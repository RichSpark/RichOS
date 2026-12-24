import { validCallRequest, withCall, changeCall } from './richmeet-review.js';
import { appleEvent } from './richbrief-apple.js';
import { outlookEvent } from './richbrief-microsoft.js';
// RichBrief actions from a live CEO conversation. The app selects the account,
// private app state and turn. A missed write approval never replaces the sync credential.
import fs from 'node:fs';
import path from 'node:path';
import { createHash } from 'node:crypto';
import { GOOGLE_SCOPES } from '../config.js';
import { loadClientConfig } from './client-config.js';
import { defaultSecretBackend } from './keychain.js';
import { parseGrantedScopes } from './registry.js';
import { calendarService, eventScope } from './richbrief.js';
import { TokenManager } from './token-manager.js';

const scopes = [GOOGLE_SCOPES.calendar, eventScope];
const primary = 'https://www.googleapis.com/calendar/v3/calendars/primary';
const read = file => fs.readFileSync(file, 'utf8');
function active(env, review) {
  const scope = review ?? JSON.parse(read(env.RICHOS_APP_SCOPE));
  const binding = scope.binding;
  // Desktop conversations use ecs::ceo_seat(thread_id). Older engines use
  // the default seat. A worker or a different thread cannot use this grant.
  const seatMatches = scope.seat == null ||
    (binding?.thread_id && scope.seat === 'ceo-thread:' + binding.thread_id);
  if (scope.version !== 1 || scope.actions_allowed !== true || !seatMatches ||
      binding?.audience !== 'ceo' || !binding.turn_id || !scope.user_instruction?.sha256) return null;
  // Slot identifiers are unsigned 64-bit numbers. Never round one into a different account.
  let preferences;
  try {
    preferences = read(path.resolve(env.RICHOS_APP_STATE, '..', 'meeting-notes.json'));
  } catch (error) {
    if (error.code === 'ENOENT') return { disconnected:true };
    throw error;
  }
  const { help } = JSON.parse(preferences,
    (key, value, context) => key === 'calendarSlot' ? context.source : value);
  if (help?.calendarOff !== false || !/^[1-9][0-9]{0,19}$/.test(help.calendarSlot)) return { disconnected:true };
  const zone = path.resolve(env.RICHOS_APP_STATE, '..', 'richbrief-calendars', help.calendarSlot);
  if (!fs.existsSync(zone)) return { disconnected:true };
  if (fs.realpathSync(zone) !== path.join(fs.realpathSync(path.resolve(env.RICHOS_APP_STATE,'..')), 'richbrief-calendars', help.calendarSlot)) return null;
  const google = loadClientConfig(path.join(zone, '_oauth_client.json'));
  const microsoft = loadClientConfig(path.join(zone, '_oauth_client_microsoft.json'));
  const apple = loadClientConfig(path.join(zone, '_apple_calendar.json'));
  if (apple) {
    if (google || microsoft || !apple.accountId) return null;
    return {zone,vendor:'apple',account:apple.accountId,clientId:apple.target,canEdit:help.calendarCanEdit === true,
      binding,replayOf:scope.replay_of,ledger:scope.user_instruction.ledger_ref,instruction:scope.user_instruction.sha256};
  }
  if (microsoft && (google || microsoft.tenant !== 'common')) return null;
  const config = microsoft || google;
  const account = config?.accounts?.[0]?.accountId;
  if (!account || !config.clientId || config.accounts.length !== 1) return null;
  return { zone, vendor:microsoft?'microsoft':'google', account, canEdit: help.calendarCanEdit === true, clientId: config.clientId, binding, replayOf:scope.replay_of, ledger:scope.user_instruction.ledger_ref, instruction: scope.user_instruction.sha256 };
}

const instant = t => typeof t === 'string' && /^\d{4}-\d\d-\d\dT\d\d:\d\d(:\d\d)?(Z|[+-]\d\d:\d\d)$/.test(t)
  && Number.isFinite(Date.parse(t)) && new Date(t.slice(0,10)).toISOString().startsWith(t.slice(0,10));
const clean = s => typeof s === 'string' && s.trim() && s.length <= 220 && !/[\p{Cc}\p{Cf}]/u.test(s);
function valid(r, vendor) {
  const timed = instant(r.start) && instant(r.end) && Date.parse(r.start) < Date.parse(r.end);
  if (r.richmeet !== undefined && !validCallRequest(r)) return false;
  const fields = {
    list: ['start','end'], create: ['title','start','end','location','guests'],
    edit: ['id','etag','title','start','end','location','richmeet'], cancel: ['id','etag','richmeet'],
  };
  if (!Object.hasOwn(fields,r.action) || Object.keys(r).some(k => k !== 'action' && !fields[r.action].includes(k))) return false;
  if (r.action === 'list') return timed && Date.parse(r.end)-Date.parse(r.start) <= 31*86400000;
  if (r.title !== undefined && !clean(r.title)) return false;
  if (r.location !== undefined && !clean(r.location)) return false;
  if (r.guests !== undefined && !(Array.isArray(r.guests) && r.guests.length <= 20 &&
    r.guests.every(email => clean(email) && /^[^\s<>,@]+@[^\s<>,@]+\.[^\s<>,@]+$/.test(email)))) return false;
  if (r.action === 'create') return timed && !!r.title;
  const reference = vendor === 'apple'
    ? /^[a-f0-9]{64}$/.test(r.id) && /^[a-f0-9]{64}$/.test(r.etag)
    : vendor === 'microsoft'
    ? /^[A-Za-z0-9_+\/-]{1,1024}={0,2}$/.test(r.id) && /^(?:W\/)?"[a-zA-Z0-9_+\/=-]{1,512}"$/.test(r.etag)
    : /^[A-Za-z0-9_-]{1,512}$/.test(r.id) && /^"[-a-zA-Z0-9_]+"$/.test(r.etag);
  return typeof r.id === 'string' && typeof r.etag === 'string' && reference
    && (r.action === 'cancel' || ((timed || (r.start === undefined && r.end === undefined)) &&
      !!(r.title || r.location || timed)));
}

function summary(e) {
  return { id: e.id, etag: e.etag, title: e.summary, start: e.start?.dateTime ?? e.start?.date,
    end: e.end?.dateTime ?? e.end?.date, location: e.location,
    guests: (e.attendees || []).map(p => p.email), organizer: e.organizer?.email };
}

// Only a trusted caller can supply the approval callback. A request cannot
// approve itself. A missing, dismissed or ambiguous response refuses the write.
export async function calendarEvent(r, { env = process.env, backend = defaultSecretBackend(),
  http = globalThis.fetch, approve, review, expected } = {}) {
  let sent = false;
  try {
    const selected = active(env, review);
    if (expected && JSON.stringify(selected) !== JSON.stringify(expected)) return {stage:'inactive'};
    const unsupported = reason => expected ? {stage:'unsupported',reason} : {stage:'unsupported'};
    if (!r || !valid(r, selected?.vendor)) return {stage:'invalid'};
    if (!selected) return {stage:'inactive'};
    if (selected.disconnected) return {stage:'inactive', disconnected:true};
    const stillActive = () => JSON.stringify(active(env, review)) === JSON.stringify(selected);
    const { zone, account, clientId } = selected;
    const service = calendarService(zone);
    const request = (url, init) => http(url, {...init, redirect:'error', signal: AbortSignal.timeout(20000)});
    const joining = r.action === 'create' && /^https:\/\/meet\.richos\.ceo\/[^/?#\s]+\/[a-z1-9]{5}-[a-z1-9]{6}$/.test(r.location?.trim())
      ? 'Open the RichMeet link to join the video call in your browser.' : undefined;
    if (selected.vendor === 'apple') return await appleEvent(r, {selected,approve,stillActive,unsupported,
      snapshot:loadClientConfig(path.join(zone,'_apple_calendar.json'))});
    if (selected.vendor === 'microsoft') return await outlookEvent(r,
      {selected,backend,service,request,approve,review,stillActive,joining,unsupported});
    const opts = { backend, service, accountId:account, config:{clientId, scopes}, http:request };
    const reader = new TokenManager(opts);
    const grants = parseGrantedScopes(reader.load()?.scope);
    if (!grants.includes(GOOGLE_SCOPES.calendar)) return {stage:'inactive'};
    const canInvite = selected.canEdit && grants.includes(eventScope);
    if (r.action !== 'list' && !canInvite) return {stage:'read-only'};
    const headers = {authorization:'Bearer ' + await reader.getAccessToken()};
    const events = primary + '/events';
    if (r.action === 'list') {
      const query = new URLSearchParams({timeMin:r.start,timeMax:r.end,singleEvents:'true',
        orderBy:'startTime', maxResults:'100'});
      const res = await request(events+'?'+query, {headers});
      if (!res.ok || !stillActive()) return {stage:'unavailable'};
      const page = await res.json();
      if (expected && !Array.isArray(page.items)) return {stage:'unavailable'};
      return {stage:'ready',account,canInvite,events:(page.items || []).map(summary),more:!!page.nextPageToken};
    }
    const creating = r.action === 'create', cancel = r.action === 'cancel';
    const url = creating ? events : events+'/'+r.id;
    let before;
    if (!creating) {
      const res = await request(url,{headers});
      if (!res.ok) return {stage:'unavailable'};
      before = await res.json();
      if ((!review && before.etag !== r.etag) || before.id !== r.id || before.status === 'cancelled') return {stage:'changed'};
      if (!before.organizer?.self) return unsupported('other-organizer');
      if (before.recurrence || before.attendeesOmitted ||
          (before.eventType && before.eventType !== 'default')) return {stage:'unsupported'};
    }
    const body = {};
    if (joining) body.description = joining;
    if (r.title) body.summary = r.title.trim();
    if (r.location) body.location = r.location.trim();
    if (r.start) { body.start = {dateTime:r.start}; body.end = {dateTime:r.end}; }
    if (r.guests?.length) body.attendees = r.guests.map(email => ({email}));
    if (creating) body.id = createHash('sha256').update(JSON.stringify([account,selected.binding.turn_id,
      body.summary,body.start,body.end])).digest('hex');
    const event = summary({...before,...body});
    const guests = event.guests.filter(g => g && g !== account);
    const proposal = {account, ...(joining && {joining}), action:r.action, before:before && summary(before), event, guests};
    if (!stillActive()) return {stage:'inactive'};
    // A different Google version can only be shown for another approval.
    if (before && before.etag !== r.etag) return {stage:'changed', current:proposal, selected};
    if (typeof approve !== 'function' || await approve(proposal, selected) !== true) return {stage:'declined'};
    if (!stillActive()) return {stage:'inactive'};
    const method = creating ? 'POST' : cancel ? 'DELETE' : 'PATCH';
    const payload = {...headers,'content-type':'application/json'};
    if (!creating) payload['If-Match'] = r.etag;
    sent = true;
    const res = await request(url+'?sendUpdates=all', {method,headers:payload,
      ...(cancel ? {} : {body:JSON.stringify(body)})});
    // A retry after a lost POST response reuses the same ID. Only report
    // success if the event Google already has matches the approved request.
    if (creating && res.status === 409) {
      if (!stillActive()) return {stage:'uncertain'};
      const existing = await request(events+'/'+body.id, {headers});
      if (!existing.ok) return {stage:'uncertain'};
      const found = await existing.json();
      if (!stillActive()) return {stage:'uncertain'};
      // Google can include the primary account among its own invitees.
      // Ignore only this account, never another attendee or delegate.
      const guestEmails = e => (e.attendees || []).map(a => a.email.toLowerCase())
        .filter(email => email !== account.toLowerCase()).sort();
      const matches = found.id === body.id && found.status === 'confirmed' &&
        found.organizer?.self && !found.recurrence && !found.attendeesOmitted &&
        (!joining || found.description === joining) && found.summary === body.summary && (found.location || '') === (body.location || '') &&
        Date.parse(found.start?.dateTime) === Date.parse(body.start.dateTime) &&
        Date.parse(found.end?.dateTime) === Date.parse(body.end.dateTime) &&
        JSON.stringify(guestEmails(found)) === JSON.stringify(guestEmails(body));
      return matches ? {stage:'ready',action:r.action,event:summary(found)} : {stage:'changed'};
    }
    if (res.status === 412 || res.status === 409) return {stage:'changed'};
    if (res.status === 401) return {stage:'denied'};
    if (!res.ok) return {stage:res.status >= 500 ? 'uncertain' : 'refused'};
    if (cancel) return {stage:'ready',action:r.action,id:r.id};
    const saved = await res.json();
    if (saved.id !== (creating ? body.id : r.id)) return {stage:'uncertain'};
    return {stage:'ready',action:r.action,event:summary(saved)};
  } catch (e) {
    return {stage:sent ? 'uncertain' : ['denied','timeout','canceled','nobrowser'].includes(e.stage) ? e.stage : 'unavailable'};
  }
}

// A missing link is permission to change the call alone only after a complete
// read. Pin the selected calendar and turn across the lookup and preparation.
export async function prepareCallUpdate(call, changes, options = {}) {
  const expected = active(options.env ?? process.env);
  const refused = {stage:'refused',reason:'Could not verify the calendar event. Nothing changed. Try again.'};
  if (!expected) return refused;
  if (expected.disconnected) return {event:'no-calendar'};
  const blocked = reason => ({stage:'event-cannot-be-changed',reason,reference:call.reference});
  const pinned = {...options,expected};
  const seconds = ms => new Date(ms).toISOString().slice(0,19)+'Z';
  const list = (from,to) => calendarEvent({action:'list',start:seconds(from),end:seconds(to)},pinned);
  const day = 86400000, from = Math.floor(Date.now()/1000)*1000, to = from+31*day;
  const end = Date.parse(call.end), start = call.start ? Date.parse(call.start) : end-day;
  const matches = page => page.events.filter(e=>e.location === call.link);
  let page = await list(from,to);
  if (page.stage !== 'ready') return refused;
  let found = matches(page);
  if (!found.length && (page.more || start < from || end > to)) {
    // Overlap the original slot, excluding earlier events even on a busy day.
    // Older bookings only record the end. Never infer a start for the edit.
    page = await list(start,Math.min(start+31*day,end+1000));
    if (page.stage === 'outside-window') return blocked(page.stage);
    if (page.stage !== 'ready') return refused;
    found = matches(page);
    if (!found.length && (page.more || end > start+31*day)) return refused;
  }
  if (!found.length) return {event:'none'};
  if (found.length !== 1) return blocked('multiple-events');
  const {id,etag,guests} = found[0];
  const result = await prepareCalendarEvent({...changes,id,etag,richmeet:call.link},pinned);
  if (result.stage === 'review') return changes.action === 'cancel'
    ? {...result,guests:call.guests ?? [],eventGuests:guests} : result;
  if (['read-only','unsupported','changed'].includes(result.stage)) {
    return blocked(result.reason ?? result.stage);
  }
  return refused;
}

// A conversation can prepare a review, never submit one. The content address
// binds the native button to the precise details shown, even across a reload.
export async function prepareCalendarEvent(request, options = {}) {
  const env = options.env ?? process.env;
  let record;
  const result = await calendarEvent(request, { ...options, review:undefined,
    approve: async (proposal, selected) => {
      const {binding, instruction, ledger, replayOf, zone, clientId} = selected;
      // A delegated continuation has the original instruction, but no
      // matching CEO message in this turn to confirm against.
      if (binding.thread_id && binding.entity_id &&
          ledger === 'ledger:'+binding.thread_id+':'+(replayOf ?? binding.turn_id)) {
        const checked = await withCall(request, proposal, options.meeting);
        if (checked) record = JSON.stringify({binding, instruction, zone, clientId, request, proposal:checked});
      }
      return false;
    }
  });
  if (result.disconnected) return {stage:'inactive',...(request?.action === 'list' ? {canInvite:false} : {}),control:'`brief-calendar disconnected`'};
  if (result.stage === 'read-only') return {...result,control:'`brief-calendar read-only`'};
  if (result.stage !== 'declined') return result;
  if (!record) return {stage:request.richmeet ? 'changed' : 'inactive'};
  const id = createHash('sha256').update(record).digest('hex');
  const directory = path.join(env.RICHOS_APP_STATE,'calendar-reviews');
  const file = path.join(directory, id+'.json');
  fs.mkdirSync(directory,{recursive:true,mode:0o700});
  try { fs.writeFileSync(file,record,{flag:'wx',mode:0o600}); }
  catch (error) {
    if (error.code !== 'EEXIST' || read(file) !== record) throw error;
  }
  return {stage:'review',control:'`brief-calendar '+id+'`'};
}

// The originating turn has closed. The app checked the signed-in conversation
// and claimed the exact record once. Re-read Google and the current selection
// before submitting, including the guest list and the original event version.
export async function submitCalendarReview(record, options = {}) {
  const {binding,instruction,zone,clientId,request,proposal} = record;
  const review = {version:1,actions_allowed:true,binding,user_instruction:{sha256:instruction}};
  const check = approve => calendarEvent(request, { ...options, review, approve });
  let call;
  let result = await check(async (current,selected) => {
    if (selected.zone !== zone || selected.clientId !== clientId) return false;
    const checked = await withCall(request, current, options.meeting);
    if (!checked || JSON.stringify(checked) !== JSON.stringify(proposal)) return false;
    if (!checked.richmeet) return true;
    call = await changeCall(request, checked.richmeet, options.meeting);
    return call === 'done';
  });
  if (call) {
    if (call !== 'done') return {stage:call};
    // The native handler owns the actual EventKit write.
    if (proposal.vendor === 'apple') return {stage:'apply-apple'};
    if (result.stage !== 'ready') return {stage:result.stage === 'uncertain' ? 'calendar-unconfirmed' : 'calendar-failed'};
  }
  // A different event revision needs a new review of both halves. Never
  // reapply a successful call operation after a calendar conflict.
  if (request.richmeet && result.stage === 'changed') return {stage:'changed'};
  // A 412 can also arrive between the GET and PATCH. Fetch once, with
  // approval disabled, so the CEO sees the new version before any retry.
  if (result.stage === 'changed' && !result.current && request.action !== 'create') {
    result = await check(() => false);
  }
  if (result.current) {
    const {current,selected} = result;
    const updated = {...request,etag:current.before.etag};
    if (selected.zone !== zone || selected.clientId !== clientId ||
        current.account !== proposal.account || !valid(updated,selected.vendor)) return {stage:'changed'};
    return {stage:'stale',refresh:JSON.stringify({...record,request:updated,proposal:current})};
  }
  return result.stage === 'declined' ? {stage:'changed'} : result;
}
