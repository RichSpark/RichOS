#!/usr/bin/env node
// connect-probe.mjs — does RichConnect for RichOS let a new Mac in? The managed service's own
// answer to the three requests the desktop app makes when its user presses "Set up RichConnect for
// RichOS" (app/src-tauri/src/phone/connect/state.rs `enable`), signed the way the app signs them
// (connect/client.rs `Identity::headers`), from a throwaway identity that exists only in this run.
//
//   connect-probe.mjs [--origin https://connect.richos.ceo] [--keep]
//
// Why: the app turns EVERY refusal into one sentence, "RichConnect for RichOS could not be
// reached. ... Try again shortly." (client.rs `unavailable`), so its screen cannot tell a network
// failure from a full service, a provider outage or a bad signature. This asks the service itself:
//   1. GET  /healthz           the service's own readiness (no identity)
//   2. POST /v1/hosts {}       enroll and enable a new Mac; the app needs 200, enabled and phase active
//   3. POST /v1/host/token {}  the tunnel token the app's connector runs with (status only: the
//                              token itself is never printed)
//   4. DELETE /v1/host {}      the throwaway Mac turned off again, as "Turn off RichConnect" does,
//                              unless --keep. The service keeps the disabled row (store.mjs).
// It prints one JSON document: each request's status and the service's answer with the token
// removed. Exit 0 when the app would have got an active address and a token; 1 when the service
// answered but refused (the answer says why, e.g. capacity_reached, provider_unavailable,
// rate_limited); 2 when it could not ask (bad arguments, no network, no answer).
import { createHash, generateKeyPairSync, randomBytes, sign } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';

const HELP = readFileSync(fileURLToPath(import.meta.url), 'utf8').split('\n')
  .slice(1, 23).map(l => l.replace(/^\/\/ ?/, '')).join('\n');

function die(code, sentence) { process.stderr.write('connect-probe: ' + sentence + '\n'); process.exit(code); }

const argv = process.argv.slice(2);
let origin = 'https://connect.richos.ceo', keep = false;
for (let i = 0; i < argv.length; i++) {
  const a = argv[i];
  if (a === '--help' || a === '-h') { process.stdout.write(HELP + '\n'); process.exit(0); }
  else if (a === '--keep') keep = true;
  else if (a === '--origin' && i + 1 < argv.length) origin = argv[++i];
  else die(2, `unknown argument ${a}; see --help`);
}
let base;
try { base = new URL(origin); } catch { die(2, `--origin ${origin} is not a URL`); }
// http only for a loopback origin: the toolkit suite's stub service (qa.test.sh CP1-CP4).
if (base.protocol !== 'https:' && !(base.protocol === 'http:' && base.hostname === '127.0.0.1'))
  die(2, '--origin must be https: the service refuses anything else');
origin = base.origin;

const b64url = b => Buffer.from(b).toString('base64url');
const { privateKey, publicKey } = generateKeyPairSync('ec', { namedCurve: 'prime256v1' });
const point = publicKey.export({ format: 'der', type: 'spki' }).subarray(-65); // the raw 04||X||Y point ring exports
const key = b64url(point);
const id = createHash('sha256').update(point).digest('hex').slice(0, 32);

async function call(method, path, body) {
  const time = String(Date.now()), nonce = randomBytes(16).toString('hex');
  const input = `RICHOS-CONNECT-V1\n${time}\n${nonce}\n${method}\n${path}\n${createHash('sha256').update(body).digest('hex')}`;
  const signature = b64url(sign('sha256', Buffer.from(input), { key: privateKey, dsaEncoding: 'ieee-p1363' }));
  const started = Date.now();
  let r;
  try {
    r = await fetch(origin + path, { method, body, signal: AbortSignal.timeout(25000), headers: {
      'Content-Type': 'application/json', 'x-richos-key': key, 'x-richos-time': time,
      'x-richos-nonce': nonce, 'x-richos-signature': signature } });
  } catch (e) { return { method, path, error: e.message, ms: Date.now() - started }; }
  const text = await r.text();
  let value = null;
  try { value = JSON.parse(text); } catch { value = { unparsed: text.slice(0, 200) }; }
  if (value && typeof value === 'object' && 'token' in value) value = { ...value, token: value.token ? '(present, not printed)' : value.token };
  return { method, path, status: r.status, ms: Date.now() - started, answer: value };
}

const report = { origin, throwawayHostId: id, steps: [] };
try {
  const r = await fetch(origin + '/healthz', { signal: AbortSignal.timeout(15000) });
  report.steps.push({ method: 'GET', path: '/healthz', status: r.status, answer: await r.json().catch(() => null) });
} catch (e) {
  report.steps.push({ method: 'GET', path: '/healthz', error: e.message });
  console.log(JSON.stringify(report, null, 2));
  die(2, `cannot reach ${origin}: ${e.message}`);
}
const enroll = await call('POST', '/v1/hosts', '{}');
report.steps.push(enroll);
let token = null;
const active = enroll.status === 200 && enroll.answer?.enabled && enroll.answer?.phase === 'active';
if (active) { token = await call('POST', '/v1/host/token', '{}'); report.steps.push(token); }
if (!keep && enroll.status === 200) report.steps.push(await call('DELETE', '/v1/host', '{}'));
const tokenOk = token?.status === 200 && token.answer?.token === '(present, not printed)';
report.verdict = active && tokenOk
  ? 'the service enrolled a new Mac, gave it an active address and a tunnel token: the app would connect'
  : enroll.error ? `no answer to the enrollment: ${enroll.error}`
  : `the service refused a new Mac: POST /v1/hosts answered ${enroll.status} ${JSON.stringify(enroll.answer)}`
    + (token ? `; token ${token.status} ${JSON.stringify(token.answer)}` : '');
console.log(JSON.stringify(report, null, 2));
process.exit(active && tokenOk ? 0 : enroll.error ? 2 : 1);
