// Isolated protocol test server. Never reads the user's Mac identity, ledger or pairing.
import { execFileSync } from 'node:child_process';
import http from 'node:http';
import https from 'node:https';
import { createHash, randomBytes } from 'node:crypto';
import { renameSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { createRequire } from 'node:module';
const require = createRequire(import.meta.url);
const { createStubMac } = require('../../web/web-app/test/stub-mac.js');
const { phraseFromHex, pointFromJwk, v2Input, wordsFromBytes } = require('../../web/web-app/lib/fingerprint.js');
export async function serve(cache) {
  // Both physical benchmarks use the very same history as their on-device seed.
  const fixture = process.env.RICHOS_LAB_CHATS === '1' ? JSON.parse(execFileSync('python3', ['-B', '-c',
    'import condition,json; print(json.dumps({k:json.loads(v) for k,v in condition.chat_fixture().items()}))'
  ], { cwd: new URL('../perf/', import.meta.url) })) : null;
  const origin = fixture && process.env.RICHOS_MOBILE_MAC_ORIGIN;
  if (fixture && !origin) throw Error('The chat lab needs RICHOS_MOBILE_MAC_ORIGIN');
  const session = fixture?.['session.json'];
  const stub = createStubMac({ bindHost: '127.0.0.1', history: 0, pairCode: randomBytes(24).toString('base64url'),
    capabilities: fixture ? ['text', 'chats'] : ['text'], apiBase: origin, threads: session?.threads,
    threadId: session?.selectedThreadId, chatList: fixture?.['chats.json'] });
  if (fixture) {
    const history = fixture['history.json'];
    stub.state.ledger = history.rows[session.selectedThreadId];
    stub.state.nextCursor = history.cursor + 1;
  }
  const tlsPort = await stub.listen(0);
  const proxy = http.createServer((request, response) => {
    const upstream = https.request({ hostname: '127.0.0.1', servername: 'localhost', port: tlsPort, path: request.url, method: request.method,
      headers: request.headers, ca: stub.caPem }, result => { response.writeHead(result.statusCode, result.headers); result.pipe(response); });
    upstream.on('error', error => { console.error('Lab upstream TLS failure:', error.code); response.writeHead(502); response.end(); });
    request.pipe(upstream); response.on('close', () => upstream.destroy());
  });
  await new Promise(resolve => proxy.listen(Number(process.env.RICHOS_LAB_PORT || 0), '127.0.0.1', resolve));
  let connectedAt;
  function pairing() {
    if (!fixture) return {};
    const [deviceId, device] = stub.state.devices.entries().next().value || [];
    if (stub.state.streams.size) connectedAt = Date.now();
    const words = device && wordsFromBytes(createHash('sha256').update(
      v2Input(origin, stub.caFingerprintHex, pointFromJwk(device.jwk))).digest());
    return { origin, deviceId, words, connectedAt, chats: fixture['chats.json'].chats.length };
  }
  const status = () => ({ ...pairing(), pid: process.pid, port: proxy.address()?.port, fingerprintWords: phraseFromHex(stub.caFingerprintHex),
    pairingCode: stub.state.pairCode, pairedDevices: stub.state.devices.size, activeStreams: stub.state.streams.size,
    received: stub.received(), messages: stub.state.ledger });
  const save = () => {
    const next = join(cache, 'lab.json.next');
    writeFileSync(next, JSON.stringify(status(), null, 2), { mode: 0o600 });
    renameSync(next, join(cache, 'lab.json'));
  };
  save(); const timer = setInterval(save, 500);
  console.log(JSON.stringify({ ok: true, mode: 'lab', state: status() }));
  // Match the Mac's idle SSE comments so a quiet lab does not force a reconnect.
  const keepalive = setInterval(() => {
    for (const stream of stub.state.streams) stream.write(`: keep-alive ${Date.now()}\n\n`);
  }, 15000);
  let finish; const finished = new Promise(resolve => { finish = resolve; });
  let stopped = false;
  const shutdown = async () => { if (stopped) return; stopped = true; clearInterval(timer); clearInterval(keepalive); clearTimeout(expiry); proxy.closeAllConnections(); proxy.close(); await stub.close(); finish({ stopped: true }); };
  process.on('SIGTERM', shutdown); process.on('SIGINT', shutdown);
  const expiry = setTimeout(shutdown, 60 * 60 * 1000);
  return await finished;
}
