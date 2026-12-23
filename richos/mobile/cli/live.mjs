// THE LIVE CHECK: is every service RichOS runs on the internet serving what this checkout says it
// serves? Read-only: GET requests to Cloudflare's API with the operator's token, nothing deployed,
// changed or deleted. It is the readback half of `connect deploy` and `report deploy`, run alone.
//
// The private profile (the operator's, never in this repository) names the Cloudflare account, the
// token file and every service:
//   { "accountId": "<32 hex>", "tokenFile": "<0600 file>", "services": [
//     { "worker": "richos-connect", "kind": "connect", "profile": "<connect deployment profile>" },
//     { "worker": "richos-report", "kind": "report", "profile": "<relay profile>" },
//     { "worker": "richos-update-policy", "kind": "policy", "profile": "<update-notice profile>" },
//     { "worker": "<name>", "kind": "pages", "source": "<directory>", "files": ["index.html", ...] },
//     { "worker": "<name>", "kind": "commit", "url": "<HTTPS endpoint>", "header": "<header>", "commitFile": "<approved commit file>" },
//     { "worker": "richconnect-review", "kind": "review", "config": "<deployed wrangler.toml>" },
//     { "worker": "<name>" | "name": "<host>", "kind": "listed", "why": "<the open decision>" } ] }
// `connect`, `report` and `policy` require their public name attached and healthy, and compare each module's SHA-256 with this checkout's file, every binding that
// is not a secret with the artifact the deploy command uploads, and the schedule. `pages` compares
// each named file with the live module of that name (wrangler prefixes a content hash). `review`
// (the App Store and Play review host, which Wrangler bundles) requires this checkout's source
// stamp (`review.mjs` reviewSource) inside the live module and from the access name's `/healthz`,
// every binding that is not a secret as the deployed configuration names it, and every one of its
// names attached. For releases built elsewhere, `commit` compares the configured HTTPS response
// header with a full SHA in a private file. `listed`
// services are shown with their reason and never compared: an open decision, not a difference.
// A Worker in the account that the profile does not name is a difference: a live service nothing
// describes, such as a test copy left running.
//
// Exits 0 whenever it could read everything; `matches` says whether every service matched, and
// `differs` says how each one did not. Exits nonzero only when it could not read.
import { createHash } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { managedArtifact } from './connect.mjs';
import { cloudflare, readToken, reportArtifact } from './report.mjs';
import { workerArtifact } from '../service/policy-hosted.mjs';
import { reviewDeployment, reviewSource } from './review.mjs';

const sha256 = text => createHash('sha256').update(text).digest('hex');
// A binding as the deploy commands compare it; a secret is never compared (its value is unreadable).
const describe = b => b.type === 'plain_text' ? `${b.name}=${b.text}` : b.type === 'ratelimit' ? `${b.name}:ratelimit:${JSON.stringify(b.simple)}`
  : b.type === 'd1' ? `${b.name}:d1:${b.id ?? b.database_id}` : b.type === 'r2_bucket' ? `${b.name}:r2_bucket:${b.bucket_name}` : `${b.name}:${b.type}`;

/**
 * The review host against this checkout: how it differs, or an empty list. Read-only, like `check`.
 * Also the readback of `review deploy`.
 */
export async function checkReview(service, { accountId, token, fetch: fetchImpl = fetch }) {
  const why = [];
  const expected = reviewDeployment(service.config), { digest } = reviewSource();
  const api = cloudflare(accountId, token, fetchImpl);
  const response = await fetchImpl(`https://api.cloudflare.com/client/v4/accounts/${accountId}/workers/scripts/${service.worker}/content/v2`,
    { redirect: 'error', headers: { Authorization: `Bearer ${token}` } });
  if (!response.ok) throw Error(`Cloudflare module readback of ${service.worker} failed (HTTP ${response.status})`);
  let stamped = false;
  for (const [, part] of (await response.formData()).entries()) if ((typeof part === 'string' ? part : await part.text()).includes(`"${digest}"`)) stamped = true;
  if (!stamped) why.push(`the live bundle is not built from this checkout (source ${digest.slice(0, 16)} is not in it)`);
  const settings = await api('GET', `/workers/scripts/${service.worker}/settings`);
  const have = (settings.bindings || []).filter(b => b.type !== 'secret_text').map(describe).sort();
  for (const b of expected.bindings.filter(b => !have.includes(b))) why.push(`binding ${b} is missing`);
  for (const b of have.filter(b => !expected.bindings.includes(b))) why.push(`binding ${b} is deployed and is not in ${service.config}`);
  const hostnames = ((await api('GET', `/workers/domains?service=${service.worker}`)) || []).map(d => d.hostname).sort();
  for (const h of expected.hostnames.filter(h => !hostnames.includes(h))) why.push(`public name ${h} is not attached (attached: ${hostnames.join(', ') || 'none'})`);
  const health = await (await fetchImpl(`https://${expected.access}/healthz`, { redirect: 'error' }).catch(() => null))?.json().catch(() => null) ?? null;
  if (health?.ready !== true) why.push(`https://${expected.access}/healthz does not answer healthy`);
  else if (health.source !== digest) why.push(`https://${expected.access}/healthz reports source ${String(health.source).slice(0, 16)}, this checkout's is ${digest.slice(0, 16)}`);
  return why;
}

export async function check(profile, { token, fetch: fetchImpl = fetch } = {}) {
  if (!/^[a-f0-9]{32}$/.test(profile?.accountId || '') || !Array.isArray(profile.services)) throw Error('The live-services profile needs accountId and services');
  const api = cloudflare(profile.accountId, token, fetchImpl);
  const content = async worker => {
    const response = await fetchImpl(`https://api.cloudflare.com/client/v4/accounts/${profile.accountId}/workers/scripts/${worker}/content/v2`,
      { redirect: 'error', headers: { Authorization: `Bearer ${token}` } });
    if (!response.ok) throw Error(`Cloudflare module readback of ${worker} failed (HTTP ${response.status})`);
    const live = new Map();
    for (const [name, part] of (await response.formData()).entries()) live.set(name, sha256(typeof part === 'string' ? part : await part.text()));
    return live;
  };
  const deployed = new Set(((await api('GET', '/workers/scripts')) || []).map(s => s.id));
  const result = { matches: true, checked: [], differs: [], listed: [] };
  const named = new Set();
  for (const service of profile.services) {
    const name = service.worker || service.name;
    named.add(name);
    if (service.kind === 'listed') { result.listed.push({ name, deployed: deployed.has(name), why: service.why || 'no reason given' }); continue; }
    const why = [];
    if (!deployed.has(name)) why.push('not deployed');
    else if (['connect', 'report', 'policy'].includes(service.kind)) {
      const artifact = { connect: managedArtifact, report: reportArtifact, policy: workerArtifact }[service.kind](JSON.parse(readFileSync(service.profile, 'utf8')));
      const live = await content(name);
      for (const module of artifact.modules) {
        if (!live.has(module.name)) why.push(`${module.name} is not deployed`);
        else if (live.get(module.name) !== module.sha256) why.push(`${module.name} is ${live.get(module.name).slice(0, 16)}, this checkout's is ${module.sha256.slice(0, 16)}`);
      }
      for (const extra of [...live.keys()].filter(n => !artifact.modules.some(m => m.name === n))) why.push(`${extra} is deployed and is not in this checkout`);
      const settings = await api('GET', `/workers/scripts/${name}/settings`);
      const have = (settings.bindings || []).filter(b => b.type !== 'secret_text').map(describe).sort();
      const want = artifact.metadata.bindings.map(describe).sort();
      for (const b of want.filter(b => !have.includes(b))) why.push(`binding ${b} is missing`);
      for (const b of have.filter(b => !want.includes(b))) why.push(`binding ${b} is deployed and is not in this checkout`);
      // The public name: the Custom Domain is attached and answers healthy from outside, as the deploy
      // commands require (review rv-20261212T180246Z-153bc168-26f9: matching files behind a detached
      // name would otherwise pass).
      const hostnames = ((await api('GET', `/workers/domains?service=${name}`)) || []).map(d => d.hostname).sort();
      const wanted = service.kind === 'connect' ? hostnames : [artifact.hostname];
      if (!hostnames.length || wanted.some(h => !hostnames.includes(h))) why.push(`public name ${wanted.join(', ') || '(any)'} is not attached (attached: ${hostnames.join(', ') || 'none'})`);
      for (const hostname of wanted.filter(h => hostnames.includes(h))) {
        const path = service.kind === 'report' ? '/v1/health' : '/healthz';
        const health = await (await fetchImpl(`https://${hostname}${path}`, { redirect: 'error' }).catch(() => null))?.json().catch(() => null) ?? null;
        if (!(service.kind === 'report' ? health?.ok === true : health?.ready === true)) why.push(`https://${hostname}${path} does not answer healthy`);
      }
      const crons = ((await api('GET', `/workers/scripts/${name}/schedules`))?.schedules || []).map(s => s.cron).sort();
      const planned = (artifact.schedules || []).map(s => s.cron).sort();
      if (JSON.stringify(crons) !== JSON.stringify(planned)) why.push(`schedule is ${crons.join(', ') || 'none'}, this checkout's is ${planned.join(', ')}`);
    } else if (service.kind === 'commit') {
      const endpoint = new URL(service.url);
      if (endpoint.protocol !== 'https:' || endpoint.username || endpoint.password || endpoint.hash)
        throw Error('The commit check needs an HTTPS endpoint without credentials or a fragment');
      if (typeof service.header !== 'string' || !/^[a-z0-9-]+$/i.test(service.header))
        throw Error('The commit check needs a response header name');
      const expected = readFileSync(service.commitFile, 'utf8').trim();
      if (!/^[0-9a-f]{40}$/i.test(expected)) throw Error('The approval file must contain a full commit SHA');
      const response = await fetchImpl(endpoint.href, { redirect: 'error', cache: 'no-store', signal: AbortSignal.timeout(10000) }).catch(() => null);
      const actual = response?.headers.get(service.header);
      await response?.body?.cancel().catch(() => {});
      if (!response) why.push('commit endpoint did not answer');
      else if (!response.ok) why.push(`commit check returned HTTP ${response.status}`);
      else if (!actual) why.push('commit header is missing');
      else if (actual.toLowerCase() !== expected.toLowerCase()) why.push('deployed commit differs from the approved commit');
    } else if (service.kind === 'review') {
      why.push(...await checkReview(service, { accountId: profile.accountId, token, fetch: fetchImpl }));
    } else if (service.kind === 'pages') {
      const live = await content(name);
      for (const file of service.files || []) {
        const local = sha256(readFileSync(join(service.source, file), 'utf8'));
        // Strip only Wrangler's module prefix. A sibling like calendar-privacy.html
        // must never satisfy the check for privacy.html.
        const match = [...live.entries()].find(([n]) => {
          const name = n.replace(/^\.\//, '');
          return name === file || name.replace(/^(?:[a-f0-9]{8}|[a-f0-9]{40})-/, '') === file;
        });
        if (!match) why.push(`${file} is not deployed`);
        else if (match[1] !== local) why.push(`${file} is ${match[1].slice(0, 16)}, the source's is ${local.slice(0, 16)}`);
      }
    } else why.push(`unknown kind ${service.kind}`);
    if (why.length) result.differs.push({ name, why }); else result.checked.push({ name, kind: service.kind });
  }
  for (const name of [...deployed].filter(n => !named.has(n)).sort()) result.differs.push({ name, why: ['deployed, and nothing describes it'] });
  result.matches = result.differs.length === 0;
  return result;
}

export async function command(action, file) {
  if (action !== 'check' || !file) throw Error('Expected: live check <private live-services profile.json>');
  const profile = JSON.parse(readFileSync(file, 'utf8'));
  return check(profile, { token: readToken(profile.tokenFile) });
}
