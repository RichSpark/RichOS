import { validateStorage } from './machine-settings.mjs';
import { createHash, randomBytes } from 'node:crypto';
import { readFileSync } from 'node:fs';

// Domain/account identifiers belong in the operator's private deployment record.
// This artifact contains only the reproducible upload and its source digest.
export function artifact() {
  const source = readFileSync(new URL('../service/connect-bootstrap.mjs', import.meta.url), 'utf8');
  return {
    stage: 'bootstrap',
    sha256: createHash('sha256').update(source).digest('hex'),
    metadata: {
      main_module: 'connect-bootstrap.mjs',
      compatibility_date: '2026-09-21',
      bindings: [],
      // A closed-service rollback must retain the managed database and credential.
      keep_bindings: ['secret_text', 'd1'],
      observability: { enabled: false },
      logpush: false,
      tail_consumers: [],
    },
    modules: [{ name: 'connect-bootstrap.mjs', type: 'application/javascript+module', source }],
    subdomain: { enabled: false, previews_enabled: false },
  };
}

export function managedArtifact(profile) {
  for (const name of ['accountId', 'zoneId']) if (!/^[a-f0-9]{32}$/.test(profile[name])) throw Error('Invalid deployment identifier');
  if (!/^[a-f0-9-]{36}$/.test(profile.databaseId) || !/^[a-z0-9][a-z0-9.-]+\.[a-z]{2,}$/.test(profile.domain)) throw Error('Invalid deployment domain/database');
  if (!Number.isInteger(profile.capacity) || profile.capacity < 1) throw Error('Host capacity must be a whole number of at least 1');
  const push = profile.push || {};
  if (Object.keys(push).some(k=>!['teamId','sandboxKeyId','productionKeyId','topics'].includes(k))) throw Error('Invalid push profile');
  for (const key of ['teamId','sandboxKeyId','productionKeyId']) if (push[key] && !/^[A-Z0-9]{10}$/.test(push[key])) throw Error('Invalid push identifier');
  // Preserved and development iPhone IDs remain valid alongside RichConnect's permanent ID, and
  // `dev.richos.connect.perf` is the team's TEST copy, which pushes under its own ID (CEO 2026-10-03).
  if (push.topics && (!Array.isArray(push.topics) || push.topics.some(t=>!['dev.richos.mobile.loop','dev.richos.mobile.integration','dev.richos.native.ios','dev.richos.connect','dev.richos.connect.perf'].includes(t)))) throw Error('Invalid push topics');
  // Android push: the Firebase project ID and the allowed Android application IDs are identifiers.
  // The service-account key is the Worker secret FCM_SERVICE_ACCOUNT, never part of a profile.
  const fcm = profile.fcm || {};
  if (Object.keys(fcm).some(k=>!['projectId','apps'].includes(k)) || (Object.keys(fcm).length && !fcm.projectId)) throw Error('Invalid FCM profile');
  if (fcm.projectId && !/^[a-z][a-z0-9-]{4,28}[a-z0-9]$/.test(fcm.projectId)) throw Error('Invalid FCM project ID');
  if (fcm.projectId && (!Array.isArray(fcm.apps) || !fcm.apps.length || fcm.apps.some(a=>typeof a !== 'string' || !/^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z][A-Za-z0-9_]*)+$/.test(a)))) throw Error('Invalid FCM application IDs');
  const names = ['connect-worker.mjs', 'connect/auth.mjs', 'connect/store.mjs', 'connect/provider.mjs', 'connect/lifecycle.mjs', 'connect/apns.mjs', 'connect/fcm.mjs', 'connect/notifications.mjs', 'connect/limits.mjs'];
  return {
    stage: 'managed',
    metadata: {
      main_module: 'connect-worker.mjs', compatibility_date: '2026-09-21',
      keep_bindings: ['secret_text'], observability: { enabled: false }, logpush: false, tail_consumers: [],
      bindings: [
        { name: 'DB', type: 'd1', id: profile.databaseId },
        { name: 'REQUEST_LIMIT', type: 'ratelimit', namespace_id: '18443', simple: { limit: 60, period: 60 } },
        ...Object.entries({ CF_ACCOUNT_ID: profile.accountId, CF_ZONE_ID: profile.zoneId, CONNECT_DOMAIN: profile.domain,
          HOST_CAPACITY: String(profile.capacity),
          ...(push.teamId ? {APNS_TEAM_ID:push.teamId,APNS_TOPICS:(push.topics || []).join(',')} : {}),
          ...(push.sandboxKeyId ? {APNS_SANDBOX_KEY_ID:push.sandboxKeyId} : {}),
          ...(push.productionKeyId ? {APNS_PRODUCTION_KEY_ID:push.productionKeyId} : {}),
          ...(fcm.projectId ? {FCM_PROJECT_ID:fcm.projectId,FCM_APPS:fcm.apps.join(',')} : {}) }).map(([name, text]) => ({ name, type: 'plain_text', text })),
      ],
    },
    modules: names.map(name => {
      const source = readFileSync(new URL('../service/' + name, import.meta.url), 'utf8');
      return { name, type: 'application/javascript+module', source, sha256: createHash('sha256').update(source).digest('hex') };
    }),
    subdomain: { enabled: false, previews_enabled: false },
    // Every minute: notification retries; host repair runs on every fifth (connect-worker.mjs).
    schedules: [{ cron: '* * * * *' }],
  };
}

// HOST_CAPACITY must fit the zone: every Mac that is on has one DNS record in it, beside the zone's
// other records (the site, the Workers' own names, mail). Cloudflare's per-zone record quota
// (developers.cloudflare.com/dns/manage-dns-records/, "DNS records quota"): Free zones created on or
// after 2024-09-01 hold 200, older Free zones 1,000, Pro and Business 3,500. ZONE_RESERVE records
// stay free for everything else. Returns the most Macs that may be on.
export const ZONE_RESERVE = 50;
export function zoneRoom(zone) {
  const plan = zone?.plan?.legacy_id;
  const limit = plan === 'free' ? (Date.parse(zone.created_on) >= Date.parse('2024-09-01T00:00:00Z') ? 200 : 1000)
    : plan === 'pro' || plan === 'business' ? 3500 : null;
  if (!limit) throw Error(`The ${zone?.name || 'Connect'} zone's plan (${plan || 'unknown'}) has no known DNS record quota here; size HOST_CAPACITY by hand`);
  return { limit, room: limit - ZONE_RESERVE };
}

// The whole managed rollout from CONNECT.md "Deployment", in order: the idempotent schema and its
// table readback, the
// exact upload (the Worker's secrets are kept by keep_bindings, never read or sent), workers.dev
// and previews off, the reconciliation schedule, then readback of bindings, module hashes,
// logging and HTTPS health on every Custom Domain of the Worker. Prints the version it replaced.
export async function deploy(profile, { token, fetch: fetchImpl = fetch } = {}) {
  if (!/^[a-z0-9][a-z0-9-]{0,62}$/.test(profile.worker || '')) throw Error('The profile names no Worker');
  const artifact = managedArtifact(profile), { cloudflare, d1 } = await import('./report.mjs');
  const api = cloudflare(profile.accountId, token, fetchImpl), query = d1(profile, token, fetchImpl);
  const script = `/workers/scripts/${profile.worker}`;
  const version = async () => (await api('GET', `${script}/deployments`))?.deployments?.[0]?.versions?.map(v => `${v.version_id}@${v.percentage}%`).join(',') || null;
  const zoneReply = await (await fetchImpl(`https://api.cloudflare.com/client/v4/zones/${profile.zoneId}`, { redirect: 'error', headers: { Authorization: `Bearer ${token}` } })).json().catch(() => null);
  if (zoneReply?.success !== true) throw Error('Cloudflare zone readback failed');
  const { limit, room } = zoneRoom(zoneReply.result);
  if (profile.capacity > room) throw Error(`capacity ${profile.capacity} does not fit ${zoneReply.result.name}: the zone holds ${limit} DNS records and ${ZONE_RESERVE} stay for its other records, so at most ${room} Macs can be on`);
  const before = await api('GET', `${script}/settings`), previous = await version();
  let secrets = (before.bindings || []).filter(b => b.type === 'secret_text').map(b => b.name).sort();
  // The key of the setup count's address hash. Made once, here, and never printed or stored
  // anywhere else; a lost or replaced key only restarts every address's 24-hour count.
  if (!secrets.includes('SETUP_SALT')) {
    await api('PUT', `${script}/secrets`, { name: 'SETUP_SALT', text: randomBytes(32).toString('base64url'), type: 'secret_text' });
    secrets = [...secrets, 'SETUP_SALT'].sort();
  }
  const schema = readFileSync(new URL('../service/connect/schema.sql', import.meta.url), 'utf8');
  for (const statement of schema.split('\n').filter(line => !line.startsWith('--')).join('\n').split(';').map(s => s.trim()).filter(Boolean)) await query(statement);
  // The live schema read back: exactly the tables this checkout's schema creates, nothing left over.
  // SQLite's and D1's own tables (sqlite_*, _cf_*) are not the schema's.
  const tables = (await query("SELECT name FROM sqlite_master WHERE type='table'")).results.map(row => row.name).filter(name => !/^(sqlite|_cf)_/.test(name)).sort();
  const created = [...schema.matchAll(/^CREATE TABLE IF NOT EXISTS (\w+)/gm)].map(match => match[1]).sort();
  if (JSON.stringify(tables) !== JSON.stringify(created)) throw Error(`The Connect database's tables read back as ${tables.join(', ')}; this checkout's schema creates ${created.join(', ')}`);
  const form = new FormData();
  form.append('metadata', new Blob([JSON.stringify(artifact.metadata)], { type: 'application/json' }));
  for (const module of artifact.modules) form.append(module.name, new Blob([module.source], { type: module.type }), module.name);
  await api('PUT', script, form, null);
  await api('POST', `${script}/subdomain`, artifact.subdomain);
  await api('PUT', `${script}/schedules`, artifact.schedules);
  const settings = await api('GET', `${script}/settings`);
  const bindings = (settings.bindings || []).map(b => b.type === 'plain_text' ? `${b.name}=${b.text}` : `${b.name}:${b.type}`).sort();
  const expected = [...artifact.metadata.bindings.map(b => b.type === 'plain_text' ? `${b.name}=${b.text}` : `${b.name}:${b.type}`), ...secrets.map(name => `${name}:secret_text`)].sort();
  if (JSON.stringify(bindings) !== JSON.stringify(expected)) throw Error(`Bindings read back as ${bindings.join(', ')}`);
  if (settings.logpush || (settings.tail_consumers || []).length || settings.observability?.enabled) throw Error('Logs, Logpush or tails are not off');
  const content = await fetchImpl(`https://api.cloudflare.com/client/v4/accounts/${profile.accountId}${script}/content/v2`, { redirect: 'error', headers: { Authorization: `Bearer ${token}` } });
  if (!content.ok) throw Error(`Cloudflare module readback failed (HTTP ${content.status})`);
  const live = await content.formData(), modules = [];
  for (const module of artifact.modules) {
    const part = live.get(module.name), sha256 = part === null ? null : createHash('sha256').update(typeof part === 'string' ? part : await part.text()).digest('hex');
    if (sha256 !== module.sha256) throw Error(`Module ${module.name} read back as ${sha256}, expected ${module.sha256}`);
    modules.push({ name: module.name, sha256 });
  }
  const hostnames = ((await api('GET', `/workers/domains?service=${profile.worker}`)) || []).map(d => d.hostname).sort();
  if (!hostnames.length) throw Error('The Worker has no Custom Domain to check health on');
  const health = {};
  for (const hostname of hostnames) {
    for (let i = 0; i < 10 && health[hostname]?.ready !== true; i++) {
      if (i) await new Promise(resolve => setTimeout(resolve, 3000));
      health[hostname] = await (await fetchImpl(`https://${hostname}/healthz`, { redirect: 'error' }).catch(() => null))?.json().catch(() => null) ?? null;
    }
    if (health[hostname]?.ready !== true) throw Error(`https://${hostname}/healthz did not answer ready`);
  }
  return { worker: profile.worker, previous, version: await version(), tables, modules, bindings, secretsKept: secrets, schedules: artifact.schedules,
    capacity: { hosts: profile.capacity, zoneRecords: limit, reserved: ZONE_RESERVE }, health };
}

export async function command(action, file) {
  if (action === 'deploy') {
    const tokenFile = process.env.RICHOS_CONNECT_TOKEN_FILE;
    if (!tokenFile || !file) throw Error('Expected: RICHOS_CONNECT_TOKEN_FILE=<0600 Cloudflare token file> connect deploy <private-profile.json>');
    const { readToken } = await import('./report.mjs');
    return deploy(JSON.parse(readFileSync(file, 'utf8')), { token: readToken(tokenFile) });
  }
  if (action === 'lab-check') {
    if (!file) throw Error('Live proof state requires an explicit file');
    file = validateStorage(file);
    const { spawnSync } = await import('node:child_process');
    const { fileURLToPath } = await import('node:url');
    const run = spawnSync(process.execPath, ['--test', fileURLToPath(new URL('../test/mac-server.test.mjs', import.meta.url))],
      { env: { ...process.env, RICHOS_MOBILE_REMOTE_STATE: file }, encoding: 'utf8', timeout: 120000 });
    if (run.status !== 0) throw Error((run.stdout || '') + (run.stderr || '') + (run.error?.message || ''));
    return { verified: true, output: run.stdout };
  }
  if (action?.startsWith("lab-")) return (await import("../dev/connect-lab.mjs")).lab(action, file);
  if (action === 'managed-artifact' && file) return managedArtifact(JSON.parse(readFileSync(file, 'utf8')));
  if (action !== 'artifact') throw Error('Expected connect artifact, managed-artifact <profile.json> or deploy <profile.json>.');
  return artifact();
}
