import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { desktopCalendarCommand } from '../lib/workspace/richbrief.js';
import { memorySecretBackend } from '../lib/workspace/keychain.js';
import { GOOGLE_SCOPES } from '../lib/config.js';

const root = fs.mkdtempSync(path.join(os.tmpdir(), 'richbrief-calendar-'));
const clientFile = path.join(root, 'fixture.json');
const backend = memorySecretBackend();
const account = 'morgan@northstar.example';
const events = [];
let callback, failure, reply, rejected, requested;
const api = async (url, opts) => {
  const u = new URL(url);
  requested.push(u.pathname);
  if (u.hostname === 'oauth2.googleapis.com') {
    const body = new URLSearchParams(opts.body);
    assert(body.get('code_verifier'));
    assert.equal(body.get('code'), 'fixture-code');
    return Response.json({ access_token: 'fixture-access', refresh_token: 'fixture-refresh', scope: GOOGLE_SCOPES.calendar });
  }
  assert.equal(opts.headers.authorization, 'Bearer fixture-access');
  if (u.pathname.endsWith('/calendars/primary')) return Response.json({ id: failure === 'unknown' ? null : account });
  if (failure === 'expired') return new Response('', { status: 401 });
  if (failure === 'offline') throw new Error('network unavailable');
  if (u.pathname.endsWith('/calendarList')) return Response.json({ items: [{ id: 'primary' }] });
  assert(u.pathname.endsWith('/primary/events'));
  return Response.json({ items: [], nextSyncToken: 'opaque' });
};
const openBrowser = url => {
  const q = new URL(url).searchParams;
  assert.equal(q.get('scope'), GOOGLE_SCOPES.calendar);
  assert.equal(q.get('code_challenge_method'), 'S256');
  assert.match(q.get('prompt'), /select_account/);
  assert(!url.includes('fixture-secret'));
  if (failure === 'browser') return false;
  const target = q.get('redirect_uri');
  assert.equal(new URL(target).hostname, '127.0.0.1');
  if (failure === 'idle') return true;
  callback = (async () => {
    const stale = await fetch(target + '?error=access_denied&state=old');
    assert.equal(stale.status, 400);
    reply = await (await fetch(target + '?state=' + q.get('state') +
      (failure === 'denied' ? '&error=access_denied' : '&code=fixture-code'))).text();
    assert.match(reply, /Back to RichBrief/);
    assert(!/fixture-|terminal|is connected/.test(reply));
  })().catch(err => { rejected = err; });
  return true;
};
async function run(slot, connect, fault, expected) {
  requested = [];
  events.length = 0;
  failure = fault;
  const result = await desktopCalendarCommand({ zone: path.join(root, slot), connect, clientFile,
    backend, emit: event => events.push(event), openBrowser, http: api, timeoutMs: fault === 'idle' ? 30 : 5000 });
  await callback;
  if (rejected) throw rejected;
  assert.equal(result.stage, expected, JSON.stringify({ result, requested, events }));
  assert(!JSON.stringify([events, result]).includes('fixture-'));
  if (expected === 'ready') {
    assert.equal(result.account, account);
    assert.equal(result.calendarInstances.length, 1);
    assert.deepEqual(result.calendarRecovery, []);
  }
  console.log('PASS', slot, connect ? 'connect' : 'check', fault, expected);
}
try {
  fs.writeFileSync(clientFile, JSON.stringify({ installed: { client_id: 'fixture-client', client_secret: 'fixture-secret' } }));
  for (const reason of ['timeout', 'canceled']) {
    let target;
    const controller = new AbortController();
    const result = await desktopCalendarCommand({
      connect: true, zone: path.join(root, 'late'), clientFile, backend, controller,
      timeoutMs: 100, lateMs: 2000, http: api,
      openBrowser(url) {
        const q = new URL(url).searchParams;
        target = q.get('redirect_uri') + '?state=' + q.get('state') + '&code=too-late';
        if (reason === 'canceled') controller.abort('canceled');
        return true;
      },
    });
    assert.equal(result.stage, reason);
    const late = await fetch(target);
    assert.equal(late.status, 410);
    const html = await late.text();
    assert(html.includes(reason === 'timeout' ? 'This request timed out' : 'This request was canceled'));
    assert(!html.includes('too-late'));
    assert.equal(backend._map.size, 0);
    console.log('PASS late reply', reason);
  }
  await run('a', true, 'browser', 'nobrowser');
  await run('a', true, 'idle', 'timeout');
  await run('a', true, 'denied', 'denied');
  assert.equal(backend._map.size, 0);
  await run('a', true, 'unknown', 'failed');
  assert(!fs.existsSync(path.join(root, 'a', '_oauth_client.json')));
  await run('a', false, 'offline', 'failed');
  await run('a', false, 'empty', 'ready');
  assert(!requested.includes('/token'));
  const saved = fs.readFileSync(path.join(root, 'a', '_oauth_client.json'), 'utf8');
  assert(!/fixture-(?:secret|access|refresh)/.test(saved));
  await run('b', true, 'offline', 'failed');
  await run('b', false, 'expired', 'expired');
  await run('a', false, 'empty', 'ready');
  assert.equal(fs.readFileSync(path.join(root, 'a', '_oauth_client.json'), 'utf8'), saved);
  await run('c', true, 'empty', 'ready');
  assert.deepEqual(events.map(e => e.stage), ['waiting', 'checking', 'staged', 'checking']);
} finally {
  fs.rmSync(root, { recursive: true, force: true });
}
