import { addressOf, authenticate, digest, readBody } from './connect/auth.mjs';
import { Store } from './connect/store.mjs';
import { Provider } from './connect/provider.mjs';
import { transition, view } from './connect/lifecycle.mjs';
import { APNs } from './connect/apns.mjs';
import { FCM } from './connect/fcm.mjs';
import { Notifications } from './connect/notifications.mjs';

function json(status, body, retryAfter = 60) {
  return new Response(JSON.stringify(body), { status, headers: {
    'Content-Type': 'application/json; charset=utf-8', 'Cache-Control': 'no-store',
    'X-Content-Type-Options': 'nosniff', 'Referrer-Policy': 'no-referrer',
    'Content-Security-Policy': "default-src 'none'; frame-ancestors 'none'",
    ...(status === 429 || status === 503 ? { 'Retry-After': String(retryAfter) } : {}),
  } });
}
const routes = new Set(['POST /v1/hosts', 'GET /v1/host', 'DELETE /v1/host', 'POST /v1/host/token', 'PUT /v1/host/device',
  'POST /v1/push/hosts', 'PUT /v1/push/device', 'POST /v1/push/events']);
// New-Mac setups one internet address (an IPv6 address by its /64) may make in any 24 hours. A real user sets up a Mac once; ten
// leaves room for an office or household whose Macs share one address, and still lets one address
// take at most ten of HOST_CAPACITY's places a day.
const SETUPS_PER_DAY = 10;
// The setup count's only record of an address: an HMAC-SHA256 keyed by the SETUP_SALT secret, so the
// stored value cannot be turned back into the address without a secret that is never read back.
async function addressHash(env, address) {
  const key = await crypto.subtle.importKey('raw', new TextEncoder().encode(env.SETUP_SALT), { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']);
  return [...new Uint8Array(await crypto.subtle.sign('HMAC', key, new TextEncoder().encode(address)))].map(b => b.toString(16).padStart(2, '0')).join('');
}
function configured(env) {
  return !!(env.DB && env.CF_API_TOKEN && /^[a-f0-9]{32}$/.test(env.CF_ACCOUNT_ID)
    && /^[a-f0-9]{32}$/.test(env.CF_ZONE_ID) && /^[a-z0-9][a-z0-9.-]+\.[a-z]{2,}$/.test(env.CONNECT_DOMAIN)
    && env.REQUEST_LIMIT && typeof env.SETUP_SALT === 'string' && env.SETUP_SALT.length >= 32 && Number.isInteger(Number(env.HOST_CAPACITY)) && Number(env.HOST_CAPACITY) > 0);
}

export async function handle(request, env, ports = {}) {
  const now = ports.now || Date.now;
  const url = new URL(request.url);
  if (url.protocol !== 'https:') return json(400, { error: 'https_required' });
  if (request.method === 'GET' && url.pathname === '/healthz' && !url.search) {
    const ready = configured(env);
    const response = json(ready ? 200 : 503, { service: 'richos-connect', protocol: 1, ready });
    response.headers.set('Access-Control-Allow-Origin','*');
    return response;
  }
  if (url.search || !routes.has(request.method + ' ' + url.pathname)) return json(404, { error: 'not_found' });
  if (!configured(env)) return json(503, { error: 'service_unavailable' });
  try {
    // The internet address itself is never persisted or logged. The request limit counts a SHA-256
    // of it in the provider's ephemeral counters; new-Mac setup (below) keeps only a keyed one-way
    // hash of it in setup_marks, and each mark is deleted 24 hours after its setup.
    const address = addressOf(request.headers.get('cf-connecting-ip') || 'unknown'), key = await digest(address);
    if (!(await env.REQUEST_LIMIT.limit({ key: 'ip:' + key })).success) return json(429, { error: 'rate_limited' });
    const body = await readBody(request);
    if (request.method !== 'PUT' && url.pathname !== '/v1/push/events' && body !== '' && body !== '{}') return json(400, { error: 'invalid_request' });
    const identity = await authenticate(request, body, now());
    if (!identity) return json(404, { error: 'not_found' });
    if (!(await env.REQUEST_LIMIT.limit({ key: 'host:' + identity.id })).success) return json(429, { error: 'rate_limited' });
    const store = ports.store || new Store(env.DB, now), provider = ports.provider || new Provider(env);
    let host = await store.get(identity.id);
    if (!host && !['/v1/hosts','/v1/push/hosts'].includes(url.pathname)) return json(404, { error: 'not_found' });
    if (!host) {
      // Setting up a new Mac has its own per-address limit, SETUPS_PER_DAY in any 24 hours: each new
      // Mac signs with a fresh key, so the per-identity limit above never applies to it.
      // A refused Mac is told the real wait: until the address's oldest setup in the window expires.
      const mark = await store.setup(await addressHash(env, address), SETUPS_PER_DAY);
      if (mark.until) {
        const seconds = Math.max(1, Math.ceil((mark.until - now()) / 1000));
        return json(429, { error: 'setup_limit_reached', setupsPerDay: SETUPS_PER_DAY, retryAfterSeconds: seconds }, seconds);
      }
      host = await store.enroll(identity, env.CONNECT_DOMAIN, Number(env.HOST_CAPACITY), url.pathname === '/v1/push/hosts');
      // The one reason a signed Mac is not enrolled: HOST_CAPACITY Macs are already on. A setup that
      // created nothing does not count against the address.
      if (!host) { await store.unsetup(mark); return json(503, { error: 'capacity_reached' }); }
    }
    if (host.public_key !== identity.key) return json(404, { error: 'not_found' });
    if (!await store.nonce(identity.id, identity.nonce)) return json(409, { error: 'replayed_request' });
    const notifications = new Notifications(store, ports.apns || new APNs(env,{now}),env, ports.fcm || new FCM(env,{now}));
    if (url.pathname === '/v1/push/hosts') return json(200,{hostId:host.id,generation:host.generation});
    if (url.pathname.startsWith('/v1/push/')) {
      const lease=await store.lease(host.id); if (!lease) return json(409,{error:'busy'});
      try {
        host=await store.get(host.id);
        const result=url.pathname === '/v1/push/device' ? await notifications.register(host,JSON.parse(body)) : await notifications.enqueue(host,JSON.parse(body));
        const {status,...answer}=result; return json(status,answer);
      } finally {await store.release(host.id,lease);}
    }
    if (url.pathname === '/v1/hosts' || request.method === 'DELETE') {
      if (body !== '' && body !== '{}') return json(400, { error: 'invalid_request' });
      return json(200, await transition(store, provider, identity.id, request.method === 'DELETE' ? 'disable' : 'enable', env.CONNECT_DOMAIN, Number(env.HOST_CAPACITY)));
    }
    if (!host.desired) return json(410, { error: 'connect_disabled', ...view(host) });
    if (request.method === 'GET') return json(200, view(host));
    if (url.pathname === '/v1/host/token') {
      if (body !== '' && body !== '{}') return json(400, { error: 'invalid_request' });
      if (host.phase !== 'active') return json(409, { error: 'provisioning', ...view(host) });
      return json(200, { ...view(host), token: await provider.token(host) });
    }
    const data = JSON.parse(body);
    if (Object.keys(data).some(k => !['generation', 'deviceKeyHash'].includes(k)) || data.generation !== host.generation
      || (data.deviceKeyHash !== null && !/^[a-f0-9]{64}$/.test(data.deviceKeyHash))) return json(400, { error: 'invalid_request' });
    const lease = await store.lease(identity.id);
    if (!lease) return json(409, { error: 'busy' });
    try {
      // Check under the lease so an old device update cannot race host teardown.
      host = await store.get(identity.id);
      if (!host.desired || data.generation !== host.generation) return json(409, { error: 'generation_changed' });
      await store.write(identity.id, lease, { device_key_hash: data.deviceKeyHash, last_seen: now() });
      if (host.device_key_hash !== data.deviceKeyHash) await notifications.invalidate(identity.id);
      return json(200, view(await store.get(identity.id)));
    } finally { await store.release(identity.id, lease); }
  } catch (error) {
    if (error.message === 'body_too_large') return json(413, { error: 'body_too_large' });
    if (error instanceof SyntaxError) return json(400, { error: 'invalid_request' });
    if (error.message === 'busy') return json(409, { error: 'busy' });
    if (error.message === 'capacity_reached') return json(503, { error: 'capacity_reached' });
    return json(503, { error: 'service_unavailable' });
  }
}

// A scheduled run is one Worker invocation, and Workers Free allows it 50 D1 queries. A host repair
// needs at most 8 (lease to release) and a notification retry at most 8, so the run counts its
// queries and starts one only while it fits: it never takes a Mac's lease without the query that
// releases it. Each run repairs 2 hosts with unfinished setup or removal and 2 Macs that are on,
// each list turning by 2 places per run, so a backlog never takes every turn from the Macs that are
// on; the due notification retries get the rest.
const RUN_QUERIES = 50, HOST_QUERIES = 8, JOB_QUERIES = 8, HOSTS_EACH = 2;
const turn = (rows, run, n) => { if (rows.length <= n) return rows; const at = (run * n) % rows.length; return [...rows, ...rows].slice(at, at + n); };
export async function reconcile(env, ports = {}) {
  if (!configured(env)) return;
  const base = ports.store || new Store(env.DB);
  let used = 0;
  const store = new Store({ prepare: sql => { used++; return base.db.prepare(sql); }, batch: statements => base.db.batch(statements) }, base.now);
  const fits = cost => used + cost <= RUN_QUERIES, provider = ports.provider || new Provider(env);
  const run = Math.floor((ports.now || Date.now)() / 300_000);
  await store.forgetSetups();
  const { unfinished, on } = await store.roster();
  for (const id of [...turn(unfinished, run, HOSTS_EACH), ...turn(on, run, HOSTS_EACH)]) {
    if (!fits(HOST_QUERIES)) break;
    try { await transition(store, provider, id, 'reconcile', env.CONNECT_DOMAIN, Number(env.HOST_CAPACITY)); }
    catch { /* The row retains a bounded error code. The next scheduled run retries. */ }
  }
  await new Notifications(store,ports.apns || new APNs(env),env,ports.fcm || new FCM(env)).reconcile(() => fits(JOB_QUERIES));
}
export default { fetch: handle, scheduled: (_event, env, context) => context.waitUntil(reconcile(env)) };
