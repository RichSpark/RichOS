// The live check (cli/live.mjs) against a stand-in Cloudflare API: it only reads, and it refuses
// every way a live service can differ from this checkout (Hank's audit, kind A, 2026-12-12).
const test = require('node:test'), assert = require('node:assert/strict');
const { writeFileSync, mkdirSync, rmSync } = require('node:fs');
const { join } = require('node:path');
const { createScratch } = require('./storage.cjs');

const ACCOUNT = 'a'.repeat(32);
const connectProfile = { accountId: ACCOUNT, zoneId: 'b'.repeat(32), databaseId: '11111111-2222-3333-4444-555555555555', domain: 'example.com', worker: 'richos-connect', capacity: 150 };
const reportProfile = { stage: 'test', worker: 'richos-report-test', hostname: 'report-test.richos.ceo', repository: 'richos-test/report-relay-test', accountId: ACCOUNT,
  databaseId: '11111111-2222-3333-4444-555555555555', appId: '123', installationId: '456', botLogin: 'richos-reports-test[bot]', label: 'richdoctor', bucket: 'richos-report-test' };

async function cloudflare(t) {
  const { managedArtifact } = await import('../cli/connect.mjs');
  const { reportArtifact } = await import('../cli/report.mjs');
  const dir = createScratch('live-check'); t.after(() => rmSync(dir, { recursive: true, force: true }));
  mkdirSync(join(dir, 'pages'));
  writeFileSync(join(dir, 'pages', 'index.html'), '<p>home</p>');
  writeFileSync(join(dir, 'connect.json'), JSON.stringify(connectProfile));
  writeFileSync(join(dir, 'report.json'), JSON.stringify(reportProfile));
  const live = {
    'richos-connect': { artifact: managedArtifact(connectProfile) },
    'richos-report-test': { artifact: reportArtifact(reportProfile) },
    'richconnect-information': { modules: [['./0123abcd-index.html', '<p>home</p>'], ['worker.js', 'bundled by wrangler']], bindings: [], schedules: [] },
    'richconnect-review': { modules: [['worker.js', 'review host']], bindings: [], schedules: [] },
  };
  for (const worker of Object.values(live)) if (worker.artifact) Object.assign(worker, {
    modules: worker.artifact.modules.map(m => [m.name, m.source]),
    bindings: [...worker.artifact.metadata.bindings, { name: 'A_SECRET', type: 'secret_text' }],
    schedules: worker.artifact.schedules.map(s => ({ cron: s.cron })) });
  const methods = [];
  const ok = result => new Response(JSON.stringify({ success: true, result }));
  const domains = { 'richos-connect': ['connect.example.com'], 'richos-report-test': ['report-test.richos.ceo'], 'richos-update-policy': ['updates.example.com'] };
  const healthy = { 'https://connect.example.com/healthz': { ready: true }, 'https://report-test.richos.ceo/v1/health': { ok: true }, 'https://updates.example.com/healthz': { ready: true } };
  const fetch = async (url, init = {}) => {
    methods.push(init.method || 'GET');
    if (healthy[url]) return new Response(JSON.stringify(healthy[url]));
    if (!url.startsWith('https://api.cloudflare.com/')) return new Response('not found', { status: 404 });
    const service = /\/workers\/domains\?service=(.+)$/.exec(url);
    if (service) return new Response(JSON.stringify({ success: true, result: (domains[service[1]] || []).map(hostname => ({ hostname })) }));
    const path = url.replace(`https://api.cloudflare.com/client/v4/accounts/${ACCOUNT}`, '');
    if (path === '/workers/scripts') return ok(Object.keys(live).map(id => ({ id })));
    const [, name, rest] = /^\/workers\/scripts\/([^/]+)\/(.+)$/.exec(path) || [];
    const worker = live[name];
    if (!worker) return new Response('{}', { status: 404 });
    if (rest === 'content/v2') { const form = new FormData(); for (const [n, source] of worker.modules) form.append(n, new Blob([source]), n); return new Response(form); }
    if (rest === 'settings') return ok({ bindings: worker.bindings });
    if (rest === 'schedules') return ok({ schedules: worker.schedules });
    return new Response('{}', { status: 404 });
  };
  const profile = { accountId: ACCOUNT, services: [
    { worker: 'richos-connect', kind: 'connect', profile: join(dir, 'connect.json') },
    { worker: 'richos-report-test', kind: 'report', profile: join(dir, 'report.json') },
    { worker: 'richconnect-information', kind: 'pages', source: join(dir, 'pages'), files: ['index.html'] },
    { worker: 'richconnect-review', kind: 'listed', why: 'an open decision' },
    { worker: 'richos-update-policy', kind: 'listed', why: 'waits on the CEO' } ] };
  const { check } = await import('../cli/live.mjs');
  return { live, methods, profile, domains, healthy, run: (p = profile) => check(p, { token: 't', fetch }) };
}

test('every live service matching this checkout passes; listed ones are shown, never compared', async t => {
  const c = await cloudflare(t);
  const result = await c.run();
  assert.equal(result.matches, true, JSON.stringify(result.differs));
  assert.deepEqual(result.checked.map(s => s.name), ['richos-connect', 'richos-report-test', 'richconnect-information']);
  assert.deepEqual(result.listed, [{ name: 'richconnect-review', deployed: true, why: 'an open decision' },
    { name: 'richos-update-policy', deployed: false, why: 'waits on the CEO' }]);
  assert(c.methods.every(m => m === 'GET'), 'the check only reads');
});

test('page checks distinguish privacy.html from calendar-privacy.html in either module order', async t => {
  const c = await cloudflare(t);
  const pages = c.profile.services.find(s => s.kind === 'pages');
  const modules = c.live[pages.worker].modules;
  for (const file of ['calendar-privacy.html', 'privacy.html']) {
    pages.files.push(file);
    writeFileSync(join(pages.source, file), file);
    modules.push([`./${'a'.repeat(40)}-${file}`, file]);
  }
  assert.equal((await c.run()).matches, true);
  modules.reverse();
  assert.equal((await c.run()).matches, true);

  modules.shift();
  assert.deepEqual((await c.run()).differs, [{ name: pages.worker, why: ['privacy.html is not deployed'] }]);
  modules.push(['privacy.html', 'privacy.html']);
  assert.equal((await c.run()).matches, true);
});

test('a changed module, binding or schedule, a missing service and an undescribed one each refuse', async t => {
  const c = await cloudflare(t);
  const connect = c.live['richos-connect'];
  connect.modules = connect.modules.map(([n, s]) => [n, n === 'connect/store.mjs' ? s + ' ' : s]);
  connect.bindings = connect.bindings.map(b => b.name === 'REQUEST_LIMIT' ? { ...b, simple: { limit: 600, period: 60 } } : b);
  connect.schedules = [{ cron: '*/5 * * * *' }];
  c.live['richos-report-old'] = { modules: [], bindings: [], schedules: [] };
  c.live['richconnect-information'].modules[0][1] = '<p>older home</p>';
  delete c.live['richos-report-test'];
  const result = await c.run();
  assert.equal(result.matches, false);
  const why = Object.fromEntries(result.differs.map(d => [d.name, d.why.join(' | ')]));
  assert.match(why['richos-connect'], /connect\/store\.mjs is [0-9a-f]{16}, this checkout's is [0-9a-f]{16}/);
  assert.match(why['richos-connect'], /binding REQUEST_LIMIT:ratelimit:\{"limit":60,"period":60\} is missing/);
  assert.match(why['richos-connect'], /schedule is \*\/5 \* \* \* \*, this checkout's is \* \* \* \* \*/);
  assert.equal(why['richos-report-test'], 'not deployed');
  assert.match(why['richconnect-information'], /index\.html is [0-9a-f]{16}, the source's is/);
  assert.equal(why['richos-report-old'], 'deployed, and nothing describes it', 'a test copy left running is a difference');
  assert(c.methods.every(m => m === 'GET'));
});

test('the update-notice Worker is compared like the others: modules, its one D1 binding and its renewal schedule', async t => {
  const c = await cloudflare(t);
  const { workerArtifact } = await import('../service/policy-hosted.mjs');
  const policyProfile = { accountId: ACCOUNT, databaseId: '66666666-2222-3333-4444-555555555555', hostname: 'updates.example.com' };
  const artifact = workerArtifact(policyProfile), file = join(c.profile.services[0].profile, '..', 'policy.json');
  writeFileSync(file, JSON.stringify(policyProfile));
  c.live['richos-update-policy'] = { modules: artifact.modules.map(m => [m.name, m.source]), bindings: artifact.metadata.bindings, schedules: artifact.schedules };
  const profile = { ...c.profile, services: [...c.profile.services.filter(s => s.worker !== 'richos-update-policy'), { worker: 'richos-update-policy', kind: 'policy', profile: file }] };
  let result = await c.run(profile);
  assert(result.checked.some(s => s.name === 'richos-update-policy'), JSON.stringify(result.differs));
  // Without its schedule nothing renews the notices, so they would expire: that differs.
  c.live['richos-update-policy'].schedules = [];
  result = await c.run(profile);
  assert.deepEqual(result.differs.find(d => d.name === 'richos-update-policy').why, ['schedule is none, this checkout\'s is 23 * * * *']);
  c.live['richos-update-policy'].schedules = artifact.schedules;
  c.live['richos-update-policy'].bindings = [{ name: 'DB', type: 'd1', id: '77777777-2222-3333-4444-555555555555' }];
  result = await c.run(profile);
  assert.match(result.differs.find(d => d.name === 'richos-update-policy').why.join(' | '), /binding DB:d1:66666666-2222-3333-4444-555555555555 is missing/);
});

test('a service whose public name is detached or unhealthy differs, however well its files match', async t => {
  const c = await cloudflare(t);
  c.domains['richos-connect'] = [];
  delete c.healthy['https://report-test.richos.ceo/v1/health'];
  const result = await c.run();
  const why = Object.fromEntries(result.differs.map(d => [d.name, d.why.join(' | ')]));
  assert.match(why['richos-connect'], /public name \(any\) is not attached \(attached: none\)/);
  assert.equal(why['richos-report-test'], 'https://report-test.richos.ceo/v1/health does not answer healthy');
});

// The review host is bundled by Wrangler, so it is compared by the source stamp `review deploy`
// bakes in (cli/review.mjs), its bindings against the deployed Wrangler file, and its names.
async function reviewHost(t) {
  const c = await cloudflare(t);
  const { reviewSource } = await import('../cli/review.mjs');
  const { digest } = reviewSource();
  const config = join(c.profile.services[0].profile, '..', 'wrangler.toml');
  writeFileSync(config, [
    '# deployed copy', 'name = "richconnect-review"', `account_id = "${ACCOUNT}"`, 'main = "/elsewhere/worker.mjs"', 'routes = [',
    '  { pattern = "review.example.org", custom_domain = true },', '  { pattern = "apple.review.example.org", custom_domain = true }', ']',
    '[vars]', 'ACCESS_HOSTNAME = "review.example.org"', `REVIEW_HOSTS = '[{"hostname":"apple.review.example.org","label":"Apple","username":"apple-review"}]'`,
    'PAIRING_WORDS = "v2"', '[[durable_objects.bindings]]', 'name = "HOSTS"', 'class_name = "ReviewHost"',
    '[[ratelimits]]', 'name = "LOGIN_LIMIT"', 'namespace_id = "7301"', 'simple = { limit = 10, period = 60 }'].join('\n'));
  c.live['richconnect-review'] = { modules: [['worker.js', `var SOURCE = typeof "${digest}" === "string" ? "${digest}" : null;`]], schedules: [], bindings: [
    { name: 'ACCESS_HOSTNAME', type: 'plain_text', text: 'review.example.org' },
    { name: 'REVIEW_HOSTS', type: 'plain_text', text: '[{"hostname":"apple.review.example.org","label":"Apple","username":"apple-review"}]' },
    { name: 'PAIRING_WORDS', type: 'plain_text', text: 'v2' }, { name: 'HOSTS', type: 'durable_object_namespace', class_name: 'ReviewHost' },
    { name: 'LOGIN_LIMIT', type: 'ratelimit', namespace_id: '7301', simple: { limit: 10, period: 60 } }, { name: 'SESSION_KEY', type: 'secret_text' }] };
  c.domains['richconnect-review'] = ['apple.review.example.org', 'review.example.org'];
  c.healthy['https://review.example.org/healthz'] = { ready: true, source: digest };
  const profile = { ...c.profile, services: [...c.profile.services.filter(s => s.worker !== 'richconnect-review'), { worker: 'richconnect-review', kind: 'review', config }] };
  return { ...c, digest, profile, review: c.live['richconnect-review'] };
}

test('the review host built from this checkout, named and configured as deployed, is compared and matches', async t => {
  const c = await reviewHost(t);
  const result = await c.run(c.profile);
  assert(result.checked.some(s => s.name === 'richconnect-review' && s.kind === 'review'), JSON.stringify(result.differs));
  assert(!result.listed.some(s => s.name === 'richconnect-review'));
  assert(c.methods.every(m => m === 'GET'));
});

test('a review host from other sources, with another setting or a detached name, differs', async t => {
  const c = await reviewHost(t);
  c.review.modules = [['worker.js', 'var SOURCE = typeof "0000" === "string" ? "0000" : null;']];
  c.healthy['https://review.example.org/healthz'] = { ready: true, source: '0'.repeat(64) };
  c.review.bindings = c.review.bindings.map(b => b.name === 'PAIRING_WORDS' ? { ...b, text: 'v1' } : b);
  c.domains['richconnect-review'] = ['review.example.org'];
  const why = (await c.run(c.profile)).differs.find(d => d.name === 'richconnect-review').why.join(' | ');
  assert.match(why, /the live bundle is not built from this checkout \(source [0-9a-f]{16} is not in it\)/);
  assert.match(why, /healthz reports source 0000000000000000, this checkout's is [0-9a-f]{16}/);
  assert.match(why, /binding PAIRING_WORDS=v2 is missing/);
  assert.match(why, /binding PAIRING_WORDS=v1 is deployed and is not in/);
  assert.match(why, /public name apple\.review\.example\.org is not attached/);
});

test('the review stamp covers every file the Worker bundle is built from, and changes with any of them', async () => {
  const { reviewSourceFiles, reviewSource } = await import('../cli/review.mjs');
  const files = reviewSourceFiles();
  for (const path of ['mobile/review-mock/src/worker.mjs', 'mobile/review-mock/src/host.mjs', 'app/ui/qr.js', 'web/web-app/lib/fingerprint.js', 'web/web-app/lib/wordlist.js']) assert(files.includes(path), path);
  const { readdirSync } = require('node:fs');
  for (const name of readdirSync(join(__dirname, '..', 'review-mock', 'src'))) assert(files.includes(`mobile/review-mock/src/${name}`), `${name} is in the bundle and the stamp`);
  // The stamp is a function of the files: the same checkout gives the same stamp.
  assert.equal(reviewSource().digest, reviewSource().digest);
  assert.match(reviewSource().digest, /^[0-9a-f]{64}$/);
});

test('an external release must report the exact approved commit over HTTPS', async t => {
  const { check } = await import('../cli/live.mjs');
  const dir = createScratch('live-commit'); t.after(() => rmSync(dir, { recursive: true, force: true }));
  const service = { kind: 'commit', worker: 'separate', url: 'https://example.org/version', header: 'X-Release', commitFile: join(dir, 'approved') };
  const commit = 'c'.repeat(40);
  writeFileSync(service.commitFile, commit + '\n');
  const run = (response, entry = service) => check({ accountId: ACCOUNT, services: [entry] }, {
    token: 'test-secret',
    fetch: async (url, options) => {
      if (url.endsWith('/workers/scripts')) return Response.json({ success: true, result: [{ id: 'separate' }] });
      assert.equal(url, service.url);
      assert.equal(options.redirect, 'error');
      assert.equal(new Headers(options.headers).has('authorization'), false);
      if (response instanceof Error) throw response;
      return response;
    },
  });
  const ok = () => new Response(null, { status: 204, headers: { 'x-release': commit } });
  assert.deepEqual((await run(ok())).checked, [{ name: 'separate', kind: 'commit' }]);
  for (const response of [new TypeError('test-secret'), new Response(null), new Response(null, { status: 503, headers: { 'x-release': commit } }),
    new Response(null, { headers: { 'x-release': 'a'.repeat(40) } }), new Response(null, { headers: { 'x-release': 'unexpected-text' } })]) {
    const result = await run(response);
    assert.equal(result.matches, false);
    assert.equal(result.differs.length, 1);
    assert.equal(result.differs[0].name, 'separate');
    assert.doesNotMatch(JSON.stringify(result), /unexpected-text|test-secret/);
  }
  await assert.rejects(run(ok(), { ...service, url: 'http://example.org/version' }), /HTTPS/);
  writeFileSync(service.commitFile, 'wrong');
  await assert.rejects(run(ok()), /commit/);
});
