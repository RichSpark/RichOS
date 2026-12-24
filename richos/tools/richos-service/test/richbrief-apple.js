import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import {prepareCalendarEvent,submitCalendarReview} from '../lib/workspace/calendar-event.js';
import {memorySecretBackend} from '../lib/workspace/keychain.js';

const root = fs.mkdtempSync(path.join(os.tmpdir(),'apple-'));
try {
  const env = {RICHOS_APP_SCOPE:path.join(root,'scope.json'),RICHOS_APP_STATE:path.join(root,'state'),RICHOS_CALENDAR_CORPUS:root};
  const zone = path.join(root,'richbrief-calendars','1');
  fs.mkdirSync(zone,{recursive:true});
  fs.writeFileSync(env.RICHOS_APP_SCOPE,JSON.stringify({version:1,actions_allowed:true,binding:{
    audience:'ceo',thread_id:'chat',turn_id:'one',entity_id:'co'},user_instruction:{sha256:'abc',ledger_ref:'ledger:chat:one'}}));
  const access = edit => fs.writeFileSync(path.join(root,'meeting-notes.json'),
    JSON.stringify({help:{calendarSlot:1,calendarOff:false,calendarCanEdit:edit}}));
  const now = Date.now();
  const ref = {id:'a'.repeat(64),etag:'b'.repeat(64)};
  const row = {...ref,title:'Board',location:'Room',start:now+60000,end:now+120000,attendees:[],author:{},editable:true,onTarget:true};
  const save = extra => fs.writeFileSync(path.join(zone,'_apple_calendar.json'),JSON.stringify({
    stage:'ready',accountId:'On My Mac · Work',target:'abc',writable:true,fetchedAt:now,events:[row],...extra}));
  const opts = {env,backend:memorySecretBackend()};
  const run = r=>prepareCalendarEvent(r,opts);
  const interval = {start:new Date(now).toISOString().slice(0,19)+'Z',end:new Date(now+3600000).toISOString().slice(0,19)+'Z'};
  const create = {action:'create',title:'Appointment',...interval};
  save({});
  access(false);
  assert.equal((await run({action:'list',...interval})).events[0].id,ref.id);
  assert.equal((await run(create)).stage,'read-only');
  access(true);
  assert.equal((await run({action:'list',...interval})).canInvite,false);
  {
    const link = 'https://meet.richos.ceo/alex/tg5b4-7kf9mx';
    save({events:[{...row,location:link}]});
    const actions = [];
    const linked = {...opts,meeting:async op=>{
      if (op === 'list') return {meetings:[{link,title:row.title}]};
      actions.push(op);
      return {canceled:true};
    }};
    const plan = await prepareCalendarEvent({...ref,action:'cancel',richmeet:link},linked);
    assert.equal(plan.stage,'review');
    const pending = JSON.parse(fs.readFileSync(path.join(env.RICHOS_APP_STATE,'calendar-reviews',plan.control.split(' ')[1].slice(0,-1)+'.json')));
    save({writable:false});
    assert.equal((await submitCalendarReview(pending,linked)).stage,'read-only');
    assert.deepEqual(actions,[]);
    save({events:[{...row,location:link}]});
    assert.equal((await submitCalendarReview(pending,linked)).stage,'apply-apple');
    assert.deepEqual(actions,['cancel']);
    save({});
  }
  const invite = await run({...create,guests:['guest@example.org']});
  assert.equal(invite.stage,'review');
  const invited = JSON.parse(fs.readFileSync(path.join(env.RICHOS_APP_STATE,'calendar-reviews',invite.control.split(' ')[1].slice(0,-1)+'.json')));
  assert.deepEqual(invited.proposal.inviteInCalendar,['guest@example.org']);
  assert.deepEqual(invited.proposal.guests,[]);
  assert.deepEqual(invited.proposal.event.guests,[]);
  const short = await run({...create,start:'2027-02-02T10:00+01:00',end:'2027-02-02T11:00+01:00'});
  assert.equal(short.stage,'review');
  const raw = fs.readFileSync(path.join(env.RICHOS_APP_STATE,'calendar-reviews',short.control.split(' ')[1].slice(0,-1)+'.json'));
  const reviewed = JSON.parse(raw).proposal.event;
  assert.equal(reviewed.start,'2027-02-02T09:00:00.000Z');
  assert.equal(reviewed.end,'2027-02-02T10:00:00.000Z');
  assert.equal((await run(create)).stage,'review');
  const edit = await run({action:'edit',title:'New title',...ref});
  assert.equal(edit.stage,'review');
  const file = path.join(env.RICHOS_APP_STATE,'calendar-reviews',edit.control.split(' ')[1].slice(0,-1)+'.json');
  const record = JSON.parse(fs.readFileSync(file));
  assert.equal(record.proposal.vendor,'apple');
  assert.equal(record.proposal.event.location,row.location);
  assert.equal((await submitCalendarReview(record,opts)).stage,'changed');
  assert.equal((await run({action:'cancel',...ref})).stage,'review');
  save({events:[{...row,editable:false}]});
  assert.equal((await run({action:'cancel',...ref})).stage,'unsupported');
  save({stage:'expired'});
  assert.equal((await run(create)).stage,'unavailable');
  console.log('Apple Calendar snapshot, guest restrictions, review-only service and revoked access passed');
} finally { fs.rmSync(root,{recursive:true,force:true}); }
