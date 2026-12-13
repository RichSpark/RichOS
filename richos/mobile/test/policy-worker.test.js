// Hosted update policy: the exact Worker module and the operator publish path, sharing one
// SQLite database behind a D1 binding and Cloudflare's D1 query API. No timers: every wait is
// released by the test, and every read waits on a stream receipt.
const test = require('node:test');
const assert = require('node:assert/strict');
const { DatabaseSync } = require('node:sqlite');
const { readFileSync, writeFileSync, chmodSync, rmSync } = require('node:fs');
const { createHash } = require('node:crypto');
const { spawnSync } = require('node:child_process');
const { join, resolve } = require('node:path');
const { createScratch } = require('./storage.cjs');
const mobile = resolve(__dirname, '..');
const TOKEN = 'operator-token-sentinel-0123456789';
// The installed app is the shipped version and build; the notice offers the next minor version.
const release = require('../release-config.json');
const later = release.version.replace(/^(\d+)\.(\d+).*$/, (_, major, minor) => `${major}.${Number(minor) + 1}.0`);
const profile = { accountId: 'a'.repeat(32), databaseId: '11111111-2222-3333-4444-555555555555', hostname: 'updates.example.com' };

async function modules() {
  return { worker: await import('../service/policy-worker.mjs'), store: await import('../service/policy-store.mjs'), hosted: await import('../service/policy-hosted.mjs'), authoring: await import('../service/policy.mjs') };
}

function harness(t, worker, { schema = true } = {}) {
  const db = new DatabaseSync(':memory:'); t.after(() => db.close());
  if (schema) db.exec(readFileSync(join(mobile, 'service/policy-schema.sql'), 'utf8'));
  const workerSQL = [], api = { calls: 0, refuse: null };
  const bound = (sql, args) => { const query = db.prepare(sql); return {
    first: async () => query.get(...args) || null,
    all: async () => ({ results: query.all(...args) }),
    run: async () => ({ meta: { changes: Number(query.run(...args).changes) } }),
  }; };
  const DB = { prepare(sql) { workerSQL.push(sql); return { ...bound(sql, []), bind: (...args) => bound(sql, args) }; } };
  const env = { DB };
  // Cloudflare's D1 query API and the public hostname, both backed by the same database.
  async function fetch(url, init = {}) {
    const { pathname, hostname } = new URL(url);
    if (hostname === profile.hostname) return worker.handle(new Request(url, { headers: init.headers }), env);
    api.calls++;
    assert.equal(pathname, `/client/v4/accounts/${profile.accountId}/d1/database/${profile.databaseId}/query`);
    assert.equal(init.method, 'POST'); assert.equal(init.redirect, 'error');
    if (api.refuse) return Response.json({ success: false, errors: [{ code: 10000, message: `Authentication error for ${init.headers.Authorization}` }] }, { status: api.refuse });
    if (init.headers.Authorization !== `Bearer ${TOKEN}`) return Response.json({ success: false, errors: [{ code: 10000 }] }, { status: 403 });
    const { sql, params } = JSON.parse(init.body);
    assert(params.every(value => typeof value === 'string'), 'D1 HTTP parameters are strings');
    const query = db.prepare(sql);
    const result = query.columns().length ? { results: query.all(...params), meta: { changes: 0 } } : { results: [], meta: { changes: Number(query.run(...params).changes) } };
    return Response.json({ success: true, errors: [], messages: [], result: [{ success: true, ...result }] });
  }
  const get = (path, init) => worker.handle(new Request('https://updates.example.com' + path, init), env);
  const rows = () => db.prepare('SELECT revision, digest, audit FROM revisions ORDER BY revision').all();
  return { db, env, get, fetch, api, rows, workerSQL };
}

function policy(revision, extra = {}) {
  const now = Date.now();
  return { schema: 1, revision, issuedAt: new Date(now).toISOString(), expiresAt: new Date(now + 3600000).toISOString(),
    severity: 'none', title: '', message: '', allowDismiss: true, remindAfterSeconds: 60, ...extra };
}
function notice(revision) {
  const verifiedAt = new Date(Date.now() - 60000).toISOString();
  return policy(revision, { severity: 'banner', title: 'Update available', message: `RichOS ${later} is ready in the App Store.`,
    latest: { version: later, build: '3', minimumOS: '16.0', appId: '1234567890', storefronts: ['USA'], verifiedAt } });
}
const receipt = value => ({ downloadVerified: true, ...value.latest, evidence: 'Downloaded on a supported test iPhone in USA' });

async function publisher(t, options) {
  const m = await modules(), h = harness(t, m.worker, options);
  const request = (value, extra = {}) => ({ operator: 'release-operator', policy: value, previewDigest: m.authoring.preview(value, []).digest, ...extra });
  const publish = (value, extra) => m.hosted.publishHosted(profile, request(value, extra), { token: TOKEN, fetch: h.fetch });
  return { ...m, ...h, request, publish };
}

test('served policy is exactly the latest published revision, read back through the public route', async t => {
  const p = await publisher(t);
  assert.equal((await p.get('/v1/policy')).status, 503, 'an empty store serves no policy rather than an invented one');
  const first = policy(1, { features: { recording: false } });
  const published = await p.publish(first);
  assert.equal(published.revision, 1); assert.equal(published.served, 1); assert.equal(published.servedError, null);
  let response = await p.get('/v1/policy');
  assert.equal(response.status, 200);
  assert.equal(response.headers.get('cache-control'), 'no-store');
  assert.match(response.headers.get('content-type'), /^application\/json/);
  assert.deepEqual(await response.json(), first);
  const second = notice(2);
  await p.publish(second, { availability: receipt(second) });
  response = await p.get('/v1/policy');
  assert.deepEqual(await response.json(), second);
  assert.deepEqual((await (await p.get('/healthz')).json()), { service: 'richos-update-policy', protocol: 1, ready: true, revision: 2 });
});

test('the operator schema command creates the append-only store through the D1 API, repeatably', async t => {
  const p = await publisher(t, { schema: false });
  assert.equal(p.hosted.schemaStatements().length, 3);
  const first = await p.hosted.applySchema(profile, { token: TOKEN, fetch: p.fetch });
  assert.deepEqual(first.schema, ['revisions', 'revisions_no_delete', 'revisions_no_update']);
  assert.deepEqual((await p.hosted.applySchema(profile, { token: TOKEN, fetch: p.fetch })).schema, first.schema);
  await p.publish(policy(1));
  assert.throws(() => p.db.exec('DELETE FROM revisions'), /append-only/);
  assert.equal((await (await p.get('/v1/policy')).json()).revision, 1);
});

test('deploy-hosted applies the schema, uploads the exact modules, attaches the name and reads everything back', async t => {
  const p = await publisher(t, { schema: false });
  const artifact = p.hosted.workerArtifact(profile), seen = [];
  let uploaded = null, tamper = false, schedules = [];
  const ok = result => new Response(JSON.stringify({ success: true, result }));
  const fetch = async (url, init = {}) => {
    const path = url.replace(`https://api.cloudflare.com/client/v4/accounts/${profile.accountId}`, ''), method = init.method || 'GET';
    if (path.startsWith('/workers/')) seen.push(`${method} ${path}`);
    if (method === 'PUT' && path === '/workers/scripts/richos-update-policy') { uploaded = init.body; return ok({ id: 'version-1' }); }
    if (path === '/workers/scripts/richos-update-policy/subdomain') { assert.deepEqual(JSON.parse(init.body), { enabled: false, previews_enabled: false }); return ok({}); }
    if (path === '/workers/scripts/richos-update-policy/schedules') {
      if (method === 'PUT') { schedules = JSON.parse(init.body).map(row => ({ ...row, created_on: 'now' })); return ok({ schedules }); }
      return ok({ schedules });
    }
    if (path === '/workers/domains') { assert.deepEqual(JSON.parse(init.body), { hostname: 'updates.example.com', service: 'richos-update-policy', zone_name: 'example.com' }); return ok({}); }
    if (path === '/workers/scripts/richos-update-policy/settings') return ok({ bindings: [{ name: 'DB', type: 'd1', id: profile.databaseId }], logpush: false, tail_consumers: [], observability: { enabled: false } });
    if (path.endsWith('/content/v2')) { const form = new FormData(); for (const m of artifact.modules) form.append(m.name, new Blob([tamper ? m.source + ' ' : m.source]), m.name); return new Response(form); }
    return p.fetch(url, init);
  };
  const result = await p.hosted.deployHosted(profile, { token: TOKEN, fetch });
  assert.deepEqual(result.schema.schema, ['revisions', 'revisions_no_delete', 'revisions_no_update']);
  assert.deepEqual(JSON.parse(await uploaded.get('metadata').text()), artifact.metadata);
  for (const m of artifact.modules) assert.equal(await uploaded.get(m.name).text(), m.source);
  assert(seen.indexOf('PUT /workers/domains') > seen.indexOf('PUT /workers/scripts/richos-update-policy'), 'the name is attached after the upload');
  assert.deepEqual(result.bindings, [`DB:d1:${profile.databaseId}`]);
  assert.deepEqual(result.schedules, ['23 * * * *'], 'the renewal schedule is set and read back');
  assert(seen.indexOf('PUT /workers/scripts/richos-update-policy/schedules') > seen.indexOf('PUT /workers/scripts/richos-update-policy'), 'the schedule is set after the code it runs');
  assert.deepEqual(result.health, { service: 'richos-update-policy', protocol: 1, ready: true, revision: 0 });
  tamper = true;
  await assert.rejects(p.hosted.deployHosted(profile, { token: TOKEN, fetch }), /read back as/);
});

test('a stale or out-of-order revision is never served over a newer one', async t => {
  const p = await publisher(t);
  await p.publish(policy(5));
  await assert.rejects(p.publish(policy(3)), /new increasing revision \(hosted revision is 5\)/);
  await assert.rejects(p.publish(policy(5)), /new increasing revision/);
  // The statement itself refuses a lower revision, even if the CLI's pre-check was skipped.
  const stale = policy(4);
  assert.equal(Number(p.db.prepare(p.hosted.PUBLISH).run('4', JSON.stringify(stale), 'a'.repeat(64), '{}', 'now').changes), 0);
  // A hand-inserted older row still loses to the newest.
  p.db.prepare('INSERT INTO revisions VALUES (?, ?, ?, ?, ?)').run(4, JSON.stringify(stale), 'a'.repeat(64), '{}', 'now');
  assert.equal((await (await p.get('/v1/policy')).json()).revision, 5);
  assert.throws(() => p.db.exec('UPDATE revisions SET revision = 9 WHERE revision = 5'), /append-only/);
  assert.throws(() => p.db.exec('DELETE FROM revisions WHERE revision = 5'), /append-only/);
  // A corrupt newest row is refused, never replaced by the older record: the phone keeps its cache.
  p.db.prepare('INSERT INTO revisions VALUES (?, ?, ?, ?, ?)').run(6, JSON.stringify(policy(7)), 'a'.repeat(64), '{}', 'now');
  assert.equal((await p.get('/v1/policy')).status, 503);
});

test('the hint stream announces each newer revision and never an older one', { timeout: 10000 }, async t => {
  const p = await publisher(t);
  await p.publish(policy(5));
  let time = 0, notify; const pending = [];
  const ports = { now: () => time, wait: ms => new Promise(resolve => { pending.push({ ms, resolve }); notify?.(); }) };
  // Release exactly one wait once the stream has asked for it (a receipt, not a sleep).
  const step = async () => { while (!pending.length) await new Promise(resolve => { notify = resolve; }); const { ms, resolve } = pending.shift(); time += ms; resolve(); };
  const response = await p.worker.handle(new Request('https://updates.example.com/v1/events'), p.env, ports);
  assert.equal(response.status, 200);
  assert.equal(response.headers.get('content-type'), 'text/event-stream');
  assert.equal(response.headers.get('cache-control'), 'no-store');
  const reader = response.body.getReader(), decoder = new TextDecoder();
  const next = async () => decoder.decode((await reader.read()).value);
  assert.equal(await next(), 'event: policy\ndata: 5\n\n');
  await p.publish(policy(6));
  await step();
  assert.equal(await next(), 'event: policy\ndata: 6\n\n');
  p.db.prepare('INSERT INTO revisions VALUES (?, ?, ?, ?, ?)').run(2, JSON.stringify(policy(2)), 'a'.repeat(64), '{}', 'now');
  for (let i = 0; i < 4; i++) await step();
  assert.equal(await next(), ': alive\n\n', 'an older row produces no announcement');
  await reader.cancel();
});

test('one stream stays inside the Free plan query budget and ends before the client resource timeout', { timeout: 10000 }, async t => {
  const p = await publisher(t);
  await p.publish(policy(1));
  let time = 0;
  const ports = { now: () => time, wait: async ms => { time += ms; } };
  const before = p.workerSQL.length;
  const response = await p.worker.handle(new Request('https://updates.example.com/v1/events'), p.env, ports);
  let body = ''; const decoder = new TextDecoder();
  for (const reader = response.body.getReader(); ;) { const { value, done } = await reader.read(); if (done) break; body += decoder.decode(value); }
  const queries = p.workerSQL.length - before;
  assert(queries <= 40, `${queries} D1 queries; Workers Free allows 50 per invocation`);
  assert(time >= p.store.STREAM.lifetime && time < 120000, `stream lasted ${time} ms of the client's 120 s resource timeout`);
  assert.equal(body.match(/event: policy/g).length, 1);
  const gaps = p.store.STREAM.keepalive; assert(gaps < 15000, 'keepalives stay inside the client 15 s idle timeout');
  assert.equal(body.match(/: alive/g).length, Math.floor(p.store.STREAM.lifetime / gaps));
});

test('no route accepts a write, and no request data is read, stored or logged', async t => {
  const p = await publisher(t);
  await p.publish(policy(1));
  const before = JSON.stringify(p.rows());
  const logged = []; const methods = ['log', 'info', 'warn', 'error', 'debug'];
  const original = Object.fromEntries(methods.map(name => [name, console[name]]));
  for (const name of methods) console[name] = (...args) => logged.push(args);
  t.after(() => Object.assign(console, original));
  let pulled = 0;
  const statements = p.workerSQL.length;
  for (const method of ['POST', 'PUT', 'PATCH', 'DELETE']) for (const path of ['/v1/policy', '/v1/events', '/v1/metrics', '/v1/publish', '/healthz', '/']) {
    const body = new ReadableStream({ pull(controller) { pulled++; controller.enqueue(new TextEncoder().encode('{"revision":99}')); controller.close(); } }, { highWaterMark: 0 });
    const response = await p.get(path, { method, body, duplex: 'half', headers: { Cookie: 'session=secret', 'CF-Connecting-IP': '192.0.2.1' } });
    assert.equal(response.status, 405, `${method} ${path}`); assert.equal(response.headers.get('allow'), 'GET');
  }
  assert.equal(pulled, 0, 'no request body was read');
  assert.equal(p.workerSQL.length, statements, 'refused writes touch no storage');
  assert.equal((await p.get('/v1/policy?revision=99')).status, 404);
  assert.equal((await p.worker.handle(new Request('http://updates.example.com/v1/policy'), p.env)).status, 400);
  const served = await (await p.get('/v1/policy', { headers: { Cookie: 'session=secret', 'CF-Connecting-IP': '192.0.2.1' } })).text();
  assert(!served.includes('secret') && !served.includes('192.0.2.1'));
  assert.equal(JSON.stringify(p.rows()), before, 'the store is unchanged');
  assert(p.workerSQL.every(sql => /^SELECT /.test(sql)), 'the Worker only issues SELECT statements');
  assert.deepEqual(logged, []);
  const source = ['service/policy-worker.mjs', 'service/policy-store.mjs'].map(name => readFileSync(join(mobile, name), 'utf8')).join('\n').replace(/\/\/.*$/gm, '');
  assert.doesNotMatch(source, /\b(INSERT|UPDATE|DELETE|REPLACE|CREATE|DROP|ALTER|PRAGMA)\b/, 'no write statement exists in the Worker');
  for (const [, sql] of source.matchAll(/'([^']*\brevisions\b[^']*)'/g)) assert.match(sql, /^SELECT /);
  assert.doesNotMatch(source, /console\.|request\.(headers|body|json|text|formData|arrayBuffer|cf)\b|cf-connecting-ip/i, 'no logging or request data access');
  // The Worker's one write is the schedule's renewal: the append-only insert, beside SELECTs only.
  const renewal = readFileSync(join(mobile, 'service/policy-renew.mjs'), 'utf8').replace(/\/\/.*$/gm, '');
  assert.deepEqual([...renewal.matchAll(/\b(INSERT|UPDATE|DELETE|REPLACE|CREATE|DROP|ALTER|PRAGMA)\b/g)].map(m => m[1]), ['INSERT']);
  assert.doesNotMatch(renewal, /console\.|request\b/, 'the renewal reads no request and logs nothing');
  assert.match(readFileSync(join(mobile, 'service/policy-worker.mjs'), 'utf8'), /scheduled: \(controller, env, ctx\) => ctx\.waitUntil\(renew\(env\.DB, controller\.scheduledTime\)\)/, 'only the schedule reaches it');
});

test('publication without a matching preview digest, operator identity or availability receipt is refused before any network call', async t => {
  const p = await publisher(t);
  const plain = policy(1), update = notice(2);
  const cases = [
    [{ operator: 'release-operator', policy: plain }, /Preview/],
    [p.request(plain, { previewDigest: p.authoring.preview(policy(1, { message: 'other' }), []).digest }), /Preview/],
    [p.request(plain, { operator: undefined }), /operator identity/],
    [p.request(plain, { operator: 'x;rm -rf' }), /operator identity/],
    [p.request(update), /download verification receipt/],
    [p.request(update, { availability: { ...receipt(update), build: '4' } }), /download verification receipt/],
    [p.request(update, { availability: { ...receipt(update), downloadVerified: false } }), /download verification receipt/],
  ];
  for (const [request, message] of cases) await assert.rejects(p.hosted.publishHosted(profile, request, { token: TOKEN, fetch: p.fetch }), message);
  assert.equal(p.api.calls, 0);
  assert.deepEqual(p.rows(), []);
});

test('rollback is a higher revision carrying the earlier content, with every audit record kept', async t => {
  const p = await publisher(t);
  const good = policy(1, { features: { recording: true } });
  await p.publish(good);
  await p.publish(policy(2, { features: { recording: false }, message: 'Recording is paused while we fix a problem.' }));
  assert.equal((await (await p.get('/v1/policy')).json()).features.recording, false);
  const rollback = { ...good, revision: 3, issuedAt: new Date().toISOString() };
  await p.publish(rollback);
  const served = await (await p.get('/v1/policy')).json();
  assert.equal(served.revision, 3); assert.equal(served.features.recording, true);
  const rows = p.rows();
  assert.deepEqual(rows.map(row => row.revision), [1, 2, 3]);
  for (const row of rows) {
    const audit = JSON.parse(row.audit);
    assert.equal(audit.operator, 'release-operator'); assert.equal(audit.digest, row.digest); assert.equal(audit.availability, null);
    assert(Number.isFinite(Date.parse(audit.publishedAt)));
  }
});

test('the operator token stays in a private file and out of output, errors and the audit record', async t => {
  const p = await publisher(t), dir = createScratch('policy-token');
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const file = join(dir, 'token'); writeFileSync(file, TOKEN + '\n'); chmodSync(file, 0o644);
  assert.throws(() => p.hosted.readToken(file), /private/);
  chmodSync(file, 0o600); assert.equal(p.hosted.readToken(file), TOKEN);
  assert.throws(() => p.hosted.readToken(undefined), /RICHOS_POLICY_TOKEN_FILE/);
  p.api.refuse = 403;
  const refused = await p.publish(policy(1)).catch(error => error);
  assert.match(refused.message, /Cloudflare D1 query failed \(HTTP 403, codes 10000\)/);
  assert(!refused.message.includes(TOKEN) && !refused.stack.includes(TOKEN));
  p.api.refuse = null;
  const published = await p.publish(policy(1));
  assert(!JSON.stringify(published).includes(TOKEN));
  assert(!JSON.stringify(p.rows()).includes(TOKEN));
  // The CLI takes no token argument and refuses without the private profile and token file.
  const env = { ...process.env, RICHOS_MOBILE_CACHE: join(dir, 'cache'), TMPDIR: dir + '/' };
  delete env.RICHOS_POLICY_PROFILE; delete env.RICHOS_POLICY_TOKEN_FILE;
  const request = join(dir, 'request.json'); writeFileSync(request, JSON.stringify(p.request(policy(2))));
  const cli = spawnSync(process.execPath, [join(mobile, 'cli/mobile.mjs'), 'update', 'publish-hosted', request], { env, encoding: 'utf8' });
  assert.equal(cli.status, 1); assert.match(JSON.parse(cli.stderr).error, /RICHOS_POLICY_PROFILE/);
  writeFileSync(join(dir, 'profile.json'), JSON.stringify(profile));
  const noToken = spawnSync(process.execPath, [join(mobile, 'cli/mobile.mjs'), 'update', 'publish-hosted', request], { env: { ...env, RICHOS_POLICY_PROFILE: join(dir, 'profile.json') }, encoding: 'utf8' });
  assert.equal(noToken.status, 1); assert.match(JSON.parse(noToken.stderr).error, /RICHOS_POLICY_TOKEN_FILE/);
});

test('the worker artifact is the exact upload: four modules, one D1 binding, the renewal schedule, logs and traces off', async t => {
  const { hosted } = await modules(), dir = createScratch('policy-artifact');
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  writeFileSync(join(dir, 'profile.json'), JSON.stringify({ ...profile, hostname: 'updates.richos.ceo' }));
  const run = spawnSync(process.execPath, [join(mobile, 'cli/mobile.mjs'), 'update', 'worker-artifact', join(dir, 'profile.json')],
    { env: { ...process.env, RICHOS_MOBILE_CACHE: join(dir, 'cache'), TMPDIR: dir + '/' }, encoding: 'utf8' });
  assert.equal(run.status, 0, run.stderr);
  const artifact = JSON.parse(run.stdout).result;
  assert.equal(artifact.worker, 'richos-update-policy');
  assert.equal(artifact.policyURL, 'https://updates.richos.ceo/v1/policy');
  assert.deepEqual(artifact.metadata, { main_module: 'service/policy-worker.mjs', compatibility_date: hosted.COMPATIBILITY_DATE,
    bindings: [{ name: 'DB', type: 'd1', id: profile.databaseId }], observability: { enabled: false }, logpush: false, tail_consumers: [] });
  assert.deepEqual(artifact.subdomain, { enabled: false, previews_enabled: false });
  const names = artifact.modules.map(module => module.name);
  assert.deepEqual(names, ['service/policy-worker.mjs', 'service/policy-store.mjs', 'service/policy-renew.mjs', 'core/updates.js']);
  assert.deepEqual(artifact.schedules, [{ cron: '23 * * * *' }], 'renewal runs hourly');
  for (const module of artifact.modules) {
    const source = readFileSync(join(mobile, module.name), 'utf8');
    assert.equal(module.source, source); assert.equal(module.sha256, createHash('sha256').update(source).digest('hex'));
    assert.equal(module.type, 'application/javascript+module');
    // Every relative import resolves to a module in the same upload.
    for (const [, specifier] of source.matchAll(/^import\s+(?:[^'"]*from\s+)?['"](\.[^'"]+)['"]/gm)) {
      assert(names.includes(new URL(specifier, 'file:///' + module.name).pathname.slice(1)), `${module.name} imports ${specifier}`);
    }
  }
  assert.equal(artifact.schema.sha256, createHash('sha256').update(readFileSync(join(mobile, 'service/policy-schema.sql'), 'utf8')).digest('hex'));
  assert(!JSON.stringify(artifact.metadata).match(/secret_text|token/i), 'no credential or secret binding in the upload');
  for (const bad of [{ accountId: 'x' }, { databaseId: 'dd8483e3' }, { hostname: 'policy.connect.richos.ceo' }, { hostname: 'richos.ceo' }]) {
    assert.throws(() => hosted.workerArtifact({ ...profile, ...bad }), /Invalid/);
  }
});

test('the unchanged client controller shows a newly published notice from the hosted service without relaunch', { timeout: 10000 }, async t => {
  const p = await publisher(t), Updates = require('../core/updates.js');
  await p.publish(policy(1));
  let time = 0, notify; const pending = [];
  const streamPorts = { now: () => time, wait: ms => new Promise(resolve => { pending.push({ ms, resolve }); notify?.(); }) };
  const step = async () => { while (!pending.length) await new Promise(resolve => { notify = resolve; }); const { ms, resolve } = pending.shift(); time += ms; resolve(); };
  const readers = [];
  const controller = await Updates.createController({
    client: { appId: '1234567890', storefront: 'USA', version: release.version, build: release.build, osVersion: '17.0' },
    authority: 'https://updates.example.com/v1/policy', load: async () => null, save: async () => {},
    setTimeout: () => 0, clearTimeout: () => {}, // the 60 s fallback never fires here; only the hint stream can deliver
    // Mirrors UpdateService.swift: 200 + application/json for policy, and any stream bytes are a refetch hint.
    fetchPolicy: async () => { const response = await p.get('/v1/policy'); assert.equal(response.status, 200); assert.match(response.headers.get('content-type'), /^application\/json/); return response.json(); },
    subscribe: async signal => {
      const response = await p.worker.handle(new Request('https://updates.example.com/v1/events'), p.env, streamPorts);
      assert.equal(response.headers.get('content-type'), 'text/event-stream');
      const reader = response.body.getReader(); readers.push(reader);
      (async () => { while (!(await reader.read()).done) signal(); })().catch(() => {});
      return { close: () => reader.cancel() };
    },
  });
  const seen = predicate => new Promise(resolve => { const stop = controller.subscribe(state => { if (predicate(state)) { queueMicrotask(() => stop()); resolve(state); } }); });
  const initial = seen(state => state.policyRevision === 1);
  await controller.start(); await initial;
  assert.equal(controller.state().mode, 'none');
  const update = notice(2);
  await p.publish(update, { availability: receipt(update) });
  const shown = seen(state => state.mode === 'banner');
  await step();
  const state = await shown;
  assert.equal(state.policyRevision, 2);
  assert.equal(state.storeURL, 'https://apps.apple.com/app/id1234567890');
  controller.stop(); for (const reader of readers) await reader.cancel().catch(() => {});
});

test('the hourly schedule re-issues each app\'s newest notice before it expires, so a phone keeps showing it', { timeout: 10000 }, async t => {
  const p = await publisher(t), Updates = require('../core/updates.js'), { renew, RENEWAL } = await import('../service/policy-renew.mjs');
  const hour = 3600000, start = Date.now();
  // The preserved app: a release notice for one hour. Android: a feature switch for a full day.
  const update = notice(1);
  await p.publish(update, { availability: receipt(update) });
  await p.publish(policy(2, { target: 'android-native', features: { recording: false }, expiresAt: new Date(start + 24 * hour).toISOString() }));
  let time = start;
  const controller = await Updates.createController({
    client: { appId: '1234567890', storefront: 'USA', version: release.version, build: release.build, osVersion: '17.0' },
    authority: 'https://updates.example.com/v1/policy', load: async () => null, save: async () => {}, now: () => time,
    setTimeout: () => 0, clearTimeout: () => {},
    fetchPolicy: async () => (await p.get('/v1/policy')).json(),
  });
  await controller.start(); await controller.refresh(true);
  assert.equal(controller.state().mode, 'banner'); assert.equal(controller.state().policyRevision, 1);

  // An hour left is under 12: only the preserved notice is renewed, as the next revision, for a day.
  const day = 24 * hour;
  const first = await renew(p.env.DB, time);
  assert.deepEqual(first, [{ target: 'ios-preserved', renews: 1, revision: 3, expiresAt: new Date(time + day).toISOString() }]);
  const served = await (await p.get('/v1/policy')).json();
  assert.equal(served.revision, 3); assert.equal(served.notice, 1, 'the renewal names the notice it continues');
  assert.equal(served.issuedAt, new Date(time).toISOString()); assert.equal(served.expiresAt, new Date(time + day).toISOString());
  const { notice: continued, ...copied } = served;
  assert.deepEqual({ ...copied, revision: 1, issuedAt: update.issuedAt, expiresAt: update.expiresAt }, update, 'nothing but the revision, its times and the notice changes');
  assert.equal(continued, 1);
  assert.equal(served.latest.verifiedAt, update.latest.verifiedAt, 'the download check keeps the date it was made');
  const audit = JSON.parse(p.rows().find(row => row.revision === 3).audit);
  assert.deepEqual(audit, { operator: 'renewal', publishedAt: served.issuedAt, digest: createHash('sha256').update(JSON.stringify(served)).digest('hex'), renews: 1, availability: null });
  assert.equal(p.rows().find(row => row.revision === 3).digest, audit.digest);
  assert.deepEqual(await renew(p.env.DB, time), [], 'a notice with its whole window ahead is left alone');

  // Two hours on, the original has expired; the phone still shows the notice, from the renewal.
  time += 2 * hour; await controller.refresh(true);
  assert.equal(controller.state().mode, 'banner'); assert.equal(controller.state().policyRevision, 3); assert.equal(controller.state().expired, false);

  // Past 12 hours both are renewed again, each to its own app: the Android switch unchanged, and the
  // release notice, whose download check is still under a day old, with that check's date.
  time = start + 13 * hour;
  assert.deepEqual((await renew(p.env.DB, time)).map(row => [row.target, row.renews, row.revision]), [['ios-preserved', 3, 4], ['android-native', 2, 5]]);
  const android = await (await p.get('/v1/policy/android-native')).json();
  assert.equal(android.revision, 5); assert.deepEqual(android.features, { recording: false }); assert.equal(android.target, 'android-native'); assert.equal(android.notice, 2);
  const preserved = await (await p.get('/v1/policy')).json();
  assert.equal(preserved.revision, 4, 'the preserved route never serves the Android renewal');
  assert.equal(preserved.notice, 1); assert.equal(preserved.latest.verifiedAt, update.latest.verifiedAt);

  // A schedule that missed a whole day still renews both: a notice is served until an operator replaces it.
  // The banner's download check is now days old, so its renewal stamps `verifiedAt` with its own issue time.
  time = start + 3 * day;
  assert.deepEqual((await renew(p.env.DB, time)).map(row => [row.target, row.revision]), [['ios-preserved', 6], ['android-native', 7]]);
  await controller.refresh(true);
  assert.equal(controller.state().mode, 'banner'); assert.equal(controller.state().expired, false); assert.equal(controller.state().policyRevision, 6);
  assert.equal((await (await p.get('/v1/policy')).json()).latest.verifiedAt, new Date(time).toISOString());

  // The operator's newer notice replaces it; renewal then carries the operator's, never the old one.
  const replacement = policy(8, { expiresAt: new Date(Date.now() + hour).toISOString() });
  await p.publish(replacement);
  assert.equal((await (await p.get('/v1/policy')).json()).revision, 8);
  const after = await renew(p.env.DB, Date.now());
  assert.deepEqual(after.map(row => [row.target, row.renews]), [['ios-preserved', 8]]);
  const carried = await (await p.get('/v1/policy')).json();
  assert.equal(carried.severity, 'none'); assert.equal(carried.notice, 8);

  // A renewal meeting a publication in the same instant: the statement keeps the newer one.
  const { PUBLISH } = await import('../service/policy-renew.mjs');
  assert.equal(Number(p.db.prepare(PUBLISH).run('9', '{}', 'a'.repeat(64), '{}', 'now').changes), 0, 'a revision already taken is refused');
  // An invalid newest row is never copied (it is not served either).
  p.db.prepare('INSERT INTO revisions VALUES (?, ?, ?, ?, ?)').run(20, JSON.stringify(policy(21)), 'a'.repeat(64), '{}', 'now');
  assert.deepEqual((await renew(p.env.DB, start + 4 * day)).map(row => [row.target, row.revision]), [['android-native', 21]]);
});

test('"Later" outlives renewals of the same notice, and an operator\'s new notice starts fresh', async t => {
  const p = await publisher(t), { renew } = await import('../service/policy-renew.mjs');
  const start = Date.now();
  const first = notice(1);
  await p.publish(first, { availability: receipt(first) });
  // A phone that pressed "Later" on revision 1 holds that notice's identity: `notice`, else the revision.
  const dismissed = first.notice ?? first.revision;
  // A one-hour notice is renewed for a day.
  const [row] = await renew(p.env.DB, start);
  const served = await (await p.get('/v1/policy')).json();
  assert.equal(row.revision, 2); assert.equal(served.revision, 2);
  assert.equal(served.notice ?? served.revision, dismissed, 'the renewal is still the notice "Later" was pressed on');
  // The operator's next publication is a new notice: its identity is its own revision, so "Later" resets.
  const next = notice(3);
  await p.publish(next, { availability: receipt(next) });
  const fresh = await (await p.get('/v1/policy')).json();
  assert.equal(fresh.revision, 3); assert.equal(fresh.notice, undefined);
  assert.notEqual(fresh.notice ?? fresh.revision, dismissed);
  const [renewal] = await renew(p.env.DB, Date.now());
  assert.equal(renewal.renews, 3); assert.equal((await (await p.get('/v1/policy')).json()).notice, 3, 'its renewals then carry the new notice');
  // An operator cannot carry a served renewal's `notice` into a new publication, so a new notice always resets "Later".
  const copied = { ...notice(5), notice: 3 };
  await assert.rejects(p.publish(copied, { availability: receipt(copied) }), /only the hourly renewal sets it/);
  assert.throws(() => p.store.validateTargeted({ ...notice(6), notice: 6 }), /Invalid renewed notice/);
  assert.throws(() => p.store.validateTargeted({ ...notice(6), notice: '4' }), /Invalid renewed notice/);
});

test('a block lasts a day after its download check, then the same notice stays up as a dialog', async t => {
  const p = await publisher(t), Updates = require('../core/updates.js'), { renew } = await import('../service/policy-renew.mjs');
  const hour = 3600000, start = Date.now();
  const block = { ...notice(1), severity: 'blocking', allowDismiss: false, minimum: { version: later, build: '3' }, features: { recording: false } };
  await p.publish(block, { availability: receipt(block) });
  const verified = block.latest.verifiedAt, end = Date.parse(verified) + 24 * hour;
  const client = { appId: '1234567890', storefront: 'USA', version: release.version, build: release.build, osVersion: '17.0' };
  assert.equal(Updates.evaluate(block, client, start).blocked, true);
  // Within the check's day the block is renewed, its download check keeping the date it was made.
  const [row] = await renew(p.env.DB, start);
  const renewed = await (await p.get('/v1/policy')).json();
  assert.equal(row.revision, 2); assert.equal(renewed.latest.verifiedAt, verified); assert.equal(renewed.severity, 'blocking');
  assert.equal(renewed.expiresAt, new Date(end).toISOString(), 'never later than a day after the check');
  // A healthy hourly schedule for a week: blocked until the last two hours of the check's day,
  // then the same notice as a dialog, with its feature pause, for as long as the service runs.
  for (let at = start + hour; at <= start + 7 * 24 * hour; at += hour) {
    await renew(p.env.DB, at);
    const served = await (await p.get('/v1/policy')).json(), state = Updates.evaluate(served, client, at);
    assert.equal(state.expired, false, `served at +${(at - start) / hour}h`);
    assert.equal(state.blocked, end - at > 2 * hour, `blocked only within the check's day, at +${(at - start) / hour}h`);
    assert.equal(state.mode, state.blocked ? 'blocking' : 'dialog'); assert.equal(state.features.recording, false);
    assert.equal(served.notice, 1, 'the same notice throughout');
  }
  for (const stored of p.db.prepare('SELECT policy, audit FROM revisions').all()) {
    const value = JSON.parse(stored.policy);
    if (value.severity === 'blocking') { assert.equal(value.latest.verifiedAt, verified, 'a block always carries the actual check'); assert(Date.parse(value.expiresAt) <= end); }
  }
  assert.equal(JSON.parse(p.rows().at(-1).audit).availability, null, 'no receipt is ever invented');
});

test('the dialog a block leaves behind can be put off with "Later"', async t => {
  const p = await publisher(t), Updates = require('../core/updates.js'), { renew } = await import('../service/policy-renew.mjs');
  const hour = 3600000;
  const block = { ...notice(1), severity: 'blocking', allowDismiss: false, remindAfterSeconds: 3600, minimum: { version: later, build: '3' } };
  await p.publish(block, { availability: receipt(block) });
  // The hourly run in the last two hours of the download check's day lifts the block.
  const at = Date.parse(block.latest.verifiedAt) + 23 * hour;
  await renew(p.env.DB, at);
  const served = await (await p.get('/v1/policy')).json();
  assert.deepEqual([served.severity, served.allowDismiss, served.notice], ['dialog', true, 1]);
  const client = { appId: '1234567890', storefront: 'USA', version: release.version, build: release.build, osVersion: '17.0' };
  const saved = [], controller = await Updates.createController({ authority: 'test', client, now: () => at,
    load: async () => ({ authority: 'test', policy: served }), save: async value => { saved.push(value); } });
  assert.deepEqual([controller.state().mode, controller.state().dismissible], ['dialog', true]);
  await controller.dismiss();
  assert.equal(controller.state().mode, 'none', '"Later" puts it off');
  assert.equal(saved.at(-1).dismissal.until, at + 3600000, 'for the notice\'s own reminder time');
});

test('a block never outlives a day after its download check', async t => {
  const p = await publisher(t), Updates = require('../core/updates.js'), { renew, PUBLISH } = await import('../service/policy-renew.mjs');
  const hour = 3600000, start = Date.now(), checked = start - 18 * hour, end = checked + 24 * hour;
  const block = { ...notice(1), severity: 'blocking', allowDismiss: false, minimum: { version: later, build: '3' }, expiresAt: new Date(start + 24 * hour).toISOString() };
  block.latest = { ...block.latest, verifiedAt: new Date(checked).toISOString() };
  // A full-day block on an 18-hour-old check is refused at publication, naming the last allowed expiry.
  await assert.rejects(p.publish(block, { availability: receipt(block) }), new RegExp(`set expiresAt no later than ${new Date(end).toISOString()}`));
  assert.equal(p.rows().length, 0);
  // A block stored with a copy running past that day (as one published before this rule) is still
  // lifted by the hourly run in the check's last two hours, though its copy has more than 12 hours left.
  const audit = { operator: 'release-operator', publishedAt: block.issuedAt, digest: createHash('sha256').update(JSON.stringify(block)).digest('hex'), availability: receipt(block) };
  p.db.prepare(PUBLISH).run('1', JSON.stringify(block), audit.digest, JSON.stringify(audit), block.issuedAt);
  const client = { appId: '1234567890', storefront: 'USA', version: release.version, build: release.build, osVersion: '17.0' };
  for (let at = start + hour; at <= start + 12 * hour; at += hour) {
    await renew(p.env.DB, at);
    const state = Updates.evaluate(await (await p.get('/v1/policy')).json(), client, at);
    assert.equal(state.expired, false);
    assert.equal(state.blocked, end - at > 2 * hour, `blocked only within the check's day, at +${(at - start) / hour}h`);
    assert.equal(state.mode, state.blocked ? 'blocking' : 'dialog');
  }
  // The same block with its copy ending with that day is published as before.
  const fitted = { ...block, expiresAt: new Date(end).toISOString() };
  fitted.revision = p.rows().at(-1).revision + 1;
  assert.equal((await p.publish(fitted, { availability: receipt(fitted) })).revision, fitted.revision);
});

test('an ordinary update dialog stays up on a healthy service until the operator replaces it', async t => {
  const p = await publisher(t), Updates = require('../core/updates.js'), { renew } = await import('../service/policy-renew.mjs');
  const hour = 3600000, start = Date.now();
  // A 24-hour dialog that also pauses recording, renewed hourly, read on a phone at every hour for a week.
  const dialog = { ...notice(1), severity: 'dialog', features: { recording: false }, expiresAt: new Date(start + 24 * hour).toISOString() };
  await p.publish(dialog, { availability: receipt(dialog) });
  // The Android app's own dialog, naming a Google Play release, follows the same rule.
  const play = { ...policy(2, { target: 'android-native', severity: 'dialog', title: 'Update available', message: 'A new version is ready.', expiresAt: dialog.expiresAt }),
    latest: { packageName: 'dev.richos.android', version: '9.0.0', build: '90', minimumSdk: 26, verifiedAt: dialog.latest.verifiedAt } };
  await p.publish(play, { availability: receipt(play) });
  const client = { appId: '1234567890', storefront: 'USA', version: release.version, build: release.build, osVersion: '17.0' };
  for (let at = start + hour; at <= start + 7 * 24 * hour; at += hour) {
    await renew(p.env.DB, at);
    const served = await (await p.get('/v1/policy')).json(), state = Updates.evaluate(served, client, at);
    assert.deepEqual([state.mode, state.features.recording, state.expired], ['dialog', false, false], `served at +${(at - start) / hour}h`);
    assert.equal(served.notice ?? served.revision, 1, 'the same notice throughout');
    const android = p.store.validateTargeted(await (await p.get('/v1/policy/android-native')).json());
    assert(Date.parse(android.expiresAt) > at && android.severity === 'dialog' && (android.notice ?? android.revision) === 2, `Android served at +${(at - start) / hour}h`);
  }
  // The operator's withdrawal replaces it at once, and renewal carries the withdrawal from then on.
  const head = p.rows().at(-1).revision;
  await p.publish(policy(head + 1));
  await renew(p.env.DB, start + 8 * 24 * hour);
  const after = await (await p.get('/v1/policy')).json();
  assert.equal(after.severity, 'none'); assert.equal(after.notice ?? after.revision, head + 1);
});

test('a renewal never follows an operator\'s publication that lands while it runs', async t => {
  const p = await publisher(t), { renew } = await import('../service/policy-renew.mjs'), { TARGET_LATEST } = p.store;
  const first = notice(1);
  await p.publish(first, { availability: receipt(first) });
  // The operator's withdrawal lands just after the renewal has read the notice it would copy.
  let landed = false;
  const DB = { prepare(sql) {
    const statement = p.env.DB.prepare(sql);
    return { ...statement, bind: (...args) => { const bound = statement.bind(...args); return { ...bound, async first() {
      const value = await bound.first();
      if (sql === TARGET_LATEST && !landed) { landed = true; await p.publish(policy(2, { title: 'Withdrawn' })); }
      return value;
    } }; } };
  } };
  assert.deepEqual(await renew(DB, Date.now()), []);
  const served = await (await p.get('/v1/policy')).json();
  assert.equal(served.revision, 2); assert.equal(served.severity, 'none', 'the withdrawal stands');
  assert.equal(p.rows().length, 2, 'nothing was inserted after it');
});
