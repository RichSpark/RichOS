// One isolated workspace per RichBrief connection. The app selects a workspace
// only after its identity and initial calendar pull have both succeeded.
import { createHash } from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import { GOOGLE_SCOPES, workspaceZone } from '../config.js';
import { loadClientConfig, saveClientConfig } from './client-config.js';
import { readInstalledClientFile } from './client-secret.js';
import { openInBrowser, sync } from './commands.js';
import { awaitAuthorizationCode, consentState } from './consent.js';
import { GoogleClient } from './google-client.js';
import { GOOGLE_IDENTITY_PROBES } from './identity.js';
import { defaultSecretBackend } from './keychain.js';
import { buildAuthUrl, exchangeCode, pkcePair } from './oauth.js';
import { parseGrantedScopes } from './registry.js';
import { TokenManager } from './token-manager.js';

export const eventScope = 'https://www.googleapis.com/auth/calendar.events.owned';
const scopes = [GOOGLE_SCOPES.calendar];
const redirect = 'http://127.0.0.1:0/callback';
const pending = 'pending-calendar';

function completion(kind, icon, changing) {
  const nothing = changing ? "The account didn’t change." : "Nothing was connected.";
  const [heading, detail] = kind === 'allowed'
    ? ['You’re done here', 'Return to RichBrief to see your connection status. You can close this tab.']
    : kind === 'denied' ? ['Access not allowed', nothing + ' You can close this tab.']
      : kind === 'timeout' ? ['This request timed out', 'RichBrief stopped waiting for it. ' + nothing + ' You can close this tab.']
      : kind === 'canceled' ? ['This request was canceled', 'It was canceled in RichBrief. ' + nothing + ' You can close this tab.']
      : ['This request is no longer active', 'Return to RichBrief to try again.'];
  return `<!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width">
<title>RichBrief</title><style>
:root{color-scheme:light dark;--bg:#f6f3ed;--ink:#142039;--gold:#9d7833;--on:#151515}
@media(prefers-color-scheme:dark){:root{--bg:#0a1020;--ink:#eff1f6;--gold:#d4b46a}}
body{margin:0;display:grid;min-height:100vh;place-items:center;background:var(--bg);color:var(--ink);font:16px/1.5 system-ui}
main{max-width:27rem;padding:26px}img{display:block;border-radius:10px;margin-bottom:12px}
h1{font:400 1.625rem/1.2 Georgia,serif;margin:6px 0}p{margin:0 0 16px}
a{display:inline-block;text-decoration:none;font-weight:600;color:var(--on);background:#d4b46a;border-radius:6px;padding:7px 16px}
a:focus-visible{outline:2px solid currentColor;outline-offset:3px}
</style><main>${icon ? '<img width="44" height="44" alt="" src="data:image/png;base64,' + icon + '">' : ''}
RichBrief<h1>${heading}</h1><p>${detail}</p><a href="richos-calendar://return">Back to RichBrief</a></main></html>`;
}

async function authorize(client, { openBrowser, emit, http, timeoutMs, icon, changing, lateMs, controller,
  requested }) {
  const state = consentState();
  const { verifier, challenge } = pkcePair();
  let redirectUri;
  let completed = false;
  const { code } = await awaitAuthorizationCode({
    redirectUri: redirect, state, timeoutMs, signal: controller.signal,
    lateMs, desktopPage: kind => completion(kind, icon, changing),
    onListening({ url }) {
      redirectUri = url;
      const auth = new URL(buildAuthUrl({ ...client, scopes: requested, redirectUri }, { state, challenge }));
      auth.searchParams.set('prompt', 'select_account consent');
      Promise.resolve().then(() => openBrowser(auth.href)).then(ok => {
        if (completed) return;
        if (!ok) return controller.abort();
        emit({ stage: 'waiting' });
      }).catch(() => controller.abort());
    },
  }).catch(err => { throw Object.assign(err, { stage: err.stage || 'nobrowser' }); });
  // A fast callback may arrive before the OS opener exits.
  completed = true;
  emit({ stage: 'checking' });
  return exchangeCode({ ...client, redirectUri, scopes }, { code, verifier }, http);
}

export function calendarService(zone) {
  return 'com.richos.richbrief.' + createHash('sha256').update(zone).digest('hex');
}

export async function desktopCalendarCommand({
  connect, manageEvents = false, clientFile, verifyEvent, emit = () => {}, openBrowser = openInBrowser, timeoutMs,
  changing = false, lateMs = 0, controller = new AbortController(),
  zone = workspaceZone(), backend = defaultSecretBackend(), http = globalThis.fetch, iconFile = process.env.RICHBRIEF_ICON,
}) {
  const keychainService = calendarService(zone);
  const file = path.join(zone, '_oauth_client.json');
  let config = loadClientConfig(file);
  let account = config?.accounts?.[0]?.accountId;
  const manager = (id, clientId) => new TokenManager({ backend, service: keychainService,
    accountId: id, config: { clientId, scopes, redirectUri: redirect }, http });
  let unauthorized = false;
  const request = async (url, init) => {
    const response = await http(url, { ...init, redirect: 'error' });
    if (response.status === 401) unauthorized = true;
    return response;
  };
  try {
    if (connect) {
      if (config) return { stage: 'failed' }; // never overwrite an active connection
      if (!clientFile) return { stage: 'unavailable' };
      const client = readInstalledClientFile(clientFile);
      const icon = iconFile && fs.existsSync(iconFile) ? fs.readFileSync(iconFile).toString('base64') : '';
      const requested = manageEvents ? [...scopes, eventScope] : scopes;
      const tokens = await authorize(client, { requested, openBrowser, emit, http: request, timeoutMs, icon, changing, lateMs, controller });
      const granted = parseGrantedScopes(tokens.scope);
      if (manageEvents && granted.includes(eventScope) && !granted.includes(scopes[0])) {
        return { stage: 'noread' };
      }
      if (!tokens.refresh_token || !tokens.access_token || !granted.includes(scopes[0]) || granted.some(scope => !requested.includes(scope))) {
        return { stage: 'denied' };
      }
      // Until Google names the account only this staging key can read the grant.
      // Keep it for Try again if the identity probe is temporarily unavailable.
      const tm = manager(pending, client.clientId);
      tm.saveClientSecret(client.clientSecret);
      tm.onAuthorized(tokens, { appMode: 'external-production' });
      backend.set(keychainService, 'pending-client', client.clientId);
      emit({ stage: 'staged' });
    }
    if (!config) {
      const clientId = backend.get(keychainService, 'pending-client');
      if (!clientId) return { stage: 'failed' };
      const tm = manager(pending, clientId);
      const probe = GOOGLE_IDENTITY_PROBES.find(p => p.scopes.includes(scopes[0]));
      const google = new GoogleClient({ getAccessToken: () => tm.getAccessToken(), http: request });
      account = String(probe.pick(await google.getJson(probe.url)) || '').trim().toLowerCase();
      if (!/^[^\s@<>]+@[^\s@<>]+$/.test(account) || account.length > 254) return { stage: 'failed' };
      manager(account, clientId).save({ ...tm.load(), identity: { email: account, via: probe.label, verifiedAt: Date.now() } });
      config = saveClientConfig({ clientId, accounts: [{ accountId: account, sources: ['calendar'] }] }, file);
      backend.remove(keychainService, tm.account);
      backend.remove(keychainService, 'pending-client');
    }
    if (!account || config.accounts.length !== 1) return { stage: 'failed' };
    const canEdit = parseGrantedScopes(manager(account, config.clientId).load()?.scope).includes(eventScope);
    if (!verifyEvent) emit({ stage: 'checking', account, canEdit });
    const result = await sync({ zone, clientConfigFile: file, backend, keychainService, http: request, out: () => {},
      vendor: 'google', only: ['calendar'], promote: false, verifyEvent });
    if (verifyEvent) return { stage: result.exitCode ? 'failed' : 'ready', revision: result.verifiedRevision || null };
    const { calendarRecovery, calendarInstances } = result;
    if (unauthorized || calendarRecovery?.length) {
      return { stage: 'expired', account, calendarRecovery: [account], calendarInstances: [] };
    }
    const ok = !result.exitCode && result.polled && result.results?.[0]?.summary?.polled && calendarInstances?.length === 1;
    return ok ? { stage: 'ready', account, canEdit, calendarRecovery: [], calendarInstances } : { stage: 'failed', account };
  } catch (err) {
    const stage = unauthorized || err.needsReauth ? 'expired' : err.stage || 'failed';
    return { stage, account };
  }
}
