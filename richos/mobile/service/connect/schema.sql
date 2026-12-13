-- Schema 1. Public identities and routing state only, never conversation content.
CREATE TABLE IF NOT EXISTS hosts (
  id TEXT PRIMARY KEY,
  public_key TEXT NOT NULL,
  generation INTEGER NOT NULL DEFAULT 1 CHECK (generation > 0),
  desired INTEGER NOT NULL DEFAULT 1 CHECK (desired IN (0,1)),
  phase TEXT NOT NULL DEFAULT 'pending' CHECK (phase IN ('pending','active','disabled')),
  tunnel_id TEXT,
  dns_id TEXT,
  hostname TEXT NOT NULL,
  lease_id TEXT,
  lease_until INTEGER NOT NULL DEFAULT 0,
  device_key_hash TEXT,
  created_at INTEGER NOT NULL,
  last_seen INTEGER NOT NULL,
  last_error TEXT
);
CREATE TABLE IF NOT EXISTS nonces (
  host_id TEXT NOT NULL,
  nonce TEXT NOT NULL,
  expires_at INTEGER NOT NULL,
  PRIMARY KEY (host_id, nonce)
);
CREATE INDEX IF NOT EXISTS nonces_expiry ON nonces(expires_at);
-- Schema 2 additions are idempotent. No conversation content or labels.
CREATE TABLE IF NOT EXISTS push_bindings (
  host_id TEXT PRIMARY KEY,
  revision INTEGER NOT NULL,
  device_hash TEXT,
  token TEXT,
  environment TEXT,
  topic TEXT,
  route TEXT,
  generation INTEGER NOT NULL,
  updated_at INTEGER NOT NULL,
  platform TEXT CHECK (platform IS NULL OR platform IN ('apns','fcm'))
);
-- Schema 3 (native Android push) is one additive column: NULL is an APNs row written before it.
-- An existing schema-2 database gets it once, before the schema-3 Worker is deployed, with exactly
-- the statement on the next line (the tests execute that line against a schema-2 database):
-- migrate 3: ALTER TABLE push_bindings ADD COLUMN platform TEXT CHECK (platform IS NULL OR platform IN ('apns','fcm'));
CREATE TABLE IF NOT EXISTS push_jobs (
  host_id TEXT NOT NULL,
  event_ref TEXT NOT NULL,
  thread_ref TEXT NOT NULL,
  revision INTEGER NOT NULL,
  expires_at INTEGER NOT NULL,
  next_at INTEGER NOT NULL,
  attempts INTEGER NOT NULL DEFAULT 0,
  state TEXT NOT NULL DEFAULT 'pending',
  preview TEXT,
  PRIMARY KEY (host_id, event_ref)
);
CREATE INDEX IF NOT EXISTS push_jobs_due ON push_jobs(state,next_at);
-- Expiry deletes by time alone, every minute (connect/notifications.mjs), so it needs its own index.
CREATE INDEX IF NOT EXISTS push_jobs_expiry ON push_jobs(expires_at);
-- Schema 4: new-Mac setup marks, one per setup, for the per-address limit of setups in any 24
-- hours. address_hash is an HMAC-SHA256 of the internet address keyed by the SETUP_SALT secret,
-- never the address; a mark is deleted 24 hours after `at` (on the next setup or scheduled run).
CREATE TABLE IF NOT EXISTS setup_marks (
  address_hash TEXT NOT NULL CHECK (length(address_hash) = 64),
  at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS setup_marks_address ON setup_marks(address_hash,at);
-- Expiry deletes by time alone (every setup and every scheduled run), so it needs its own index.
CREATE INDEX IF NOT EXISTS setup_marks_expiry ON setup_marks(at);
-- Schema 5: the private pilot's admission table is gone ("Nothing is in a private pilot", CEO
-- 2026-10-06). Nothing has read it since; every deploy drops it, so no database keeps it.
DROP TABLE IF EXISTS allowed_hosts;
