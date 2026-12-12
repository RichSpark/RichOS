const DAY = 86_400_000;
// A Mac holds a tunnel and a public DNS record from the moment it is turned on until its removal has
// finished. HOST_CAPACITY bounds these rows, never rows ever written: a removed Mac frees its place.
const ON = "(desired=1 OR phase!='disabled')";
export class Store {
  constructor(db, now = Date.now) { this.db = db; this.now = now; }
  statement(sql, ...args) { return this.db.prepare(sql).bind(...args); }
  get(id) { return this.statement('SELECT * FROM hosts WHERE id=?', id).first(); }
  async nonce(id, nonce) {
    const now = this.now();
    const results = await this.db.batch([
      this.statement('DELETE FROM nonces WHERE expires_at < ?', now),
      this.statement('INSERT OR IGNORE INTO nonces(host_id,nonce,expires_at) VALUES(?,?,?)', id, nonce, now + 120_000),
    ]);
    return results[1].meta.changes === 1;
  }
  async enroll(identity, domain, capacity, pushOnly = false) {
    const now = this.now();
    // A single SQL statement enforces capacity even across Worker isolates. A push-only Mac is
    // enrolled off: it holds no tunnel or DNS record, so it takes no place.
    await this.statement(`INSERT OR IGNORE INTO hosts(id,public_key,hostname,created_at,last_seen,desired,phase)
      SELECT ?,?,?,?,?,?,? WHERE ? OR (SELECT count(*) FROM hosts WHERE ${ON}) < ?`,
    identity.id, identity.key, `c-${identity.id}-g1.${domain}`, now, now, pushOnly ? 0 : 1, pushOnly ? 'disabled' : 'pending', pushOnly ? 1 : 0, capacity).run();
    return this.get(identity.id);
  }
  async lease(id) {
    const token = crypto.randomUUID(), now = this.now();
    const result = await this.statement('UPDATE hosts SET lease_id=?,lease_until=? WHERE id=? AND lease_until < ?', token, now + 120_000, id, now).run();
    return result.meta.changes === 1 ? token : null;
  }
  async write(id, lease, fields) {
    const allowed = ['desired','phase','generation','hostname','tunnel_id','dns_id','device_key_hash','last_seen','last_error'];
    if (!Object.keys(fields).length || Object.keys(fields).some(k => !allowed.includes(k))) throw Error('invalid_fields');
    const result = await this.statement(`UPDATE hosts SET ${Object.keys(fields).map(k => k+'=?').join(',')} WHERE id=? AND lease_id=? AND lease_until >= ?`,
      ...Object.values(fields), id, lease, this.now()).run();
    if (result.meta.changes !== 1) throw Error('lease_lost');
  }
  // Turning a Mac that is off back on takes a place: the write happens only while fewer than
  // `capacity` Macs are on, in the same statement.
  async turnOn(id, lease, fields, capacity) {
    if (!Number.isInteger(capacity) || capacity < 1) throw Error('invalid_capacity');
    const result = await this.statement(`UPDATE hosts SET ${Object.keys(fields).map(k => k+'=?').join(',')}
      WHERE id=? AND lease_id=? AND lease_until >= ? AND (SELECT count(*) FROM hosts WHERE ${ON}) < ?`,
      ...Object.values(fields), id, lease, this.now(), capacity).run();
    if (result.meta.changes === 1) return;
    const host = await this.get(id);
    throw Error(host?.lease_id === lease && host.lease_until >= this.now() ? 'capacity_reached' : 'lease_lost');
  }
  async release(id, lease) { await this.statement('UPDATE hosts SET lease_id=NULL,lease_until=0 WHERE id=? AND lease_id=?', id, lease).run(); }
  // One mark per new-Mac setup, keyed by the address's one-way hash. The insert happens only while
  // that hash has fewer than `limit` marks in the last 24 hours, in one statement, so concurrent
  // setups cannot pass the limit together. Marks older than 24 hours are deleted first.
  async setup(addressHash, limit) {
    const now = this.now();
    await this.forgetSetups();
    const result = await this.statement(`INSERT INTO setup_marks(address_hash,at) SELECT ?,?
      WHERE (SELECT count(*) FROM setup_marks WHERE address_hash=? AND at > ?) < ?`, addressHash, now, addressHash, now - DAY, limit).run();
    return result.meta.changes === 1 ? { addressHash, at: now } : null;
  }
  // A setup that created nothing (the service was full) gives its mark back.
  async unsetup(mark) {
    await this.statement('DELETE FROM setup_marks WHERE rowid=(SELECT rowid FROM setup_marks WHERE address_hash=? AND at=? LIMIT 1)', mark.addressHash, mark.at).run();
  }
  async forgetSetups() { await this.statement('DELETE FROM setup_marks WHERE at <= ?', this.now() - DAY).run(); }
  // The scheduled run's hosts: up to `size`, those whose setup or removal is unfinished first, then
  // Macs that are on, for drift repair. Each list turns by `size` places per run, so every host is
  // reached within ceil(count / size) runs, however many there are.
  async pending(run, size) {
    const ids = async where => (await this.statement(`SELECT id FROM hosts WHERE ${where} ORDER BY id`).all()).results;
    const turn = (rows, n) => { if (rows.length <= n) return rows; const at = (run * n) % rows.length; return [...rows, ...rows].slice(at, at + n); };
    const unfinished = turn(await ids("(desired=1 AND phase!='active') OR (desired=0 AND phase!='disabled')"), size);
    return [...unfinished, ...turn(await ids("desired=1 AND phase='active'"), size - unfinished.length)];
  }
}
