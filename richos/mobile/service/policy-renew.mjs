// Renewal: a published notice stays served until a newer one replaces it, with no hand step.
// Every policy still lives at most 24 hours, because that lifetime is the phones' protection against
// a dead service: a phone that stops hearing from the service releases any block and feature switch
// when its copy expires (README, "Failure and recovery"). So the Worker's own schedule re-issues each
// app's newest notice as a new revision before it expires. If the Worker or its database is gone,
// renewal stops with it, and every phone's copy still expires within a day, exactly as before.
//
// A renewal copies the notice unchanged except for its revision and its validity times. A notice
// that names a release was published with an operator's download receipt (policy.mjs `authorize`);
// the renewal carries that release forward and re-dates `latest.verifiedAt` to its own issue time, so
// the phones' rule that the release was verified within 24 hours of issue keeps passing. The audit
// row names the revision it renews, so every renewal traces back to the operator's receipt.
// This is the only write in the Worker, and no HTTP route reaches it.
import { TARGETS, TARGET_LATEST, scope, validateTargeted } from './policy-store.mjs';

// One statement: the insert happens only if it is newer than every stored revision, so two
// operators racing, a renewal meeting a publication, a replayed request or an out-of-order rollback
// can never lower the latest. D1's HTTP API binds parameters as strings; CAST keeps the comparison numeric.
export const PUBLISH = `INSERT INTO revisions (revision, policy, digest, audit, published_at)
SELECT CAST(?1 AS INTEGER), ?2, ?3, ?4, ?5
WHERE CAST(?1 AS INTEGER) > (SELECT COALESCE(MAX(revision), 0) FROM revisions)`;
const NEWEST = 'SELECT COALESCE(MAX(revision), 0) AS revision FROM revisions';

// Hourly. A notice is renewed once it has less than 12 hours left, so a phone that checks at any
// time always holds a copy with at least 11 hours to run, and a schedule that misses a few runs
// still renews before anything expires.
export const RENEWAL = Object.freeze({ cron: '23 * * * *', lifetime: 86400000, before: 43200000 });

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
    if (policy.revision !== row.revision || Date.parse(policy.expiresAt) - now > RENEWAL.before) continue;
    const issuedAt = new Date(now).toISOString();
    const next = { ...policy, revision: (await db.prepare(NEWEST).first()).revision + 1, issuedAt, expiresAt: new Date(now + RENEWAL.lifetime).toISOString() };
    if (policy.latest) next.latest = { ...policy.latest, verifiedAt: issuedAt };
    validateTargeted(next);
    const hash = await digest(next);
    const audit = { operator: 'renewal', publishedAt: issuedAt, digest: hash, renews: policy.revision, availability: null };
    const result = await db.prepare(PUBLISH).bind(next.revision, JSON.stringify(next), hash, JSON.stringify(audit), issuedAt).run();
    // Zero changes: an operator published meanwhile. Their newer revision stands; the next run looks again.
    if (result.meta?.changes === 1) renewed.push({ target, renews: policy.revision, revision: next.revision, expiresAt: next.expiresAt });
  }
  return renewed;
}
