const test=require('node:test'),assert=require('node:assert/strict');
const {fixture}=require('./connect-fixture.cjs');
async function setup(t,route='connect') {
 const f=await fixture(t),id=await f.identity();
 Object.assign(f.env,{APNS_TEAM_ID:'A123456789',APNS_SANDBOX_KEY_ID:'B123456789',APNS_SANDBOX_KEY:'server-secret',APNS_TOPICS:'dev.richos.mobile.integration'});
 assert.equal((await f.send(await id.request('POST',route==='connect'?'/v1/hosts':'/v1/push/hosts'))).status,200);
 const deviceHash='a'.repeat(64),event={eventRef:'b'.repeat(64),threadRef:'c'.repeat(64),revision:1,deviceHash};
 if(route==='connect')assert.equal((await f.send(await id.request('PUT','/v1/host/device',JSON.stringify({generation:1,deviceKeyHash:deviceHash})))).status,200);
 const registration={revision:1,generation:1,deviceHash,token:'d'.repeat(64),topic:'dev.richos.mobile.integration',environment:'sandbox',route};
 const send=(path,data,method='POST')=>id.request(method,path,JSON.stringify(data)).then(f.send);
 assert.equal((await send('/v1/push/device',registration,'PUT')).status,200);
 return {...f,id,event,registration,sendRequest:f.send,send};
}
test('APNs jobs are authenticated, content-free, deduplicated and bound to the registered phone',async t=>{
 const f=await setup(t);
 assert.equal((await f.send('/v1/push/events',f.event)).status,202);assert.equal(f.pushes.length,1);
 assert.equal((await f.send('/v1/push/events',f.event)).status,202);assert.equal(f.pushes.length,1);
 assert.equal((await f.send('/v1/push/events',{...f.event,threadRef:'e'.repeat(64)})).status,409);
 assert.equal((await f.send('/v1/push/events',{...f.event,text:'private'})).status,400);
 assert.equal((await f.send('/v1/push/events',{...f.event,deviceHash:'e'.repeat(64)})).status,409);
 const other=await f.identity();assert.equal((await f.sendRequest(await other.request('POST','/v1/push/events',JSON.stringify(f.event)))).status,404);
});
test('token rotation and stale registration cannot deliver old queued notifications',async t=>{
 const f=await setup(t);f.pushOutcome('retry');
 assert.equal((await f.send('/v1/push/events',f.event)).status,202);
 assert.equal((await f.send('/v1/push/device',{...f.registration,revision:2,token:'e'.repeat(64)},'PUT')).status,200);
 assert.equal((await f.send('/v1/push/device',f.registration,'PUT')).status,409);
 f.advance(300000);await f.reconcile();assert.equal(f.pushes.length,1);
 assert.equal((await f.send('/v1/push/events',f.event)).status,409);
});
test('revocation and provider invalid-token responses delete tokens and pending work',async t=>{
 const f=await setup(t);f.pushOutcome('invalid');await f.send('/v1/push/events',f.event);
 assert.equal((await f.store.statement('SELECT token FROM push_bindings WHERE host_id=?',f.id.id).first()).token,null);
 assert.equal((await f.send('/v1/push/events',f.event)).status,409);
 assert.equal((await f.send('/v1/push/device',{...f.registration,revision:2},'PUT')).status,200);
 f.pushOutcome('retry');await f.send('/v1/push/events',{...f.event,revision:2});
 await f.sendRequest(await f.id.request('DELETE','/v1/host'));
 f.advance(300000);await f.reconcile();assert.equal(f.pushes.length,2);
 assert.equal((await f.store.statement('SELECT token FROM push_bindings WHERE host_id=?',f.id.id).first()).token,null);
});
test('a push outage of hours delays a notification, never drops it, and it expires after six hours',async t=>{
 const f=await setup(t);f.pushOutcome('retry');await f.send('/v1/push/events',f.event);
 // Five hours of outage on a scheduler that runs every minute: retried every 15 minutes at most.
 for(let n=0;n<300;n++){f.advance(60000);await f.reconcile();}
 assert(f.pushes.length>=20 && f.pushes.length<=24,'attempts: '+f.pushes.length);
 assert.equal((await f.store.statement('SELECT state FROM push_jobs').first()).state,'pending');
 // The service is back: the next retry delivers it, and the sent job is kept one hour for dedupe.
 f.pushOutcome('sent');for(let n=0;n<15;n++){f.advance(60000);await f.reconcile();}
 assert.equal((await f.store.statement('SELECT state FROM push_jobs').first()).state,'sent');
 assert.equal((await f.send('/v1/push/events',f.event)).status,202);const sent=f.pushes.length;
 f.advance(3600000);await f.reconcile();assert.equal((await f.store.statement('SELECT count(*) AS n FROM push_jobs').first()).n,0);
 assert.equal(f.pushes.length,sent,'a repeat of a sent notification is never sent again');
 // A notice that never gets through is gone six hours after the Mac handed it over.
 f.pushOutcome('retry');await f.send('/v1/push/events',{...f.event,eventRef:'e'.repeat(64)});
 f.advance(6*3600000);await f.reconcile();assert.equal((await f.store.statement('SELECT count(*) AS n FROM push_jobs').first()).n,0);
});
test('a reply that arrives while the scheduled retry holds the lease is answered 503, so the Mac keeps it and nothing queued is lost',async t=>{
 // Review rv-20261212T180246Z-153bc168-26f9, P1: a 409 made the Mac re-register, which deletes every queued job.
 const f=await setup(t);f.pushOutcome('retry');
 assert.equal((await f.send('/v1/push/events',f.event)).status,202);
 const lease=await f.store.lease(f.id.id);
 const busy=await f.send('/v1/push/events',{...f.event,eventRef:'e'.repeat(64)});
 assert.equal(busy.status,503);assert.deepEqual(await busy.json(),{error:'busy'});assert.equal(busy.headers.get('retry-after'),'5');
 assert.equal((await f.store.statement('SELECT count(*) AS n FROM push_jobs').first()).n,1,'the queued job is still there');
 await f.store.release(f.id.id,lease);
 assert.equal((await f.send('/v1/push/events',{...f.event,eventRef:'e'.repeat(64)})).status,202,'the Mac\'s next pass delivers it');
 assert.equal((await f.store.statement('SELECT count(*) AS n FROM push_jobs').first()).n,2);
});
test('one run sends at most HOST_SENDS to a Mac, so its sends end inside the lease and are never sent twice',async t=>{
 // Review rv-20261212T180246Z-153bc168-26f9, P2.
 const {HOST_SENDS}=await import('../service/connect/notifications.mjs');
 const f=await setup(t);f.pushOutcome('sent');
 for(let i=0;i<10;i++) await f.store.statement('INSERT INTO push_jobs(host_id,event_ref,thread_ref,revision,expires_at,next_at) VALUES(?,?,?,1,?,0)',f.id.id,String(i).repeat(64),'c'.repeat(64),1790037000000+3600000).run();
 f.advance(60000);await f.reconcile();assert.equal(f.pushes.length,HOST_SENDS);
 f.advance(60000);await f.reconcile();assert.equal(f.pushes.length,10);
 assert.equal(new Set(f.pushes.map(p=>p.job.event_ref)).size,10,'each sent once');
});
test('the every-minute expiry and the due list are index searches, never a read of every job',async t=>{
 const f=await setup(t);
 for(const [sql,index] of [['DELETE FROM push_jobs WHERE expires_at<=?','push_jobs_expiry'],["SELECT host_id FROM push_jobs WHERE state='pending' AND next_at<=? ORDER BY next_at LIMIT 200",'push_jobs_due']]) {
  const plan=JSON.stringify((await f.store.statement('EXPLAIN QUERY PLAN '+sql,0).all()).results);
  assert.match(plan,new RegExp('USING (COVERING )?INDEX '+index),plan);
 }
});
test('a run stops sending to a push service after three retries in a row and leaves the rest first in line',async t=>{
 const f=await setup(t);
 const macs=[];for(let i=0;i<6;i++){const m=await f.identity();assert.equal((await f.sendRequest(await m.request('POST','/v1/push/hosts','',{headers:{'cf-connecting-ip':'198.51.100.'+i}}))).status,200);macs.push(m);}
 for(const m of macs){
  await f.store.statement('INSERT INTO push_bindings(host_id,revision,device_hash,token,environment,topic,route,generation,updated_at) VALUES(?,1,?,?,?,?,?,1,0)',m.id,'a'.repeat(64),'d'.repeat(64),'sandbox','dev.richos.mobile.integration','tailnet').run();
  await f.store.statement('INSERT INTO push_jobs(host_id,event_ref,thread_ref,revision,expires_at,next_at) VALUES(?,?,?,1,?,0)',m.id,'b'.repeat(64),'c'.repeat(64),1790037000000+6*3600000).run();
 }
 f.pushOutcome('retry');f.advance(60000);await f.reconcile();
 assert.equal(f.pushes.length,3,'three sends, then APNs is taken as down for this run');
 assert.equal((await f.store.statement('SELECT count(*) AS n FROM push_jobs WHERE attempts=0').first()).n,3,'the rest are untouched');
 f.pushOutcome('sent');f.advance(60000);await f.reconcile();
 assert.equal((await f.store.statement("SELECT count(*) AS n FROM push_jobs WHERE state='sent'").first()).n,3,'the untouched ones go first once APNs answers');
 assert.equal((await f.store.statement('SELECT count(*) AS n FROM hosts WHERE lease_id IS NOT NULL').first()).n,0);
});
test('Tailscale users can opt into hosted alerts without allocating a tunnel',async t=>{
 const f=await setup(t,'tailnet');assert.equal(f.tunnels.size,0);assert.equal(f.dns.size,0);
 await f.send('/v1/push/events',f.event);assert.equal(f.pushes.length,1);
 assert.equal((await f.send('/v1/push/device',{...f.registration,revision:2,environment:'production'},'PUT')).status,400);
 assert.equal((await f.send('/v1/push/device',{...f.registration,revision:2,topic:'unapproved'},'PUT')).status,400);
});
test('APNs signs only the chosen environment and sends a generic alert with opaque references',async()=>{
 const {APNs}=await import('../service/connect/apns.mjs');
 const keys=await crypto.subtle.generateKey({name:'ECDSA',namedCurve:'P-256'},true,['sign','verify']);
 const key=Buffer.from(await crypto.subtle.exportKey('pkcs8',keys.privateKey)).toString('base64');let request;
 const env={APNS_TEAM_ID:'A123456789',APNS_SANDBOX_KEY_ID:'B123456789',APNS_SANDBOX_KEY:key,APNS_TOPICS:'dev.richos.mobile.integration'};
 const provider=new APNs(env,{now:()=>1790000000000,fetchImpl:async(url,options)=>{request={url,options};return new Response('',{status:200})}});
 assert.equal((await provider.send({host_id:'a'.repeat(32),token:'d'.repeat(64),environment:'sandbox',topic:env.APNS_TOPICS},{event_ref:'b'.repeat(64),thread_ref:'c'.repeat(64),expires_at:1790003600000})).outcome,'sent');
 assert.match(request.url,/^https:\/\/api.sandbox.push.apple.com\/3\/device\/[a-f0-9]+$/);
 const token=request.options.headers.authorization.slice(7),[header,payload,signature]=token.split('.');
 assert.equal(await crypto.subtle.verify({name:'ECDSA',hash:'SHA-256'},keys.publicKey,Buffer.from(signature,'base64url'),Buffer.from(header+'.'+payload)),true);
 assert.deepEqual(JSON.parse(Buffer.from(payload,'base64url')),{iss:env.APNS_TEAM_ID,iat:1790000000});
 assert.equal(JSON.parse(request.options.body).aps.alert.body,'Rich has replied.');
 assert.equal(request.options.redirect,'manual');assert.equal(request.options.headers['apns-topic'],env.APNS_TOPICS);
 assert(!request.options.body.includes('private'));assert(!request.options.body.includes(key));
 const preview={v:1,nonce:'a'.repeat(16),body:'b'.repeat(100)};
 await provider.send({host_id:'a'.repeat(32),token:'d'.repeat(64),environment:'sandbox',topic:env.APNS_TOPICS},{event_ref:'b'.repeat(64),thread_ref:'c'.repeat(64),expires_at:1790003600000,preview:JSON.stringify(preview)});
 const sealed=JSON.parse(request.options.body);assert.deepEqual(sealed.preview,preview);assert.equal(sealed.aps['mutable-content'],1);assert.equal(sealed.aps.alert.body,'Rich has replied.');
});
test('default provider transport calls global fetch with its native receiver',async()=>{
 const {APNs}=await import('../service/connect/apns.mjs');const original=globalThis.fetch;
 try {
  globalThis.fetch=function(){assert.equal(this,globalThis,'Worker fetch must not receive the APNs adapter as its receiver');return Promise.resolve(Response.json({reason:'BadDeviceToken'},{status:400}));};
  const provider=new APNs({APNS_TEAM_ID:'A123456789',APNS_SANDBOX_KEY_ID:'B123456789',APNS_SANDBOX_KEY:'fixture',APNS_TOPICS:'dev.richos.mobile.integration'});provider.token=async()=> 'signed-fixture';
  const result=await provider.send({token:'a'.repeat(64),environment:'sandbox',topic:'dev.richos.mobile.integration'},{event_ref:'b'.repeat(64),expires_at:Date.now()+1000});assert.equal(result.outcome,'invalid');
 }finally{globalThis.fetch=original;}
});

test('provider retains only bounded ciphertext and refuses plaintext preview fields',async t=>{
 const f=await setup(t),preview={v:1,nonce:'a'.repeat(16),body:'b'.repeat(100)};
 assert.equal((await f.send('/v1/push/events',{...f.event,preview})).status,202);
 assert.equal(f.pushes.length,1);assert.equal(f.pushes[0].job.preview,JSON.stringify(preview));
 assert.equal((await f.send('/v1/push/events',{...f.event,preview:{...preview,body:'c'.repeat(100)}})).status,409);
 for(const invalid of [{text:'private'}, {...preview,body:'a'.repeat(1400)}, {...preview,nonce:'short'}, {...preview,v:2}]) {
  assert.equal((await f.send('/v1/push/events',{...f.event,preview:invalid})).status,400);
 }
});
