// WHAT A REVIEWER SEES: fictional conversations and simulated replies, labeled as a demo.
//
// Nothing here is real. The people, companies and numbers are invented for the review. Every
// reply the review host writes starts with "Demo reply" and says what a real Mac would do
// instead, so no reviewer can mistake a canned answer for Rich. There is no AI behind it.

export const DEMO_PREFIX = 'Demo reply';

/** The conversations every review host starts with, and returns to on an explicit reset. */
export const THREADS = [
	{ id: 'thr_review_welcome', title: 'Welcome to the review demo' },
	{ id: 'thr_board_prep', title: 'Board meeting prep' },
	{ id: 'thr_hiring', title: 'Hiring a head of sales' }
];

const HOUR = 3_600_000;

const WELCOME = 'Welcome to the RichConnect review demo.\n\nThis review host stands in for a Mac running RichOS. It uses fictional conversations and writes simulated replies; there is no AI behind it. Files you attach are checked and then discarded, and the conversation is kept only on this review host.\n\nTry it: send a text message, hold the microphone to send a voice message, or attach a photo or a file. A demo reply arrives within a few seconds.';
const WITH_PUSH = ' Turn on notifications and close the app to receive the reply as a notification.';
const WITHOUT_PUSH = ' Notifications are not switched on for this review host.';

const OUTLINE_LINES = [
	'Board meeting outline (review demo)',
	'',
	'1. Third-quarter revenue: up 12% over the second quarter, led by renewals.',
	'2. Hiring: two of three open roles filled.',
	'3. Ask: approve the budget for the new support team.',
	'',
	'All names and numbers in this demo are invented.'
];

/**
 * A one-page PDF of `lines` in Helvetica, built here so the file Rich "attached" is a real PDF the
 * phone opens. Plain ASCII only; the cross-reference offsets are counted, not guessed.
 */
export function pdfOf(lines) {
	const escaped = (line) => line.replace(/[\\()]/g, (c) => '\\' + c);
	const text = ['BT', '/F1 14 Tf', '72 740 Td', '18 TL', ...lines.map((l) => `(${escaped(l)}) '`), 'ET'].join('\n');
	const objects = [
		'<< /Type /Catalog /Pages 2 0 R >>',
		'<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
		'<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 4 0 R >> >> /Contents 5 0 R >>',
		'<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>',
		`<< /Length ${text.length} >>\nstream\n${text}\nendstream`
	];
	let out = '%PDF-1.4\n';
	const offsets = [];
	objects.forEach((body, i) => { offsets.push(out.length); out += `${i + 1} 0 obj\n${body}\nendobj\n`; });
	const xref = out.length;
	out += `xref\n0 ${objects.length + 1}\n0000000000 65535 f \n${offsets.map((o) => `${String(o).padStart(10, '0')} 00000 n \n`).join('')}`;
	out += `trailer\n<< /Size ${objects.length + 1} /Root 1 0 R >>\nstartxref\n${xref}\n%%EOF\n`;
	return new TextEncoder().encode(out);
}

/**
 * The files Rich "attached" in the sample conversations (`rich_files.rs`): the phone is handed an
 * id, never a path, and asks for the bytes with a signed `GET /api/messages?kind=file`.
 */
export const RICH_FILES = [
	{ id: 'rf_5a3e0c1d7b2f4a96', thread_id: 'thr_board_prep', name: 'Board-meeting-outline.pdf', media_type: 'application/pdf', bytes: pdfOf(OUTLINE_LINES) }
];

/** `rich_files.rs` size_label: decimal units, as Finder shows them. */
const sizeLabel = (n) => (n < 1000 ? `${n} bytes` : n < 1e6 ? `${Math.round(n / 1e3)} KB` : `${(n / 1e6).toFixed(1)} MB`);

/** `rich_files.rs` file_value, for a file that is here. */
function fileValue({ id, name, bytes }) {
	return { id, name, ext: 'PDF', type: 'PDF', meta: `PDF · ${sizeLabel(bytes.length)}`, bytes: bytes.length, exists: true, refused: false };
}

/**
 * The sample rows, oldest first, as `[thread, role, text, hoursAgo]`. The CEO rows are what a
 * person would have typed; the Rich rows are clearly sample content. A `file` row is the file Rich
 * attached in that turn, under his reply (`rows.rs`), and its text is the file's name.
 */
const SAMPLE = [
	['thr_board_prep', 'ceo', 'Can you pull together talking points for Thursday\'s board meeting?', 50],
	['thr_board_prep', 'rich', 'Sample conversation (review demo). Here is a draft outline for Thursday:\n\n1. Third-quarter revenue: up 12% over the second quarter, led by renewals.\n2. Hiring: two of three open roles filled.\n3. Ask: approve the budget for the new support team.\n\nThe outline is attached as a PDF. All names and numbers in this demo are invented.', 49.9],
	['thr_board_prep', 'file', RICH_FILES[0].id, 49.9],
	['thr_board_prep', 'ceo', 'Move the hiring update to the end.', 30],
	['thr_board_prep', 'rich', 'Sample conversation (review demo). Done. The hiring update is now the last item, after the budget request.', 29.9],
	['thr_hiring', 'ceo', 'Where are we on the head of sales search?', 26],
	['thr_hiring', 'rich', 'Sample conversation (review demo). Three candidates are in the final round. Interviews are booked for Monday and Tuesday. The candidates in this demo are fictional.', 25.9],
	['thr_review_welcome', 'rich', WELCOME, 1]
];

/** The sample rows with ids, threads and timestamps relative to `now`. Cursors are assigned by the caller. */
export function sampleRows(now, { push = false } = {}) {
	return SAMPLE.map(([thread, role, text, hoursAgo], i) => {
		const file = role === 'file' ? RICH_FILES.find((f) => f.id === text) : null;
		return {
			id: file ? file.id : role === 'ceo' ? `sample_${i + 1}:user` : `sample_${i + 1}:text:0`,
			thread_id: thread,
			role: file ? 'rich' : role,
			kind: file ? 'file' : 'text',
			text: file ? file.name : text === WELCOME ? text + (push ? WITH_PUSH : WITHOUT_PUSH) : text,
			...(file ? { file: fileValue(file) } : {}),
			created_at: new Date(now - Math.round(hoursAgo * HOUR)).toISOString(),
			client_id: null,
			has_audio: false,
			from_microphone: false,
			state: role === 'ceo' ? 'sent' : 'complete',
			complete: true
		};
	});
}

const quote = (text) => {
	const flat = String(text).split(/\s+/).filter(Boolean).join(' ');
	const chars = Array.from(flat);
	return chars.length > 80 ? chars.slice(0, 79).join('') + '…' : flat;
};

const seconds = (ms) => (ms / 1000).toFixed(1);

/**
 * The simulated reply to one accepted message. `what` is the message as the review host
 * recorded it: `{ kind: 'text', text }`, `{ kind: 'voice', durationMs }` or
 * `{ kind: 'attachments', text, files: [{ name, media_type, size }] }`.
 */
export function replyFor(what) {
	const tail = 'On a real Mac, Rich would answer this himself. Tap play to hear the spoken version; in this demo it is a short chime instead of a voice.';
	if (what.kind === 'voice') {
		return `${DEMO_PREFIX}: your ${seconds(what.durationMs)}-second voice message arrived. The review demo measures the recording but does not transcribe speech. ${tail}`;
	}
	if (what.kind === 'attachments') {
		const names = what.files.map((f) => `${f.name} (${f.size} bytes)`).join(', ');
		const count = what.files.length === 1 ? '1 file' : `${what.files.length} files`;
		return `${DEMO_PREFIX}: ${count} arrived: ${names}. The review demo checked ${what.files.length === 1 ? 'it' : 'them'} the way a Mac would, then discarded ${what.files.length === 1 ? 'it' : 'them'}.${what.text ? ` Your note said: “${quote(what.text)}”.` : ''} ${tail}`;
	}
	return `${DEMO_PREFIX}: your message arrived: “${quote(what.text)}”. ${tail}`;
}

/** Split a reply into the pieces the stream sends as `delta`s, about four words each. */
export function chunks(text) {
	const words = text.split(/(\s+)/);
	const out = [];
	for (let i = 0; i < words.length; i += 8) out.push(words.slice(i, i + 8).join(''));
	return out.filter((s) => s.length);
}

/** The reviewer-visible sentence for a voice note the review host received. */
export function voiceRowText(durationMs) {
	return `Voice message (${seconds(durationMs)} seconds). The review demo does not transcribe speech.`;
}
