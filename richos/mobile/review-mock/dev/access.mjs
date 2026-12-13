#!/usr/bin/env node
// The review access page, operated the way a reviewer does, from a script: what a real-phone walk
// needs on the "Mac" side while `rios device run` or `randroid device` drives the phone. It submits
// the page's own forms over HTTPS, so it uses exactly what a reviewer's browser uses.
//
//   node dev/access.mjs <username> status            the page's state: unpaired, link, waiting (with
//                                                    the six words), finishing (pressed here, the
//                                                    phone has not used the pairing yet), paired
//   node dev/access.mjs <username> link --out FILE   a fresh pairing link, written to FILE (it pairs
//                                                    one phone for 5 minutes); refused while a phone
//                                                    is paired, as the page refuses
//   node dev/access.mjs <username> confirm --after-waiting SECONDS [--timeout SECONDS]
//                                                    wait until a phone reached the host, wait SECONDS
//                                                    more (the reviewer reading the words and pressing
//                                                    in the app first), then press They match; prints
//                                                    the words and the press time
//   node dev/access.mjs <username> reset             Reset this review host (removes the phone,
//                                                    restores the sample conversations)
//
// The credentials come from the review service's private file (README "Deploy", `review-secrets.mjs`;
// RICHOS_REVIEW_CREDENTIALS overrides the path) and are never printed. Output is one JSON object.

import { readFileSync, writeFileSync } from 'node:fs';
import { stateDir } from '../../cli/machine-settings.mjs';

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

export function credentials(username, path = process.env.RICHOS_REVIEW_CREDENTIALS || stateDir('review-mock/secrets/review-credentials.json')) {
	const data = JSON.parse(readFileSync(path, 'utf8'));
	const entry = (data.credentials || []).find((c) => c.username === username);
	if (!data.access_page || !entry?.password) throw Error(`${path} has no access page or credentials for ${username}`);
	const access = new URL(String(data.access_page).startsWith('https://') ? data.access_page : `https://${data.access_page}/`).origin;
	return { access, username, password: entry.password, host: entry.hostname };
}

/** The page's state, read from its HTML (`portal.mjs` hostView). */
export function stateOf(html) {
	if (/<h2>Paired<\/h2>/.test(html)) return { state: 'paired' };
	if (/<h2>Finishing pairing<\/h2>/.test(html)) return { state: 'finishing' };
	const words = html.match(/<p class="words">([^<]*)<\/p>/);
	if (words) return { state: 'waiting', words: words[1].split(' ') };
	const link = html.match(/id="pairing-link" value="([^"]+)"/);
	if (link) return { state: 'link', link: link[1].replace(/&amp;/g, '&') };
	if (/action="\/link"/.test(html)) return { state: 'unpaired' };
	throw Error('the access page answered with a page this tool does not know');
}

export async function session({ access, username, password }, fetchImpl = fetch) {
	const headers = { 'user-agent': 'Mozilla/5.0 (RichConnect review check)', origin: access, referer: `${access}/` };
	const form = (body) => ({ method: 'POST', redirect: 'manual', headers: { ...headers, 'content-type': 'application/x-www-form-urlencoded' }, body: new URLSearchParams(body).toString() });
	const login = await fetchImpl(`${access}/login`, form({ username, password }));
	await login.arrayBuffer();
	const cookie = (login.headers.get('set-cookie') || '').split(';')[0];
	if (login.status !== 303 || !cookie) throw Error(`sign-in as ${username} was refused (HTTP ${login.status})`);
	const withCookie = (init) => ({ ...init, headers: { ...init.headers, cookie } });
	const page = async () => {
		const response = await fetchImpl(`${access}/`, withCookie({ headers }));
		if (response.status !== 200) throw Error(`the access page answered HTTP ${response.status}`);
		return stateOf(await response.text());
	};
	const post = async (path, body = {}) => {
		const response = await fetchImpl(`${access}${path}`, withCookie(form(body)));
		await response.arrayBuffer();
		if (response.status !== 303) throw Error(`${path} answered HTTP ${response.status}`);
		return page();
	};
	return { page, post };
}

async function main([username, action, ...rest]) {
	const option = (name, fallback = null) => { const at = rest.indexOf(name); return at === -1 ? fallback : rest[at + 1]; };
	const creds = credentials(username);
	const s = await session(creds);
	if (action === 'status') return { host: creds.host, ...(await s.page()) };
	if (action === 'reset') return { host: creds.host, ...(await s.post('/reset', { confirm: 'yes' })) };
	if (action === 'link') {
		const out = option('--out');
		if (!out) throw Error('link needs --out FILE');
		const now = await s.page();
		if (['paired', 'finishing', 'waiting'].includes(now.state)) throw Error(`a phone is ${now.state === 'waiting' ? 'waiting at' : 'paired with'} ${creds.host}; reset it first`);
		const after = await s.post('/link');
		if (after.state !== 'link') throw Error(`no link after Get a pairing link (page state ${after.state})`);
		writeFileSync(out, after.link);
		return { host: creds.host, state: 'link', out, at: new Date().toISOString() };
	}
	if (action === 'confirm') {
		const after = Number(option('--after-waiting', '0')), timeout = Number(option('--timeout', '300'));
		const began = Date.now();
		let now = await s.page();
		while (now.state !== 'waiting') {
			if (now.state === 'paired' || now.state === 'finishing') throw Error('the phone is already paired');
			if (Date.now() - began > timeout * 1000) throw Error(`no phone reached ${creds.host} in ${timeout} s`);
			await sleep(1000);
			now = await s.page();
		}
		const arrived = new Date().toISOString();
		await sleep(after * 1000);
		const pressedAt = new Date().toISOString();
		const result = await s.post('/confirm', { match: 'yes' });
		return { host: creds.host, words: now.words, arrived, pressedAt, state: result.state };
	}
	throw Error('Expected: <username> status | link --out FILE | confirm --after-waiting S | reset');
}

if (import.meta.url === `file://${process.argv[1]}`) {
	main(process.argv.slice(2)).then((r) => console.log(JSON.stringify(r)), (e) => { console.log(JSON.stringify({ ok: false, error: e.message })); process.exit(1); });
}
