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
// `authorize`), and the Worker cannot download anything. So only a block is held to the age of that
// check: a blocking notice is renewed with `latest.verifiedAt` exactly as the operator recorded it,
// never past 24 hours after it, and the hourly run that finds that day within its last two hours
// renews it as the same notice without the block (a dialog the person can put off with "Later"),
// whatever time its copy has left, so no healthy Worker keeps anyone locked out on an old check.
// Publication refuses a block whose copy runs past that day (policy.mjs `authorize`), so a phone that
// stops hearing from the service is not held past it either. A notice that does not block keeps renewing until an operator replaces
// it: the phones accept a release only if `verifiedAt` is at most 24 hours before the copy's issue
// time (updates.js `validate`), so once the operator's check is older than that, a renewal stamps
// `verifiedAt` with its own issue time. The audit row names the revision it renews, so every renewal
// traces back to the operator's receipt and the date of the actual download check.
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
// accept a notice naming that release (updates.js `validate`: verified at most 24 hours before issue)
// and how long a block lasts after it; `last` is when, before that, the block is lifted: two hourly
// runs, so one missed run still lifts it on time.
export const RENEWAL = Object.freeze({ cron: '23 * * * *', lifetime: 86400000, before: 43200000, proof: 86400000, last: 7200000 });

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
    if (policy.revision !== row.revision) continue;
    const checked = policy.latest ? Date.parse(policy.latest.verifiedAt) : NaN, end = checked + RENEWAL.proof;
    // A block ends with its download check's day however long its copy still runs, so the run that
    // reaches that day's last two hours lifts it even when the copy has more than 12 hours left.
    const lift = policy.severity === 'blocking' && end - now <= RENEWAL.last;
    if (!lift && Date.parse(policy.expiresAt) - now > RENEWAL.before) continue;
    const issuedAt = new Date(now).toISOString();
    const next = { ...policy, revision: (await db.prepare(NEWEST).first()).revision + 1, issuedAt, expiresAt: new Date(now + RENEWAL.lifetime).toISOString(), notice: policy.notice ?? policy.revision };
    if (policy.latest) {
      if (policy.severity === 'blocking' && !lift) {
        // Still a block: renewed only within its download check's day, which the copy phones hold may already reach.
        if (end <= Date.parse(policy.expiresAt)) continue;
        next.expiresAt = new Date(Math.min(now + RENEWAL.lifetime, end)).toISOString();
      } else {
        // The check's day is out (or never mattered): the same notice, without a block. A block never
        // let the person put it off; the dialog it leaves does, for the notice's own reminder time.
        if (lift) Object.assign(next, { severity: 'dialog', allowDismiss: true });
        if (now - checked > RENEWAL.proof) next.latest = { ...policy.latest, verifiedAt: issuedAt };
      }
    }
    try { validateTargeted(next); } catch { continue; }
    const hash = await digest(next);
    const audit = { operator: 'renewal', publishedAt: issuedAt, digest: hash, renews: policy.revision, availability: null };
    const result = await db.prepare(RENEW).bind(next.revision, JSON.stringify(next), hash, JSON.stringify(audit), issuedAt, ...scope(target), policy.revision).run();
    // Zero changes: an operator published meanwhile. Their newer revision stands; the next run looks again.
    if (result.meta?.changes === 1) renewed.push({ target, renews: policy.revision, revision: next.revision, expiresAt: next.expiresAt });
  }
  return renewed;
}
