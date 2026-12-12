// EVERY LIMIT IN THE HOSTED SERVICES, BESIDE ITS TWO NUMBERS (Hank's audit, kind B, 2026-12-12:
// "a limit from a first version nobody sized for real use"). Each row says what one real user needs
// and what the limit protects, and its check fails when the two disagree. The inventory test fails on
// any rate limit, row cap or batch limit in the service code that no row claims, so a new unsized
// limit cannot land.
const test = require('node:test'), assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');
const { fixture } = require('./connect-fixture.cjs');

const MOBILE = join(__dirname, '..');
const FILES = ['cli/connect.mjs', 'cli/report.mjs', 'service/connect-worker.mjs', 'service/connect/store.mjs', 'service/connect/notifications.mjs',
  'service/connect/lifecycle.mjs', 'service/connect/limits.mjs', 'service/report-worker.mjs', 'service/report/store.mjs', 'review-mock/wrangler.example.toml'];
// What counts as a limit: a rate-limit binding, a SQL LIMIT above 1, a row-count cap, a `limit = n`
// default, and every number in connect/limits.mjs and the notification and relay share constants.
const LIMIT = /simple\s*[:=]\s*\{\s*limit|\bLIMIT\s+(\?|[2-9]|\d{2,})|count\(\*\)[^;]*?\)\s*<\s*(\?|\d)|\blimit\s*=\s*\d|export const [A-Z_]+ = \d|export const ADDRESS_/;

const MINUTE = 60_000, HOUR = 3_600_000, DAY = 86_400_000;
// The Connect cap as deployed: richos.ceo is a Free zone created 2026-09-22 (200 DNS records).
const CAPACITY = 150;

// [file, the line's own words, what it is sized against]. Each claim is checked by the test named.
const SIZED = [
  ['cli/connect.mjs', "name: 'REQUEST_LIMIT'", 'Connect requests per address and per Mac a minute: an office of SETUPS_PER_DAY Macs pairing at once'],
  ['service/connect/limits.mjs', 'SETUPS_PER_DAY', 'new Macs per address a day: an office, against HOST_CAPACITY'],
  ['service/connect/store.mjs', 'FROM hosts WHERE ${ON}) < ?', 'HOST_CAPACITY: Macs that are on, against the zone\'s DNS records'],
  ['service/connect/store.mjs', 'FROM setup_marks WHERE address_hash=? AND at > ?) < ?', 'SETUPS_PER_DAY, counted'],
  ['service/connect/limits.mjs', 'RUN_QUERIES', 'Cloudflare\'s per-invocation allowances, not ours to size'],
  ['service/connect/limits.mjs', 'HOST_QUERIES', 'what one host repair can spend'],
  ['service/connect/limits.mjs', 'HOSTS_EACH', 'repair turns: every host within a day at full capacity'],
  ['service/connect/notifications.mjs', 'JOB_LIFETIME', 'notifications through a push outage of hours, every Mac at capacity'],
  ['service/connect/notifications.mjs', 'RETRY_EVERY', 'the same'],
  ['service/connect/notifications.mjs', 'DOWN_AFTER', 'the same'],
  ['service/connect/notifications.mjs', 'HOST_SENDS', 'sends to one Mac a run: they end inside its lease'],
  ['service/connect/notifications.mjs', 'FROM push_jobs WHERE host_id=?) < ?', 'HOST_QUEUE, counted'],
  ['service/connect/notifications.mjs', 'ORDER BY next_at LIMIT 200', 'due rows read a run: more than one run can send'],
  ['cli/report.mjs', "name: 'CREATE_LIMIT'", 'reports a minute: a day\'s share sent at once by an outbox'],
  ['cli/report.mjs', "name: 'STATUS_LIMIT'", 'status reads a minute: every waiting report, every outbox pass'],
  ['cli/report.mjs', "name: 'UPLOAD_LIMIT'", 'screenshots a minute: one report\'s worth'],
  ['service/report/store.mjs', 'export const ADDRESS_DAY', 'one address\'s share of the relay\'s day'],
  ['service/report/store.mjs', 'export const ADDRESS_SHARE', 'the same'],
  ['service/report/store.mjs', 'limit = 25', 'screenshot sets cleaned an hour, against the day\'s reports'],
  ['service/report/store.mjs', 'a.deleted_at IS NULL) LIMIT ?3', 'the same 25, counted'],
  ['cli/connect.mjs', 'export const ZONE_RESERVE', 'DNS records kept for the zone\'s other names, beside HOST_CAPACITY'],
  ['review-mock/wrangler.example.toml', 'simple = { limit = 10, period = 60 }', 'review sign-ins: two reviewer accounts, guarding a password'],
];

test('every limit in the hosted services is in this table, beside its two numbers', () => {
  const unsized = [];
  for (const file of FILES) {
    readFileSync(join(MOBILE, file), 'utf8').split('\n').forEach((line, i) => {
      if (LIMIT.test(line) && !SIZED.some(([f, words]) => f === file && line.includes(words))) unsized.push(`${file}:${i + 1}: ${line.trim()}`);
    });
  }
  assert.deepEqual(unsized, [], 'a limit nobody sized; add its row and its check here');
  for (const [file, words] of SIZED) assert(readFileSync(join(MOBILE, file), 'utf8').includes(words), `${file} no longer says ${words}`);
});

test('Connect: one address, an office included, never takes more than a tenth of the Macs that can be on in a day', async () => {
  const { SETUPS_PER_DAY } = await import('../service/connect/limits.mjs');
  const { managedArtifact, zoneRoom } = await import('../cli/connect.mjs');
  // B1 and B2: an office's Macs all fit, and one address's day is at most a tenth of the cap.
  assert(SETUPS_PER_DAY >= 10, 'an office of ten Macs behind one address sets them all up');
  assert(SETUPS_PER_DAY * 10 <= CAPACITY, `one address takes ${SETUPS_PER_DAY} of ${CAPACITY} places a day`);
  // B3: the cap fits the zone's DNS records with room for its other names.
  assert.equal(zoneRoom({ name: 'richos.ceo', plan: { legacy_id: 'free' }, created_on: '2026-09-22T00:04:22Z' }).room, CAPACITY);
  // The request limit: an office of SETUPS_PER_DAY Macs pairing in the same minute (setup, token,
  // device, push registration) fits it.
  const binding = managedArtifact({ accountId: 'a'.repeat(32), zoneId: 'b'.repeat(32), databaseId: '11111111-2222-3333-4444-555555555555', domain: 'richos.ceo', capacity: CAPACITY })
    .metadata.bindings.find(b => b.name === 'REQUEST_LIMIT');
  assert.equal(binding.simple.period, 60);
  assert(SETUPS_PER_DAY * 4 <= binding.simple.limit, 'an office pairing all its Macs at once is not refused');
});

test('Connect: every host is reached by the repair run within a day at full capacity, and a repair fits its allowance', async t => {
  const { HOSTS_EACH, REPAIR_EVERY, HOST_SUBREQUESTS, RUN_QUERIES, HOST_QUERIES } = await import('../service/connect/limits.mjs');
  // B4: the worst case is every place's host unfinished at once.
  assert(Math.ceil(CAPACITY / HOSTS_EACH) * REPAIR_EVERY * MINUTE <= DAY, 'a stuck setup or removal waits under a day');
  assert(2 + 2 * HOSTS_EACH * HOST_QUERIES <= RUN_QUERIES, 'a repair run fits one invocation');
  // A new Mac's whole setup through the real provider adapter: its Cloudflare calls stay inside HOST_SUBREQUESTS.
  const { Provider } = await import('../service/connect/provider.mjs');
  const calls = [];
  const provider = new Provider({ CF_API_TOKEN: 't', CF_ACCOUNT_ID: 'a'.repeat(32), CF_ZONE_ID: 'b'.repeat(32) }, async (url, init) => {
    calls.push(`${init.method} ${url}`);
    const ok = result => new Response(JSON.stringify({ success: true, result }));
    if (init.method === 'POST' && url.includes('/cfd_tunnel')) return ok({ id: 'tunnel-1', name: 'richos-' + 'c'.repeat(32) + '-g1' });
    if (url.includes('/cfd_tunnel/tunnel-1')) return ok(url.endsWith('/configurations') ? {} : { id: 'tunnel-1', name: 'richos-' + 'c'.repeat(32) + '-g1' });
    if (init.method === 'POST' && url.includes('/dns_records')) return ok({ id: 'dns-1' });
    return ok([]);
  });
  const f = await fixture(t), { transition } = await import('../service/connect/lifecycle.mjs');
  await f.store.statement("INSERT INTO hosts(id,public_key,hostname,created_at,last_seen,desired,phase) VALUES(?,?,?,0,0,1,'pending')", 'c'.repeat(32), 'k', `c-${'c'.repeat(32)}-g1.richos.ceo`).run();
  const before = f.env.DB.queries;
  await transition(f.store, provider, 'c'.repeat(32), 'reconcile', 'richos.ceo', CAPACITY);
  const spent = f.env.DB.queries - before, row = await f.store.get('c'.repeat(32));
  assert.equal(row.phase, 'active', row.last_error);
  assert(calls.length <= HOST_SUBREQUESTS, calls.join('\n'));
  assert(spent <= HOST_QUERIES, 'queries: ' + spent);
});

test('Connect: through a three-hour push outage, every Mac at capacity gets every notification once it ends', async t => {
  // B5. One real user: 20 notifications in three hours (an unread reply every nine minutes, a busy
  // afternoon). Every Mac at the cap has them at once. Each minute's run stays inside Workers Free's
  // 50 D1 queries and 50 subrequests; nothing expires unsent and nothing is sent twice.
  const { JOB_LIFETIME, HOST_QUEUE } = await import('../service/connect/notifications.mjs');
  const { RUN_SUBREQUESTS } = await import('../service/connect/limits.mjs');
  const PER_MAC = 20, OUTAGE = 3 * HOUR;
  // A Mac's sends end inside its 120-second lease: each waits at most 10 s, plus one FCM token.
  const { HOST_SENDS } = await import('../service/connect/notifications.mjs');
  assert((HOST_SENDS + 1) * 10_000 <= 120_000 / 1.5, 'a Mac\'s sends take at most two thirds of its lease');
  assert(PER_MAC <= HOST_QUEUE);
  const f = await fixture(t); f.env.HOST_CAPACITY = String(CAPACITY);
  const start = 1790037000000, ids = [];
  for (let i = 0; i < CAPACITY; i++) {
    const id = i.toString(16).padStart(32, '0'); ids.push(id);
    await f.store.statement("INSERT INTO hosts(id,public_key,hostname,created_at,last_seen,desired,phase,tunnel_id,dns_id,device_key_hash) VALUES(?,?,?,0,0,1,'active','t','d',?)", id, 'k', `c-${id}-g1.example.com`, 'a'.repeat(64)).run();
    await f.store.statement("INSERT INTO push_bindings(host_id,revision,device_hash,token,environment,topic,route,generation,updated_at) VALUES(?,1,?,?,'sandbox','dev.richos.mobile.integration','connect',1,0)", id, 'a'.repeat(64), 'd'.repeat(64)).run();
  }
  const provider = f.provider; let providerCalls = 0;
  for (const name of ['createTunnel', 'configure', 'dns', 'remove']) { const original = provider[name]; provider[name] = async (...a) => { providerCalls++; return original(...a); }; }
  const delivered = new Map();
  f.pushOutcome('retry');
  let minute = 0, made = 0;
  for (; minute < 24 * 60; minute++) {
    const now = start + minute * MINUTE;
    if (now >= start + OUTAGE) f.pushOutcome('sent');
    // Notifications made during the outage: each Mac's 20 spread over the three hours; the Mac's own
    // first attempt failed, so each waits its first two-minute retry.
    if (minute < 180) for (const [i, id] of ids.entries()) if ((minute + i) % 9 === 0 && made < CAPACITY * PER_MAC) {
      await f.store.statement('INSERT INTO push_jobs(host_id,event_ref,thread_ref,revision,expires_at,next_at,attempts) VALUES(?,?,?,1,?,?,1)',
        id, `${minute}-${id}`.padEnd(64, '0'), 'c'.repeat(64), now + JOB_LIFETIME, now + 2 * MINUTE).run();
      made++;
    }
    const pushesBefore = f.pushes.length, callsBefore = providerCalls, queries = f.env.DB.queries;
    f.env.DB.ceiling = queries + 50;
    try { await f.reconcile(); } finally { f.env.DB.ceiling = Infinity; }
    assert(f.pushes.length - pushesBefore + providerCalls - callsBefore <= RUN_SUBREQUESTS, `minute ${minute}: subrequests`);
    if (now >= start + OUTAGE) for (const p of f.pushes.slice(pushesBefore)) {
      assert(!delivered.has(p.job.event_ref), 'never sent twice'); delivered.set(p.job.event_ref, now);
    }
    if (minute >= 180 && delivered.size === made) break;
    f.advance(MINUTE);
  }
  assert.equal(made, CAPACITY * PER_MAC);
  assert.equal(delivered.size, made, `${delivered.size} of ${made} delivered`);
  const last = Math.max(...delivered.values()), drained = (last - (start + OUTAGE)) / MINUTE;
  assert(last < start + 180 * MINUTE + JOB_LIFETIME - OUTAGE, 'the last one is sent before the first ones expire');
  assert(drained <= 120, `the backlog of ${made} is sent within two hours of the outage ending (took ${drained} minutes)`);
  t.diagnostic(`${made} notifications from ${CAPACITY} Macs, all sent ${drained} minutes after a three-hour outage ended`);
  assert.equal((await f.store.statement('SELECT count(*) AS n FROM hosts WHERE lease_id IS NOT NULL').first()).n, 0);
});

test('Relay: one address never uses up the day, and an outbox sends a day\'s share in one pass', async () => {
  const { ADDRESS_DAY, ADDRESS_SHARE } = await import('../service/report/store.mjs');
  const { reportArtifact, operate } = await import('../cli/report.mjs');
  const { MAX_IMAGES } = await import('../service/report/images.mjs');
  const limits = Object.fromEntries(reportArtifact({ stage: 'test', worker: 'richos-report-test', hostname: 'report-test.richos.ceo', repository: 'richos-test/report-relay-test',
    accountId: 'a'.repeat(32), databaseId: '11111111-2222-3333-4444-555555555555', appId: '123', installationId: '456', botLogin: 'richos-reports-test[bot]',
    label: 'richdoctor', bucket: 'richos-report-test' }).metadata.bindings.filter(b => b.type === 'ratelimit').map(b => [b.name, b.simple]));
  // B6 and B7: the operator cannot set a day one address can use up (control refuses it).
  assert(ADDRESS_SHARE >= 5);
  await assert.rejects(operate('control', { stage: 'test', worker: 'richos-report-test', hostname: 'report-test.richos.ceo', repository: 'richos-test/report-relay-test',
    accountId: 'a'.repeat(32), databaseId: '11111111-2222-3333-4444-555555555555', appId: '123', installationId: '456', botLogin: 'richos-reports-test[bot]',
    label: 'richdoctor', bucket: 'richos-report-test' }, ['on', 'Rich', String(ADDRESS_SHARE * ADDRESS_DAY.reports - 1), '1250'], { token: 't', fetch: async () => { throw Error('no read'); } }), /at least/);
  // Creates: a day's share in one minute (an outbox reconnecting sends them together).
  assert.equal(limits.CREATE_LIMIT.limit, ADDRESS_DAY.reports);
  // Uploads: one report's screenshots in one minute.
  assert(limits.UPLOAD_LIMIT.limit >= MAX_IMAGES);
  // Status: every waiting report of the day's share read once a pass, four passes a minute
  // (RETRY_EVERY, 15 s, app/src-tauri/src/bug_report.rs).
  assert(limits.STATUS_LIMIT.limit >= 4 * ADDRESS_DAY.reports);
  // Cleanup: 25 screenshot sets an hour outpaces the most reports the smallest allowed day holds.
  assert(25 * 24 >= ADDRESS_SHARE * ADDRESS_DAY.reports);
});

test('Review host: two reviewer accounts sign in well inside the sign-in limit that guards their password', () => {
  const toml = readFileSync(join(MOBILE, 'review-mock/wrangler.example.toml'), 'utf8');
  const [, limit] = /simple = \{ limit = (\d+), period = 60 \}/.exec(toml);
  const reviewers = (toml.match(/username/g) || []).length || 2;
  assert(reviewers * 3 <= Number(limit), 'each reviewer may mistype twice in a minute');
  assert(Number(limit) * 60 * 24 <= 15_000, 'at most 15,000 guesses a day per address against a reviewer password');
});

test('Connect and the relay count an IPv6 address by its /64, the same way', async () => {
  const connect = (await import('../service/connect/auth.mjs')).addressOf, relay = (await import('../service/report-worker.mjs')).addressOf;
  for (const ip of ['203.0.113.7', '2001:db8:1:2:aaaa:bbbb:cccc:dddd', '2001:db8:1:2::1', '2001:DB8:0001:0002::ffff', '::ffff:198.51.100.4', '2001:db8::', 'unknown'])
    assert.equal(connect(ip), relay(ip), ip);
  assert.equal(connect('2001:db8:1:2:aaaa:bbbb:cccc:dddd'), connect('2001:db8:1:2::9'));
  assert.notEqual(connect('2001:db8:1:2::1'), connect('2001:db8:1:3::1'));
});
