// RichBrief uses its own public desktop client. Never import a workspace
// tenant, client secret or the user's other Microsoft permissions here.
import fs from 'node:fs';
import { MicrosoftTokenManager, normalizeGraphScope } from './microsoft-auth.js';
import { MicrosoftGraphClient } from './microsoft-client.js';
import { microsoftTokenAccount } from './vendors.js';

export const outlookRead = 'Calendars.Read';
export const outlookManage = 'Calendars.ReadWrite';
export const graph = 'https://graph.microsoft.com/v1.0/me/calendar';

export function desktopClient(file) {
  const { clientId } = JSON.parse(fs.readFileSync(file, 'utf8'));
  if (!/^[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}$/i.test(clientId)) throw new Error('Invalid client');
  return { clientId, tenant: 'common' };
}

export function calendarPermission(scope) {
  const grants = new Set(String(scope || '').split(/\s+/).filter(Boolean)
    .map(s => normalizeGraphScope(s).toLowerCase())
    .filter(s => !['offline_access','openid','profile','email'].includes(s)));
  if (grants.size !== 1) return null;
  return [outlookRead, outlookManage].find(s => grants.has(s.toLowerCase())) ?? null;
}

export function outlookManager({ backend, service, account, clientId, http, redirectUri }) {
  const config = { clientId, tenant: 'common', redirectUri, scopes: [outlookRead] };
  const tm = new MicrosoftTokenManager({ backend, service, account: microsoftTokenAccount(account), config, http });
  if (calendarPermission(tm.load()?.scope) === outlookManage) config.scopes = [outlookManage];
  return tm;
}

export async function calendarOwner(manager, http) {
  const client = new MicrosoftGraphClient({ getAccessToken: () => manager.getAccessToken(), http });
  const calendar = await client.getJson(graph + '?$select=id,owner');
  return calendar?.id && calendar.owner?.address;
}
