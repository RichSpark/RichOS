// Renewal: a published notice stays served until a newer one replaces it, with no hand step.
// Every policy still lives at most 24 hours, because that lifetime is the phones' protection against
// a dead service: a phone that stops hearing from the service releases any block and feature switch
// when its copy expires (README, "Failure and recovery"). So the Worker's own schedule re-issues each
// app's newest notice as a new revision before it expires. If the Worker or its database is gone,
// renewal stops with it, and every phone's copy still expires within a day, exactly as before.
//
// A renewal copies the notice unchanged except for its revision, its validity times and `notice`,
// the revision of the operator's publication it continues. A phone keys "Later" to that notice, not
// to the revision, so a routine renewal never brings back a dialog the user put off; an operator's
// publication has no `notice` (policy.mjs `authorize` refuses one), so a new notice resets "Later".
//
// A notice that names a release was published with an operator's download receipt (policy.mjs
// `authorize`). The Worker cannot download anything, so a renewal keeps `latest.verifiedAt` as the
// operator recorded it and never runs past 24 hours after it: the window the phones accept a download
// check for. A notice naming a release therefore ends a day after its download check, block included,
// unless the operator checks the download again and publishes. The audit row names the revision it
// renews, so every renewal traces back to the operator's receipt.
// This is the only write in the Worker, and no HTTP route reaches it.
import { TARGETS, TARGET_LATEST, scope, validateTargeted } from './policy-store.mjs';

// One statement: the insert happens only if it is newer than every stored revision, so two
// operators racing, a renewal meeting a publication, a replayed request or an out-of-order rollback
// can never lower the latest. D1's HTTP API binds parameters as strings; CAST keeps the comparison numeric.
export const PUBLISH = `INSERT INTO revisions (revision, policy, digest, audit, published_at)
SELECT CAST(?1 AS INTEGER), ?2, ?3, ?4, ?5
WHERE CAST(?1 AS INTEGER) > (SELECT COALESCE(MAX(revision), 0) FROM revisions)`;
// A renewal also requires that the notice it copies is still its app's newest, so an operator's
// publication or withdrawal landing during the run is never followed by the old notice again.
// Parameters 6 to 8 are the target's scope, 9 the copied revision.
export const RENEW = `${PUBLISH}
AND (SELECT MAX(revision) FROM revisions WHERE COALESCE(json_extract(policy, ?6), ?7) = ?8) = CAST(?9 AS INTEGER)`;
const NEWEST = 'SELECT COALESCE(MAX(revision), 0) AS revision FROM revisions';

// Hourly. A notice is renewed once it has less than 12 hours left, so a phone that checks at any
// time always holds a copy with at least 11 hours to run, and a schedule that misses a few runs
// still renews before anything expires. `proof` is how long after a download check the phones
// accept a notice naming that release (updates.js `validate`: verified at most 24 hours before issue).
export const RENEWAL = Object.freeze({ cron: '23 * * * *', lifetime: 86400000, before: 43200000, proof: 86400000 });

// The same digest as policy.mjs `digest`: SHA-256 of the policy's JSON.
async function digest(policy) {
  const bytes = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(JSON.stringify(policy)));
  return [...new Uint8Array(bytes)].map(byte => byte.toString(16).padStart(2, '0')).join('');
}

export async function renew(db, now = Date.now()) {
  const renewed = [];
  for (const target of TARGETS) {
    const row = await db.prepare(TARGET_LATEST).bind(...scope(target)).first();
    if (!row) continue;
    // A stored row that is not valid is not served either (policy-store.mjs `latest`); never copy it.
    let policy; try { policy = validateTargeted(JSON.parse(row.policy)); } catch { continue; }
    const expires = Date.parse(policy.expiresAt);
    if (policy.revision !== row.revision || expires - now > RENEWAL.before) continue;
    let until = now + RENEWAL.lifetime;
    if (policy.latest) until = Math.min(until, Date.parse(policy.latest.verifiedAt) + RENEWAL.proof);
    // Nothing to add: the download check's window is already used up by the copy phones hold.
    if (until <= Math.max(now, expires)) continue;
    const issuedAt = new Date(now).toISOString();
    const next = { ...policy, revision: (await db.prepare(NEWEST).first()).revision + 1, issuedAt, expiresAt: new Date(until).toISOString(), notice: policy.notice ?? policy.revision };
    try { validateTargeted(next); } catch { continue; }
    const hash = await digest(next);
    const audit = { operator: 'renewal', publishedAt: issuedAt, digest: hash, renews: policy.revision, availability: null };
    const result = await db.prepare(RENEW).bind(next.revision, JSON.stringify(next), hash, JSON.stringify(audit), issuedAt, ...scope(target), policy.revision).run();
    // Zero changes: an operator published meanwhile. Their newer revision stands; the next run looks again.
    if (result.meta?.changes === 1) renewed.push({ target, renews: policy.revision, revision: next.revision, expiresAt: next.expiresAt });
  }
  return renewed;
}
