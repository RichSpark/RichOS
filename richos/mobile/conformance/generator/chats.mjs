// chats-and-jobs.json: what the Mac gives the phone for design rounds 172 (version B) and 174.
//
// THIS AREA IS MAC-DEFINED, like attachments. Every REQUEST is built with the real `api.js`
// canonicalization (`signedRequest`); every EXPECTED MAC OUTCOME is declared here and proven by
// `verifier/` against the production code: `phone/chats.rs` (a chat's state, its entry, one line of
// last words, what a `chats` frame carries), `phone/jobs.rs` (every state of a job, the first answer,
// an old card, the answer's fields) and the constants in `phone/routes.rs`. The routes themselves are
// proven by the Mac's own tests (`phone/routes.rs`, "Design rounds 172 (version B) and 174").
// The contract in words: docs/architecture/phone-chats-and-jobs.md.

import { signedRequest } from './harness.mjs';
import { mac } from './signing.mjs';

const withMac = (request) => ({ ...request, mac: mac(request) });
const SOURCE = 'The Mac additions for design rounds 172 (version B) and 174: phone/chats.rs, phone/jobs.rs, phone/previews.rs and the routes in phone/routes.rs.';
const JSON_TYPE = 'application/json';
const post = (label, body) => withMac(signedRequest({ method: 'POST', path: '/api/messages', body: JSON.stringify(body), contentType: JSON_TYPE, label: 'chats:' + label }));
const get = (label, path, query) => withMac(signedRequest({ method: 'GET', path, query, label: 'chats:' + label }));

export const NO_CHAT = 'Choose a chat first. Your message is still on your phone.';

// ---- the list ---------------------------------------------------------------------------------

const AT = 1_798_557_120_000; // 2026-12-29T15:12:00.000Z
const iso = (ms) => new Date(ms).toISOString();
const chat = (id, title, company_id, minutesAgo, facts = {}) => ({
	id, title, titled: true, company_id, last_at: AT - minutesAgo * 60_000,
	questions: 0, waiting: false, stopped: false, paused: false, working: false, back: false, unread: false,
	pinned: false, archived: false, later_until: null, ...facts
});

// The Mac's own word, in the order its sidebar decides it (ui/chat-list.js `status`).
function stateOf(c) {
	if (c.questions > 0 || c.waiting) return 'needs_you';
	if (c.stopped) return 'stopped';
	if (c.paused) return 'paused';
	if (c.working) return 'working';
	if (c.back) return 'back';
	if (c.unread) return 'new';
	return null;
}
const COMPANY_NAMES = { north: 'Northwind', lumen: 'Lumen & Oak', den: 'Den Studio' };
const entry = (c, last_words = null) => ({
	id: c.id, title: c.title, titled: c.titled, company_id: c.company_id, company: c.company_id ? COMPANY_NAMES[c.company_id] : null,
	last_at: iso(c.last_at), state: stateOf(c), questions: c.questions, pinned: c.pinned, archived: c.archived,
	later_until: c.later_until === null ? null : iso(c.later_until), last_words
});

const STATE_CASES = [
	['a quiet chat says nothing', {}],
	['something new since it was last read, here or on the Mac', { unread: true }],
	['put off for later and back now', { back: true }],
	['Rich or his team is working', { working: true }],
	['paused until usage is back', { paused: true, working: true }],
	['stopped, also while something still runs', { stopped: true, working: true, unread: true }],
	['one open question', { questions: 1, working: true }],
	['two open questions come before Stopped', { questions: 2, stopped: true }],
	['waiting for the person without a question card', { waiting: true, paused: true }],
	['pinned on the Mac', { pinned: true }],
	['archived: not in the list, found by search', { archived: true, unread: true }],
	['put off for later: not in the list until then', { later_until: AT + 3_600_000 }],
	['a chat from before companies', { company_id: null }],
	['a new chat the Mac has not named yet', { titled: false, title: 'New thread', working: true }]
].map(([name, facts]) => {
	const c = chat('thr_case', 'Lease renewal', 'lumen', 3, facts);
	return { name, facts: c, mac_outcome: { state: stateOf(c), entry: entry(c, 'The lease is signed.') } };
});

const LINE_CASES = [
	['one line', 'The lease is signed.', 'The lease is signed.'],
	['the first line that says something', '\n\n  Here is what I found.  \n\n- first\n- second', 'Here is what I found.'],
	['nothing', '', ''],
	['cut at 140 characters with an ellipsis', 'é'.repeat(200), 'é'.repeat(140) + '…'],
	['exactly 140 characters is whole', 'x'.repeat(140), 'x'.repeat(140)]
].map(([name, text, line]) => ({ name, text, mac_outcome: { line } }));

const companies = [{ id: 'north', name: 'Northwind' }, { id: 'lumen', name: 'Lumen & Oak' }, { id: 'den', name: 'Den Studio' }];
const lease = chat('thr_lease', 'Lease renewal', 'lumen', 2, { questions: 1 });
const catalog = chat('thr_catalog', 'Spring catalog reorder', 'north', 5, { pinned: true });
const invoice = chat('thr_invoice', 'Invoice for Dana', 'north', 40);
const LIST = { companies, chats: [entry(lease, 'Which unit is it, 4B or 4C?'), entry(catalog, 'I sent the order to Dana Whitlock.'), entry(invoice, 'Paid on the 12th.')] };

function frameCase(name, after, why) {
	const before = LIST;
	const old = new Map(before.chats.map((c) => [c.id, JSON.stringify(c)]));
	const ids = new Set(after.chats.map((c) => c.id));
	const changed = after.chats.filter((c) => old.get(c.id) !== JSON.stringify(c));
	const gone = [...old.keys()].filter((id) => !ids.has(id)).sort();
	const companiesChanged = JSON.stringify(before.companies) !== JSON.stringify(after.companies);
	const nothing = !changed.length && !gone.length && !companiesChanged;
	return { name, why, before, after, mac_outcome: { frame: nothing ? null : { chats: changed, gone, ...(companiesChanged ? { companies: after.companies } : {}) } } };
}
const working = { ...catalog, working: true, last_at: AT };
const answered = { ...lease, questions: 0, unread: true, last_at: AT + 60_000 };
const started = chat('thr_new1', 'New thread', 'den', -1, { titled: false, working: true });
const FRAME_CASES = [
	frameCase('nothing changed: no frame at all', LIST, 'The Mac sends a chats frame only when the list the phone holds is different now.'),
	frameCase('a chat starts working', { companies, chats: [entry(working, 'Reorder the spring catalog'), LIST.chats[0], LIST.chats[2]] }, 'Only that chat is in the frame. The phone replaces its entry by id and sorts the list itself.'),
	frameCase('a question is answered and the reply is new', { companies, chats: [entry(answered, 'It is 4C. I have written to the landlord.'), LIST.chats[1], LIST.chats[2]] }, 'Needs you goes, New comes: read on the Mac or on the phone, the next frame clears it.'),
	frameCase('a chat is started (on the phone or on the Mac)', { companies, chats: [entry(started, 'Draft the lease reply'), ...LIST.chats] }, 'titled false: the phone shows "New chat" until a frame brings the name the Mac wrote.'),
	frameCase('a chat is deleted on the Mac', { companies, chats: [LIST.chats[0], LIST.chats[2]] }, 'gone names it. The phone removes it and what it held of it.'),
	frameCase('a company is added and another renamed', { companies: [companies[0], { id: 'lumen', name: 'Lumen and Oak' }, companies[2], { id: 'acme', name: 'Acme' }], chats: LIST.chats.map((c) => (c.company_id === 'lumen' ? { ...c, company: 'Lumen and Oak' } : c)) }, 'companies is the whole list in the sidebar order whenever it changed; absent otherwise.')
];

// ---- the job ----------------------------------------------------------------------------------

const CLOCK = '2026-12-29T15:12:00.000Z';
const FIRST_CHOICES = [
	{ id: 'once', label: 'Allow once', covers: 'This job only' },
	{ id: 'time', label: 'Allow all for the next 2 hours', covers: 'Every job until 5:12 PM', length: 2, unit: 'hours', minutes: { min: 1, max: 99 }, hours: { min: 1, max: 24 } },
	{ id: 'always', label: 'Always allow', covers: 'Every job, until you end it in Settings' },
	{ id: 'cancel', label: 'Cancel' }
];
const FIRST_FOOT = 'I can read, type and save, including requested window pictures in Pictures/RichVision. For a time or always also covers other apps and sending email you told me to send. I’ll always ask before other messages, paying or irreversible changes. You handle sign-in. You can stop me from here.';
const firstCard = (id) => ({
	open: true, id, kind: 'first', title: 'Let Rich use your Mac for this job?',
	rows: [['Company', 'Northwind'], ['The job', 'Reorder the spring catalog from Brightwell Print'], ['Apps', 'Safari, Mail'], ['Goes to', 'Anthropic · pictures and text from these apps']],
	foot: FIRST_FOOT, choices: FIRST_CHOICES
});
const appCard = (id) => ({
	open: true, id, kind: 'app', title: 'Let Rich use this app too?',
	rows: [['Company', 'Northwind'], ['The job', 'Reorder the spring catalog from Brightwell Print'], ['Also allow', 'Numbers'], ['Goes to', 'Anthropic · pictures and text from these apps']],
	foot: 'I can read, type and save, including requested window pictures in Pictures/RichVision. I’ll ask before sending, paying or irreversible changes. You handle sign-in. You can stop me from here.',
	choices: [{ id: 'once', label: 'Allow once' }, { id: 'cancel', label: 'Cancel' }]
});
const secondCard = (id, title = 'Send this email?', button = 'Send', row = ['Email', 'Dana Whitlock <dana@brightwellprint.example>\nSpring catalog reorder']) => ({
	open: true, id, kind: 'second', title, rows: [['Company', 'Northwind'], ['App', 'Mail'], row], foot: 'Cancel skips this action.',
	// A JPEG of the Mac's window. Never on a frame: the phone asks for it (see `okay_picture`).
	preview: Buffer.from([0xff, 0xd8, 0xff, 0xe0, 0, 0x10]).toString('base64'),
	choices: [{ id: 'yes', label: button }, { id: 'cancel', label: 'Cancel' }]
});
const closed = (id, choice, by) => ({ open: false, id, choice, by });

// The same rules as phone/jobs.rs, written out once so the cases below need no typing by hand.
// verifier/ runs every sequence through the production desk and requires these exact values.
function run(steps) {
	let job = null;
	const ended = () => job && (job.state === 'done' || job.state === 'stopped');
	const out = [];
	for (const [what, arg] of steps) {
		const before = JSON.stringify(job);
		let opened = null;
		if (what === 'begin') job = { id: arg.id, thread_id: arg.thread_id, company: arg.company, state: 'starting', question: null, okay: null, answered: null };
		else if (what === 'card' && arg.open && job && !ended()) {
			job = { ...job, state: arg.kind === 'second' ? 'second_okay' : 'waiting', okay: { id: arg.id, kind: arg.kind, title: arg.title, rows: arg.rows, foot: arg.foot, choices: arg.choices, preview: arg.preview !== undefined } };
			opened = arg.again ? null : arg.id;
		} else if (what === 'card' && !arg.open && job && job.okay && job.okay.id === arg.id) {
			const ways = job.okay.choices.length === 4;
			const second = job.okay.kind === 'second';
			let answer = null;
			if (ways && arg.choice >= 1 && arg.choice <= 3) answer = job.okay.choices[arg.choice - 1].id;
			else if (arg.choice === 1) answer = job.okay.choices[0].id;
			else if ((ways && arg.choice === -1) || (!ways && arg.choice === 2)) answer = 'cancel';
			job = { ...job, okay: null };
			if (answer) {
				job.answered = { okay_id: arg.id, answer, by: arg.by, at: CLOCK };
				if (answer !== 'cancel' || second) job.state = second ? 'working' : 'starting';
			}
		} else if (what === 'working' && job && !ended()) job = { ...job, state: 'working', question: null };
		else if (what === 'paused' && job && !ended()) job = { ...job, state: arg ? 'question' : 'paused', question: arg };
		else if (what === 'ended' && job && !ended()) job = { ...job, state: arg ? 'done' : 'stopped', question: null, okay: null };
		const changed = JSON.stringify(job) !== before;
		if (changed && job) job = { ...job, changed_at: CLOCK };
		out.push({ event: what === 'begin' ? { begin: arg } : what === 'card' ? { card: arg } : what === 'paused' ? { paused: arg } : what === 'ended' ? { ended: arg } : { working: true },
			mac_outcome: { frame_sent: changed, notification_for_okay: changed ? opened : null, job: job === null ? null : JSON.parse(JSON.stringify(job)) } });
	}
	return out;
}
const BEGIN = ['begin', { id: 'f3a1c2d4e5b60718293a4b5c6d7e8f90', thread_id: 'thr_catalog', company: 'Northwind' }];
const JOB_SEQUENCES = [
	{ name: 'a whole job: the first okay on the phone, a pause, a question, the second okay on the Mac, done',
		steps: run([BEGIN, ['card', firstCard('0b6c1e52-8d0f-4c37-9a51-6f2f6f6b7a01')], ['card', closed('0b6c1e52-8d0f-4c37-9a51-6f2f6f6b7a01', 1, 'phone')], ['working'], ['working'], ['paused', null], ['working'],
			['paused', 'Which paper weight, 120 g or 150 g?'], ['working'], ['card', secondCard('0b6c1e52-8d0f-4c37-9a51-6f2f6f6b7a02')], ['card', closed('0b6c1e52-8d0f-4c37-9a51-6f2f6f6b7a02', 1, 'mac')], ['ended', true], ['working']]) },
	{ name: 'allowed for a time or always: no card, straight to work, stopped from the phone',
		steps: run([BEGIN, ['working'], ['ended', false]]) },
	{ name: 'each way to say yes: for the time shown, on the Mac',
		steps: run([BEGIN, ['card', firstCard('1c')], ['card', closed('1c', 2, 'mac')], ['working']]) },
	{ name: 'each way to say yes: always, on the phone',
		steps: run([BEGIN, ['card', firstCard('1d')], ['card', closed('1d', 3, 'phone')], ['working']]) },
	{ name: 'Cancel on the first okay ends the job',
		steps: run([BEGIN, ['card', firstCard('1e')], ['card', closed('1e', -1, 'phone')], ['ended', false]]) },
	{ name: 'Cancel on the second okay skips that action and the job goes on',
		steps: run([BEGIN, ['working'], ['card', secondCard('2a', 'Place this order?', 'Buy', ['Action', 'Brightwell Print\n500 catalogs, $1,240.00'])], ['card', closed('2a', 2, 'phone')], ['working'], ['ended', true]]) },
	{ name: 'another app after Allow once asks again, as on the Mac',
		steps: run([BEGIN, ['card', firstCard('3a')], ['card', closed('3a', 1, 'mac')], ['working'], ['card', appCard('3b')], ['card', closed('3b', 1, 'phone')], ['working']]) },
	{ name: 'what would be sent changed: the card closes unanswered and a new one opens',
		steps: run([BEGIN, ['working'], ['card', secondCard('4a')], ['card', closed('4a', 0, 'mac')], ['card', secondCard('4b', 'Send this email?', 'Send', ['Email', 'Dana Whitlock <dana@brightwellprint.example>\nSpring catalog reorder, 600 copies'])]]) },
	{ name: 'the time is changed on the Mac card: the old card closes unanswered and a new one stands, with no second notification',
		steps: run([BEGIN, ['card', firstCard('7a')], ['card', closed('7a', 0, 'mac')], ['card', { ...firstCard('7b'), again: true, choices: [FIRST_CHOICES[0], { ...FIRST_CHOICES[1], label: 'Allow all for the next 8 hours', covers: 'Every job until 11:12 PM', length: 8 }, FIRST_CHOICES[2], FIRST_CHOICES[3]] }]]) },
	{ name: 'stopped while an okay is open: the card closes with the job',
		steps: run([BEGIN, ['card', firstCard('5a')], ['card', closed('5a', 0, 'mac')], ['ended', false], ['card', closed('5a', 1, 'phone')]]) }
];

// The phone's press, through the production desk: who answered first and what an old card does.
// `card` is whether the Mac's card takes the press (`rv_answer`); when it does, it closes itself
// with `closes`.
const ANSWER_CASES = [
	{ name: 'the phone answers first: taken', before: [BEGIN, ['card', firstCard('6a')]], thread_id: 'thr_catalog', okay_id: '6a', card: true, closes: closed('6a', 1, 'phone'),
		mac_outcome: { status: 200, answered: { okay_id: '6a', answer: 'once', by: 'phone', at: CLOCK } } },
	{ name: 'the Mac answered first: the phone is told who and what, and its press reaches no card', before: [BEGIN, ['card', firstCard('6b')], ['card', closed('6b', 3, 'mac')]], thread_id: 'thr_catalog', okay_id: '6b', card: null,
		mac_outcome: { status: 409, refusal: 'answered', answered: { okay_id: '6b', answer: 'always', by: 'mac', at: CLOCK } } },
	{ name: 'an old card after what would be sent changed: approves nothing', before: [BEGIN, ['working'], ['card', secondCard('6c')], ['card', closed('6c', 0, 'mac')], ['card', secondCard('6d')]], thread_id: 'thr_catalog', okay_id: '6c', card: null,
		mac_outcome: { status: 409, refusal: 'gone', answered: null } },
	{ name: 'the open card, from another chat: approves nothing', before: [BEGIN, ['card', firstCard('6e')]], thread_id: 'thr_lease', okay_id: '6e', card: null,
		mac_outcome: { status: 409, refusal: 'gone', answered: null } },
	{ name: 'a card of a job that has ended', before: [BEGIN, ['card', firstCard('6f')], ['ended', false]], thread_id: 'thr_catalog', okay_id: '6f', card: null,
		mac_outcome: { status: 409, refusal: 'gone', answered: null } },
	{ name: 'the card closed in the instant of the press', before: [BEGIN, ['card', firstCard('6g')]], thread_id: 'thr_catalog', okay_id: '6g', card: false,
		mac_outcome: { status: 409, refusal: 'failed', answered: null } }
].map((c) => ({ ...c, before: c.before.map(([what, arg]) => (what === 'begin' ? { begin: arg } : what === 'card' ? { card: arg } : what === 'ended' ? { ended: arg } : { working: true })) }));

const FIELD_CASES = [
	['Allow once', { answer: 'once' }, { way: 'once', length: 0, hours: false }],
	['Allow all for the next 45 minutes', { answer: 'time', length: 45, unit: 'minutes' }, { way: 'time', length: 45, hours: false }],
	['Allow all for the next 24 hours (the most)', { answer: 'time', length: 24, unit: 'hours' }, { way: 'time', length: 24, hours: true }],
	['Always allow', { answer: 'always' }, { way: 'always', length: 0, hours: false }],
	['Send, Buy, Pay or Delete on the second okay', { answer: 'yes' }, { way: 'yes', length: 0, hours: false }],
	['Cancel', { answer: 'cancel' }, { way: 'cancel', length: 0, hours: false }],
	['100 minutes is over the Mac limit', { answer: 'time', length: 100, unit: 'minutes' }, null],
	['25 hours is over the Mac limit', { answer: 'time', length: 25, unit: 'hours' }, null],
	['no time at all', { answer: 'time', length: 0, unit: 'hours' }, null],
	['a unit the Mac does not have', { answer: 'time', length: 2, unit: 'days' }, null],
	['a length without its unit', { answer: 'time', length: 2 }, null],
	['a time without the length the phone showed', { answer: 'time' }, null],
	['a word that is no choice', { answer: 'forever' }, null],
	['no answer', {}, null]
].map(([name, fields, parsed]) => ({ name, fields, mac_outcome: parsed === null ? { accepted: false, status: 422 } : { accepted: true, parsed } }));

// ---- the file -----------------------------------------------------------------------------------

// Keep the original page positions. The live stream's IDs are not history cursors.
function openingPage() {
	const query = { thread_id: catalog.id, hello_limit: '100' };
	const latest = 3000;
	const messages = Array.from({ length: 100 }, (_, i) => {
		const cursor = latest - 99 + i;
		const complete = cursor < latest;
		return { id: `t${cursor}:text:0`, thread_id: catalog.id, cursor, role: 'rich', kind: 'text',
			text: complete ? `Item ${cursor} checked.` : 'I am checking', created_at: iso(AT - (latest - cursor) * 1000),
			client_id: null, has_audio: false, from_microphone: false, state: complete ? 'complete' : 'streaming', complete };
	});
	return {
		rule: 'Sign hello_limit=100 on every stream, including reconnects. A replay sends only the tail. A hello carries the newest 100 rows or fewer, with more true only if older rows exist. An older Mac omits more and sends all rows. Without hello_limit the Mac still sends all rows.',
		request: get('paged hello', '/api/events', query),
		resume: get('paged reconnect', '/api/events', { ...query, since: '412' }),
		note: 'As for recent, auth goes last on the wire. The frame shows the chat fields of a hello. Keep the saved words until it arrives. Continue the unfinished row live. Scroll back with before=2901.',
		frame: { event: 'hello', data: { thread_id: catalog.id, latest_cursor: latest, more: true, messages,
			capabilities: ['text', 'chats'], companies, chats: [entry(working, messages.at(-1).text), LIST.chats[0], LIST.chats[2]] } }
	};
}

export function chatsAndJobs() {
	const sent = '2026-12-29T15:12:00.000Z';
	return {
		source: SOURCE,
		contract: 'docs/architecture/phone-chats-and-jobs.md',
		capabilities: {
			chats: 'hello carries companies and chats; the chats frame; kind new_chat; company_id on a voice note and on an attachments commit; recent= on the stream. Offer New chat and the company strip only to a Mac that names it.',
			jobs: 'hello carries job; the job frame; kind okay and kind job_stop. Show the line and the okay card only to a Mac that names it.',
			'file-previews': 'a file row whose file has preview true has a small picture at its own request with preview=1.'
		},
		older_mac: 'A Mac that names none of these sends none of it. The list shows the threads it has, New chat is not offered and the sentence is "This Mac needs a newer RichOS app."',
		no_chat: {
			rule: 'A message goes to the chat the person chose and nowhere else. A text message that names no chat is refused 422, final for that message, and is never sent to the chat open on the Mac.',
			answer: { status: 422, body: { accepted: false, retry: false, reason: NO_CHAT } }
		},
		chat_entry: {
			fields: 'id, title, titled, company_id, company, last_at, state, questions, pinned, archived, later_until, last_words',
			states: ['needs_you', 'stopped', 'paused', 'working', 'back', 'new', null],
			words: { needs_you: 'Needs you', stopped: 'Stopped', paused: 'Paused', working: 'Working', back: 'Back', new: 'New' },
			list_rule: 'Newest last_at first. needs_you on top, then pinned, as in the sidebar. Leave out archived and later_until chats; search finds them. company_id null is "No company" and gets no new chats.'
		},
		state_cases: STATE_CASES,
		last_words_cases: LINE_CASES,
		hello: { rule: 'companies is the whole sidebar in its order, also companies without a chat. chats is every chat. Replace both from each hello, never merge.', companies: LIST.companies, chats: LIST.chats, job: null },
		chats_frame: { event: 'chats', rule: 'Replace each entry in chats by id, remove every id in gone, replace the companies when the key is there. The frame takes no cursor of its own.', cases: FRAME_CASES },
		hello_limit: openingPage(),
		recent: {
			rule: 'Add recent=<n> (at most 20) to the stream request to get, once behind a hello, the last 30 messages of the n newest chats other than the one the hello carries. A reconnection answered with its tail sends none. Leave it out when the phone already holds them.',
			request: get('stream with recent', '/api/events', { thread_id: 'thr_lease', recent: '20' }),
			note: 'The stream request above is signed as a header here for the verifier; on the wire the credential is the last query parameter, as for every stream (signing.json).',
			frame: { event: 'recent', data: { thread_id: 'thr_catalog', messages: [{ id: 't9:text:0', thread_id: 'thr_catalog', cursor: 12, role: 'rich', kind: 'text', text: 'I sent the order to Dana Whitlock.', created_at: '2026-12-29T15:07:00.000Z', client_id: null, has_audio: false, from_microphone: false, state: 'complete', complete: true }], more: true } },
			limits: { chats: 20, messages: 30 }
		},
		new_chat: {
			rule: 'Company, first message and the phone own message id in one request. The answer names the chat the Mac made. The same bytes again answer duplicate true with the same thread_id: one chat. An unknown company is refused and never replaced. What the Mac shows does not change.',
			requests: [
				{ name: 'start a chat with a text message', request: post('new chat', { client_id: '01JCHATS0000000000000000N1', kind: 'new_chat', company_id: 'lumen', text: 'Draft the lease reply', sent_at: sent }),
					mac_outcome: { status: 200, body: { message_id: 'intake_41', cursor: 1, thread_id: 'thr_new1', accepted_at: '2026-12-29T15:12:00.123Z', duplicate: false } } },
				{ name: 'a company this Mac does not have', request: post('new chat unknown company', { client_id: '01JCHATS0000000000000000N2', kind: 'new_chat', company_id: 'acme', text: 'Hello', sent_at: sent }),
					mac_outcome: { status: 422, body: { retry: false, reason: 'This company is not on your Mac. Your message is still on your phone.' } } },
				{ name: 'no company chosen', request: post('new chat no company', { client_id: '01JCHATS0000000000000000N3', kind: 'new_chat', text: 'Hello', sent_at: sent }),
					mac_outcome: { status: 422, body: { accepted: false, retry: false, reason: 'Choose a company first. Your message is still on your phone.' } } },
				{ name: 'start a chat with a voice note: company_id in place of thread_id', request: withMac(signedRequest({ method: 'POST', path: '/api/messages', query: { client_id: '01JCHATS0000000000000000N4', company_id: 'lumen', kind: 'voice', codec: 'wav16k', sample_rate: '16000', seconds: '2', sent_at: sent }, body: Buffer.from('RIFF conformance wav bytes'), contentType: 'audio/wav', label: 'chats:new chat voice' })),
					mac_outcome: { status: 200, note: 'answered like any voice note, with the new thread_id' } },
				{ name: 'start a chat with files: company_id in place of thread_id on the commit', request: post('new chat files', { client_id: '01JCHATS0000000000000000N5', company_id: 'lumen', kind: 'attachments', text: 'The signed lease', attachments: [{ id: 'f1', sha256: 'ab'.repeat(32) }], sent_at: sent }),
					mac_outcome: { status: 200, note: 'answered like any commit, with the new thread_id' } },
				{ name: 'a text message that names no chat', request: post('no chat', { client_id: '01JCHATS0000000000000000N6', kind: 'text', text: 'where does this go?', sent_at: sent }),
					mac_outcome: { status: 422, body: { accepted: false, retry: false, reason: NO_CHAT } } }
			]
		},
		read: 'Read on one, read on the other. Phone to Mac is today request: POST /api/pair {"seen_reply":{"thread":…,"id":…}} when a reply is on screen (signing.json). Mac to phone: the chat entry in the next chats frame no longer says new.',
		job: {
			rule: 'One job runs on a Mac at a time. hello carries it as job (null when there is none, the last one until the next begins) and every change arrives as a job frame {thread_id, job}. The line and the card belong to the chat of thread_id.',
			states: { starting: 'Starting on your Mac…', waiting: 'the okay card (or "Rich needs your okay" with Show when scrolled away)', working: 'Rich is working on your Mac', paused: 'Rich paused. Only the Mac offers Continue.', question: 'Rich needs your answer', second_okay: 'the second okay card', done: 'Done on your Mac', stopped: 'Stopped. Your Mac is yours again.' },
			okay: 'okay is the card that is open on the Mac, with the Mac own words: title, rows as [label, value] pairs, foot and choices. Draw the choices as given. For the time choice the phone may change length and unit inside the limits and writes its own label and "until" from them; it always sends the length and unit it showed. When the time is changed on the Mac the card closes unanswered and a new one opens with a new id. preview true: the picture of the Mac window is at the file request with file_id okay_<id> and preview=1.',
			answered: 'answered is the last answer, with who gave it (mac or phone). When it names the card the phone shows, close that card to its one row.',
			sequences: JOB_SEQUENCES
		},
		okay: {
			rule: 'The first answer counts, on the Mac or on the phone. Name the card by its id. 409 is final: the card was answered (answered says by whom), or it is not the card on the Mac any more and nothing was approved. No receipt is kept: sending the same press again is answered 409 with who answered.',
			requests: [
				{ name: 'Allow once', request: post('okay once', { client_id: '01JCHATS0000000000000000K1', thread_id: 'thr_catalog', kind: 'okay', okay_id: '0b6c1e52-8d0f-4c37-9a51-6f2f6f6b7a01', answer: 'once' }) },
				{ name: 'Allow all for the next 45 minutes', request: post('okay time', { client_id: '01JCHATS0000000000000000K2', thread_id: 'thr_catalog', kind: 'okay', okay_id: '0b6c1e52-8d0f-4c37-9a51-6f2f6f6b7a01', answer: 'time', length: 45, unit: 'minutes' }) },
				{ name: 'Always allow', request: post('okay always', { client_id: '01JCHATS0000000000000000K3', thread_id: 'thr_catalog', kind: 'okay', okay_id: '0b6c1e52-8d0f-4c37-9a51-6f2f6f6b7a01', answer: 'always' }) },
				{ name: 'Send on the second okay', request: post('okay yes', { client_id: '01JCHATS0000000000000000K4', thread_id: 'thr_catalog', kind: 'okay', okay_id: '0b6c1e52-8d0f-4c37-9a51-6f2f6f6b7a02', answer: 'yes' }) },
				{ name: 'Cancel', request: post('okay cancel', { client_id: '01JCHATS0000000000000000K5', thread_id: 'thr_catalog', kind: 'okay', okay_id: '0b6c1e52-8d0f-4c37-9a51-6f2f6f6b7a02', answer: 'cancel' }) }
			],
			answers: [
				{ status: 200, body: '{"message_id","thread_id","okay_id","answered":{"okay_id","answer","by":"phone","at"},"job"}', client_action: 'close the card to its row; the job frame follows' },
				{ status: 409, body: '{"retry":false,"reason","answered":{…}|null,"job"}', client_action: 'final. answered not null: close the card to "answered on your Mac". null: remove the card, nothing was approved' },
				{ status: 422, body: '{"retry":false,"reason":"Invalid answer fields"}', client_action: 'final: a field outside the choices or the limits' },
				{ status: 404, body: '', client_action: 'this Mac has no jobs capability' }
			],
			answer_cases: ANSWER_CASES,
			field_cases: FIELD_CASES,
			meaning: 'The same as on the Mac. once: this job only. time and always: every later job and every app it needs, for every company on this Mac, until the time is over or the person ends it in Settings on the Mac. The second okay (send, buy, pay, delete for good) and whatever always asks on the Mac ask here too.'
		},
		stop: {
			rule: 'Stop from the phone is the Mac own Stop for the job the phone shows: send its job_id. A press kept while away stops only that job; when it is over the answer says how it ended and no later job is stopped. Say "Stopped" only on stopped true or on a job frame with state stopped. Until then the line says "Stopping…". Without a connection keep the press and send it first.',
			request: post('job stop', { client_id: '01JCHATS0000000000000000S1', thread_id: 'thr_catalog', kind: 'job_stop', job_id: 'f3a1c2d4e5b60718293a4b5c6d7e8f90' }),
			answers: [
				{ status: 200, body: '{"message_id","thread_id","stopped":true,"job"}', client_action: 'the Mac has let go' },
				{ status: 200, body: '{"message_id","thread_id","stopped":false,"job"}', client_action: 'the stop is sent and the Mac has not let go within 5 seconds: keep "Stopping…" until the job frame' },
				{ status: 409, body: '{"retry":false,"reason","job"}', client_action: 'final: that job is over or is not the one on the Mac (job says what is there now)' }
			]
		},
		previews: {
			rule: 'A file row whose file has preview true is a picture: fetch its small JPEG (no side over 640 px) when the row arrives and keep it. The full file comes from the same request without preview, when the card is pressed.',
			small_picture: get('file preview', '/api/messages', { kind: 'file', file_id: 'rf_3f9a', thread_id: 'thr_catalog', preview: '1' }),
			okay_picture: get('okay picture', '/api/messages', { kind: 'file', file_id: 'okay_0b6c1e52-8d0f-4c37-9a51-6f2f6f6b7a02', thread_id: 'thr_catalog', preview: '1' }),
			longest_side: 640,
			offered_cases: [['Window.PNG', true], ['photo.jpeg', true], ['scan.heic', true], ['Report.pdf', false], ['notes', false], ['Contract.docx', false]].map(([name, offered]) => ({ name, mac_outcome: { offered } }))
		},
		notification: 'An okay that opens is told to the phone through the same queue and service call as a question from Rich, also when the app is closed. Its event reference is the okay id; opening it opens the chat of the job. No new kind of notification.'
	};
}
