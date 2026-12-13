// THE PHONE'S FOUR ROUTES, AND THE FLAT 404 EVERYTHING ELSE GETS — on a review host.
//
// A port of `phone/routes.rs` dispatch (the route table) and `phone/listen.rs` render (the
// headers every answer carries, including `X-RichOS-Challenge`). `dispatch` is a pure function
// from a described request to a described outcome, exactly as on the Mac, so the tests drive the
// whole path space without a network; `handlePhoneRequest` is the thin HTTP edge around it.

import { sha256hex, bytesOf, concat } from './codec.mjs';
import { MAX_BODY_BYTES, MAX_FILE_BYTES, MAX_RAW_NAME_BYTES, MAX_VOICE_BYTES } from './limits.mjs';
import { bodyHash, decodeComponent, parseAuthorization, queryValue, signedPath } from './signing.mjs';
import { validId } from './attachments.mjs';
import { validateVoice } from './wav.mjs';
import { pageHeaders, hostPage } from './pages.mjs';
import { AWAITING } from './host.mjs';

const utf8Length = (s) => bytesOf(s).length;
const NOT_FOUND = { type: 'notFound' };

/** `routes.rs` body_limit: decided from the request line and headers before the body is read. */
export function bodyLimit(method, path, query, contentType) {
	if (method !== 'POST' || path !== '/api/messages') return MAX_BODY_BYTES;
	if (queryValue(query, 'kind') === 'attachment') return MAX_FILE_BYTES;
	return contentType === 'audio/wav' ? MAX_VOICE_BYTES : MAX_BODY_BYTES;
}

function parseJson(bytes) {
	try {
		const value = JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(bytes));
		return { ok: true, value };
	} catch {
		return { ok: false };
	}
}

const asObject = (v) => (v && typeof v === 'object' && !Array.isArray(v) ? v : {});
const u64 = (text) => (typeof text === 'string' && /^\d{1,15}$/.test(text) ? Number(text) : null);

/** `routes.rs` verified: check the credential over the path the signature covers. */
async function verified(host, incoming, header, pathWithQuery) {
	const parsed = parseAuthorization(header);
	if (!parsed) return { refusal: NOT_FOUND };
	return host.verify({
		method: incoming.method,
		pathWithQuery,
		deviceId: parsed.deviceId,
		challenge: parsed.challenge,
		signature: parsed.signature,
		bodyHashHex: await bodyHash(incoming.body)
	});
}

/**
 * The route table. `incoming` is `{ method, path, query, authorization, lastEventId, contentType, body }`
 * with `path` as sent on the wire and `query` without the `?`.
 */
export async function dispatch(host, incoming) {
	await host.load();
	if (incoming.body.length > bodyLimit(incoming.method, incoming.path, incoming.query, incoming.contentType)) return { type: 'tooLarge' };
	const { method, path } = incoming;
	if (method === 'POST' && path === '/api/pair') return pair(host, incoming);
	if (method === 'POST' && path === '/api/messages') return messages(host, incoming);
	// A file Rich attached, on the message route (`routes.rs` rich_file): no new route.
	if (method === 'GET' && path === '/api/messages') return richFile(host, incoming);
	if (method === 'GET' && path === '/api/events') return events(host, incoming);
	if (method === 'GET' && path.startsWith('/api/audio/')) return audio(host, incoming, path.slice('/api/audio/'.length));
	// `routes.rs` retired_page: the two fixed credential-free answers, and the flat 404 for the rest.
	if (method === 'GET' && (path === '/' || path === '/index.html')) return { type: 'page' };
	if (method === 'GET' && path === '/sw.js') return { type: 'bytes', status: 200, contentType: 'text/javascript; charset=utf-8', body: RETIRE_WORKER };
	return NOT_FOUND;
}

/**
 * `routes.rs` RETIRE_WORKER, byte for byte: what a browser that once installed a phone web page from
 * this address gets for `/sw.js`. A review host never served one, so no browser asks; it is here so
 * the credential-free answers are the Mac's.
 */
export const RETIRE_WORKER = "// RichOS retired its phone web page. This removes it from this browser.\n\
self.addEventListener('install', () => self.skipWaiting());\n\
self.addEventListener('activate', (event) => event.waitUntil((async () => {\n\
for (const key of await caches.keys()) await caches.delete(key);\n\
await self.registration.unregister();\n\
for (const client of await self.clients.matchAll({ type: 'window' })) client.navigate(client.url);\n\
})()));\n";

async function pair(host, incoming) {
	const parsed = parseJson(incoming.body);
	if (!parsed.ok) return NOT_FOUND;
	const body = asObject(parsed.value);
	// Two requests on one route, told apart by the presence of a code (`routes.rs`).
	if (typeof body.code === 'string') return host.completePairing(body);
	if (!incoming.authorization) return NOT_FOUND;
	const check = await verified(host, incoming, incoming.authorization, signedPath(incoming.path, incoming.query));
	if (check.refusal) return check.refusal;
	// The phone's own answer to the words (its wait for the press, too) is not using the pairing.
	const answersOnly = typeof body.fingerprint_confirmed === 'boolean' && Object.keys(body).every((k) => ['fingerprint_confirmed', 'device_id', 'push_transport'].includes(k));
	if (check.active && !answersOnly) await host.markCompleted();
	return host.deviceRecord(check.device, body, check.device.id, check.active);
}

async function messages(host, incoming) {
	if (!incoming.authorization) return NOT_FOUND;
	const check = await verified(host, incoming, incoming.authorization, signedPath(incoming.path, incoming.query));
	if (check.refusal) return check.refusal;
	if (!check.active) return AWAITING;
	await host.markCompleted();
	const device = check.device;
	const kind = queryValue(incoming.query, 'kind');
	if (kind === 'attachment') return upload(host, device, incoming);
	if (kind === 'voice' || (incoming.contentType || '').startsWith('audio/')) return voice(host, device, incoming);
	const parsed = parseJson(incoming.body);
	if (!parsed.ok) return NOT_FOUND;
	const body = asObject(parsed.value);
	const clientId = body.client_id;
	if (typeof clientId !== 'string' || !clientId || utf8Length(clientId) > 128) return NOT_FOUND;
	if (body.kind === 'answer' || body.kind === 'question_seen') return questionMessage(body);
	const bodyHashHex = await sha256hex(incoming.body);
	if (body.kind === 'attachments') return host.commitAttachments(device, body, bodyHashHex);
	return host.sendText(device, body, bodyHashHex);
}

/**
 * `routes.rs` messages, `kind` answer and question_seen. A review host's conversations hold no
 * question cards, so after the Mac's own field checks every one meets the question store's
 * refusal for a question it does not hold (`questions.rs` answer_from and acknowledge).
 */
function questionMessage(body) {
	if (typeof body.thread_id !== 'string') return NOT_FOUND;
	const refuse = (reason) => ({ type: 'json', status: 422, body: JSON.stringify({ retry: false, reason }) });
	if (body.kind === 'question_seen') return typeof body.question_id === 'string' ? refuse('Unknown question.') : NOT_FOUND;
	const revision = body.expected_revision;
	if ((body.text !== undefined && typeof body.text !== 'string')
		|| (revision !== undefined && revision !== null && !(Number.isSafeInteger(revision) && revision >= 0))) return refuse('Invalid answer fields');
	const options = Object.prototype.hasOwnProperty.call(body, 'option_ids') ? body.option_ids : [];
	if (!Array.isArray(options) || options.some((o) => typeof o !== 'string')) return NOT_FOUND;
	return refuse('This question does not belong to this conversation.');
}

/** `routes.rs` rich_file: `GET /api/messages?kind=file&file_id=<id>&thread_id=<thread>`, signed like audio. */
async function richFile(host, incoming) {
	if (!incoming.authorization) return NOT_FOUND;
	const check = await verified(host, incoming, incoming.authorization, signedPath(incoming.path, incoming.query));
	if (check.refusal) return check.refusal;
	if (!check.active) return AWAITING;
	await host.markCompleted();
	if (queryValue(incoming.query, 'kind') !== 'file') return NOT_FOUND;
	const decoded = (key) => { const v = queryValue(incoming.query, key); return v === null ? null : decodeComponent(v); };
	const id = decoded('file_id'), thread = decoded('thread_id');
	const plain = (s) => typeof s === 'string' && s.length > 0 && s.length <= 256 && /^[A-Za-z0-9_:-]+$/.test(s);
	if (!plain(id) || !plain(thread)) return NOT_FOUND;
	return host.richFile(thread, id);
}

async function upload(host, device, incoming) {
	const decoded = (name) => { const v = queryValue(incoming.query, name); return v === null ? null : decodeComponent(v); };
	const clientId = decoded('client_id');
	if (!clientId || utf8Length(clientId) > 128) return NOT_FOUND;
	const id = decoded('attachment_id');
	if (!validId(id)) return NOT_FOUND;
	const name = decoded('name');
	if (name !== null && utf8Length(name) > MAX_RAW_NAME_BYTES) return NOT_FOUND;
	if (!incoming.contentType) return NOT_FOUND;
	return host.stage(device, { clientId, id, name, contentType: incoming.contentType, bytes: incoming.body });
}

async function voice(host, device, incoming) {
	const refuse = (status, reason) => ({ type: 'json', status, body: JSON.stringify({ accepted: false, retry: false, reason }) });
	if (incoming.contentType !== 'audio/wav' || queryValue(incoming.query, 'kind') !== 'voice') return NOT_FOUND;
	const client = queryValue(incoming.query, 'client_id'), thread = queryValue(incoming.query, 'thread_id');
	if (client === null || thread === null) return NOT_FOUND;
	const clientId = decodeComponent(client), threadId = decodeComponent(thread);
	if (!clientId || utf8Length(clientId) > 128 || !host.threadExists(threadId)) return NOT_FOUND;
	let durationMs;
	try { durationMs = validateVoice(incoming.body); } catch (error) { return refuse(422, error.message); }
	// Bind the receipt to both the destination and the audio (`routes.rs` voice_message).
	const receiptHashHex = await sha256hex(concat(bytesOf(threadId), Uint8Array.of(0), incoming.body));
	return host.sendVoice(device, { clientId, threadId, durationMs, receiptHashHex });
}

async function events(host, incoming) {
	const auth = queryValue(incoming.query, 'auth');
	if (auth === null) return NOT_FOUND;
	const check = await verified(host, incoming, decodeComponent(auth), signedPath(incoming.path, incoming.query));
	if (check.refusal) return check.refusal;
	if (!check.active) return AWAITING;
	await host.markCompleted();
	const threadId = queryValue(incoming.query, 'thread_id') || host.meta.currentThread;
	if (!host.threadExists(threadId)) return NOT_FOUND;
	const before = u64(queryValue(incoming.query, 'before'));
	if (before !== null) {
		const limit = Math.min(200, Math.max(1, u64(queryValue(incoming.query, 'limit')) ?? 40));
		return host.backfill(threadId, before, limit);
	}
	const since = u64(queryValue(incoming.query, 'since')) ?? u64(incoming.lastEventId);
	return host.openStream(threadId, since, check.device.id);
}

async function audio(host, incoming, rawId) {
	if (!incoming.authorization) return NOT_FOUND;
	const check = await verified(host, incoming, incoming.authorization, signedPath(incoming.path, incoming.query));
	if (check.refusal) return check.refusal;
	if (!check.active) return AWAITING;
	await host.markCompleted();
	const id = decodeComponent(rawId);
	if (!id || id.length > 256 || !/^[A-Za-z0-9_:-]+$/.test(id)) return NOT_FOUND;
	const thread = queryValue(incoming.query, 'thread_id');
	return host.audio(id, thread === null ? null : decodeComponent(thread));
}

// ---- the HTTP edge (`listen.rs`) -----------------------------------------------------------

/**
 * `listen.rs` render_with: every answer is `no-store`, `nosniff`, CORS `null`, and carries a
 * challenge. A flat refusal has no body; a forgotten phone gets `{"revoked":true}`.
 */
export async function render(host, outcome) {
	if (outcome.type === 'stream') {
		return new Response(outcome.body, { status: 200, headers: {
			'content-type': 'text/event-stream', 'cache-control': 'no-store', 'access-control-allow-origin': 'null', 'x-accel-buffering': 'no'
		} });
	}
	const headers = new Headers({ 'cache-control': 'no-store', 'x-content-type-options': 'nosniff', 'access-control-allow-origin': 'null' });
	headers.set('x-richos-challenge', await host.issueChallenge());
	let status = 404, body = null;
	switch (outcome.type) {
	case 'json':
		status = outcome.status; body = outcome.body;
		headers.set('content-type', 'application/json; charset=utf-8');
		break;
	case 'bytes':
		status = outcome.status; body = outcome.body;
		headers.set('content-type', outcome.contentType);
		break;
	case 'revoked':
		status = 403; body = '{"revoked":true}';
		headers.set('content-type', 'application/json; charset=utf-8');
		break;
	case 'rateLimited':
		status = 429; headers.set('retry-after', '60');
		break;
	case 'tooLarge':
		status = 413;
		break;
	case 'page':
		status = 200; body = hostPage(host.hostname);
		for (const [k, v] of Object.entries(await pageHeaders())) headers.set(k, v);
		break;
	default:
		status = 404;
	}
	return new Response(body, { status, headers });
}

/** Read at most `limit` bytes; `null` when the body is larger. */
export async function readBody(request, limit) {
	const declared = Number(request.headers.get('content-length') || 0);
	if (declared > limit) return null;
	if (!request.body) return new Uint8Array(0);
	const reader = request.body.getReader();
	const parts = [];
	let size = 0;
	try {
		for (;;) {
			const { value, done } = await reader.read();
			if (done) break;
			size += value.byteLength;
			if (size > limit) { await reader.cancel(); return null; }
			parts.push(value);
		}
	} finally {
		reader.releaseLock();
	}
	return concat(...parts);
}

/** One HTTPS request for a review host, from the Worker (or the Durable Object) to a Response. */
export async function handlePhoneRequest(host, request) {
	await host.load();
	const url = new URL(request.url);
	const method = request.method.toUpperCase();
	const path = url.pathname;
	const query = url.search.startsWith('?') ? url.search.slice(1) : url.search;
	const contentType = request.headers.get('content-type');
	const limit = bodyLimit(method, path, query, contentType);
	// Sage F3: before granting a body larger than any JSON request, run the no-crypto half of the
	// credential check. Only the paired, active phone presenting a live challenge may send 60 MB;
	// anyone else is answered without the body being read.
	if (limit > MAX_BODY_BYTES) {
		const parsed = parseAuthorization(request.headers.get('authorization'));
		if (parsed && host.revoked.includes(parsed.deviceId)) return render(host, { type: 'revoked' });
		if (!parsed || !(await host.largeBodyAllowed(parsed.deviceId, parsed.challenge))) return render(host, NOT_FOUND);
	}
	const body = await readBody(request, limit);
	if (body === null) return render(host, { type: 'tooLarge' });
	const incoming = {
		method, path, query, contentType, body,
		authorization: request.headers.get('authorization'),
		lastEventId: request.headers.get('last-event-id')
	};
	// `listen.rs` the hold: read BEFORE the request runs, so a press that lands between its answer
	// and the hold ends the hold at once rather than being missed for fourteen seconds.
	const wait = holdSeconds(request.headers.get('prefer'));
	const since = host.holdGeneration;
	let outcome = await dispatch(host, incoming);
	if (wait && holdable(incoming, outcome)) {
		const ended = await host.holdAnswer(since, wait);
		// Something changed (the press, a refusal, an expiry), so the request runs again and the
		// phone is sent THAT answer; a hold that ran its time or was superseded is still waiting.
		if (ended === 'released' || host.holdGeneration !== since) outcome = await dispatch(host, incoming);
	}
	return render(host, outcome);
}

/** `device.rs` PAIR_WAIT_MAX_SECONDS: the longest a phone's They match is held. */
export const PAIR_WAIT_MAX_SECONDS = 14;

/**
 * `listen.rs` hold_seconds: `Prefer: wait=N` (RFC 7240) as the seconds the answer may be held,
 * capped at PAIR_WAIT_MAX_SECONDS; null for no header, no `wait`, zero or not a number.
 */
export function holdSeconds(prefer) {
	if (prefer === null || prefer === undefined) return null;
	for (const preference of String(prefer).split(',')) {
		const token = preference.split(';')[0].trim();
		const at = token.indexOf('=');
		if (at === -1 || token.slice(0, at).trim().toLowerCase() !== 'wait') continue;
		const value = token.slice(at + 1).trim().replace(/^"+|"+$/g, '');
		// Rust's u64 parse: an optional '+', digits, and no more than a u64 holds.
		if (!/^\+?\d{1,19}$/.test(value) || BigInt(value) > 18446744073709551615n) return null;
		const seconds = Number(value);
		return seconds > 0 ? Math.min(seconds, PAIR_WAIT_MAX_SECONDS) : null;
	}
	return null;
}

/** `routes.rs` holdable: only the phone's own signed They match answered "still waiting". */
const STILL_WAITING = JSON.stringify({ ok: true, awaiting_mac_confirmation: true });
export function holdable(incoming, outcome) {
	return incoming.method === 'POST' && incoming.path === '/api/pair' && outcome.type === 'json' && outcome.status === 200 && outcome.body === STILL_WAITING;
}
