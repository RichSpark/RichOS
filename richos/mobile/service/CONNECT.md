# Connect control protocol v1

The Worker allocates Cloudflare tunnels and DNS records. It never proxies conversations, message bodies or event streams. Cloudflare terminates public HTTPS. A supervised Mac connector forwards the tunnel to a dedicated phone-only listener on `127.0.0.1:18443`.

Every control request uses a P-256 Mac identity and signs the protocol marker, millisecond timestamp, random 128-bit nonce, HTTP method, path and SHA-256 of the exact body. See `connect/auth.mjs` for canonical encoding. Requests expire after 60 seconds. D1 rejects nonce replay. Host IDs derive from the public key; every operation additionally compares the full key.

Routes:

| Method and path | Purpose |
| --- | --- |
| GET /healthz | Non-secret configuration readiness |
| POST /v1/hosts | Enroll or retry enabling the signing Mac |
| GET /v1/host | Read the signing Mac's state |
| POST /v1/host/token | Retrieve that Mac's scoped tunnel token |
| PUT /v1/host/device | Record its paired public-key hash for the current generation |
| DELETE /v1/host | Disable and remove its allocation |

Any Mac with a valid signed identity enrolls; there is no admission step (CEO 2026-10-06: nothing is in a private pilot). `HOST_CAPACITY` is an atomic ceiling on Macs that are on: a place is any row in `hosts` that is on or whose removal has not finished (`desired=1 OR phase!='disabled'`), because each holds a tunnel and a public DNS record. A removed Mac frees its place; a push-only Mac is off and takes none. A full service answers a new Mac's `POST /v1/hosts` or turning an off Mac back on, with 503 `capacity_reached`, makes no provider call, writes no row and does not count the setup against the address. Signed DELETE and scheduled reconciliation can always turn a host off. Disabled identities keep their record for ownership and retry safety. End users do not need a Cloudflare account. The operator's Tunnel Write and zone DNS Write credential exists only as the Worker secret `CF_API_TOKEN`.

D1 holds desired state before provisioning or teardown. A bounded lease serializes operations. Provider names include the host ID and generation; retries recover resource IDs after a lost response. Reenabling a fully disabled allocation creates a new generation and hostname. Cleanup checks ownership before deleting anything. Scheduled reconciliation retries interrupted work and repairs configuration/DNS drift. The scheduled run starts every minute; every fifth minute it first repairs 2 hosts whose setup or removal is unfinished and 2 Macs that are on, each list turning by 2 places per repair run, so every host is reached within `ceil(count / 2)` repair runs and a lasting backlog never takes every turn from the Macs that are on. Due notification retries get the rest of every run (`notifications.md`). Workers Free allows one invocation 50 D1 queries (a batch is one) and 50 subrequests; the run counts both, a host repair reserving 8 queries and 6 Cloudflare calls and starts work only while it fits, so it never takes a Mac's lease without the query that releases it. The numbers live in `connect/limits.mjs`, each sized in `test/limits.test.js`. An externally deleted tunnel requires operator investigation; it is not silently replaced. No operation deletes unrelated records.

Phone authentication remains enforced on the Mac. The control service's device-key record is not an alternate authority. Local disable must close the listener and stop its connector before remote cleanup. Revoking a phone must close existing streams and persist local revocation. Tunnel tokens are secrets, never log fields or command-line arguments.

## Deployment

Apply `connect/schema.sql` to D1. Prepare an upload with `node richos/mobile/cli/mobile.mjs connect managed-artifact <private-profile.json>`. Keep account identifiers and operational evidence in the private repository. Upload the exact modules and metadata, preserve `secret_text` bindings and configure the returned schedule. Disable workers.dev, preview URLs, request logging and tracing. Verify source hashes, bindings and HTTPS health after deployment. `RICHOS_CONNECT_TOKEN_FILE=<0600 Cloudflare token file> node richos/mobile/cli/mobile.mjs connect deploy <private-profile.json>` does all of this in order (schema, upload keeping the secrets, workers.dev and previews off, schedule) and refuses unless the database's tables (exactly those the schema creates; the schema drops the private pilot's `allowed_hosts`), the bindings, module hashes, logging settings and every Custom Domain's `/healthz` read back as uploaded; it prints the version it replaced, for rollback. Health indicates configuration readiness, not that a particular Mac is reachable. Before uploading, `connect deploy` reads the zone's plan and refuses a `capacity` the zone cannot hold: every Mac that is on has one DNS record in the zone, Cloudflare's per-zone quota is 200 records for a Free zone created on or after 2024-09-01 (1,000 before; 3,500 on Pro or Business) and 50 records stay for the zone's other names. `richos.ceo` is such a Free zone, so its cap is 150.

The Free-plan rate limiter is a per-location abuse bound, not a global quota. Every request is limited to 60 a minute per internet address (`REQUEST_LIMIT`) and, once signed, per Mac identity. Setting up a new Mac (a `POST /v1/hosts` or `POST /v1/push/hosts` that would create a host) has its own limit: 10 per internet address in any 24 hours (room for an office whose Macs share one address), answered `429 setup_limit_reached` past that with `setupsPerDay` and `retryAfterSeconds` (also the `Retry-After` header): the time until the address's oldest setup in the window is 24 hours old. The Mac tells the person that wait. Every limit counts an IPv6 address by its /64, which one subscriber holds whole, as the relay does. Each new Mac signs with a fresh key, so the per-identity limit never applies to it; a real user sets up a Mac once. The count is one row per setup in D1 `setup_marks`, holding only an HMAC-SHA256 of the address keyed by the Worker secret `SETUP_SALT` and the setup time; a row is deleted 24 hours after its setup (by the next setup or the next repair run). `connect deploy` creates `SETUP_SALT` once from 32 random bytes, never prints it and keeps it on later deploys; replacing it only restarts every address's count. The request limit counts a SHA-256 of the address in the provider's ephemeral counters. Neither stores or logs the address itself. `HOST_CAPACITY` bounds resource allocations independently. Conversation traffic bypasses Worker invocations.

## Recovery and rollback

A provider outage leaves a bounded error code on the host row and desired state intact. Existing cached connector credentials can keep the data path running. A failed disable denies new token retrieval immediately; scheduled reconciliation finishes deletion. Check the host row and owned tunnel/DNS records before intervening. Preserve identity and generation records during recovery.

To suspend new control operations, deploy the closed bootstrap artifact while retaining the D1 database and secret. This does not revoke existing tunnels. To revoke a host, first disable its local listener and connector, then use its signed DELETE request or explicitly remove its owned provider resources and record the operator action privately. Do not treat a Worker rollback as a conversation-access revocation.

Run `mobile-headless.test.sh` for signature, real SQLite schema, ownership, replay, capacity, interrupted provisioning and generation tests. Live provider and Mac/phone evidence is recorded separately; these headless tests do not establish tunnel or physical-device success.

## Part 4 notification boundary

The following route names are reserved and return 404 in protocol v1:

- `PUT /v1/host/notification-device`: register or rotate an APNs token for the current host generation and paired device public-key hash.
- `POST /v1/host/notifications`: request a generic reply-ready alert for that authorized phone.
- `DELETE /v1/host/notification-device`: remove the registration.

Part 4 must use the same signed host identity, replay checks and generation lease. Registration also needs proof from the paired phone's key; a caller-provided device ID is insufficient. Bind tokens to the official bundle ID and APNs environment. The Mac never receives the operator's APNs signing credential. Notification requests carry an idempotency ID and opaque thread/event references, with no prompt, transcript, title or reply body. Disable, phone replacement and revocation invalidate the registration. Retry jobs expire after six hours; invalid tokens are deleted immediately and redacted delivery diagnostics expire after seven days. These are integration requirements, not an implemented APNs service or advertised capability.

## Mac lifecycle and message safety

The signed Mac bundle includes a digest-pinned, separately signed Apache-2.0 cloudflared helper and its license. The connector binds only to the dedicated phone listener. A small child guard observes the Mac process's pipe: normal shutdown or abrupt process exit closes it, so the guard kills and reaps only its own helper. Restart backoff is bounded at 60 seconds. No USB, network-interface or unrelated process resets are used. Local configuration and scoped credentials survive restart; the private identity and token are held in the Mac's Keychain.

Phone commands retain their existing signed protocol. Challenges are reusable for bounded concurrency and SSE reconnection, valid for ten minutes. A durable receipt binds each logical message ID to its device and exact body. A lost acknowledgement or completed Mac restart replays the original receipt without a second intake. If the Mac crashes in the narrow interval where intake acceptance is uncertain, the phone retains the text and asks the person to inspect the conversation before resending. This is a deliberate safety hold, not a promise of unlimited exactly-once delivery.

The native clients share the reference client's connection diagnosis and queue semantics. Public service readiness does not prove that an individual Mac is reachable. An independent health probe can distinguish a reported service outage from an unreachable Mac; an ambiguous network error remains ambiguous. Existing paired clients do not need the control Worker in their normal message/SSE path.
