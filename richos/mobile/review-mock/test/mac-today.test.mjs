// What a phone meets on today's Mac, on a review host too (reconciled with richos main 2026-12-13,
// `phone/routes.rs`, `listen.rs`, `device.rs`): the held They match (`pair-wait`), the file Rich
// attached (`files`), answers to his questions (`questions`), the Oxford comma setting in `hello`
// and the credential-free answers left after the phone web page was retired.

import test from 'node:test';
import assert from 'node:assert/strict';
import { makeHost, Phone, pairedPhone, readStream } from './helpers.mjs';
import { holdSeconds, holdable, RETIRE_WORKER, PAIR_WAIT_MAX_SECONDS } from '../src/phone.mjs';
import { handlePhoneRequest } from '../src/phone.mjs';
import { RICH_FILES } from '../src/script.mjs';
import { readFileSync } from 'node:fs';

/** A `&str` constant from the Mac's own source, with Rust's escapes and line continuations applied. */
function macString(file, name) {
	const source = readFileSync(new URL(`../../../app/src-tauri/src/phone/${file}`, import.meta.url), 'utf8');
	const start = source.indexOf(`pub const ${name}: &str = "`);
	assert.ok(start >= 0, `${name} is in ${file}`);
	const raw = source.slice(start + `pub const ${name}: &str = "`.length, source.indexOf('";\n', start));
	return raw.replace(/\\\n\s*/g, '').replace(/\\(.)/g, (_, c) => ({ n: '\n', t: '\t', '"': '"', "'": "'", '\\': '\\' })[c]);
}

const THEY_MATCH = (phone) => ({ device_id: phone.deviceId, fingerprint_confirmed: true, push_transport: 'apns' });

/** The phone's own They match, sent again as its wait for the press, with `Prefer: wait=N`. */
async function askHeld(phone, seconds) {
	const bytes = Buffer.from(JSON.stringify(THEY_MATCH(phone)));
	const headers = { authorization: phone.authorization('POST', '/api/pair', bytes), 'content-type': 'application/json', prefer: `wait=${seconds}` };
	const began = Date.now();
	const response = await phone.fetch('/api/pair', { method: 'POST', headers, body: bytes });
	return { status: response.status, body: await response.json(), took: Date.now() - began };
}

async function waitingPhone() {
	const { host } = makeHost();
	const phone = new Phone(host);
	const { code } = await host.openPairing();
	assert.equal((await phone.pair(code)).status, 200);
	assert.equal((await phone.confirmOnPhone(true)).status, 200);
	return { host, phone };
}

// ---- pair-wait ------------------------------------------------------------------------------

test('Prefer: wait is read as the Mac reads it: capped at 14 seconds, anything else is no hold', () => {
	assert.equal(PAIR_WAIT_MAX_SECONDS, 14);
	assert.equal(holdSeconds('wait=14'), 14);
	assert.equal(holdSeconds('wait=5'), 5);
	assert.equal(holdSeconds('wait=600'), 14, 'a longer ask is capped, not refused');
	assert.equal(holdSeconds('return=minimal, wait="7"'), 7);
	for (const none of [null, '', 'wait=0', 'wait=soon', 'return=minimal', 'wait']) assert.equal(holdSeconds(none), null, String(none));
});

test('the phone and the corpus see pair-wait, questions and files beside pair-v2', async () => {
	const { host } = makeHost();
	await host.load();
	assert.deepEqual(host.capabilities().slice(-4), ['pair-v2', 'pair-wait', 'questions', 'files']);
});

test('a held They match is answered the moment They match is pressed on the access page', async () => {
	const { host, phone } = await waitingPhone();
	const held = askHeld(phone, 5);
	await new Promise((r) => setTimeout(r, 100));
	assert.deepEqual(await host.confirmOnMac(true), { ok: true });
	const answer = await held;
	assert.deepEqual([answer.status, answer.body], [200, { ok: true }]);
	assert.ok(answer.took < 2000, `answered ${answer.took} ms after the ask, not at the end of the hold`);
});

test('a held They match hears They do not match on the access page as the removal it is', async () => {
	const { host, phone } = await waitingPhone();
	const held = askHeld(phone, 5);
	await new Promise((r) => setTimeout(r, 100));
	await host.confirmOnMac(false);
	const answer = await held;
	assert.equal(answer.status, 403);
	assert.deepEqual(answer.body, { revoked: true });
	assert.ok(answer.took < 2000);
});

test('a hold with no press runs its time and says still waiting; without Prefer the answer is immediate', async () => {
	const { phone } = await waitingPhone();
	const waited = await askHeld(phone, 1);
	assert.deepEqual([waited.status, waited.body], [200, { ok: true, awaiting_mac_confirmation: true }]);
	assert.ok(waited.took >= 950 && waited.took < 3000, `held ${waited.took} ms for wait=1`);
	const began = Date.now();
	const plain = await phone.confirmOnPhone(true);
	assert.deepEqual(await plain.json(), { ok: true, awaiting_mac_confirmation: true });
	assert.ok(Date.now() - began < 500);
});

test('at most one ask is held: a newer one ends the older with still waiting', async () => {
	const { host, phone } = await waitingPhone();
	const first = askHeld(phone, 5);
	await new Promise((r) => setTimeout(r, 100));
	const second = askHeld(phone, 5);
	const older = await first;
	assert.deepEqual(older.body, { ok: true, awaiting_mac_confirmation: true });
	assert.ok(older.took < 2000, 'the older ask was let go, not held to its end');
	await host.confirmOnMac(true);
	assert.deepEqual((await second).body, { ok: true });
});

test('only the phone\'s own They match answered still waiting is ever held', async () => {
	const pair = { method: 'POST', path: '/api/pair' };
	const waiting = { type: 'json', status: 200, body: JSON.stringify({ ok: true, awaiting_mac_confirmation: true }) };
	assert.equal(holdable(pair, waiting), true);
	assert.equal(holdable({ method: 'POST', path: '/api/messages' }, waiting), false);
	assert.equal(holdable(pair, { type: 'json', status: 200, body: '{"ok":true}' }), false);
	assert.equal(holdable(pair, { type: 'notFound' }), false);
	// A stranger with Prefer is answered at once: a refusal is never held.
	const { host } = makeHost();
	const stranger = new Phone(host);
	stranger.deviceId = 'dev_unknown';
	stranger.challenge = await host.issueChallenge();
	const began = Date.now();
	const bytes = Buffer.from('{"fingerprint_confirmed":true}');
	const response = await stranger.fetch('/api/pair', { method: 'POST', headers: { authorization: stranger.authorization('POST', '/api/pair', bytes), prefer: 'wait=5', 'content-type': 'application/json' }, body: bytes });
	assert.equal(response.status, 404);
	assert.ok(Date.now() - began < 500);
});

// ---- hello ----------------------------------------------------------------------------------

test('hello carries the Oxford comma setting, off as on a Mac that was never changed, and the file capability', async () => {
	const { host } = makeHost();
	const phone = await pairedPhone(host);
	const stream = await phone.events('thread_id=thr_board_prep');
	const { text, reader } = await readStream(stream, (t) => t.includes('\n\n'));
	await reader.cancel();
	const hello = JSON.parse(text.split('data: ')[1].split('\n')[0]);
	assert.equal(hello.oxford_comma, false);
	assert.ok(hello.capabilities.includes('files') && hello.capabilities.includes('questions'));
	// The file Rich attached is a `file` row under his reply, with an id and never a path.
	const at = hello.messages.findIndex((r) => r.kind === 'file');
	assert.ok(at > 0, 'the board conversation shows the attached outline');
	const row = hello.messages[at];
	assert.equal(hello.messages[at - 1].role, 'rich', 'the file goes under his words');
	assert.equal(row.role, 'rich');
	assert.equal(row.text, 'Board-meeting-outline.pdf');
	assert.deepEqual(Object.keys(row.file).sort(), ['bytes', 'exists', 'ext', 'id', 'meta', 'name', 'refused', 'type']);
	assert.equal(row.file.id, RICH_FILES[0].id);
	assert.equal(row.file.bytes, RICH_FILES[0].bytes.length);
	assert.match(row.file.meta, /^PDF · \d+ bytes$/);
	assert.equal(row.file.path, undefined);
});

// ---- the file Rich attached -----------------------------------------------------------------

test('a file Rich attached comes over on a signed tap, from its own conversation only', async () => {
	const { host } = makeHost();
	const phone = await pairedPhone(host);
	const id = RICH_FILES[0].id;
	const query = `/api/messages?kind=file&file_id=${id}&thread_id=thr_board_prep`;
	const response = await phone.signed('GET', query);
	assert.equal(response.status, 200);
	assert.equal(response.headers.get('content-type'), 'application/pdf');
	const bytes = new Uint8Array(await response.arrayBuffer());
	assert.deepEqual(bytes, RICH_FILES[0].bytes);
	assert.equal(new TextDecoder().decode(bytes.slice(0, 8)), '%PDF-1.4');
	// Unsigned, another conversation, an id nobody attached, or no `kind`: the flat 404.
	assert.equal((await phone.fetch(query)).status, 404);
	for (const q of [`kind=file&file_id=${id}&thread_id=thr_hiring`, 'kind=file&file_id=rf_00&thread_id=thr_board_prep', `file_id=${id}&thread_id=thr_board_prep`, `kind=file&file_id=..%2Fx&thread_id=thr_board_prep`]) {
		assert.equal((await phone.signed('GET', `/api/messages?${q}`)).status, 404, q);
	}
});

// ---- Rich's questions -----------------------------------------------------------------------

test('answers to questions take the Mac\'s checks and meet its refusal for a question it does not hold', async () => {
	const { host } = makeHost();
	const phone = await pairedPhone(host);
	const send = async (body) => { const r = await phone.signed('POST', '/api/messages', { client_id: 'q1', thread_id: 'thr_board_prep', ...body }); return [r.status, r.status === 404 ? null : await r.json()]; };
	assert.deepEqual(await send({ kind: 'question_seen', question_id: 'q_1' }), [422, { retry: false, reason: 'Unknown question.' }]);
	assert.deepEqual(await send({ kind: 'answer', question_id: 'q_1', option_ids: ['a'] }), [422, { retry: false, reason: 'This question does not belong to this conversation.' }]);
	assert.deepEqual(await send({ kind: 'answer', question_id: 'q_1', text: 7 }), [422, { retry: false, reason: 'Invalid answer fields' }]);
	assert.deepEqual(await send({ kind: 'answer', question_id: 'q_1', expected_revision: -1 }), [422, { retry: false, reason: 'Invalid answer fields' }]);
	assert.deepEqual(await send({ kind: 'answer', question_id: 'q_1', option_ids: [1] }), [404, null]);
	assert.deepEqual(await send({ kind: 'answer', question_id: 'q_1', option_ids: null }), [404, null]);
	assert.deepEqual(await send({ kind: 'question_seen' }), [404, null]);
	assert.deepEqual((await phone.signed('POST', '/api/messages', { client_id: 'q2', kind: 'answer', question_id: 'q' })).status, 404, 'no thread');
});

// ---- the retired phone web page -------------------------------------------------------------

test('a browser at a review host gets the plain page at / and /index.html, the removing worker at /sw.js, and nothing else', async () => {
	const { host } = makeHost();
	await host.load();
	const get = (path) => handlePhoneRequest(host, new Request(host.origin + path));
	for (const path of ['/', '/index.html']) {
		const page = await get(path);
		assert.equal(page.status, 200, path);
		const html = await page.text();
		assert.match(html, /open the RichConnect app/, path);
	}
	const worker = await get('/sw.js');
	assert.equal(worker.status, 200);
	assert.equal(worker.headers.get('content-type'), 'text/javascript; charset=utf-8');
	assert.equal(await worker.text(), RETIRE_WORKER);
	assert.equal(RETIRE_WORKER, macString('routes.rs', 'RETIRE_WORKER'), 'byte for byte the Mac\'s worker');
	for (const step of ['skipWaiting()', 'caches.delete(key)', 'registration.unregister()', 'client.navigate(client.url)']) assert.ok(RETIRE_WORKER.includes(step), step);
	for (const path of ['/app.js', '/styles.css', '/manifest.webmanifest', '/lib/api.js', '//index.html', '//sw.js']) {
		// (`/./index.html` and `/../x` never arrive as such: the URL parser, here and at Cloudflare's edge, resolves them first.)
		assert.equal((await get(path)).status, 404, path);
	}
});

// ---- a pairing the phone never finishes (`device.rs` expire_lapsed, StoppedBy::UNFINISHED) --

test('pressed on the access page but never used by the phone: removed after the grace, and the host can pair again', async () => {
	const { makeHost: make, clock: clk } = await import('./helpers.mjs');
	const { UNFINISHED_GRACE_MS } = await import('../src/host.mjs');
	const { host, now, wakes } = make({ now: clk() });
	const phone = new Phone(host);
	const { code } = await host.openPairing();
	await phone.pair(code);
	await phone.confirmOnPhone(true);
	// The phone's own answer, asked again while it waits, is not using the pairing.
	assert.equal((await phone.confirmOnPhone(true)).status, 200);
	await host.confirmOnMac(true);
	assert.equal((await phone.confirmOnPhone(true)).status, 200, 'the held ask re-run after the press');
	let status = await host.status();
	assert.deepEqual([status.paired.active, status.paired.completed], [true, false]);
	assert.ok(wakes.includes(host.device.window_ends + UNFINISHED_GRACE_MS + 1), 'the alarm is set for the deadline');
	// The phone went away. At the deadline it is forgotten and the page says why.
	now.set(host.device.window_ends + UNFINISHED_GRACE_MS + 2);
	await host.alarm();
	status = await host.status();
	assert.equal(status.paired, null);
	assert.equal(status.notice.kind, 'unfinished');
	assert.equal((await host.openPairing()).ok, true, 'the reviewer is not locked out');
});

test('the first ordinary request after the press finishes the pairing, and a finished pairing never lapses', async () => {
	const { host, now } = makeHost();
	const phone = await pairedPhone(host);
	assert.equal((await host.status()).paired.completed, false);
	assert.equal((await phone.events('thread_id=thr_review_welcome')).status, 200);
	assert.equal((await host.status()).paired.completed, true);
	now.advance(24 * 3_600_000);
	await host.alarm();
	assert.equal((await host.status()).paired.completed, true, 'still paired a day later');
});

// ---- a host seeded by an older deploy ---------------------------------------------------------

test('a host whose conversations were seeded before the PDF existed gets the file card, once, with a new cursor', async () => {
	const { memoryStorage } = await import('./helpers.mjs');
	const storage = memoryStorage();
	const first = makeHost({ storage }).host;
	await first.load();
	// The 4 October seed: the same conversations without the file row.
	const board = (await storage.get('rows:thr_board_prep')).filter((r) => r.kind !== 'file');
	await storage.put('rows:thr_board_prep', board);
	const highest = (await storage.get('meta')).cursor;
	const upgraded = makeHost({ storage }).host;
	const phone = await pairedPhone(upgraded);
	const stream = await phone.events('thread_id=thr_board_prep');
	const { text, reader } = await readStream(stream, (t) => t.includes('\n\n'));
	await reader.cancel();
	const rows = JSON.parse(text.split('data: ')[1].split('\n')[0]).messages;
	const files = rows.filter((r) => r.kind === 'file');
	assert.equal(files.length, 1);
	assert.equal(files[0].file.id, RICH_FILES[0].id);
	assert.ok(files[0].cursor > highest, 'cursors only rise');
	await makeHost({ storage }).host.load();
	assert.equal((await storage.get('rows:thr_board_prep')).filter((r) => r.kind === 'file').length, 1, 'added once');
});
