// One isolated workspace per RichBrief connection. The app selects a workspace
// only after its identity and initial calendar pull have both succeeded.
import { createHash } from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import { GOOGLE_SCOPES, workspaceZone } from '../config.js';
import { loadClientConfig, saveClientConfig } from './client-config.js';
import { readInstalledClientFile } from './client-secret.js';
import { openInBrowser, sync } from './commands.js';
import { awaitAuthorizationCode, cleanReturnAddress, consentState } from './consent.js';
import { GoogleClient } from './google-client.js';
import { GOOGLE_IDENTITY_PROBES } from './identity.js';
import { defaultSecretBackend } from './keychain.js';
import { buildAuthUrl, exchangeCode, pkcePair } from './oauth.js';
import { parseGrantedScopes } from './registry.js';
import { TokenManager } from './token-manager.js';

import * as entra from './microsoft-auth.js';
import { outlookManager, outlookRead, outlookManage, calendarPermission, desktopClient, calendarOwner } from './richbrief-microsoft.js';

export const eventScope = 'https://www.googleapis.com/auth/calendar.events.owned';
const scopes = [GOOGLE_SCOPES.calendar];
const redirect = 'http://127.0.0.1:0/callback';
const pending = 'pending-calendar';

// RichBrief owns the whole tab once Google returns. Every resource is local.
// The account and sync result are still unknown here.
function returnAssets(iconFile) {
  if (!iconFile || !fs.existsSync(iconFile)) return {};
  const image = 'data:image/png;base64,' + fs.readFileSync(iconFile, 'base64');
  const fonts = [];
  for (const [family, file, weight] of [['Inter','Inter-Variable','100 900'], ['Newsreader','Newsreader-Regular','400']]) {
    const font = path.join(path.dirname(iconFile), file + '.woff2');
    if (fs.existsSync(font)) {
      fonts.push(`@font-face{font-family:${family};font-weight:${weight};src:url(data:font/woff2;base64,${fs.readFileSync(font, 'base64')}) format("woff2")}`);
    }
  }
  return { image, fonts: fonts.join('\n') };
}

const RB_PAGE = {
  allowed: { h: "Go back to RichBrief to finish", p: "Google sent its answer. RichBrief is checking the connection and shows you the result there.", note: "Then you can close this tab." },
  denied: { h: "Access not allowed", p: "Google didn’t give RichBrief access. You can try again whenever you like." },
  canceled: { h: "This request was canceled", p: "It was canceled in RichBrief before Google answered, so this answer wasn’t used." },
  timeout: { h: "This request timed out", p: "RichBrief stopped waiting after 5 minutes, so this answer wasn’t used." },
  admin: { h: "Your organization needs to approve RichBrief", p: "Microsoft says an admin must allow RichBrief for your work account first. If you asked for approval, Microsoft tells you when it’s decided. Then connect again in RichBrief." },
  stale: { h: "This request is no longer active", p: "RichBrief isn’t waiting for it anymore, so this answer wasn’t used." },
};

function completion(kind, { image, fonts = '' }, changing, changeAccess, microsoft) {
  const { h, p, note } = RB_PAGE[kind];
  const provider = microsoft ? 'Microsoft' : 'Google';
  const allowed = kind === 'allowed';
  const status = allowed ? provider + ' step done' : kind === 'stale' ? 'Nothing changed' :
    changeAccess ? 'Access didn’t change' : changing ? 'The account didn’t change' : 'Nothing was connected';
  const svg = (contents, cls = '') => `<svg class="rb-ico ${cls}" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">${contents}</svg>`;
  const mark = svg(allowed ? '<path d="M20 6 9 17l-5-5"/>' : '<circle cx="12" cy="12" r="9"/><path d="M8 12h8"/>');
  const arrow = svg('<path d="M5 12h14"/><path d="m13 6 6 6-6 6"/>', 'rbr-arrow');
  const lock = svg('<rect x="4" y="11" width="16" height="10" rx="2"/><path d="M8 11V7a4 4 0 0 1 8 0v4"/>');
  return `<!doctype html><html lang="en"><head><meta charset="utf-8">
<script>${cleanReturnAddress}</script><meta name="viewport" content="width=device-width,initial-scale=1">
<title>RichBrief</title>${image ? '<link rel="icon" href="' + image + '">' : ''}
<style>
${fonts}
:root { color-scheme: light dark; --ground: #0c1322; --ink: #dfe4ee; --ink-soft: rgba(223,228,238,.64);
  --chrome-edge: #6b7ea8; --gold: #c2a35c; --gold-text: #c2a35c; --gold-soft: rgba(194,163,92,.13); --on-gold: #0c1322;
  --font: Inter, system-ui, sans-serif; --font-serif: Newsreader, Georgia, serif; }
@media (prefers-color-scheme: light) {
  :root { --ground: #eae6dd; --ink: #0c1322; --ink-soft: rgba(12,19,34,.68); --chrome-edge: #454b58;
    --gold: #9c7c34; --gold-text: #715715; --gold-soft: rgba(156,124,52,.12); }
}
* { box-sizing: border-box; }
body { margin: 0; background: var(--ground); display: flex; flex-direction: column; min-height: 100vh; }
.rb-ico { flex: none; }
.rb-pill { padding: 0 9px; border: 1px solid var(--chrome-edge); border-radius: 999px; font-size: 1rem; color: var(--ink-soft); white-space: nowrap; }
.rb-pill.is-tint { border-color: var(--gold-text); background: var(--gold-soft); color: var(--ink); font-weight: 600; }
.rbr { position: relative; isolation: isolate; flex: 1 0 auto; box-sizing: border-box; display: flex; flex-direction: column; align-items: center; padding: 56px 40px 22px; overflow: hidden;
  background: var(--ground); color: var(--ink); font-family: var(--font); font-size: 1rem; line-height: 1.5; text-align: center; }
.rbr::before { content: ""; position: absolute; z-index: -1; left: 50%; top: -260px; width: 980px; height: 760px; transform: translateX(-50%); pointer-events: none;
  background: radial-gradient(closest-side, color-mix(in srgb, var(--gold) 15%, transparent), color-mix(in srgb, var(--gold) 5%, transparent) 55%, transparent); }
.rbr-in { flex: 1; display: flex; flex-direction: column; align-items: center; justify-content: center; width: 100%; max-width: 42rem; }
.rbr-icon { display: block; width: 128px; height: 128px; margin: 0 0 30px; filter: drop-shadow(0 22px 30px rgba(3, 7, 16, .55)) drop-shadow(0 2px 4px rgba(3, 7, 16, .4)); }
@media (prefers-color-scheme: light) { .rbr-icon { filter: drop-shadow(0 20px 28px rgba(12, 19, 34, .26)) drop-shadow(0 2px 4px rgba(12, 19, 34, .18)); } }
.rbr-pill { display: inline-flex; align-items: center; margin: 0 0 18px; padding: 3px 14px 3px 11px; line-height: 1.5; }
.rbr-pill .rb-ico { width: 17px; height: 17px; margin-right: 7px; vertical-align: 0; }
.rbr-pill.is-rest .rb-ico { color: var(--ink-soft); }
.rbr-h { margin: 0; font-family: var(--font-serif); font-weight: 400; font-size: 3rem; line-height: 1.1; letter-spacing: -0.01em; color: var(--ink); text-wrap: balance; }
.rbr-p { max-width: 34rem; margin: 18px 0 0; font-size: 1.25rem; line-height: 1.5; color: var(--ink-soft); text-wrap: pretty; }
.rbr-go { display: flex; flex-direction: column; align-items: center; gap: 12px; margin-top: 38px; }
.rbr-btn { background: var(--gold); border: 1px solid var(--gold); text-decoration: none; display: inline-flex; align-items: center; justify-content: center; gap: 12px; min-height: 58px; margin: 0; padding: 0 30px 0 34px; border-radius: 12px; font: inherit; font-size: 1.1875rem; font-weight: 600;
  color: var(--on-gold); cursor: pointer; box-shadow: 0 16px 30px -16px color-mix(in srgb, var(--gold) 85%, transparent); transition: filter .15s ease, box-shadow .2s ease; }
.rbr-btn:hover { color: var(--on-gold); background: var(--gold); filter: brightness(1.06); box-shadow: 0 18px 34px -14px color-mix(in srgb, var(--gold) 95%, transparent); }
.rbr-btn:focus-visible { outline: 2px solid var(--ink); outline-offset: 3px; }
.rbr-btn .rbr-arrow { width: 21px; height: 21px; transition: transform .2s cubic-bezier(.22, .61, .36, 1); }
.rbr-btn:hover .rbr-arrow { transform: translateX(4px); }
.rbr-note { margin: 0; color: var(--ink-soft); }
.rbr-foot { display: flex; align-items: center; justify-content: center; gap: 8px; margin: 36px 0 0; color: var(--ink-soft); }
.rbr-foot .rb-ico { width: 17px; height: 17px; color: var(--ink-soft); }
.rbr-in > * { animation: rbrUp .5s cubic-bezier(.22, .61, .36, 1) both; }
.rbr-in > .rbr-icon { animation-name: rbrIcon; animation-duration: .6s; }
.rbr-in > :nth-child(2) { animation-delay: .06s; } .rbr-in > :nth-child(3) { animation-delay: .1s; } .rbr-in > :nth-child(4) { animation-delay: .14s; } .rbr-in > :nth-child(5) { animation-delay: .2s; }
@keyframes rbrUp { from { opacity: 0; transform: translateY(10px); } }
@keyframes rbrIcon { from { opacity: 0; transform: translateY(6px) scale(.94); } }
@media (prefers-reduced-motion: reduce) { .rbr-in > *, .rbr-in > .rbr-icon { animation: none; } }
@media (max-width: 640px) {
  .rbr { padding: 40px 24px 20px; }
  .rbr-icon { width: 96px; height: 96px; margin-bottom: 22px; }
  .rbr-h { font-size: 2.25rem; }
  .rbr-p { font-size: 1.125rem; }
  .rbr-go { align-self: stretch; margin-top: 30px; }
  .rbr-btn { width: 100%; }
  .rbr-foot { align-items: flex-start; text-align: left; }
  .rbr-foot .rb-ico { margin-top: 3px; }
}
@media (max-width: 400px) {
  .rbr { padding: 24px 20px 16px; }
  .rbr-icon { width: 72px; height: 72px; margin-bottom: 16px; }
  .rbr-pill { margin-bottom: 12px; }
  .rbr-h { font-size: 1.75rem; }
  .rbr-p { margin-top: 10px; font-size: 1rem; }
  .rbr-go { margin-top: 22px; }
  .rbr-btn { min-height: 48px; font-size: 1.0625rem; }
  .rbr-foot { margin-top: 22px; }
}
@media (max-height: 620px) {
  .rbr { padding-top: 32px; }
  .rbr-icon { width: 104px; height: 104px; margin-bottom: 22px; }
  .rbr-go { margin-top: 28px; }
  .rbr-foot { margin-top: 24px; }
}
@media (max-height: 520px) {
  .rbr { padding-top: 20px; padding-bottom: 14px; }
  .rbr-icon { width: 72px; height: 72px; margin-bottom: 14px; }
  .rbr-pill { margin-bottom: 10px; }
  .rbr-h { font-size: 2.25rem; }
  .rbr-p { margin-top: 10px; font-size: 1.125rem; }
  .rbr-go { gap: 8px; margin-top: 20px; }
  .rbr-btn { min-height: 50px; }
  .rbr-foot { margin-top: 14px; }
}
.rb-pill .rb-ico { width: 15px; height: 15px; margin-right: 4px; vertical-align: -2px; color: var(--gold-text); }
@media (prefers-reduced-motion: reduce) {
  .rbr-btn, .rbr-btn .rbr-arrow { transition: none; }
  .rbr-btn:hover .rbr-arrow { transform: none; }
}
</style></head><body>
<main class="rbr" aria-labelledby="rbr-h"><div class="rbr-in">
${image ? '<img class="rbr-icon" src="' + image + '" width="128" height="128" alt="RichBrief">' : ''}
<p class="rb-pill rbr-pill ${allowed ? 'is-tint' : 'is-rest'}">${mark}${status}</p>
<h1 class="rbr-h" id="rbr-h">${h}</h1><p class="rbr-p">${p.replace('Google', provider)}</p>
<div class="rbr-go"><a class="rbr-btn" href="richos-calendar://return" tabindex="0" autofocus>Back to RichBrief${arrow}</a>
<p class="rbr-note">${note || 'You can close this tab.'}</p></div></div>
<p class="rbr-foot">${lock}<span>This page comes from RichBrief on your Mac and shows nothing from your account.</span></p>
</main></body></html>`;
}

async function authorize(client, { openBrowser, emit, http, timeoutMs, icon, changing, changeAccess, lateMs, controller,
  requested, microsoft }) {
  const state = consentState();
  const { verifier, challenge } = pkcePair();
  let redirectUri;
  let completed = false;
  const { code } = await awaitAuthorizationCode({
    redirectUri: redirect, state, timeoutMs, signal: controller.signal,
    lateMs, microsoft, desktopPage: kind => completion(kind, icon, changing, changeAccess, microsoft),
    onListening({ url }) {
      redirectUri = url;
      const build = microsoft ? entra.buildAuthUrl : buildAuthUrl;
      const auth = new URL(build({ ...client, scopes: requested, redirectUri }, { state, challenge }));
      auth.searchParams.set('prompt', microsoft ? 'select_account' : 'select_account consent');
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
  if (microsoft) return entra.exchangeCode({ ...client, redirectUri, scopes: requested }, { code, verifier }, http);
  return exchangeCode({ ...client, redirectUri, scopes }, { code, verifier }, http);
}

export function calendarService(zone) {
  return 'com.richos.richbrief.' + createHash('sha256').update(zone).digest('hex');
}

// Only for an existing selected slot. Treat files in the old corpus as
// untrusted hints. The account identity must come from that slot's Keychain.
export function upgradeCalendar(old, zone, backend = defaultSecretBackend()) {
  try {
    if (path.basename(old) !== path.basename(zone) || !/^[1-9]\d*$/.test(path.basename(zone)) ||
        !fs.lstatSync(old).isDirectory() || !fs.lstatSync(zone).isDirectory() || fs.readdirSync(zone).length) return false;
    const files = ['_oauth_client.json','_oauth_client_microsoft.json']
      .filter(name => fs.existsSync(path.join(old,name)));
    if (files.length !== 1 || fs.existsSync(path.join(old,'_apple_calendar.json'))) return false;
    const file = path.join(old,files[0]);
    if (!fs.lstatSync(file).isFile()) return false;
    const config = loadClientConfig(file);
    const account = config?.accounts?.[0]?.accountId;
    if (!account || config.accounts.length !== 1 || !config.clientId) return false;
    const microsoft = files[0] === '_oauth_client_microsoft.json';
    const {clientId} = config;
    const manager = service => microsoft
      ? outlookManager({backend,service,account,clientId})
      : new TokenManager({backend,service,accountId:account,config:{clientId,scopes}});
    const from = manager(calendarService(old));
    const saved = from.load();
    if (saved?.identity?.email !== account || !saved.refreshToken) return false;
    if (microsoft ? config.tenant !== 'common' || !calendarPermission(saved.scope)
      : !parseGrantedScopes(saved.scope).includes(GOOGLE_SCOPES.calendar) || !from.hasClientSecret()) return false;
    const to = manager(calendarService(zone));
    const existing = to.load();
    if (existing && JSON.stringify(existing) !== JSON.stringify(saved)) return false;
    if (!microsoft) {
      to.saveClientSecret(from.clientSecret());
      if (to.clientSecret() !== from.clientSecret()) return false;
    }
    to.save(saved);
    if (JSON.stringify(to.load()) !== JSON.stringify(saved)) return false;
    saveClientConfig({clientId, ...(microsoft ? {tenant:'common'} : {}),
      accounts:[{accountId:account,sources:['calendar']}]}, path.join(zone,files[0]),
      {vendor:microsoft ? 'microsoft' : 'google'});
    return true;
  } catch {
    return false;
  }
}

export async function desktopCalendarCommand({
  vendor = 'google', connect, manageEvents = false, clientFile, verifyEvent, emit = () => {}, openBrowser = openInBrowser, timeoutMs,
  changing = false, changeAccess = false, lateMs = 0, controller = new AbortController(),
  zone = workspaceZone(), backend = defaultSecretBackend(), http = globalThis.fetch, iconFile = process.env.RICHBRIEF_ICON,
}) {
  const keychainService = calendarService(zone);
  const microsoft = vendor === 'microsoft';
  if (!microsoft && vendor !== 'google') return { stage: 'unavailable' };
  const msFile = '_oauth_client_microsoft.json';
  const file = path.join(zone, microsoft ? msFile : '_oauth_client.json');
  if (fs.existsSync(path.join(zone, microsoft ? '_oauth_client.json' : msFile))) return { stage: 'failed' };
  const stagingKey = microsoft ? 'pending-microsoft-client' : 'pending-client';
  let config = loadClientConfig(file);
  let account = config?.accounts?.[0]?.accountId;
  const manager = (id, clientId) => microsoft
    ? outlookManager({ backend, service: keychainService, account: id, clientId, http: request, redirectUri: redirect })
    : new TokenManager({ backend, service: keychainService,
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
      const client = microsoft ? desktopClient(clientFile) : readInstalledClientFile(clientFile);
      const icon = returnAssets(iconFile);
      const requested = microsoft ? [manageEvents ? outlookManage : outlookRead] : manageEvents ? [...scopes, eventScope] : scopes;
      const tokens = await authorize(client, { microsoft, requested, openBrowser, emit, http: request, timeoutMs, icon, changing, changeAccess, lateMs, controller });
      const granted = parseGrantedScopes(tokens.scope);
      if (!microsoft && manageEvents && granted.includes(eventScope) && !granted.includes(scopes[0])) {
        return { stage: 'noread' };
      }
      const accepted = microsoft ? !!calendarPermission(tokens.scope) &&
        (!manageEvents || calendarPermission(tokens.scope) === outlookManage)
        : granted.includes(scopes[0]) && granted.every(scope => requested.includes(scope));
      if (!tokens.refresh_token || !tokens.access_token || !accepted) {
        return { stage: 'denied' };
      }
      // Until the provider names the account only this staging key can read the grant.
      // Keep it for Try again if the identity probe is temporarily unavailable.
      const tm = manager(pending, client.clientId);
      if (!microsoft) tm.saveClientSecret(client.clientSecret);
      tm.onAuthorized(tokens, { appMode: 'external-production' });
      if (microsoft) tm.save({...tm.load(), richbriefPermission:requested[0]});
      backend.set(keychainService, stagingKey, client.clientId);
      emit({ stage: 'staged' });
    }
    if (!config) {
      const clientId = backend.get(keychainService, stagingKey);
      if (!clientId) return { stage: 'failed' };
      const tm = manager(pending, clientId);
      const probe = GOOGLE_IDENTITY_PROBES.find(p => p.scopes.includes(scopes[0]));
      const identity = microsoft ? await calendarOwner(tm, request)
        : probe.pick(await new GoogleClient({ getAccessToken: () => tm.getAccessToken(), http: request }).getJson(probe.url));
      account = String(identity || '').trim().toLowerCase();
      if (!/^[^\s@<>]+@[^\s@<>]+$/.test(account) || account.length > 254) return { stage: 'failed' };
      manager(account, clientId).save({ ...tm.load(), identity: { email: account, via: microsoft ? 'default calendar owner' : probe.label, verifiedAt: Date.now() } });
      config = saveClientConfig({ clientId, ...(microsoft ? {tenant:'common'} : {}), accounts: [{ accountId: account, sources: ['calendar'] }] }, file, { vendor });
      backend.remove(keychainService, tm.account);
      backend.remove(keychainService, stagingKey);
    }
    if (!account || config.accounts.length !== 1) return { stage: 'failed' };
    const record = () => manager(account, config.clientId).load();
    const grant = () => record()?.scope;
    const writable = () => microsoft ? record()?.richbriefPermission === outlookManage && calendarPermission(grant()) === outlookManage : parseGrantedScopes(grant()).includes(eventScope);
    if (microsoft && (config.tenant !== 'common' || !calendarPermission(grant()))) return { stage: 'expired', account };
    const canEdit = writable();
    if (!verifyEvent) emit({ stage: 'checking', account, canEdit });
    const result = await sync({ zone, clientConfigFile: file, backend, keychainService, http: request, out: () => {},
      vendor, richbrief: true, only: ['calendar'], promote: false, verifyEvent });
    if (verifyEvent) return { stage: result.exitCode ? 'failed' : 'ready', revision: result.verifiedRevision || null };
    const { calendarRecovery, calendarInstances } = result;
    if (unauthorized || calendarRecovery?.length) {
      return { stage: 'expired', account, calendarRecovery: [account], calendarInstances: [] };
    }
    const ok = !result.exitCode && result.polled && result.results?.[0]?.summary?.polled && calendarInstances?.length === 1;
    return ok ? { stage: 'ready', account, canEdit: writable(), calendarRecovery: [], calendarInstances } : { stage: 'failed', account };
  } catch (err) {
    if (microsoft && !account && err.graphCode === 'MailboxNotEnabledForRESTAPI') return { stage:'nomailbox' };
    const stage = unauthorized || err.needsReauth ? 'expired' : err.stage || 'failed';
    return { stage, account };
  }
}
