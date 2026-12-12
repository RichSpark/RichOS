const test=require('node:test'),assert=require('node:assert/strict');
const {fixture}=require('./connect-fixture.cjs');
const {join}=require('node:path');
test('signed host enrolls once, retrieves only its token and cannot impersonate another host', async t => {
  const f=await fixture(t), a=await f.identity(), b=await f.identity();
  let response=await f.send(await a.request('POST','/v1/hosts'));
  assert.equal(response.status,200); const first=await response.json(); assert.equal(first.phase,'active');
  assert(!JSON.stringify(first).includes('token'));
  response=await f.send(await a.request('POST','/v1/hosts')); assert.equal(response.status,200);
  assert.equal(f.tunnels.size,1); assert.equal(f.dns.size,1);
  assert.equal((await f.send(await b.request('POST','/v1/host/token'))).status,404);
  const token=await (await f.send(await a.request('POST','/v1/host/token'))).json();
  assert.equal(token.token,'scoped-token-for-'+a.id); assert(!JSON.stringify(token).includes(f.env.CF_API_TOKEN));
  assert.equal((await f.send(await b.request('POST','/v1/hosts'))).status,200);
  const second=await (await f.send(await b.request('GET','/v1/host'))).json(); assert.notEqual(second.endpoint,first.endpoint);
});

test('service signatures bind method, path, body, timestamp and a single-use nonce', async t => {
  const f=await fixture(t), a=await f.identity();
  const enroll=await a.request('POST','/v1/hosts');
  assert.equal((await f.send(enroll.clone())).status,200);
  assert.equal((await f.send(enroll)).status,409);
  for(const mode of ['method','path','body','key','signature']) {
    const good=await a.request('POST','/v1/host/token');
    const headers=new Headers(good.headers);
    if(mode==='key') headers.set('x-richos-key',(await f.identity()).publicKey);
    if(mode==='signature') headers.set('x-richos-signature','a'.repeat(86));
    const bad=new Request('https://connect.example.com'+(mode==='path'?'/v1/hosts':'/v1/host/token'),{method:mode==='method'?'DELETE':'POST',headers,body:mode==='body'?'{}':''});
    assert.equal((await f.send(bad)).status,404,mode);
  }
  assert.equal((await f.send(await a.request('GET','/v1/host','',{time:1790036000000}))).status,404);
});

test('no admission step: a new Mac enrolls, disables and re-enables on its own signed requests (CEO 2026-10-06)', async t => {
  // "Nothing is in a private pilot." The uploaded bindings carry no admission switch and the
  // schema no admission table, so this runs on exactly what is deployed.
  const f=await fixture(t), a=await f.identity();
  assert.equal(f.env.ENROLLMENT_OPEN,undefined,'the deployed bindings have no admission switch');
  let reply=await f.send(await a.request('POST','/v1/hosts'));
  assert.equal(reply.status,200); assert.equal((await reply.json()).phase,'active');
  assert.equal((await f.send(await a.request('DELETE','/v1/host'))).status,200);
  reply=await f.send(await a.request('POST','/v1/hosts'));
  assert.equal(reply.status,200); const view=await reply.json();
  assert.equal(view.phase,'active'); assert.equal(view.generation,2); assert.equal(f.tunnels.size,1);
  // The lifecycle itself takes no admission option, and enable succeeds without one.
  const { transition }=await import('../service/connect/lifecycle.mjs');
  assert.equal((await f.send(await a.request('DELETE','/v1/host'))).status,200);
  assert.equal((await transition(f.store,f.provider,a.id,'enable','example.com')).phase,'active');
  assert.equal(await f.store.statement("SELECT name FROM sqlite_master WHERE name='allowed_hosts'").first(),null,
    'the schema still creates an admission table');
});

test('capacity stays bounded, and a full service answers capacity_reached, never an admission', async t => {
  const f=await fixture(t), a=await f.identity(), b=await f.identity();
  f.env.HOST_CAPACITY='1000';
  assert.equal((await f.send(await a.request('GET','/v1/host'))).status,404,'a Worker configured for 1000 hosts serves requests');
  f.env.HOST_CAPACITY='1';
  assert.equal((await f.send(await a.request('POST','/v1/hosts'))).status,200);
  const full=await f.send(await b.request('POST','/v1/hosts'));
  assert.equal(full.status,503); assert.deepEqual(await full.json(),{error:'capacity_reached'});
  assert.equal(f.tunnels.size,1); assert.equal(await f.store.get(b.id),null);
});

for(const stage of ['create','configure','dns']) test(`provisioning recovers after lost ${stage} response without duplicate resources`, async t => {
  const f=await fixture(t), a=await f.identity(); f.fail(stage);
  assert.equal((await f.send(await a.request('POST','/v1/hosts'))).status,503);
  assert.equal((await f.store.get(a.id)).phase,'pending');
  await f.reconcile();
  assert.equal((await f.store.get(a.id)).phase,'active');
  assert.equal(f.tunnels.size,1); assert.equal(f.dns.size,1);
});

test('disable survives provider failure, denies tokens immediately and reconciles before reenabling', async t => {
  const f=await fixture(t), a=await f.identity();
  const old=await (await f.send(await a.request('POST','/v1/hosts'))).json();
  f.fail('remove'); assert.equal((await f.send(await a.request('DELETE','/v1/host'))).status,503);
  assert.equal((await f.send(await a.request('POST','/v1/host/token'))).status,410);
  await f.reconcile(); assert.equal(f.tunnels.size,0); assert.equal(f.dns.size,0);
  const next=await (await f.send(await a.request('POST','/v1/hosts'))).json();
  assert.equal(next.generation,2); assert.notEqual(next.endpoint,old.endpoint);
});

test('an expired lease cannot write or release its replacement', async t => {
  const f=await fixture(t), a=await f.identity();
  await f.send(await a.request('POST','/v1/hosts'));
  const old=await f.store.lease(a.id); assert(old);
  assert.equal(await f.store.lease(a.id),null);
  f.advance(120001); const next=await f.store.lease(a.id); assert(next);
  await assert.rejects(f.store.write(a.id,old,{desired:0}),/lease_lost/);
  await f.store.release(a.id,old); assert.equal((await f.store.get(a.id)).lease_id,next);
});

test('device registration is host-owned and generation-bound; disable clears it', async t => {
  const f=await fixture(t), a=await f.identity();
  await f.send(await a.request('POST','/v1/hosts'));
  assert.equal((await f.send(await a.request('PUT','/v1/host/device',JSON.stringify({generation:2,deviceKeyHash:'c'.repeat(64)})))).status,400);
  assert.equal((await f.send(await a.request('PUT','/v1/host/device',JSON.stringify({generation:1,deviceKeyHash:'c'.repeat(64)})))).status,200);
  assert.equal((await f.store.get(a.id)).device_key_hash,'c'.repeat(64));
  await f.send(await a.request('DELETE','/v1/host'));
  assert.equal((await f.store.get(a.id)).device_key_hash,null);
});

test('closed route surface, body limits and rate limits do not reach the provider', async t => {
  const f=await fixture(t);
  for(const path of ['/api/messages','/v1/host?auth=secret','/admin']) assert.equal((await f.send(new Request('https://connect.example.com'+path))).status,404);
  assert.equal((await f.send(new Request('http://connect.example.com/v1/hosts',{method:'POST'}))).status,400);
  assert.equal((await f.send(new Request('https://connect.example.com/v1/hosts',{method:'POST',body:'x'.repeat(9000)}))).status,413);
  f.env.REQUEST_LIMIT.limit=async()=>({success:false});
  assert.equal((await f.send(new Request('https://connect.example.com/v1/hosts',{method:'POST'}))).status,429);
  assert.equal(f.calls.length,0);
});

test('new-Mac setup is limited per address per 24 hours, kept as a keyed hash, and an existing Mac keeps working', async t => {
  // A fresh key never meets the per-identity limit, so without this one address could take the
  // whole HOST_CAPACITY. Three setups per address in any 24 hours, counted in setup_marks.
  const f=await fixture(t), macs=[];
  for(let i=0;i<5;i++) macs.push(await f.identity());
  const [a,b,c,d,e]=macs, home={headers:{'cf-connecting-ip':'203.0.113.7'}}, elsewhere={headers:{'cf-connecting-ip':'198.51.100.9'}};
  assert.equal((await f.send(await a.request('POST','/v1/hosts','',home))).status,200);
  assert.equal((await f.send(await b.request('POST','/v1/hosts','',home))).status,200);
  assert.equal((await f.send(await c.request('POST','/v1/push/hosts','',home))).status,200,'push-only setup counts too');
  const refused=await f.send(await d.request('POST','/v1/hosts','',home));
  assert.equal(refused.status,429); assert.deepEqual(await refused.json(),{error:'setup_limit_reached'});
  assert.equal((await f.send(await d.request('POST','/v1/push/hosts','',home))).status,429);
  assert.equal(await f.store.get(d.id),null); assert.equal(f.tunnels.size,2,'a refused setup reaches no provider');
  assert.equal((await f.send(await e.request('POST','/v1/hosts','',elsewhere))).status,200,'another address has its own count');
  // Macs already set up: status, token, device, push, disable and re-enable all still work.
  const marks=async()=>(await f.store.statement('SELECT address_hash,at FROM setup_marks').all()).results;
  const before=(await marks()).length;
  assert.equal((await f.send(await a.request('GET','/v1/host','',home))).status,200);
  assert.equal((await f.send(await a.request('POST','/v1/host/token','',home))).status,200);
  assert.equal((await f.send(await a.request('PUT','/v1/host/device',JSON.stringify({generation:1,deviceKeyHash:'d'.repeat(64)}),home))).status,200);
  assert.equal((await f.send(await a.request('POST','/v1/push/hosts','',home))).status,200);
  assert.equal((await f.send(await a.request('DELETE','/v1/host','',home))).status,200);
  assert.equal((await f.send(await a.request('POST','/v1/hosts','',home))).status,200,'re-enabling a Mac is not a setup');
  assert.equal((await marks()).length,before,'only a request that creates a host leaves a mark');
  // The address is stored only as a keyed one-way hash: not the address, not its plain SHA-256.
  const { digest }=await import('../service/connect/auth.mjs'), rows=await marks();
  assert.equal(rows.length,4); assert.equal(new Set(rows.map(r=>r.address_hash)).size,2);
  for(const row of rows) {
    assert.match(row.address_hash,/^[a-f0-9]{64}$/);
    for(const ip of ['203.0.113.7','198.51.100.9']) assert.notEqual(row.address_hash,await digest(ip));
  }
  assert(!JSON.stringify(await f.store.statement('SELECT * FROM setup_marks').all()).includes('203.0.113'));
  // 24 hours later the marks are gone, deleted by the scheduled run, and the address may set up again.
  f.advance(86_400_000); await f.reconcile();
  assert.equal((await marks()).length,0,'no mark outlives its 24 hours');
  assert.equal((await f.send(await d.request('POST','/v1/hosts','',home))).status,200);
});

test('provider adapter fixes the loopback origin and refuses deletion of another DNS target', async () => {
  const { Provider }=await import('../service/connect/provider.mjs');
  const calls=[];
  const host={id:'a'.repeat(32),generation:1,tunnel_id:'owned',hostname:'c-owned.example.com'};
  let unrelated=false;
  const provider=new Provider({CF_API_TOKEN:'secret',CF_ACCOUNT_ID:'account',CF_ZONE_ID:'zone'},async (url,options)=>{
    calls.push({url,options});
    let result={id:'owned',name:'richos-'+host.id+'-g1'};
    if(url.includes('dns_records?')) result=[{id:'dns',type:'CNAME',content:unrelated?'someone-else.cfargotunnel.com':'owned.cfargotunnel.com'}];
    return Response.json({success:true,result});
  });
  await provider.configure(host);
  const config=JSON.parse(calls.find(call=>call.options.method==='PUT').options.body);
  assert.equal(config.config.ingress[0].service,'http://127.0.0.1:18443');
  assert.equal(config.config.ingress[1].service,'http_status:404');
  unrelated=true; await assert.rejects(provider.remove(host),/resource_conflict/);
  assert(!calls.some(call=>call.options.method==='DELETE'));
});

test('managed artifact preserves only server secrets and packages the tested service modules', async () => {
  const { managedArtifact } = await import('../cli/connect.mjs');
  const profile = { accountId:'a'.repeat(32),zoneId:'b'.repeat(32),databaseId:crypto.randomUUID(),domain:'example.com',capacity:10 };
  const artifact = managedArtifact(profile);
  assert.equal(artifact.metadata.main_module,'connect-worker.mjs');
  assert.deepEqual(artifact.metadata.keep_bindings,['secret_text']);
  assert.equal(artifact.metadata.bindings.find(row=>row.name==='ENROLLMENT_OPEN'),undefined,'no admission switch is uploaded');
  assert.equal(artifact.metadata.bindings.find(row=>row.name==='DB').id,profile.databaseId);
  assert.equal(artifact.modules.length,8); // schema 3 adds connect/fcm.mjs
  assert(artifact.modules.every(row=>/^[a-f0-9]{64}$/.test(row.sha256)));
  // The 10-host lifetime ceiling was the private pilot (CEO 2026-10-06); the profile's number is 1000.
  assert.equal(managedArtifact({...profile,capacity:1000}).metadata.bindings.find(row=>row.name==='HOST_CAPACITY').text,'1000');
  assert.throws(()=>managedArtifact({...profile,capacity:0}),/capacity/);
  assert.throws(()=>managedArtifact({...profile,domain:'https://example.com'}),/Invalid/);
});

test('deploy applies the schema, uploads the exact modules keeping the secrets, and reads back bindings, hashes and health', async () => {
  const { deploy, managedArtifact } = await import('../cli/connect.mjs');
  const profile = { accountId:'a'.repeat(32),zoneId:'b'.repeat(32),databaseId:'11111111-2222-3333-4444-555555555555',domain:'example.com',worker:'richos-connect',capacity:1000 };
  const artifact = managedArtifact(profile), seen = [], statements = [];
  const secrets = [{name:'CF_API_TOKEN',type:'secret_text'},{name:'APNS_SANDBOX_KEY',type:'secret_text'}];
  let uploaded = null, subdomain, schedules, tamper = false; const salts = [];
  const ok = result => new Response(JSON.stringify({success:true,result}));
  const fake = async (url, init = {}) => {
    const path = url.replace(`https://api.cloudflare.com/client/v4/accounts/${profile.accountId}`,''), method = init.method || 'GET';
    seen.push(`${method} ${path.startsWith('/d1/') ? '/d1/query' : path}`);
    if (path.endsWith('/query')) { statements.push(JSON.parse(init.body).sql); return ok([{success:true,results:[],meta:{changes:0}}]); }
    if (path === '/workers/scripts/richos-connect/settings') return ok({ bindings: uploaded
      ? [...artifact.metadata.bindings, ...secrets] : [{name:'ENROLLMENT_OPEN',type:'plain_text',text:'false'}, ...secrets], logpush:false, tail_consumers:[] });
    if (path.endsWith('/deployments')) return ok({deployments:[{versions:[{version_id:uploaded?'new':'old',percentage:100}]}]});
    if (method === 'PUT' && path === '/workers/scripts/richos-connect') { uploaded = init.body; return ok({id:'richos-connect'}); }
    if (method === 'PUT' && path === '/workers/scripts/richos-connect/secrets') {
      const secret = JSON.parse(init.body); salts.push(secret.text); secrets.push({name:secret.name,type:secret.type}); return ok({});
    }
    if (path.endsWith('/subdomain')) { subdomain = JSON.parse(init.body); return ok({}); }
    if (path.endsWith('/schedules')) { schedules = JSON.parse(init.body); return ok({}); }
    if (path.endsWith('/content/v2')) {
      const form = new FormData();
      for (const m of artifact.modules) form.append(m.name, new Blob([tamper && m.name === 'connect/store.mjs' ? m.source + ' ' : m.source]), m.name);
      return new Response(form);
    }
    if (path === '/workers/domains?service=richos-connect') return ok([{hostname:'connect.example.com'}]);
    if (url === 'https://connect.example.com/healthz') return new Response(JSON.stringify({service:'richos-connect',protocol:1,ready:true}));
    return new Response('{}',{status:404});
  };
  const result = await deploy(profile, { token:'t', fetch:fake });
  assert(statements.length >= 5 && statements.every(sql => /^CREATE (TABLE|INDEX) IF NOT EXISTS/.test(sql)), 'only the idempotent schema runs');
  assert(seen.indexOf('POST /d1/query') < seen.indexOf('PUT /workers/scripts/richos-connect'), 'the schema goes before the upload');
  assert.deepEqual(JSON.parse(await uploaded.get('metadata').text()), artifact.metadata);
  for (const m of artifact.modules) assert.equal(await uploaded.get(m.name).text(), m.source);
  assert(![...uploaded.keys()].some(k => /TOKEN|KEY$/.test(k)), 'no secret goes into the upload');
  assert.deepEqual(subdomain, {enabled:false,previews_enabled:false});
  assert.deepEqual(schedules, [{cron:'*/5 * * * *'}]);
  assert.deepEqual(result.secretsKept, ['APNS_SANDBOX_KEY','CF_API_TOKEN','SETUP_SALT']);
  assert.equal(salts.length, 1); assert.match(salts[0], /^[A-Za-z0-9_-]{43}$/, 'the setup-count key is 32 random bytes');
  assert(seen.indexOf('PUT /workers/scripts/richos-connect/secrets') < seen.indexOf('PUT /workers/scripts/richos-connect'), 'the key exists before the code that needs it');
  assert(!JSON.stringify(result).includes(salts[0]), 'the key is never printed');
  assert(result.bindings.includes('HOST_CAPACITY=1000') && !result.bindings.some(b => b.startsWith('ENROLLMENT_OPEN')));
  assert.equal(result.previous, 'old@100%'); assert.equal(result.version, 'new@100%');
  assert.equal(result.health['connect.example.com'].ready, true);
  uploaded = null; tamper = true;
  await assert.rejects(deploy(profile, { token:'t', fetch:fake }), /connect\/store\.mjs read back as/);
  assert.equal(salts.length, 1, 'an installed key is kept, never replaced');
  await assert.rejects(deploy({...profile, worker:undefined}, { token:'t', fetch:fake }), /names no Worker/);
});

test('provider uses Worker-compatible manual redirects and rejects redirect responses', async () => {
  const { Provider } = await import('../service/connect/provider.mjs');
  const provider = new Provider({CF_API_TOKEN:'fixture'}, async (_url, options) => {
    assert.equal(options.redirect, 'manual');
    return new Response('', {status:302,headers:{location:'https://unrelated.example'}});
  });
  await assert.rejects(provider.api('/fixture'), /provider_unavailable/);
});

test('isolated host CLI signs control requests and keeps scoped credentials out of its result', async t => {
  const { lab } = await import('../dev/connect-lab.mjs');
  const { authenticate } = await import('../service/connect/auth.mjs');
  const fs = require('node:fs');
  const dir = require('./storage.cjs').createScratch('connect-host');
  t.after(() => fs.rmSync(dir,{recursive:true,force:true}));
  const identity = await lab('lab-identity',dir);
  assert.equal((await lab('lab-identity',dir)).id,identity.id);
  const transport = async (url, options) => {
    const request = new Request(url,options);
    const auth = await authenticate(request,options.body || '');
    assert.equal(auth.id,identity.id);
    return Response.json({id:identity.id,generation:1,enabled:options.method!=='DELETE',phase:'active',
      endpoint:`https://c-${identity.id}-g1.richos.ceo`,...(url.endsWith('/token')?{token:'scoped-fixture-token'}:{})});
  };
  const result = await lab('lab-enable',dir,transport);
  assert(!JSON.stringify(result).includes('scoped-fixture-token'));
  assert.equal(fs.statSync(join(dir,'tunnel-token')).mode & 0o777,0o600);
  await lab('lab-disable',dir,transport);
  assert(!fs.existsSync(join(dir,'tunnel-token')));
  await assert.rejects(lab('lab-identity','relative-lab-directory'),/storage path must be absolute/);
});



test('obsolete notification route names stay closed', async t => {
  const f=await fixture(t), a=await f.identity();
  for(const [method,path] of [['PUT','/v1/host/notification-device'],['POST','/v1/host/notifications'],['DELETE','/v1/host/notification-device']]) {
    assert.equal((await f.send(await a.request(method,path,'{}'))).status,404);
  }
  assert.equal(f.tunnels.size,0);
});
