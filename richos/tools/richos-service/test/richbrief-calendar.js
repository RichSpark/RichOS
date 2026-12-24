import { calendarEvent, prepareCalendarEvent, submitCalendarReview } from '../lib/workspace/calendar-event.js';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { desktopCalendarCommand } from '../lib/workspace/richbrief.js';
import { memorySecretBackend } from '../lib/workspace/keychain.js';
import { GOOGLE_SCOPES } from '../lib/config.js';

const root = fs.mkdtempSync(path.join(os.tmpdir(), 'richbrief-calendar-'));
const clientFile = path.join(root, 'fixture.json');
const backend = memorySecretBackend();
const account = 'morgan@northstar.example';
const events = [];
const granted = GOOGLE_SCOPES.calendar+' https://www.googleapis.com/auth/calendar.events.owned';
let callback, failure, reply, rejected, requested;
const api = async (url, opts) => {
  const u = new URL(url);
  requested.push(u.pathname);
  if (u.hostname === 'oauth2.googleapis.com') {
    const body = new URLSearchParams(opts.body);
    assert(body.get('code_verifier'));
    assert.equal(body.get('code'), 'fixture-code');
    return Response.json({ access_token: 'fixture-access', refresh_token: 'fixture-refresh', scope: failure === 'both' ? granted : failure === 'write-only' ? granted.split(' ')[1] : failure === 'extra' ? granted+' unexpected' : GOOGLE_SCOPES.calendar });
  }
  assert.equal(opts.headers.authorization, 'Bearer fixture-access');
  if (u.pathname.endsWith('/calendars/primary')) return Response.json({ id: failure === 'unknown' ? null : account });
  if (failure === 'expired') return new Response('', { status: 401 });
  if (failure === 'offline') throw new Error('network unavailable');
  if (u.pathname.endsWith('/calendarList')) return Response.json({ items: [{ id: 'primary' }] });
  assert(u.pathname.endsWith('/primary/events'));
  return Response.json({ items: [], nextSyncToken: 'opaque' });
};
const openBrowser = url => {
  const q = new URL(url).searchParams;
  assert.equal(q.get('scope'), ['both','partial','write-only','extra'].includes(failure) ? granted : GOOGLE_SCOPES.calendar);
  assert.equal(q.get('code_challenge_method'), 'S256');
  assert.match(q.get('prompt'), /select_account/);
  assert(!url.includes('fixture-secret'));
  if (failure === 'browser') return false;
  const target = q.get('redirect_uri');
  assert.equal(new URL(target).hostname, '127.0.0.1');
  if (failure === 'idle') return true;
  callback = (async () => {
    const stale = await fetch(target + '?error=access_denied&state=old');
    assert.equal(stale.status, 400);
    const expired = await stale.text();
    assert.match(expired, /This request is no longer active/);
    assert.match(expired, /Nothing changed/);
    const response = await fetch(target + '?state=' + q.get('state') +
      (failure === 'denied' ? '&error=access_denied' : '&code=fixture-code'));
    reply = await response.text();
    assert.match(reply, /href="richos-calendar:\/\/return"/);
    assert.match(reply, /Back to RichBrief/);
    assert.match(reply, failure === 'denied' ? /Access not allowed/ : /Go back to RichBrief to finish/);
    assert(!reply.includes(account) && !reply.includes(q.get('state')));
    assert.equal(response.headers.get('cache-control'), 'no-store');
    assert.equal(response.headers.get('referrer-policy'), 'no-referrer');
    const cleanup = 'history.replaceState(null,"",location.pathname)';
    const hash = createHash('sha256').update(cleanup).digest('base64');
    assert(reply.includes(`<script>${cleanup}</script>`));
    assert.equal(response.headers.get('content-security-policy').split('; ').find(s => s.startsWith('script-src')),
      `script-src 'sha256-${hash}'`);
    assert(!/fixture-|terminal|is connected/.test(reply));
  })().catch(err => { rejected = err; });
  return true;
};
async function run(slot, connect, fault, expected, options = {}) {
  requested = [];
  events.length = 0;
  failure = fault;
  const result = await desktopCalendarCommand({ zone: path.join(root, slot), connect, clientFile, ...options, manageEvents: ['both','partial','write-only','extra'].includes(fault),
    backend, emit: event => events.push(event), openBrowser, http: api, timeoutMs: fault === 'idle' ? 30 : 5000 });
  await callback;
  if (rejected) throw rejected;
  if (expected === 'ready') assert.equal(result.canEdit, fault === 'both');
  assert.equal(result.stage, expected, JSON.stringify({ result, requested, events }));
  assert(!JSON.stringify([events, result]).includes('fixture-'));
  if (expected === 'ready') {
    assert.equal(result.account, account);
    assert.equal(result.calendarInstances.length, 1);
    assert.deepEqual(result.calendarRecovery, []);
  }
  console.log('PASS', slot, connect ? 'connect' : 'check', fault, expected);
}
try {
  fs.writeFileSync(clientFile, JSON.stringify({ installed: { client_id: 'fixture-client', client_secret: 'fixture-secret' } }));
  for (const reason of ['timeout', 'canceled']) {
    let target;
    const controller = new AbortController();
    const result = await desktopCalendarCommand({
      connect: true, zone: path.join(root, 'late'), clientFile, backend, controller,
      timeoutMs: 100, lateMs: 2000, http: api,
      openBrowser(url) {
        const q = new URL(url).searchParams;
        target = q.get('redirect_uri') + '?state=' + q.get('state') + '&code=too-late';
        if (reason === 'canceled') controller.abort('canceled');
        return true;
      },
    });
    assert.equal(result.stage, reason);
    const late = await fetch(target);
    assert.equal(late.status, 410);
    const html = await late.text();
    assert(html.includes(reason === 'timeout' ? 'This request timed out' : 'This request was canceled'));
    assert(!html.includes('too-late'));
    assert.equal(backend._map.size, 0);
    console.log('PASS late reply', reason);
  }
  await run('a', true, 'browser', 'nobrowser');
  await run('a', true, 'idle', 'timeout');
  await run('a', true, 'denied', 'denied');
  assert.match(reply, /Nothing was connected/);
  await run('a', true, 'denied', 'denied', { changing: true });
  assert.match(reply, /The account didn’t change/);
  await run('a', true, 'denied', 'denied', { changing: true, changeAccess: true });
  assert.match(reply, /Access didn’t change/);
  await run('only', true, 'write-only', 'noread');
  await run('extra', true, 'extra', 'denied');
  await run('a', true, 'unknown', 'failed');
  assert(!fs.existsSync(path.join(root, 'a', '_oauth_client.json')));
  await run('a', false, 'offline', 'failed');
  await run('a', false, 'empty', 'ready');
  assert(!requested.includes('/token'));
  const saved = fs.readFileSync(path.join(root, 'a', '_oauth_client.json'), 'utf8');
  assert(!/fixture-(?:secret|access|refresh)/.test(saved));
  await run('b', true, 'offline', 'failed');
  await run('b', false, 'expired', 'expired');
  await run('a', false, 'empty', 'ready');
  assert.equal(fs.readFileSync(path.join(root, 'a', '_oauth_client.json'), 'utf8'), saved);
  await run('c', true, 'empty', 'ready');
  assert.deepEqual(events.map(e => e.stage), ['waiting', 'checking', 'staged', 'checking']);
  // Exercise the delivered action with the same isolated credentials as Calendar Connect.
  const slot = '18446744073709551610';
  const corpus = path.join(root, 'corpus');
  const zone = path.join(root, 'richbrief-calendars', slot);
  const { upgradeCalendar } = await import('../lib/workspace/richbrief.js');
  const old = path.join(root,'legacy',slot);
  await run(path.relative(root,old),true,'both','ready');
  fs.mkdirSync(zone,{recursive:true});
  const previous = fs.readFileSync(path.join(old,'_oauth_client.json'),'utf8');
  assert.equal(upgradeCalendar(old,zone,memorySecretBackend()),false);
  assert.deepEqual(fs.readdirSync(zone),[]);
  assert.equal(upgradeCalendar(old,zone,backend),true);
  assert.deepEqual(fs.readdirSync(zone),['_oauth_client.json']);
  assert.equal(fs.readFileSync(path.join(old,'_oauth_client.json'),'utf8'),previous);
  assert.equal(upgradeCalendar(old,zone,backend),false);
  await run(path.relative(root, zone), false, 'both', 'ready');
  for (const name of fs.readdirSync(zone)) {
    if (name !== '_oauth_client.json') fs.rmSync(path.join(zone,name),{recursive:true});
  }
  await run(path.relative(root, zone), false, 'both', 'ready');
  console.log('PASS local upgrade and reconnect without copying any events or repeating consent');
  const marker = path.join(root,'meeting-notes.json');
  const selected = '{"help":{"calendarOff":false,"calendarCanEdit":true,"calendarSlot":'+slot+'}}';
  fs.writeFileSync(marker,selected);
  const env = { RICHOS_APP_SCOPE:path.join(root,'scope.json'), RICHOS_APP_STATE:path.join(root,'engine-state'),
    RICHOS_CALENDAR_CORPUS:corpus };
  const scope = {version:1, binding:{audience:'ceo',turn_id:'one',thread_id:'chat',entity_id:'company'},actions_allowed:true,user_instruction:{sha256:'abc',ledger_ref:'ledger:chat:one'}};
  const save = s => fs.writeFileSync(env.RICHOS_APP_SCOPE,JSON.stringify(s));
  save(scope);
  const time = {start:'2027-03-01T10:00:00Z',end:'2027-03-01T11:00:00Z'};
  const create = {action:'create',title:'Board meeting',location:'https://meet.richos.ceo/alex/tg5b4-7kf9mx',...time,guests:['dana@example.test']};
  const original = {id:'abc123',etag:'"123"',start:{dateTime:time.start},end:{dateTime:time.end},
    summary:'Planning',organizer:{self:true,email:account}};
  const reference = {id:original.id,etag:original.etag};
  const edit = {action:'edit',...reference,title:'Planning update'};
  const cancel = {action:'cancel',...reference};
  let mode, stored;
  const writes=[];
  const opts = {env,backend, approve:async()=>true,
    http:async (url,init) => {
      assert.equal(init.redirect,'error');
      const u=new URL(url);
      assert.equal(u.hostname,'www.googleapis.com');
      if (mode === 'duplicate') {
        assert.equal(init.headers.authorization,'Bearer fixture-access');
        if (init.method === 'POST') return new Response(null,{status:409});
        assert.equal(init.method,undefined);
        assert.equal(u.pathname,'/calendar/v3/calendars/primary/events/'+stored.id);
        return stored.missing ? new Response(null,{status:404}) : Response.json(stored);
      }
      if (!init.method) return Response.json(u.pathname.endsWith('/events') ? {items:[original]} : original);
      writes.push({method:init.method,body:init.body && JSON.parse(init.body),headers:init.headers,url});
      if (mode==='lost') throw Error('offline');
      if (mode==='stale') return new Response(null,{status:412});
      if (init.method==='DELETE') return new Response(null,{status:204});
      return Response.json({...original,...JSON.parse(init.body)});
    }};
  const exercise = async (request,stage,override={})=>{
    const result=await calendarEvent(request,{...opts,...override});
    assert.equal(result.stage,stage,JSON.stringify(result));
    return result;
  };
  assert.equal((await exercise({action:'list',...time},'ready')).events[0].title,'Planning');
  assert.equal((await exercise({action:'list',...time},'ready')).canInvite,true);
  assert.equal(fs.existsSync(corpus),false);
  await exercise({...edit,id:'../primary'},'invalid');
  await exercise({...create,end:time.start},'invalid');
  await exercise({...create,extra:true},'invalid');
  await exercise({...edit,etag:'"987"'},'changed');
  await exercise(create,'declined',{approve:undefined});
  await exercise(edit,'declined',{approve:async()=>({approved:true})});
  await exercise(create,'declined',{approve:async proposal=>{
    assert.equal(proposal.account,account);
    assert.equal(proposal.event.title,create.title);
    assert.deepEqual(proposal.guests,create.guests);
    return false;
  }});
  save({...scope,actions_allowed:false});
  await exercise(create,'inactive');
  save({...scope,seat:'worker'});
  await exercise(create,'inactive');
  save(scope);
  await exercise(create,'inactive',{approve:async()=>{fs.writeFileSync(marker,selected.replace('false','true'));return true;}});
  fs.writeFileSync(marker,selected);
  const partial = slot.replace('610','611');
  await run(path.relative(root,zone.replace(slot,partial)),true,'partial','ready');
  fs.writeFileSync(marker,selected.replace(slot,partial));
  assert.equal((await exercise({action:'list',...time},'ready')).canInvite,false);
  for (const action of [create, edit, cancel]) await exercise(action,'read-only');
  fs.writeFileSync(marker,selected.replace('true','false'));
  assert.equal((await exercise({action:'list',...time},'ready')).canInvite,false);
  for (const action of [create, edit, cancel]) await exercise(action,'read-only');
  fs.writeFileSync(marker,selected);
  assert.equal(writes.length,0);
  assert.equal((await exercise({action:'list',...time},'ready')).account,account);
  mode='';
  const result=await exercise(create,'ready');
  assert.match(result.event.id,/^[a-f0-9]{64}$/);
  await exercise(edit,'ready');
  await exercise(cancel,'ready');
  assert.deepEqual(writes.map(x=>x.method),['POST','PATCH','DELETE']);
  assert.equal(writes[0].body.description,'Open the RichMeet link to join the video call in your browser.');
  assert.deepEqual(writes[0].body.attendees,[{email:create.guests[0]}]);
  assert.deepEqual(writes[1].body,{summary:edit.title});
  assert.equal(writes[1].headers['If-Match'],edit.etag);
  assert.equal(writes[2].headers['If-Match'],edit.etag);
  assert(writes.every(w=>w.headers.authorization==='Bearer fixture-access' && w.url.endsWith('?sendUpdates=all')));
  mode='stale';
  await exercise(edit,'changed');
  mode='lost';
  await exercise(create,'uncertain');
  assert.equal(writes.length,5);
  assert.equal(writes[4].body.id,writes[0].body.id);
  mode='duplicate';
  stored={...original,...writes[4].body,status:'confirmed',start:{dateTime:'2027-03-01T11:00:00+01:00'}};
  assert.equal((await exercise(create,'ready')).event.id,stored.id);
  const description=stored.description;
  delete stored.description;
  await exercise(create,'changed');
  stored.description=description;
  stored.attendees.unshift({email:account.toUpperCase(),self:true,organizer:true});
  assert.equal((await exercise(create,'ready')).event.id,stored.id);
  stored.attendees.push({email:'extra@example.test',organizer:true});
  await exercise(create,'changed');
  stored.attendees.pop();
  await exercise({...create,guests:['other@example.test']},'changed');
  await exercise({...create,location:'Other room'},'changed');
  for (const location of ['Other room','https://meet.richos.ceo.example/room','https://meet.richos.ceo/host#secret'])
    await exercise({...create,location},'declined',{approve:proposal=>{assert.equal(proposal.joining,undefined);return false;}});
  stored.status='cancelled';
  await exercise(create,'changed');
  stored.missing=true;
  await exercise(create,'uncertain');
  mode = undefined;
  for (const seat of ['ceo-thread:another','stu-thread:chat','worker']) {
    save({...scope,seat});
    assert.equal((await prepareCalendarEvent(edit,opts)).stage,'inactive');
  }
  save({...scope,binding:{...scope.binding,turn_id:'delegated'}});
  assert.equal((await prepareCalendarEvent(edit,opts)).stage,'inactive');
  const retry = {...scope,seat:'ceo-thread:chat',binding:{...scope.binding,turn_id:'retry'},replay_of:'one'};
  save(retry);
  const replayed = await prepareCalendarEvent(edit,opts);
  assert.equal(replayed.stage,'review');
  const retryId = replayed.control.split(' ')[1].slice(0,-1);
  const retryRecord = JSON.parse(fs.readFileSync(path.join(env.RICHOS_APP_STATE,'calendar-reviews',retryId+'.json')));
  assert.equal(retryRecord.binding.turn_id,'retry');
  assert.equal(retryRecord.instruction,scope.user_instruction.sha256);
  save({...retry,replay_of:'unrelated'});
  assert.equal((await prepareCalendarEvent(edit,opts)).stage,'inactive');
  save({...retry,binding:{...retry.binding,thread_id:'other'},seat:'ceo-thread:other'});
  assert.equal((await prepareCalendarEvent(edit,opts)).stage,'inactive');
  save({...scope,seat:'ceo-thread:chat'});
  // A matching RichMeet call must survive a dismissed review. Even the first
  // write is forbidden until the signed app submits the exact approved card.
  {
    original.location = create.location;
    const link = create.location;
    const calls = [];
    let fail = '', meetings = [{link,title:original.summary,...time}];
    const both = {...opts, meeting:async (op, input)=>{
      if (op === 'list') return {meetings};
      calls.push(op);
      if (op === 'cancel' && fail === 'running') throw Object.assign(Error(),{code:'RICHMEET_IN_PROGRESS'});
      if (op === fail) throw Error('offline');
      if (op === 'change') return {reference:'draft',browserDraft:false};
      if (op === 'publish') return {link};
      if (op === 'move') return {link,start:input.start,end:input.end};
      return {canceled:true};
    }, http:async (url, init)=>{
      if (init.method) calls.push(init.method);
      return opts.http(url,init);
    }};
    const request = {...cancel,richmeet:link};
    async function card(r){
      const result = await prepareCalendarEvent(r,both);
      assert.equal(result.stage,'review');
      const key = result.control.match(/[a-f0-9]{64}/)[0];
      return JSON.parse(fs.readFileSync(path.join(env.RICHOS_APP_STATE,'calendar-reviews',key+'.json')));
    }
    const kept = await card(request);
    assert.equal(kept.proposal.richmeet.link,link);
    assert.deepEqual(calls,[]);
    assert.notEqual((await prepareCalendarEvent({...request,richmeet:link+'z'},both)).stage,'review');
    assert.notEqual((await prepareCalendarEvent({...create,richmeet:link},both)).stage,'review');
    assert.notEqual((await prepareCalendarEvent({...edit,location:'Room 1',richmeet:link},both)).stage,'review');
    assert.equal((await submitCalendarReview({...kept,zone:'changed'},both)).stage,'changed');
    original.etag='"new"';
    assert.equal((await submitCalendarReview(kept,both)).stage,'changed');
    original.etag=cancel.etag;
    meetings[0].title='Changed in the meantime';
    assert.equal((await submitCalendarReview(kept,both)).stage,'changed');
    meetings[0].title=original.summary;
    assert.deepEqual(calls,[]);
    fail='cancel';
    assert.equal((await submitCalendarReview(kept,both)).stage,'call-unconfirmed');
    assert.deepEqual(calls.splice(0),['cancel']);
    fail='running';
    assert.equal((await submitCalendarReview(kept,both)).stage,'call-running');
    assert.deepEqual(calls.splice(0),['cancel']);
    fail='';
    assert.equal((await submitCalendarReview(kept,both)).stage,'ready');
    assert.deepEqual(calls.splice(0),['cancel','DELETE']);
    const moved = {...edit,richmeet:link,start:'2027-03-02T15:00:00Z',end:'2027-03-02T16:00:00Z'};
    const update = await card(moved);
    assert.deepEqual(calls,[]);
    assert.equal((await submitCalendarReview(update,both)).stage,'ready');
    assert.deepEqual(calls.splice(0),['change','publish','move','PATCH']);
    fail='move';
    assert.equal((await submitCalendarReview(update,both)).stage,'rename-only');
    assert.deepEqual(calls.splice(0),['change','publish','move']);
    fail='';
    mode='lost';
    assert.equal((await submitCalendarReview(kept,both)).stage,'calendar-unconfirmed');
    assert.deepEqual(calls.splice(0),['cancel','DELETE']);
    mode='stale';
    assert.equal((await submitCalendarReview(update,both)).stage,'calendar-failed');
    assert.deepEqual(calls.splice(0),['change','publish','move','PATCH']);
    mode='';
    delete original.location;
    writes.splice(5);
    console.log('PASS linked calendar review, Keep, changed call, cancellation, rename and move, partial receipts');
  }
  const prepared = await prepareCalendarEvent(edit, opts);
  assert.equal(prepared.stage,'review');
  const id = prepared.control.match(/^`brief-calendar ([0-9a-f]{64})`$/)[1];
  const record = JSON.parse(fs.readFileSync(path.join(env.RICHOS_APP_STATE,'calendar-reviews',id+'.json')));
  assert.equal(record.proposal.before.title, 'Planning');
  assert.equal(record.proposal.event.title, edit.title);
  assert.equal((await prepareCalendarEvent({...edit,approved:true},opts)).stage,'invalid');
  save({...scope,actions_allowed:false});
  assert.equal((await prepareCalendarEvent(edit,opts)).stage,'inactive');
  assert.equal((await submitCalendarReview({...record,zone:'other'},opts)).stage,'changed');
  assert.equal((await submitCalendarReview({...record,request:cancel},opts)).stage,'changed');
  fs.writeFileSync(marker,selected.replace('true','false'));
  assert.equal((await submitCalendarReview(record,opts)).stage,'read-only');
  assert.equal(writes.length,5);
  fs.writeFileSync(marker,selected);
  assert.equal((await submitCalendarReview(record,opts)).stage,'ready');
  assert.equal(writes.length,6);
  assert.equal(writes.at(-1).method,'PATCH');
  original.etag = '"456"';
  original.location = 'Room 2A';
  const stale = await submitCalendarReview(record,opts);
  assert.equal(stale.stage,'stale');
  const fresh = JSON.parse(stale.refresh);
  assert.equal(fresh.proposal.before.location,original.location);
  assert.equal(fresh.request.etag,original.etag);
  assert.equal((await submitCalendarReview({...record,zone:'other'},opts)).stage,'changed');
  assert.equal(writes.length,6);
  assert.equal((await submitCalendarReview(fresh,opts)).stage,'ready');
  assert.equal(writes.length,7);
  assert.equal(writes.at(-1).headers['If-Match'],original.etag);
  save({...scope,seat:'ceo-thread:chat'});
  fs.writeFileSync(marker,selected.replace('false','true'));
  assert.equal((await prepareCalendarEvent(edit,opts)).control,'`brief-calendar disconnected`');
  fs.writeFileSync(marker,'{');
  assert.equal((await prepareCalendarEvent(edit,opts)).stage,'unavailable');
  fs.unlinkSync(marker);
  fs.mkdirSync(marker);
  assert.equal((await prepareCalendarEvent(edit,opts)).stage,'unavailable');
  fs.rmdirSync(marker);
  assert.equal((await prepareCalendarEvent({action:'list',...time},opts)).canInvite,false);
  assert.deepEqual(await prepareCalendarEvent(edit,opts),{stage:'inactive',control:'`brief-calendar disconnected`'});
  console.log('PASS only missing calendar preferences count as disconnected on first use');
  console.log('PASS stale edit requires fresh approval, latest If-Match and disconnected guidance');
  console.log('PASS prepare-only conversation, closed turn, changed account, proposal and permission');
  console.log('PASS lost response with matching, changed, cancelled and unreadable existing events');
  console.log('PASS calendar list, create, edit, cancel, stopped grant, read-only, partial consent, approval, conflict and uncertain outcome');
} finally {
  fs.rmSync(root, { recursive: true, force: true });
}
