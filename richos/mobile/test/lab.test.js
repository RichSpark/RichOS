const test = require('node:test');
const assert = require('node:assert/strict');
const { spawn } = require('node:child_process');
const { once } = require('node:events');
const { generateKeyPairSync, sign, createHash } = require('node:crypto');
const { readFileSync, rmSync, existsSync } = require('node:fs');
const { join } = require('node:path');
const { createScratch } = require('./storage.cjs');

for (const chats of [false, true]) test(`isolated lab (chat seed ${chats}) verifies signed requests and closes its session`, { timeout: chats ? 35000 : 15000 }, async t => {
  const dir = createScratch('native-lab');
  const child = spawn(process.execPath, [join(__dirname, '../cli/mobile.mjs'), 'lab', 'serve'], {
    env: { ...process.env, RICHOS_MOBILE_CACHE: dir, RICHOS_LAB_PORT: '0', RICHOS_LAB_CHATS: chats ? '1' : '0', RICHOS_MOBILE_MAC_ORIGIN: 'https://lab.example', TMPDIR: dir + '/' },
    stdio: ['ignore', 'pipe', 'pipe']
  });
  const stopped = once(child, 'close');
  let stderr = ''; child.stderr.on('data', data => { stderr += data; });
  t.after(async () => { if (child.exitCode === null) child.kill('SIGTERM'); await stopped; rmSync(dir, { recursive: true, force: true }); });
  const first = await new Promise((resolve, reject) => {
    let text = '';
    child.once('error', reject);
    child.once('exit', code => reject(Error(`Lab exited ${code}: ${stderr}`)));
    child.stdout.on('data', chunk => { text += chunk; if (text.includes('\n')) resolve(JSON.parse(text.split('\n')[0])); });
  });
  const base = `http://127.0.0.1:${first.state.port}`;
  const { privateKey, publicKey } = generateKeyPairSync('ec', { namedCurve: 'prime256v1' });
  const paired = await (await fetch(base + '/api/pair', { method: 'POST', headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ code: first.state.pairingCode, public_key_jwk: publicKey.export({ format: 'jwk' }), device_name: 'Isolated proof' }) })).json();
  assert(paired.device_id); assert(paired.challenge);
  let challenge = paired.challenge;
  async function request(path, body, wrongSignature = false) {
    const text = JSON.stringify(body);
    const input = `${challenge}\nPOST\n${path}\n${createHash('sha256').update(text).digest('hex')}`;
    const signature = sign('sha256', Buffer.from(wrongSignature ? input + 'wrong' : input), { key: privateKey, dsaEncoding: 'ieee-p1363' }).toString('base64url');
    const response = await fetch(base + path, { method: 'POST', headers: { 'Content-Type': 'application/json',
      Authorization: `RichOS-Device ${paired.device_id}.${challenge}.${signature}` }, body: text });
    challenge = response.headers.get('X-RichOS-Challenge') || challenge;
    return response;
  }
  assert((await request('/api/pair', { ca_verified: true })).ok);
  if (chats) {
    assert.equal(first.state.messages.length, 100);
    assert.equal(first.state.messages.at(-1).id, 'row-00099');
    assert.equal(paired.thread_id, 'perf-thread');
    for (const since of [0, 200]) {
      const path = '/api/events?since=' + since;
      const signature = sign('sha256', Buffer.from(`${challenge}\nGET\n${path}\n`),
        { key: privateKey, dsaEncoding: 'ieee-p1363' }).toString('base64url');
      const auth = encodeURIComponent(`RichOS-Device ${paired.device_id}.${challenge}.${signature}`);
      const stream = await fetch(base + path + '&auth=' + auth, { headers: { Accept: 'text/event-stream' } });
      assert.equal(stream.status, 200);
      const reader = stream.body.pipeThrough(new TextDecoderStream()).getReader();
      let data = '';
      while (!data.includes('\n\n')) {
        const part = await reader.read();
        assert(!part.done);
        data += part.value;
      }
      const { wordsV2, pointFromJwk } = require('../../web/web-app/lib/fingerprint.js');
      const words = await wordsV2(first.state.origin, paired.ca_fingerprint_sha256, pointFromJwk(publicKey.export({ format: 'jwk' })));
      const status = () => JSON.parse(readFileSync(join(dir, 'lab.json')));
      for (let i = 0; i < 50 && !status().activeStreams; i++) await new Promise(resolve => setTimeout(resolve, 50));
      const live = status();
      assert.deepEqual(live.words, words);
      assert.equal(live.deviceId, paired.device_id);
      assert(live.connectedAt > 0);
      if (since === 200) {
        // A quiet paired lab must speak before the phone's 20-second silence limit.
        const stop = setTimeout(() => reader.cancel(), 19000);
        try {
          while (!/: keep-alive \d+\n\n/.test(data)) {
            const part = await reader.read();
            assert(!part.done, 'no keep-alive on the idle chat stream');
            data += part.value;
          }
        } finally { clearTimeout(stop); }
      }
      await reader.cancel();
      for (let i = 0; i < 50 && status().activeStreams; i++) await new Promise(resolve => setTimeout(resolve, 50));
      assert.equal(status().activeStreams, 0);
      assert(!data.includes('event: message'));
      const hello = JSON.parse(data.split('\n')[1].slice('data: '.length));
      assert.deepEqual(hello.messages, first.state.messages);
      assert(hello.capabilities.includes('chats'));
      assert.equal(hello.latest_cursor, 200);
      assert.deepEqual({ companies: hello.companies, chats: hello.chats }, require('../perf/fixtures/chats.json'));
    }
  } else assert.equal(first.state.messages.length, 0);
  const message = { client_id: 'one-message', thread_id: paired.threads[0].id, kind: 'text', text: 'Signed lab proof', sent_at: new Date().toISOString() };
  assert.equal((await request('/api/messages', message, true)).status, 404);
  const accepted = await request('/api/messages', message); assert(accepted.ok);
  const retry = await (await request('/api/messages', message)).json(); assert.equal(retry.duplicate, true);
  child.kill('SIGTERM');
  const [code] = await stopped; assert.equal(code, 0, stderr);
  assert.equal(existsSync(join(dir, 'lab.cli.lock')), false);
  await assert.rejects(fetch(base + '/api/challenge'));
});

test('independent update lab uses the publication path and stops its service and timers', { timeout: 15000 }, async t => {
  const dir = createScratch('update-lab');
  const child = spawn(process.execPath, [join(__dirname, '../cli/mobile.mjs'), 'lab', 'updates'], { env: { ...process.env, RICHOS_MOBILE_CACHE: dir, TMPDIR: dir + '/' }, stdio: ['ignore', 'pipe', 'pipe'] });
  const stopped = once(child, 'close'); let stderr = ''; child.stderr.on('data', chunk => { stderr += chunk; });
  t.after(async () => { if (child.exitCode === null) child.kill('SIGTERM'); await stopped; rmSync(dir, { recursive: true, force: true }); });
  const first = await new Promise((resolve, reject) => {
    let output = ''; child.once('error', reject); child.once('exit', code => reject(Error(`Lab exited ${code}: ${stderr}`)));
    child.stdout.on('data', chunk => { output += chunk; if (output.includes('\n')) resolve(JSON.parse(output.split('\n')[0])); });
  });
  const url = `http://127.0.0.1:${first.policyLab.port}/v1/policy`;
  const policy = await (await fetch(url)).json(); assert.equal(policy.severity, 'none'); assert.equal(policy.features.recording, true);
  child.kill('SIGTERM'); const [code] = await stopped; assert.equal(code, 0, stderr); await assert.rejects(fetch(url));
});
