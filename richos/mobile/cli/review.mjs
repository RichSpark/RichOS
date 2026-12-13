// THE REVIEW HOST'S DEPLOY AND ITS SOURCE STAMP (`richos/mobile/review-mock`, the Worker App Store and
// Play reviewers pair RichConnect with).
//
// Wrangler bundles the Worker, so the live module is not a byte copy of any file in this checkout
// and cannot be compared the way `connect` and `report` modules are. Instead the deploy bakes the
// SHA-256 of every source file the bundle is built from into the bundle itself (`--define
// REVIEW_SOURCE`), and `/healthz` reports it. `live check` (kind `review`) recomputes it from this
// checkout and requires it inside the live module and from the live `/healthz`: identity, never a
// timestamp.
//
// The deployed configuration is the private Wrangler file outside Git (README "Deploy"); the
// Worker's secrets stay in Cloudflare and are never read. The Cloudflare token is the operator's
// 0600 file, handed to Wrangler in its environment only.
//
//   RICHOS_REVIEW_TOKEN_FILE=<0600 file> node richos/mobile/cli/mobile.mjs review deploy <deployed wrangler.toml>
//   node richos/mobile/cli/mobile.mjs review source

import { createHash } from 'node:crypto';
import { existsSync, readFileSync } from 'node:fs';
import { dirname, join, relative, resolve } from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const RICHOS = resolve(dirname(fileURLToPath(import.meta.url)), '..', '..');
export const ENTRY = join(RICHOS, 'mobile', 'review-mock', 'src', 'worker.mjs');
const sha256 = (data) => createHash('sha256').update(data).digest('hex');

/** Every file the review Worker's bundle is built from: the entry and what it imports or requires, transitively. */
export function reviewSourceFiles(entry = ENTRY) {
	const seen = new Set(), queue = [entry];
	while (queue.length) {
		const file = queue.shift();
		if (seen.has(file)) continue;
		if (!existsSync(file)) throw Error(`The review Worker imports ${relative(RICHOS, file)}, which is not in this checkout`);
		seen.add(file);
		// Comment lines name files that are not imported (`app/ui/qr.js` mentions a removed `require`).
		const code = readFileSync(file, 'utf8').split('\n').filter((line) => !/^\s*(\/\/|\*|\/\*)/.test(line)).join('\n');
		for (const match of code.matchAll(/(?:\bfrom\s*|\bimport\s*\(\s*|\brequire\s*\(\s*)['"](\.{1,2}\/[^'"]+)['"]/g)) queue.push(resolve(dirname(file), match[1]));
	}
	return [...seen].map((file) => relative(RICHOS, file)).sort();
}

/** The stamp: SHA-256 over each source file's path (under `richos/`) and SHA-256, in path order. */
export function reviewSource(entry = ENTRY) {
	const files = reviewSourceFiles(entry).map((path) => ({ path, sha256: sha256(readFileSync(join(RICHOS, path))) }));
	return { digest: sha256(files.map((f) => `${f.path}\0${f.sha256}\n`).join('')), files };
}

/**
 * What the deployed Wrangler file says, read from the subset of TOML it uses: the Worker's name,
 * the account, every custom-domain route, the access name and the bindings that are not secrets,
 * as `live.mjs` describes them.
 */
export function reviewDeployment(path) {
	const toml = readFileSync(path, 'utf8').split('\n').map((line) => line.replace(/\s+#.*$/, '')).filter((line) => !/^\s*#/.test(line)).join('\n');
	const sections = toml.split(/^(?=\[)/m);
	const top = sections[0];
	const string = (text, key) => (text.match(new RegExp(`^${key}\\s*=\\s*(?:"([^"]*)"|'([^']*)')`, 'm')) || []).slice(1).find((v) => v !== undefined);
	const vars = {};
	for (const section of sections.filter((s) => /^\[vars\]/.test(s))) {
		for (const m of section.matchAll(/^([A-Z][A-Z0-9_]*)\s*=\s*(?:"([^"]*)"|'([^']*)')/gm)) vars[m[1]] = m[2] ?? m[3];
	}
	const bindings = Object.entries(vars).map(([name, text]) => `${name}=${text}`);
	for (const section of sections.filter((s) => /^\[\[durable_objects\.bindings\]\]/.test(s))) bindings.push(`${string(section, 'name')}:durable_object_namespace`);
	for (const section of sections.filter((s) => /^\[\[ratelimits\]\]/.test(s))) {
		const simple = section.match(/^simple\s*=\s*\{\s*limit\s*=\s*(\d+)\s*,\s*period\s*=\s*(\d+)\s*\}/m);
		bindings.push(`${string(section, 'name')}:ratelimit:${JSON.stringify({ limit: Number(simple?.[1]), period: Number(simple?.[2]) })}`);
	}
	const worker = string(top, 'name'), accountId = string(top, 'account_id');
	const hostnames = [...top.matchAll(/\{\s*pattern\s*=\s*"([^"]+)"\s*,\s*custom_domain\s*=\s*true\s*\}/g)].map((m) => m[1]).sort();
	if (!worker || !/^[a-f0-9]{32}$/.test(accountId || '') || !hostnames.length || !vars.ACCESS_HOSTNAME || !hostnames.includes(vars.ACCESS_HOSTNAME)) {
		throw Error(`${path} needs name, account_id, the custom-domain routes and ACCESS_HOSTNAME among them`);
	}
	return { worker, accountId, hostnames, access: vars.ACCESS_HOSTNAME, bindings: bindings.sort() };
}

/**
 * Deploy this checkout's review Worker with the deployed configuration, the source stamp baked in,
 * then read it back exactly as `live check` does. Wrangler keeps the Worker's secrets.
 */
export async function deploy(config, { tokenFile, wrangler = 'wrangler', run = spawnSync, check } = {}) {
	const deployment = reviewDeployment(config);
	const { readToken } = await import('./report.mjs');
	const token = readToken(tokenFile);
	const { digest } = reviewSource();
	const args = ['deploy', ENTRY, '--config', config, '--define', `REVIEW_SOURCE:"${digest}"`];
	const result = run(wrangler, args, {
		encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'],
		env: { ...process.env, CLOUDFLARE_API_TOKEN: token, CLOUDFLARE_ACCOUNT_ID: deployment.accountId, WRANGLER_SEND_METRICS: 'false' }
	});
	const said = `${result.stdout || ''}${result.stderr || ''}`;
	if (result.status !== 0) throw Error(`wrangler deploy failed (exit ${result.status}): ${said.split('\n').filter((l) => /error|✘/i.test(l)).slice(0, 5).join(' ').slice(0, 600) || 'no error line'}`);
	const version = (said.match(/Current Version ID:\s*([0-9a-f-]{36})/) || [])[1] || null;
	// The readback: the same comparison `live check` makes, with a few tries while the new version
	// reaches every edge location.
	const { checkReview } = await import('./live.mjs');
	let readback = null;
	for (let i = 0; i < 10; i++) {
		if (i) await new Promise((r) => setTimeout(r, 3000));
		readback = await (check || checkReview)({ worker: deployment.worker, kind: 'review', config }, { accountId: deployment.accountId, token });
		if (!readback.length) break;
	}
	if (readback.length) throw Error(`Deployed version ${version}, but the readback differs: ${readback.join('; ')}`);
	return { worker: deployment.worker, version, source: digest, hostnames: deployment.hostnames, bindings: deployment.bindings, matches: true };
}

export async function command(action, arg) {
	if (action === 'source') return reviewSource();
	if (action === 'deploy') {
		if (!arg || !process.env.RICHOS_REVIEW_TOKEN_FILE) throw Error('Expected: RICHOS_REVIEW_TOKEN_FILE=<0600 Cloudflare token file> review deploy <deployed wrangler.toml>');
		return deploy(arg, { tokenFile: process.env.RICHOS_REVIEW_TOKEN_FILE });
	}
	throw Error('Expected: review source | review deploy <deployed wrangler.toml>');
}
