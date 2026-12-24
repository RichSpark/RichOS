import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { desktopCalendarCommand, calendarService } from '../lib/workspace/richbrief.js';
import { outlookManager } from '../lib/workspace/richbrief-microsoft.js';
import { memorySecretBackend } from '../lib/workspace/keychain.js';

const root = fs.mkdtempSync(path.join(os.tmpdir(), 'outlook-'));
const clientFile = path.join(root, 'RichBriefMicrosoft.json');
const clientId = '11111111-1111-4111-8111-111111111111';
fs.writeFileSync(clientFile, JSON.stringify({ clientId }));
const account = 'alex@example.org';
try {
  for (const mode of ['read','manage','excess','insufficient','unrelated','missing','denied','admin','nomailbox']) {
    const zone = path.join(root, mode, 'richbrief-calendars', '1');
    const backend = memorySecretBackend();
    const manageEvents = mode === 'manage' || mode === 'insufficient';
    const permission = manageEvents ? 'Calendars.ReadWrite' : 'Calendars.Read';
    let callback, consent, refresh, calls = [];
    const openBrowser = async url => {
      consent = new URL(url);
      const q = consent.searchParams;
      const target = new URL(q.get('redirect_uri'));
      target.searchParams.set('state',q.get('state'));
      if (mode === 'admin') {
        target.searchParams.set('error','access_denied');
        target.searchParams.set('error_description','AADSTS90094: private-company');
      } else if (mode === 'denied') target.searchParams.set('error','access_denied');
      else target.searchParams.set('code','test');
      callback = fetch(target).then(r => r.text());
      return true;
    };
    const http = async (url, init) => {
      const u = new URL(url);
      calls.push(u.pathname);
      if (u.hostname === 'login.microsoftonline.com') {
        const form = new URLSearchParams(init.body);
        refresh = form.get('grant_type');
        calls.push(form.get('scope'));
        assert.equal(form.has('client_secret'),false);
        return Response.json({access_token:'access',refresh_token:'refresh',expires_in:3600,
          scope:mode === 'excess' ? 'Calendars.Read Calendars.ReadWrite' :
            mode === 'insufficient' ? 'Calendars.Read' : mode === 'unrelated' ? 'Mail.Read' : 'https://graph.microsoft.com/' + permission});
      }
      assert.equal(u.hostname,'graph.microsoft.com');
      assert.equal(new Headers(init.headers).get('authorization'),'Bearer access');
      if (mode === 'nomailbox') return Response.json({error:{code:'MailboxNotEnabledForRESTAPI'}},{status:404});
      const id = 'primary-id';
      if (u.pathname === '/v1.0/me/calendar') return Response.json({ id, owner: mode === 'missing' ? {} : { address: account } });
      if (u.pathname === '/v1.0/me/calendars') return Response.json({value:[{id,isDefaultCalendar:true}]});
      if (u.pathname === '/v1.0/me/calendarView/delta') return Response.json({value:[],
        '@odata.deltaLink': 'https://graph.microsoft.com'+u.pathname+'?$deltatoken=abc'});
      throw Error(u.pathname);
    };
    const opts = {zone,backend,http,openBrowser,clientFile,vendor:'microsoft',manageEvents,timeoutMs:2000};
    const result = await desktopCalendarCommand({...opts,connect:true});
    assert.equal(consent?.pathname,'/common/oauth2/v2.0/authorize');
    assert.equal(consent.searchParams.get('code_challenge_method'),'S256');
    assert.equal(consent.searchParams.get('scope'),permission+' offline_access');
    const page = await callback;
    assert.match(page,/Microsoft/);
    assert.doesNotMatch(page,/Google/);
    if (mode === 'admin' || mode === 'nomailbox') {
      assert.equal(result.stage,mode);
      if (mode === 'admin') assert.match(page,/Your organization needs to approve RichBrief/);
      assert.doesNotMatch(page,/private-company/);
      assert.equal(fs.existsSync(path.join(zone,'_oauth_client_microsoft.json')),false);
      continue;
    }
    if (mode === 'insufficient' || mode === 'unrelated' || mode === 'denied' || mode === 'missing') {
      assert.equal(result.stage,mode === 'missing' ? 'failed' : 'denied');
      assert.equal(fs.existsSync(path.join(zone,'_oauth_client_microsoft.json')),false);
      continue;
    }
    assert.equal(result.stage,'ready',JSON.stringify({result,calls}));
    assert.equal(result.account,account);
    assert.equal(result.canEdit,manageEvents);
    assert.equal(result.calendarInstances.length,1);
    const tm = outlookManager({backend,service:calendarService(zone),clientId,account,http});
    tm.save({...tm.load(),accessTokenExpiresAt:1});
    const again = await desktopCalendarCommand(opts);
    assert.equal(again.stage,'ready',JSON.stringify({again,calls}));
    assert.equal(refresh,'refresh_token');
    assert.equal(calls.filter(x=>x===permission+' offline_access').length,2);
    assert.equal((await desktopCalendarCommand({...opts,vendor:'google'})).stage,'failed');
    const next = path.join(root,mode,'upgraded','1');
    fs.mkdirSync(next,{recursive:true});
    const {upgradeCalendar} = await import('../lib/workspace/richbrief.js');
    assert.equal(upgradeCalendar(zone,next,backend),true);
    assert.deepEqual(fs.readdirSync(next),['_oauth_client_microsoft.json']);
    assert.equal((await desktopCalendarCommand({...opts,zone:next})).stage,'ready');
    await exerciseEvents(mode, backend);
  }
  console.log('Outlook consent, permissions, calendar identity, initial sync and refresh passed');
} finally { fs.rmSync(root,{recursive:true,force:true}); }

import { calendarEvent, prepareCalendarEvent, submitCalendarReview } from '../lib/workspace/calendar-event.js';

async function exerciseEvents(mode, backend) {
  const env = { RICHOS_APP_STATE:path.join(root,mode,'state'),RICHOS_CALENDAR_CORPUS:path.join(root,mode),
    RICHOS_APP_SCOPE:path.join(root,'scope.json') };
  const marker = path.join(root,mode,'meeting-notes.json');
  const select = enabled => fs.writeFileSync(marker, JSON.stringify({help:{calendarSlot:1,calendarOff:false,calendarCanEdit:enabled}}));
  select(true);
  fs.writeFileSync(env.RICHOS_APP_SCOPE, JSON.stringify({version:1,actions_allowed:true,
    binding:{turn_id:'t',thread_id:'c',audience:'ceo',entity_id:'co'},user_instruction:{sha256:'abc',ledger_ref:'ledger:c:t'}}));
  const time = {start:'2027-02-02T10:00:00+01:00',end:'2027-02-02T11:00:00+01:00'};
  const ref = {id:'AAMk+/abc==',etag:'W/"k+/1="'};
  const create = {action:'create',title:'Board',location:'https://meet.richos.ceo/alex/tg5b4-7kf9mx',guests:['test@example.org'],...time};
  const edit = {action:'edit',title:'New title',...ref};
  let event = {id:ref.id,'@odata.etag':ref.etag,subject:'Agenda',type:'singleInstance',isOrganizer:true,
    start:{dateTime:'2027-02-02T09:00:00.0000000',timeZone:'UTC'},end:{dateTime:'2027-02-02T10:00:00.0000000',timeZone:'UTC'}};
  const writes = [];
  let failure;
  const http = async (url,opts) => {
    if (url.includes('/calendarView?')) return Response.json({value:[event]});
    if (!opts.method) return Response.json(event);
    writes.push({url,...opts});
    if (failure) return new Response(null,{status:failure});
    if (opts.method === 'DELETE') return new Response(null,{status:204});
    return Response.json({...event,...JSON.parse(opts.body)});
  };
  const opts = {env,backend,http};
  const list = await calendarEvent({action:'list',...time},opts);
  assert.equal(list.canInvite,mode !== 'read' && mode !== 'excess');
  assert.equal(list.events[0].start,'2027-02-02T09:00:00.000Z');
  assert.equal((await calendarEvent({...edit,id:'../events'},opts)).stage,'invalid');
  if (mode === 'read' || mode === 'excess') {
    assert.equal((await calendarEvent(create,{...opts,approve:()=>true})).stage,'read-only');
    assert.equal(writes.length,0);
    return;
  }
  const prepare = async r => {
    const result = await prepareCalendarEvent(r,opts);
    assert.equal(result.stage,'review');
    const id = result.control.split(' ')[1].slice(0,-1);
    return JSON.parse(fs.readFileSync(path.join(env.RICHOS_APP_STATE,'calendar-reviews',id+'.json')));
  };
  const record = await prepare(create);
  assert.equal(record.proposal.vendor,'microsoft');
  assert.equal((await calendarEvent(create,opts)).stage,'declined');
  select(false);
  assert.equal((await calendarEvent({action:'list',...time},opts)).canInvite,false);
  assert.equal((await submitCalendarReview(record,opts)).stage,'read-only');
  select(true);
  assert.equal(writes.length,0);
  assert.equal((await submitCalendarReview(record,opts)).stage,'ready');
  const body = JSON.parse(writes[0].body);
  assert.equal(body.attendees[0].emailAddress.address,create.guests[0]);
  assert.equal(body.start.dateTime,'2027-02-02T09:00:00.000');
  assert.deepEqual(body.body,{contentType:'text',content:'Open the RichMeet link to join the video call in your browser.'});
  assert.equal(record.proposal.joining,body.body.content);
  assert.ok(body.transactionId);
  {
    const link = create.location, actions = [];
    event.location={displayName:link};
    opts.meeting = async op => {
      if (op === 'list') return {meetings:[{link,title:'Agenda'}]};
      actions.push(op);
      return {canceled:true};
    };
    const together = await prepare({...ref,action:'cancel',richmeet:link});
    assert.deepEqual(actions,[]);
    const outcome = await submitCalendarReview(together,{...opts,http:async (url,init)=>{
      if (!init.method) return http(url,init);
      actions.push(init.method);
      return new Response(null,{status:204});
    }});
    assert.equal(outcome.stage,'ready');
    assert.deepEqual(actions,['cancel','DELETE']);
    delete opts.meeting;
    delete event.location;
  }
  const patch = await prepare(edit);
  event['@odata.etag'] = 'W/"new"';
  const stale = await submitCalendarReview(patch,opts);
  assert.equal(stale.stage,'stale');
  assert.equal(writes.length,1);
  assert.equal((await submitCalendarReview(JSON.parse(stale.refresh),opts)).stage,'ready');
  assert.equal(writes[1].headers['If-Match'],event['@odata.etag']);
  assert.equal(writes[1].method,'PATCH');
  assert.equal(JSON.parse(writes[1].body).body,undefined);
  assert.ok(writes[1].url.endsWith('/'+encodeURIComponent(event.id)));
  const cancel = await prepare({action:'cancel',id:ref.id,etag:event['@odata.etag']});
  failure = 412;
  assert.equal((await submitCalendarReview(cancel,opts)).stage,'changed');
  failure = 502;
  assert.equal((await submitCalendarReview(cancel,opts)).stage,'uncertain');
  failure = null;
  assert.equal((await submitCalendarReview(cancel,opts)).stage,'ready');
  assert.equal(writes.at(-1).method,'DELETE');
  event.isOrganizer = false;
  assert.equal((await submitCalendarReview(cancel,opts)).stage,'unsupported');
  console.log('Outlook list, approval, create, stale edit, cancellation and uncertain response passed');
}

// A new quarter must not keep following a delta URL for a past quarter.
import { MicrosoftCalendarAdapter } from '../lib/workspace/adapters/microsoft-calendar.js';
{
  let now = Date.parse('2027-01-01T00:00:00Z');
  const urls = [];
  const delta = 'https://graph.microsoft.com/v1.0/me/calendarView/delta?$deltatoken=opaque';
  const adapter = new MicrosoftCalendarAdapter({accountId:account,calendarIds:['primary'],now:()=>now,
    client:{getJson:async url => {urls.push(url);return {value:[],'@odata.deltaLink':delta};}}});
  adapter.rollingWindow = true;
  let result = await adapter.listChanges(null);
  now += 29*86400000;
  result = await adapter.listChanges(result.nextSyncState);
  assert.equal(urls[1],delta);
  now += 2*86400000;
  await adapter.listChanges(result.nextSyncState);
  const end = url=>Date.parse(new URL(url).searchParams.get('endDateTime'));
  assert.equal(end(urls[2])-end(urls[0]),31*86400000);
  console.log('Outlook advances the fixed Graph date range before the end of the quarter');
}

{
  const base = 'https://graph.microsoft.com/v1.0/me/';
  const delta = base+'calendarView/delta?$deltatoken=opaque';
  let poll = 0;
  const adapter = new MicrosoftCalendarAdapter({accountId:account,client:{getJson:async url=>{
    const path = new URL(url).pathname;
    if (path.endsWith('/me/calendars')) return {value:[{id:'A',isDefaultCalendar:true},{id:'B'}]};
    if (path.endsWith('/me/calendarView/delta')) return {value:poll?[]:[{id:'first'}],'@odata.deltaLink':delta};
    assert.equal(path,'/v1.0/me/calendars/B/calendarView');
    if (poll===2) return {};
    if (poll) return {value:[]};
    if (url.endsWith('skip=2')) return {value:[{id:'third'}]};
    return {value:[{id:'second'}],'@odata.nextLink':base+'calendars/B/calendarView?skip=2'};
  }}});
  adapter.rollingWindow = true;
  const first = await adapter.listChanges(null);
  assert.deepEqual(first.items.map(x=>x.id),['first','second','third']);
  poll++;
  const next = await adapter.listChanges(first.nextSyncState);
  assert.deepEqual(next.items.map(x=>x.id),['second','third']);
  assert.ok(next.items.every(x=>x['@removed']));
  poll++;
  await assert.rejects(adapter.listChanges(next.nextSyncState),/Incomplete calendar view/);
  console.log('Outlook secondary calendars, pagination, withdrawals and incomplete response passed');
}
