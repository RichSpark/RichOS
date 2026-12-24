import { createHash } from "node:crypto";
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
  // Entra may return permissions from an earlier consent. A broader
  // grant covers reading. The selected RichBrief mode still gates writes.
  return [outlookManage, outlookRead].find(s => grants.has(s.toLowerCase())) ?? null;
}

export function outlookManager({ backend, service, account, clientId, http, redirectUri }) {
  const config = { clientId, tenant: 'common', redirectUri, scopes: [outlookRead] };
  const tm = new MicrosoftTokenManager({ backend, service, account: microsoftTokenAccount(account), config, http });
  if (tm.load()?.richbriefPermission === outlookManage && calendarPermission(tm.load()?.scope) === outlookManage) config.scopes = [outlookManage];
  return tm;
}

export async function calendarOwner(manager, http) {
  const client = new MicrosoftGraphClient({ getAccessToken: () => manager.getAccessToken(), http });
  const calendar = await client.getJson(graph + '?$select=id,owner');
  return calendar?.id && calendar.owner?.address;
}

function utc(value) {
  if (!value?.dateTime || value.timeZone !== 'UTC') throw Error('Expected UTC');
  return new Date(value.dateTime.replace(/Z?$/, 'Z')).toISOString();
}

function details(event) {
  return { id:event.id, etag:event['@odata.etag'], title:event.subject,
    start:utc(event.start), end:utc(event.end), location:event.location?.displayName,
    guests:(event.attendees || []).map(a => a.emailAddress?.address),
    organizer:event.organizer?.emailAddress?.address };
}

const time = input => ({dateTime:new Date(input).toISOString().slice(0,-1), timeZone:'UTC'});

// Use the default calendar for both lookup and mutation. Never interpret an
// event identifier supplied by the conversation as a Graph path or URL.
export async function outlookEvent(r, {selected, backend, service, request, approve, review, stillActive, joining, unsupported}) {
  const {account, clientId} = selected;
  const tm = outlookManager({backend,service,account,clientId,http:request});
  const permission = () => calendarPermission(tm.load()?.scope);
  const writable = () => selected.canEdit && tm.load()?.richbriefPermission === outlookManage && permission() === outlookManage;
  if (!permission()) return {stage:'inactive'};
  if (r.action !== 'list' && !writable()) return {stage:'read-only'};
  const headers = {authorization:'Bearer '+await tm.getAccessToken(), Prefer:'outlook.timezone="UTC"'};
  if (!stillActive() || !permission()) return {stage:'inactive'};
  if (r.action === 'list') {
    const query = new URLSearchParams({startDateTime:r.start,endDateTime:r.end,'$top':'100',
      '$select':'id,subject,start,end,location,organizer,attendees,isCancelled', '$orderby':'start/dateTime'});
    const res = await request(graph+'/calendarView?'+query,{headers});
    if (!res.ok || !stillActive()) return {stage:'unavailable'};
    const page = await res.json();
    return {stage:'ready',account,canInvite:writable(),events:page.value.filter(e=>!e.isCancelled).map(details),more:!!page['@odata.nextLink']};
  }
  if (!writable()) return {stage:'read-only'};
  const creating = r.action === 'create', cancel = r.action === 'cancel';
  const url = graph+'/events'+(creating ? '' : '/'+encodeURIComponent(r.id));
  let before;
  if (!creating) {
    const res = await request(url,{headers});
    if (!res.ok) return {stage:'unavailable'};
    before = await res.json();
    if (before.id !== r.id || before.isCancelled || !before['@odata.etag'] ||
        (!review && before['@odata.etag'] !== r.etag)) return {stage:'changed'};
    if (!before.isOrganizer) return unsupported('other-organizer');
    if (before.type !== 'singleInstance' || before.isAllDay ||
        before.recurrence || before.hideAttendees) return {stage:'unsupported'};
  }
  const body = {};
  if (joining) body.body = {contentType:'text',content:joining};
  if (r.title) body.subject = r.title.trim();
  if (r.location) body.location = {displayName:r.location.trim()};
  if (r.start) { body.start = time(r.start); body.end = time(r.end); }
  if (r.guests?.length) body.attendees = r.guests.map(address => ({emailAddress:{address},type:'required'}));
  if (creating) body.transactionId = createHash('sha256')
    .update(JSON.stringify([account,selected.binding.turn_id,body])).digest('hex');
  const event = details({...before,...body});
  if (event.guests.some(g=>!g)) return {stage:'unsupported'};
  const guests = event.guests.filter(g=>g.toLowerCase() !== account);
  const proposal = {vendor:'microsoft',account,...(joining && {joining}),action:r.action,before:before && details(before),event,guests};
  if (!stillActive()) return {stage:'inactive'};
  if (before && before['@odata.etag'] !== r.etag) return {stage:'changed',current:proposal,selected};
  if (typeof approve !== 'function' || await approve(proposal, selected) !== true) return {stage:'declined'};
  if (!stillActive() || !writable()) return {stage:'inactive'};
  if (!creating) headers['If-Match'] = r.etag;
  try {
    const res = await request(url,{method:creating?'POST':cancel?'DELETE':'PATCH',
      headers:{...headers,'Content-Type':'application/json'},...(cancel?{}:{body:JSON.stringify(body)})});
    if (res.status === 409 || res.status === 412) return {stage:'changed'};
    if (res.status === 401 || res.status === 403) return {stage:'denied'};
    if (!res.ok) return {stage:res.status >= 500 || res.status === 408 ? 'uncertain' : 'refused'};
    if (!stillActive()) return {stage:'uncertain'};
    if (cancel) return res.status === 204 ? {stage:'ready',action:r.action,id:r.id} : {stage:'uncertain'};
    const saved = await res.json();
    if (!saved.id || (!creating && saved.id !== r.id)) return {stage:'uncertain'};
    return {stage:'ready',action:r.action,event:details(saved)};
  } catch { return {stage:'uncertain'}; }
}
