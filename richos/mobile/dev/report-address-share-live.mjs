// Proves one address's share of the day (RICHDOCTOR-RELAY.md, "How the relay decides", step 1) on a
// deployed relay, production included, and never posts anything to GitHub. It registers report A
// with two screenshots and uploads the first, then finds that upload counted under its own
// address's tag in D1 (which proves the Worker's key and the address it sees). Only then does it
// mark that address's share as used, and it sends the second upload, which must answer `closed`,
// `daily_cap`. Only after that refusal does it ask to complete report B (text only), which must
// answer the same. All its requests use IPv4, from the one address Cloudflare's trace names. It
// retires both reports and deletes its address's row for today, however it ends.
//
//   RICHOS_REPORT_PROFILE=<profile.json> RICHOS_REPORT_TOKEN_FILE=<0600 file> RICHOS_REPORT_APP_KEY_FILE=<0600 file> \
//     node richos/mobile/dev/report-address-share-live.mjs
import https from 'node:https';
import { createHmac } from 'node:crypto';
import { readFileSync, statSync } from 'node:fs';
import { checkProfile, d1, readToken } from '../cli/report.mjs';
import { addressOf } from '../service/report-worker.mjs';
import { ADDRESS_DAY } from '../service/report/store.mjs';
import { registerBody, screenshotReport, uploadInit } from './report-client.mjs';

const TITLE = 'RichDoctor relay limit check: harmless, never posted';
const fixture = name => readFileSync(new URL(`../service/report/fixtures/relay/${name}`, import.meta.url));

function request(url, { method = 'GET', headers = {}, body } = {}) {
  return new Promise((resolve, reject) => {
    const sent = https.request(url, { method, headers: body ? { ...headers, 'Content-Length': String(Buffer.byteLength(body)) } : headers, family: 4 }, response => {
      const parts = [];
      response.on('data', part => parts.push(part));
      response.on('end', () => resolve({ status: response.statusCode, text: Buffer.concat(parts).toString('utf8') }));
    });
    sent.on('error', reject);
    sent.setTimeout(60_000, () => sent.destroy(Error('The relay did not answer within 60 seconds')));
    sent.end(body);
  });
}
const parsed = response => { try { return { status: response.status, ...JSON.parse(response.text) }; } catch { return { status: response.status, text: response.text.slice(0, 200) }; } };

export async function proveAddressShare(profile, { token, appKey }) {
  checkProfile(profile);
  const now = Date.now(), day = new Date(now).toISOString().slice(0, 10);
  if (Date.parse(day + 'T00:00:00Z') + 86_400_000 - now < 15 * 60_000) throw Error('It is within 15 minutes of midnight UTC; run it after midnight');
  const base = `https://${profile.hostname}`, query = d1(profile, token);
  const health = parsed(await request(base + '/v1/health'));
  if (!health.ok || !health.accepting) throw Error(`The relay is not accepting reports: ${JSON.stringify(health)}`);
  const traced = async () => /^ip=(.+)$/m.exec((await request(base + '/cdn-cgi/trace')).text)?.[1];
  const ip = await traced();
  if (!ip) throw Error('Cloudflare trace named no address');
  const address = addressOf(ip), tag = createHmac('sha256', appKey).update(`richos-report address ${day} ${address}`).digest('hex');
  const row = async () => (await query('SELECT creates, bytes FROM addresses WHERE day=?1 AND tag=?2', [day, tag])).results[0] || null;
  const shared = async () => (await query('SELECT creates, bytes FROM daily WHERE day=?1', [day])).results[0] || { creates: 0, bytes: 0 };
  const post = (path, body) => request(base + path, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body });
  const upload = (payload, n) => { const init = uploadInit(payload, n); return request(`${base}/v1/reports/${payload.report_id}/uploads/${n}`, { method: 'PUT', headers: init.headers, body: init.body }); };
  const receipt = payload => JSON.stringify({ receipt_secret: payload.receipt_secret });
  const lines = ['### What happened', 'An automated check of the relay limits\\. It is never posted\\.'];
  const a = screenshotReport({ origin: base, title: TITLE, lines, files: [{ bytes: fixture('accept-rgb.png'), type: 'image/png' }, { bytes: fixture('accept-palette.png'), type: 'image/png' }] });
  const b = screenshotReport({ origin: base, title: TITLE, lines, files: [] });
  const result = { relay: profile.hostname, day, addressKind: address.includes(':') ? 'IPv6 /64' : 'IPv4', share: ADDRESS_DAY };
  const registered = [];
  try {
    result.sharedBefore = await shared();
    const first = parsed(await post('/v1/reports', registerBody(a)));
    if (first.state !== 'receiving') throw Error(`Registering A answered ${JSON.stringify(first)}`);
    registered.push(a);
    result.firstUpload = parsed(await upload(a, 1)).state;
    result.countedUnderAddress = await row();
    if (result.firstUpload !== 'receiving' || result.countedUnderAddress?.bytes !== a.manifest[0].bytes)
      throw Error(`The first upload was not counted under this address (${JSON.stringify(result)}); nothing is completed`);
    await query('UPDATE addresses SET creates=?3, bytes=?4 WHERE day=?1 AND tag=?2', [day, tag, ADDRESS_DAY.reports, ADDRESS_DAY.bytes]);
    const refusedUpload = parsed(await upload(a, 2));
    result.secondUpload = { status: refusedUpload.status, state: refusedUpload.state, reason: refusedUpload.reason, retry_after_seconds: refusedUpload.retry_after_seconds };
    if (refusedUpload.state !== 'closed' || refusedUpload.reason !== 'daily_cap') throw Error(`The upload past the share was not refused (${JSON.stringify(result)}); nothing is completed`);
    if (await traced() !== ip) throw Error('The address changed during the check; nothing is completed');
    const second = parsed(await post('/v1/reports', registerBody(b)));
    if (second.state !== 'ready') throw Error(`Registering B answered ${JSON.stringify(second)}`);
    registered.push(b);
    const refusedCompletion = parsed(await post(`/v1/reports/${b.report_id}/complete`, receipt(b)));
    result.completion = { status: refusedCompletion.status, state: refusedCompletion.state, reason: refusedCompletion.reason, retry_after_seconds: refusedCompletion.retry_after_seconds };
    result.sharedAfter = await shared();
    result.ok = refusedCompletion.state === 'closed' && refusedCompletion.reason === 'daily_cap'
      && result.sharedAfter.creates === result.sharedBefore.creates && result.sharedAfter.bytes === result.sharedBefore.bytes + a.manifest[0].bytes;
    return result;
  } finally {
    result.retired = [];
    for (const payload of registered) result.retired.push(parsed(await post(`/v1/reports/${payload.report_id}/retire`, receipt(payload))).state);
    await query('DELETE FROM addresses WHERE day=?1 AND tag=?2', [day, tag]);
    result.addressRowAfterCleanup = await row();
  }
}

if (import.meta.url === `file://${process.argv[1]}`) {
  try {
    const keyFile = process.env.RICHOS_REPORT_APP_KEY_FILE || '';
    if (!keyFile || (statSync(keyFile).mode & 0o077) !== 0) throw Error('Set RICHOS_REPORT_APP_KEY_FILE to the private (mode 0600) GitHub App key file the relay was deployed with');
    const profile = JSON.parse(readFileSync(process.env.RICHOS_REPORT_PROFILE || '', 'utf8'));
    const result = await proveAddressShare(profile, { token: readToken(process.env.RICHOS_REPORT_TOKEN_FILE), appKey: readFileSync(keyFile, 'utf8') });
    console.log(JSON.stringify(result, null, 2));
    if (!result.ok) process.exitCode = 1;
  } catch (error) { console.error(JSON.stringify({ ok: false, error: error.message })); process.exitCode = 1; }
}
