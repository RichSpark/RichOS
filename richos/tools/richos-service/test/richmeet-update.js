import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import {after, test} from 'node:test';
import {fileURLToPath} from 'node:url';
import {GOOGLE_SCOPES} from '../lib/config.js';
import {submitCalendarReview} from '../lib/workspace/calendar-event.js';
import {memorySecretBackend} from '../lib/workspace/keychain.js';
import {calendarService,eventScope} from '../lib/workspace/richbrief.js';
import {outlookManager,outlookManage} from '../lib/workspace/richbrief-microsoft.js';
import {TokenManager} from '../lib/workspace/token-manager.js';

// Use the installed engine layout. No browser, system credentials or external requests.
const root = fs.mkdtempSync(path.join(os.tmpdir(),'meet-update-'));
after(()=>fs.rmSync(root,{recursive:true,force:true}));
fs.mkdirSync(path.join(root,'scripts'));
fs.copyFileSync(new URL('../../../engine/scripts/richmeet.mjs',import.meta.url),path.join(root,'scripts/richmeet.mjs'));
fs.mkdirSync(path.join(root,'service'));
fs.symlinkSync(fileURLToPath(new URL('../../',import.meta.url)),path.join(root,'service/tools'));
const {meeting} = await import(path.join(root,'scripts/richmeet.mjs'));
const link = 'https://meet.richos.ceo/example/qqqqq-wwwwww';
const reference = 'a'.repeat(32);
const day = 86400000;
const now = Math.floor(Date.now()/1000)*1000;
const iso = t=>new Date(t).toISOString();
const move = {start:iso(now+3*day).replace('.000Z','Z'),end:iso(now+3*day+3600000).replace('.000Z','Z')};
const write = (file,obj)=>fs.writeFileSync(file,JSON.stringify(obj));

function fixture(vendor, {days=2, crowded=false, guests=[], organizer=true, writable=true,
    location=link, draft=false, fail}={}) {
  const base = fs.mkdtempSync(path.join(root,'case-'));
  const state = process.env.RICHOS_APP_STATE = path.join(base,'state');
  const scope = process.env.RICHOS_APP_SCOPE = path.join(base,'scope');
  write(scope,{version:1,actions_allowed:true,binding:{audience:'ceo',entity_id:'co',thread_id:'chat',turn_id:'one'},
    user_instruction:{sha256:'abc',ledger_ref:'ledger:chat:one'}});
  const dir = path.join(state,'richmeet');
  fs.mkdirSync(dir,{recursive:true,mode:0o700});
  const start = now+days*day, end = start+1800000;
  const record = {id:'one',link,title:'Planning',host:'Taylor',guests:['Lee Park'],start:iso(start),final:end};
  write(path.join(dir,reference),record);
  const read = ()=>JSON.parse(fs.readFileSync(path.join(dir,reference)));
  const attempts = [], writes = [], ranges = [], active = ['one'];
  const send = async (op,data)=>{
    if (op === 'list') return {active};
    attempts.push([op,data.id]);
    assert.equal(data.id,'one');
    if (op === 'details') return {version:2,final:read().final,draft,
      cards:{host:{name:record.host,title:read().title},a:{name:'Lee Park'}}};
    if (op==='cancel' && fail==='running') throw Object.assign(Error(),{code:'RICHMEET_IN_PROGRESS'});
    if (op==='move' && fail==='limit') throw Object.assign(Error('Choose an end date within 18 months.'),{failure:'request'});
    if (op==='move' && fail==='lost') throw new TypeError('fetch failed');
    writes.push(op);
    if (op==='publish') return {path:new URL(link).pathname};
    if (op==='move') return {final:data.final};
    assert.equal(op,'cancel');
    return {};
  };
  const zone = path.join(base,'richbrief-calendars','1');
  const account = 'host@example.org', clientId='example';
  const backend = memorySecretBackend(), service = calendarService(zone);
  const token = {accessToken:'fixture',accessTokenExpiresAt:now+day};
  const config = {clientId,accounts:[{accountId:account}],tenant:'common'};
  const apple = vendor==='apple', outlook = vendor==='outlook';
  if (vendor) {
    fs.mkdirSync(zone,{recursive:true});
    write(path.join(base,'meeting-notes.json'),{help:{calendarSlot:1,calendarOff:false,calendarCanEdit:writable}});
    if (apple) {
      const event = {id:'a'.repeat(64),etag:'b'.repeat(64),title:'Different',location,start,end,
        attendees:guests.map(email=>({email})),author:{},editable:!guests.length,onTarget:true};
      write(path.join(zone,'_apple_calendar.json'),{stage:'ready',accountId:account,target:'local',
        writable,fetchedAt:now,events:[event]});
    } else if (outlook) {
      write(path.join(zone,'_oauth_client_microsoft.json'),config);
      outlookManager({backend,service,account,clientId}).save({...token,scope:outlookManage,richbriefPermission:outlookManage});
    } else {
      write(path.join(zone,'_oauth_client.json'),config);
      new TokenManager({backend,service,accountId:account,config}).save({...token,scope:GOOGLE_SCOPES.calendar+' '+eventScope});
    }
  }
  const time = t=>({dateTime:iso(t),timeZone:'UTC'});
  const event = {id:'event',start:time(start),end:time(end),...(outlook ?
    {'@odata.etag':'W/"v1"',subject:'Different',isOrganizer:organizer,type:'singleInstance',location:{displayName:location},
      attendees:guests.map(address=>({emailAddress:{address}}))} :
    {etag:'"v1"',summary:'Different',organizer:{self:organizer},location,attendees:guests.map(email=>({email}))})};
  const http = async (url,init)=>{
    const query = new URL(url).searchParams;
    if (fail==='offline') throw new TypeError('fetch failed');
    if (query.has(outlook?'startDateTime':'timeMin')) {
      const from = Date.parse(query.get(outlook?'startDateTime':'timeMin'));
      const to = Date.parse(query.get(outlook?'endDateTime':'timeMax'));
      ranges.push([from,to]);
      const rows = from<end && to>start ? [event] : [];
      if (fail==='duplicate' && rows.length) rows.push({...event,id:'duplicate'});
      if (crowded) for (let i=1;i<=100;i++) {
        const at = start-i*60000;
        if (at+60000>from && at<to) rows.unshift({...event,id:'before'+i,location:'Room',start:time(at),end:time(at+60000)});
      }
      const more = rows.length>100 || fail==='incomplete';
      return Response.json(outlook ? {value:rows.slice(0,100),'@odata.nextLink':more?'next':undefined} :
        {items:rows.slice(0,100),nextPageToken:more?'next':undefined});
    }
    assert.ok(url.includes('/events/event'));
    if (init.method) writes.push(init.method);
    if (init.method==='DELETE') return new Response(null,{status:204});
    return Response.json(event);
  };
  const client = (op,input)=>meeting(op,input,send,undefined,undefined,{backend,http});
  const update = input=>client('update',{match:{guest:'lee'},...input});
  const review = result=>{
    assert.equal(result.stage,'review');
    assert.match(result.control,/^`brief-calendar [a-f0-9]{64}`$/);
    const file = path.join(state,'calendar-reviews',result.control.slice(16,-1)+'.json');
    return JSON.parse(fs.readFileSync(file));
  };
  const press = row=>submitCalendarReview(row,{backend,http,meeting:client});
  return {update,review,press,attempts,writes,ranges,read,record,dir,active};
}

for (const vendor of ['google','outlook','apple']) test(vendor+' prepares a linked card and waits for approval',async()=>{
  const cancel = vendor==='outlook';
  const f = fixture(vendor,{days:cancel?45:2,crowded:vendor==='google',guests:cancel?['lee@example.org']:[]});
  const changes = cancel ? {cancel:true} : vendor==='apple' ? move : {title:'Studio',...move};
  const result = await f.update(changes);
  const card = f.review(result);
  assert.equal(result.reference,reference);
  assert.equal(card.request.richmeet,link);
  assert.equal(card.proposal.richmeet.title,'Planning');
  assert.equal(card.request.action,cancel?'cancel':'edit');
  if (!cancel) assert.equal(card.request.start,move.start);
  if (cancel) {
    assert.deepEqual(result.guests,f.record.guests);
    assert.deepEqual(result.eventGuests,['lee@example.org']);
  }
  if (vendor!=='apple') assert.equal(f.ranges.length,2);
  assert.deepEqual(f.read(),f.record);
  assert.deepEqual(f.writes,[]); // Dismissing the card never submits it.
  assert.equal((await f.press(card)).stage,vendor==='apple'?'apply-apple':'ready');
  assert.deepEqual(f.writes,cancel?['cancel','DELETE']:vendor==='apple'?['move']:['publish','move','PATCH']);
});

for (const [vendor,options,reason] of [
  ['apple',{days:100},'outside-window'],['google',{fail:'duplicate'},'multiple-events'],
  ['google',{writable:false},'read-only'],['apple',{guests:['lee@example.org']},'apple-guests'],
  ['outlook',{organizer:false},'other-organizer'],['google',{organizer:false},'other-organizer']
]) test(vendor+' '+reason+' waits for onlyCall',async()=>{
  const f = fixture(vendor,options);
  assert.deepEqual(await f.update({cancel:true}),{stage:'event-cannot-be-changed',reason,reference});
  assert.deepEqual(f.read(),f.record);
  assert.deepEqual(f.writes,[]);
  assert.deepEqual(await f.update({match:{reference},cancel:true,onlyCall:true}),
    {stage:'updated',reference,event:'only-call',canceled:true,guests:f.record.guests});
  assert.deepEqual(f.writes,['cancel']);
});

test('disconnected or no exact link applies only the requested changes',async()=>{
  for (const vendor of [undefined,'google']) {
    const f = fixture(vendor,{location:link+'x'});
    const result = await f.update({match:{link},title:'Studio',...move});
    assert.deepEqual(result,{stage:'updated',reference,event:vendor?'none':'no-calendar',meeting:{reference,link,title:'Studio',host:'Taylor',guests:['Lee Park'],
      start:iso(Date.parse(move.start)),end:iso(Date.parse(move.end))}});
    assert.deepEqual(f.writes,['publish','move']);
  }
});

test('intersect clues, exclude inactive calls and ask on ambiguity',async()=>{
  const f = fixture();
  const second = {...f.record,id:'two',link:link+'x',title:'Review'};
  write(path.join(f.dir,'b'.repeat(32)),second);
  f.active.push('two');
  const result = await f.update({cancel:true});
  assert.equal(result.stage,'candidates');
  assert.deepEqual(result.meetings.map(m=>m.title).sort(),['Planning','Review']);
  const miss = await f.update({match:{guest:'Sam',title:'Planning'},cancel:true});
  assert.equal(result.matched,true);
  assert.deepEqual(miss,{...result,matched:false});
  assert.deepEqual(f.writes,[]);
  f.active.pop();
  assert.equal((await f.update({match:{title:'planning',guest:'Lee'},title:'New'})).meeting.title,'New');
  assert.deepEqual(f.writes,['publish']);
});

for (const [match,record] of [
  [{title:'the Acme call'},{title:'Acme: kickoff'}],
  [{title:'budget'},{title:'Budget, hiring'}],
  [{title:'Planning video meeting'},{}],
  [{guest:"O'Brien"},{guests:['Sám O’Brien']}],
  [{guest:'OBRIEN'},{guests:['Sam O’Brien']}],
  [{guest:'my call with Jose'},{guests:['José Ruiz']}],
  [{guest:'Marcus'},{title:'Marcus catch-up',guests:[]}],
  [{title:'my video call with Lee'},{}],
  [{title:'review quarterly'},{title:'Quarterly – budget review'}],
  [{link:link.slice(8)},{}],
]) test('ordinary clues select the meeting '+JSON.stringify({match,record}),async()=>{
  const f = fixture();
  write(path.join(f.dir,reference),{...f.record,...record});
  assert.equal((await f.update({match,...move})).stage,'updated');
  assert.deepEqual(f.writes,['move']);
});

test('unmatched clues return even a sole active call without acting on it',async()=>{
  const f = fixture('google');
  write(path.join(f.dir,reference),{...f.record,title:'Video call with Lee'});
  for (const match of [{guest:'Sam'},{title:'my call with Sam'},{guest:'Leena'},{guest:'Lee Jones'},
    {link:link+'x'},{reference:'b'.repeat(32)},{title:'!!!'}]) {
    const result = await f.update({match,cancel:true});
    assert.equal(result.stage,'candidates',JSON.stringify(match));
    assert.equal(result.matched,false);
    assert.deepEqual(result.meetings.map(m=>m.reference),[reference]);
  }
  f.active.length = 0;
  const empty = await f.update({match:{guest:'Sam'},cancel:true});
  assert.equal(empty.stage,'refused');
  assert.match(empty.reason,/active meeting/);
  assert.deepEqual(f.ranges,[]);
  assert.deepEqual(f.writes,[]);
});

test('word matching returns only the fitting candidates, including title-only guests',async()=>{
  const f = fixture();
  for (const [id,title] of [['two','Lee: catch-up'],['three','Sam']]) {
    write(path.join(f.dir,id.padEnd(32,'x')),{...f.record,id,link:link+id,title,guests:[]});
    f.active.push(id);
  }
  const r = await f.update({match:{guest:'lee'},cancel:true});
  assert.equal(r.stage,'candidates');
  assert.equal(r.matched,true);
  assert.deepEqual(r.meetings.map(m=>m.title).sort(),['Lee: catch-up','Planning']);
  assert.deepEqual(f.writes,[]);
});

// For a unique match the first call has a linked event. Inspect the
// unsubmitted review. A miss must be safe even without a calendar.
const sam = 'Sam Jones', lee = 'Lee Park';
const budget = ['Quarterly budget review',sam], review = ['Review',lee];
const company = [['Catch-up',lee],['Acme',sam]];
for (const [label,calls,match,expected,change={cancel:true}] of [
  ['separate title and guest',[budget,review],{title:'budget review',guest:'Sam'},'review'],
  ['guest in title clue',[budget,review],{title:'budget review with Sam'},'review'],
  ['unmatched word and shared guest',[[budget[0],lee],review],{title:'budget review session',guest:'Lee'},'miss'],
  ['guest and company on different calls',company,{guest:'Lee from Acme'},'miss'],
  ['move with guest and company on different calls',company,{guest:'Lee from Acme'},'miss',move],
  ['contradictory guest',[['Planning',lee]],{title:'my planning call with Sam'},'miss'],
  ['missing part of title',[['Planning',lee]],{title:'Budget planning'},'miss'],
  ['full title before shorter neighbor',[['Budget planning',sam],['Planning',lee]],{title:'Budget planning'},'review'],
  ['generic title',[['Video call',lee],['Planning',sam]],{title:'Video call'},'review'],
  ['surname missing',[['Planning','Lee']],{guest:lee},'miss'],
  ['surname missing in both fields',[['Lee: planning','Lee']],{guest:lee},'miss'],
  ['normalized title before longer title',[['Búdget: planning',sam],['Budget planning weekly',lee]],{title:'Budget PLANNING'},'review'],
  ['exact guest before longer guest',[['Budget','Lee'],['Planning',lee]],{guest:'Lee'},'review'],
  ['exact title with contradictory guest',[['Planning',lee],['Other',sam]],{title:'Planning',guest:'Sam'},'miss'],
  ['exact ties exclude partial matches',[['Review',sam],review,['Budget review',lee]],{title:'review'},'tie'],
]) test('selection: '+label,async()=>{
  const f = fixture(expected==='review' ? 'google' : undefined);
  const records = calls.map(([title,guest],i)=>{
    const ref = 'abc'[i].repeat(32);
    const id = ['one','two','three'][i];
    const file = path.join(f.dir,ref);
    const row = {...f.record,id,title,guests:[guest],link:i ? link.slice(0,-1)+'abc'[i] : link};
    if (i) f.active.push(id);
    write(file,row);
    return {file,row,ref};
  });
  const result = await f.update({match,...change});
  assert.deepEqual(f.attempts,[]);
  assert.deepEqual(f.writes,[]);
  for (const {file,row} of records) assert.deepEqual(JSON.parse(fs.readFileSync(file)),row);
  if (expected==='review') {
    assert.equal(result.reference,reference);
    assert.equal(f.review(result).request.richmeet,link);
  } else {
    assert.equal(result.stage,'candidates');
    assert.equal(result.matched,expected==='tie');
    const candidates = expected==='tie' ? records.slice(0,2) : records;
    assert.deepEqual(result.meetings.map(m=>m.reference).sort(),candidates.map(r=>r.ref));
    assert.deepEqual(f.ranges,[]);
  }
});

test('refuse running cancellation and preserve the call',async()=>{
  const f = fixture(undefined,{fail:'running'});
  assert.deepEqual(await f.update({cancel:true}),{stage:'refused',reference,reason:'The meeting is in progress. End it from the host page.'});
  assert.deepEqual(f.read(),f.record);
  const {recent} = await meeting('diagnostics',{});
  assert.deepEqual(recent.at(-1).slice(1,4),['update','cancel','refused']);
  assert.equal(recent.at(-1)[5],'in_progress');
  assert.ok(!JSON.stringify(recent).includes('Planning'));
});

test('incomplete reads, drafts and invalid requests do not authorize writes',async()=>{
  for (const fail of ['offline','incomplete','draft']) {
    const f = fixture('google',{fail,location:'Room',draft:true});
    const refusal = await f.update({title:'New'});
    assert.equal(refusal.stage,'refused');
    assert.equal(refusal.reference,reference);
    assert.deepEqual(f.writes,[]);
  }
  const f = fixture();
  for (const input of [{title:'New',start:move.start},{cancel:true,title:'New'},{cancel:true,onlyCall:'yes'},
    {match:{typo:'Sam'},cancel:true},{title:'New',start:move.end,end:move.start}]) {
    assert.equal((await f.update(input)).stage,'refused');
  }
  assert.deepEqual(f.writes,[]);
});

test('never claim success if the move reply was lost after a rename',async()=>{
  const f = fixture(undefined,{fail:'lost'});
  const result = await f.update({title:'Studio',...move});
  assert.equal(result.stage,'refused');
  assert.match(result.reason,/renamed.*move/i);
  assert.equal(result.reference,reference);
  assert.deepEqual(f.writes,['publish']);
});

test('a linked rename does not move the event and only the button applies it',async()=>{
  const f = fixture('google');
  const card = f.review(await f.update({match:{title:'Planning'},title:'Studio'}));
  assert.deepEqual(card.request,{action:'edit',title:'Studio',id:'event',etag:'"v1"',richmeet:link});
  assert.deepEqual(f.writes,[]);
  assert.deepEqual(f.read(),f.record);
  assert.equal((await f.press(card)).stage,'ready');
  assert.deepEqual(f.writes,['publish','PATCH']);
  assert.equal(f.read().title,'Studio');
});

test('a linked cancellation still checks for a running call at approval',async()=>{
  const f = fixture('google',{fail:'running'});
  const card = f.review(await f.update({cancel:true}));
  assert.equal((await f.press(card)).stage,'call-running');
  assert.deepEqual(f.read(),f.record);
  assert.deepEqual(f.writes,[]);
});

test('a complete second read with no link permits cancellation',async()=>{
  const f = fixture('google',{days:45,location:link+'?extra'});
  assert.deepEqual(await f.update({match:{},cancel:true}),{stage:'updated',reference,event:'none',canceled:true,guests:['Lee Park']});
  assert.equal(f.ranges.length,2);
  assert.deepEqual(f.writes,['cancel']);
});

test('definite refusals retain their reason and any completed rename',async()=>{
  for (const rename of [false,true]) {
    const f = fixture(undefined,{fail:'limit'});
    const result = await f.update(rename ? {...move,title:'Studio'} : move);
    assert.equal(result.stage,'refused');
    assert.equal(result.reason,(rename?'The meeting was renamed. ':'')+'Choose an end date within 18 months.');
    assert.equal(result.reference,reference);
    assert.deepEqual(f.writes,rename?['publish']:[]);
  }
});
