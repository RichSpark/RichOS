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
  assert.equal((await transition(f.store,f.provider,a.id,'enable','example.com',10)).phase,'active');
  assert.equal(await f.store.statement("SELECT name FROM sqlite_master WHERE name='allowed_hosts'").first(),null,
    'the schema still creates an admission table');
});

test('capacity counts Macs that are on: a removed Mac frees its place, push alone takes none', async t => {
  const f=await fixture(t), [a,b,c]=[await f.identity(),await f.identity(),await f.identity()];
  f.env.HOST_CAPACITY='1000';
  assert.equal((await f.send(await a.request('GET','/v1/host'))).status,404,'a Worker configured for 1000 hosts serves requests');
  f.env.HOST_CAPACITY='1';
  assert.equal((await f.send(await a.request('POST','/v1/hosts'))).status,200);
  const full=await f.send(await b.request('POST','/v1/hosts'));
  assert.equal(full.status,503); assert.deepEqual(await full.json(),{error:'capacity_reached'});
  assert.equal(await f.store.get(b.id),null,'a refused setup writes no row');
  assert.equal((await f.store.statement('SELECT count(*) AS n FROM setup_marks').first()).n,1,'and does not count against the address');
  assert.equal((await f.send(await c.request('POST','/v1/push/hosts'))).status,200,'a push-only Mac holds no tunnel or DNS record');
  await f.send(await a.request('POST','/v1/hosts'));
  assert.equal((await f.send(await a.request('PUT','/v1/host/device',JSON.stringify({generation:2,deviceKeyHash:'c'.repeat(64)})))).status,400);
  assert.equal((await f.send(await a.request('PUT','/v1/host/device',JSON.stringify({generation:1,deviceKeyHash:'c'.repeat(64)})))).status,200);
  assert.equal((await f.store.get(a.id)).device_key_hash,'c'.repeat(64));
  // Turning A off frees the one place: B sets up. Turning A on again is refused while B holds it.
  assert.equal((await f.send(await a.request('DELETE','/v1/host'))).status,200);
  assert.equal((await f.store.get(a.id)).device_key_hash,null);
  assert.equal((await f.send(await b.request('POST','/v1/hosts'))).status,200,'a removed Mac frees its place');
  const again=await f.send(await a.request('POST','/v1/hosts'));
  assert.equal(again.status,503); assert.deepEqual(await again.json(),{error:'capacity_reached'});
  const row=await f.store.get(a.id); assert.equal(row.phase,'disabled'); assert.equal(row.desired,0); assert.equal(row.lease_id,null);
  assert.equal((await f.send(await c.request('POST','/v1/hosts'))).status,503,'turning a push-only Mac on takes a place');
  assert.equal(f.tunnels.size,1); assert.equal(f.dns.size,1);
  assert.equal((await f.send(await b.request('DELETE','/v1/host'))).status,200);
  assert.equal((await f.send(await a.request('POST','/v1/hosts'))).status,200,'the place is free again');
});

test('the scheduled run reaches every host in turns, unfinished work first, however many there are', async t => {
  const f=await fixture(t); f.env.HOST_CAPACITY='100';
  const macs=[]; for(let i=0;i<25;i++) macs.push(await f.identity());
  for(const [i,m] of macs.entries()) assert.equal((await f.send(await m.request('POST','/v1/hosts','',{headers:{'cf-connecting-ip':'198.51.100.'+i}}))).status,200);
  const configure=f.provider.configure, touched=[];
  f.provider.configure=async host=>{touched.push(host.id);return configure(host);};
  const reached=new Set();
  for(let run=0;run<13;run++) {
    touched.length=0; await f.reconcile(); f.advance(300_000);
    assert(touched.length<=2,'one run checks at most 2 Macs that are on'); touched.forEach(id=>reached.add(id));
  }
  assert.equal(reached.size,25,'every Mac that is on is checked for drift within ceil(25/2) runs');
  // A removal left unfinished on the host with the highest ID is finished on the next run.
  const last=[...macs].sort((x,y)=>x.id<y.id?-1:1).at(-1);
  await f.store.statement("UPDATE hosts SET desired=0, phase='pending' WHERE id=?",last.id).run();
  await f.reconcile();
  const row=await f.store.get(last.id); assert.equal(row.phase,'disabled'); assert.equal(row.tunnel_id,null);
});

test('a lasting backlog of unfinished setups never takes every turn from the Macs that are on', async t => {
  const f=await fixture(t); f.env.HOST_CAPACITY='100';
  const ok=await f.identity();
  assert.equal((await f.send(await ok.request('POST','/v1/hosts','',{headers:{'cf-connecting-ip':'192.0.2.200'}}))).status,200);
  const create=f.provider.createTunnel; f.provider.createTunnel=async()=>{throw Error('provider_unavailable');};
  for(let i=0;i<10;i++) { const m=await f.identity(); assert.equal((await f.send(await m.request('POST','/v1/hosts','',{headers:{'cf-connecting-ip':'192.0.2.'+i}}))).status,503); }
  assert.equal((await f.store.roster()).unfinished.length,10);
  const configure=f.provider.configure; let repairs=0;
  f.provider.configure=async host=>{ if(host.id===ok.id) repairs++; return configure(host); };
  for(let run=0;run<3;run++) { await f.reconcile(); f.advance(300_000); }
  assert.equal(repairs,3,'the Mac that is on is repaired on every run while ten setups stay stuck');
  f.provider.createTunnel=create;
});

test('the scheduled run stays inside the 50 D1 queries Workers Free allows and leaves no Mac leased', async t => {
  const f=await fixture(t); f.env.HOST_CAPACITY='100';
  const macs=[]; for(let i=0;i<12;i++) { const m=await f.identity(); assert.equal((await f.send(await m.request('POST','/v1/hosts','',{headers:{'cf-connecting-ip':'198.51.100.'+i}}))).status,200); macs.push(m); }
  // Due notification retries on every Mac, so the run has more work than one invocation can hold.
  for(const m of macs) await f.store.statement(`INSERT INTO push_jobs(host_id,event_ref,thread_ref,revision,expires_at,next_at) VALUES(?,?,?,?,?,?)`,
    m.id,'e'.repeat(64),'t'.repeat(64),1,1790037000000+3_600_000,0).run();
  const db=f.env.DB, start=db.queries; db.ceiling=start+50;
  try { await f.reconcile(); } finally { db.ceiling=Infinity; }
  assert(db.queries-start<=50,'queries: '+(db.queries-start));
  assert.equal((await f.store.statement('SELECT count(*) AS n FROM hosts WHERE lease_id IS NOT NULL').first()).n,0,'every lease the run took was released');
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
  // whole HOST_CAPACITY. Ten setups per address in any 24 hours, counted in setup_marks: enough for
  // an office whose Macs share one address.
  const f=await fixture(t), macs=[]; f.env.HOST_CAPACITY='100';
  for(let i=0;i<12;i++) macs.push(await f.identity());
  const office={headers:{'cf-connecting-ip':'203.0.113.7'}}, elsewhere={headers:{'cf-connecting-ip':'198.51.100.9'}};
  for(const [i,m] of macs.slice(0,10).entries()) {
    assert.equal((await f.send(await m.request('POST',i===9?'/v1/push/hosts':'/v1/hosts','',office))).status,200,'setup '+(i+1)+' an hour apart');
    f.advance(3_600_000);
  }
  const [a]=macs, d=macs[10], e=macs[11];
  const refused=await f.send(await d.request('POST','/v1/hosts','',office));
  // The refused Mac is told the real wait: 14 hours, until the office's first setup is 24 hours old.
  assert.equal(refused.status,429); assert.deepEqual(await refused.json(),{error:'setup_limit_reached',setupsPerDay:10,retryAfterSeconds:14*3600});
  assert.equal(refused.headers.get('retry-after'),String(14*3600));
  assert.equal((await f.send(await d.request('POST','/v1/push/hosts','',office))).status,429,'push-only setup counts too');
  assert.equal(await f.store.get(d.id),null); assert.equal(f.tunnels.size,9,'a refused setup reaches no provider');
  assert.equal((await f.send(await e.request('POST','/v1/hosts','',elsewhere))).status,200,'another address has its own count');
  // Macs already set up: status, token, device, push, disable and re-enable all still work.
  const marks=async()=>(await f.store.statement('SELECT address_hash,at FROM setup_marks').all()).results;
  const before=(await marks()).length;
  assert.equal((await f.send(await a.request('GET','/v1/host','',office))).status,200);
  assert.equal((await f.send(await a.request('POST','/v1/host/token','',office))).status,200);
  assert.equal((await f.send(await a.request('PUT','/v1/host/device',JSON.stringify({generation:1,deviceKeyHash:'d'.repeat(64)}),office))).status,200);
  assert.equal((await f.send(await a.request('POST','/v1/push/hosts','',office))).status,200);
  assert.equal((await f.send(await a.request('DELETE','/v1/host','',office))).status,200);
  assert.equal((await f.send(await a.request('POST','/v1/hosts','',office))).status,200,'re-enabling a Mac is not a setup');
  assert.equal((await marks()).length,before,'only a request that creates a host leaves a mark');
  // The address is stored only as a keyed one-way hash: not the address, not its plain SHA-256.
  const { digest }=await import('../service/connect/auth.mjs'), rows=await marks();
  assert.equal(rows.length,11); assert.equal(new Set(rows.map(r=>r.address_hash)).size,2);
  for(const row of rows) {
    assert.match(row.address_hash,/^[a-f0-9]{64}$/);
    for(const ip of ['203.0.113.7','198.51.100.9']) assert.notEqual(row.address_hash,await digest(ip));
  }
  assert(!JSON.stringify(await f.store.statement('SELECT * FROM setup_marks').all()).includes('203.0.113'));
  // Expiry finds old marks through an index on the time, never by reading every mark.
  const plan=JSON.stringify((await f.store.statement('EXPLAIN QUERY PLAN DELETE FROM setup_marks WHERE at <= ?',0).all()).results);
  assert.match(plan,/USING (COVERING )?INDEX setup_marks_expiry/,plan);
  // Once the first setup is 24 hours old, its mark is gone (deleted by the scheduled run) and the
  // office may set up one more Mac.
  f.advance(86_400_000-10*3_600_000); await f.reconcile();
  assert.equal((await marks()).length,10,'the first mark does not outlive its 24 hours');
  assert.equal((await f.send(await d.request('POST','/v1/hosts','',office))).status,200);
  f.advance(86_400_000); await f.reconcile();
  assert.equal((await marks()).length,0,'no mark outlives its 24 hours');
});

test('new-Mac setups from rotating IPv6 addresses inside one /64 count as one address', async t => {
  // Review rv-20261212T164452Z-7f4b0506-3cb6, finding 1: one IPv6 subscriber holds a whole /64.
  const f=await fixture(t); f.env.HOST_CAPACITY='100';
  for(let i=0;i<10;i++) {
    const m=await f.identity();
    assert.equal((await f.send(await m.request('POST','/v1/push/hosts','',{headers:{'cf-connecting-ip':`2001:db8:5:6:${(i+1).toString(16)}::${i+7}`}}))).status,200);
  }
  const eleventh=await f.identity();
  const refused=await f.send(await eleventh.request('POST','/v1/hosts','',{headers:{'cf-connecting-ip':'2001:db8:5:6:ffff:ffff:ffff:1'}}));
  assert.equal(refused.status,429); assert.equal((await refused.json()).error,'setup_limit_reached');
  const neighbor=await f.identity();
  assert.equal((await f.send(await neighbor.request('POST','/v1/hosts','',{headers:{'cf-connecting-ip':'2001:db8:5:7::1'}}))).status,200,'the next /64 is another subscriber');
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
  assert.equal(artifact.modules.length,9); // schema 3 adds connect/fcm.mjs, then connect/limits.mjs
  assert(artifact.modules.every(row=>/^[a-f0-9]{64}$/.test(row.sha256)));
  // The 10-host lifetime ceiling was the private pilot (CEO 2026-10-06); the profile's number is 1000.
  assert.equal(managedArtifact({...profile,capacity:1000}).metadata.bindings.find(row=>row.name==='HOST_CAPACITY').text,'1000');
  assert.throws(()=>managedArtifact({...profile,capacity:0}),/capacity/);
  assert.throws(()=>managedArtifact({...profile,domain:'https://example.com'}),/Invalid/);
});

test('deploy applies the schema, uploads the exact modules keeping the secrets, and reads back bindings, hashes and health', async () => {
  const { deploy, managedArtifact } = await import('../cli/connect.mjs');
  const profile = { accountId:'a'.repeat(32),zoneId:'b'.repeat(32),databaseId:'11111111-2222-3333-4444-555555555555',domain:'example.com',worker:'richos-connect',capacity:150 };
  const zone = { name:'example.com', plan:{legacy_id:'free'}, created_on:'2026-09-22T00:04:22Z' };
  const artifact = managedArtifact(profile), seen = [], statements = [];
  const secrets = [{name:'CF_API_TOKEN',type:'secret_text'},{name:'APNS_SANDBOX_KEY',type:'secret_text'}];
  let uploaded = null, subdomain, schedules, tamper = false; const salts = [];
  let tables = ['hosts','nonces','push_bindings','push_jobs','setup_marks','_cf_KV'];
  const ok = result => new Response(JSON.stringify({success:true,result}));
  const fake = async (url, init = {}) => {
    const path = url.replace(`https://api.cloudflare.com/client/v4/accounts/${profile.accountId}`,''), method = init.method || 'GET';
    seen.push(`${method} ${path.startsWith('/d1/') ? '/d1/query' : path}`);
    if (url === `https://api.cloudflare.com/client/v4/zones/${profile.zoneId}`) return ok(zone);
    if (path.endsWith('/query')) {
      const sql = JSON.parse(init.body).sql; statements.push(sql);
      return ok([{success:true,results:/^SELECT name FROM sqlite_master/.test(sql) ? tables.map(name => ({name})) : [],meta:{changes:0}}]);
    }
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
  const changes = statements.filter(sql => !/^SELECT /.test(sql));
  assert(changes.length >= 5 && changes.every(sql => /^CREATE (TABLE|INDEX) IF NOT EXISTS|^DROP TABLE IF EXISTS allowed_hosts$/.test(sql)), 'only the idempotent schema runs');
  assert.equal(changes.at(-1), 'DROP TABLE IF EXISTS allowed_hosts', 'the private pilot\'s admission table is dropped');
  assert.deepEqual(result.tables, ['hosts','nonces','push_bindings','push_jobs','setup_marks'], 'the live tables are read back');
  assert(seen.indexOf('POST /d1/query') < seen.indexOf('PUT /workers/scripts/richos-connect'), 'the schema goes before the upload');
  assert.deepEqual(JSON.parse(await uploaded.get('metadata').text()), artifact.metadata);
  for (const m of artifact.modules) assert.equal(await uploaded.get(m.name).text(), m.source);
  assert(![...uploaded.keys()].some(k => /TOKEN|KEY$/.test(k)), 'no secret goes into the upload');
  assert.deepEqual(subdomain, {enabled:false,previews_enabled:false});
  assert.deepEqual(schedules, [{cron:'* * * * *'}], 'notification retries run every minute');
  assert.deepEqual(result.secretsKept, ['APNS_SANDBOX_KEY','CF_API_TOKEN','SETUP_SALT']);
  assert.equal(salts.length, 1); assert.match(salts[0], /^[A-Za-z0-9_-]{43}$/, 'the setup-count key is 32 random bytes');
  assert(seen.indexOf('PUT /workers/scripts/richos-connect/secrets') < seen.indexOf('PUT /workers/scripts/richos-connect'), 'the key exists before the code that needs it');
  assert(!JSON.stringify(result).includes(salts[0]), 'the key is never printed');
  assert(result.bindings.includes('HOST_CAPACITY=150') && !result.bindings.some(b => b.startsWith('ENROLLMENT_OPEN')));
  assert.deepEqual(result.capacity, { hosts:150, zoneRecords:200, reserved:50 });
  assert.equal(result.previous, 'old@100%'); assert.equal(result.version, 'new@100%');
  assert.equal(result.health['connect.example.com'].ready, true);
  // A table the schema does not create (the admission table surviving the drop) refuses the deploy.
  tables = [...tables, 'allowed_hosts'];
  await assert.rejects(deploy(profile, { token:'t', fetch:fake }), /tables read back as allowed_hosts, hosts/);
  tables = tables.filter(name => name !== 'allowed_hosts');
  uploaded = null; tamper = true;
  await assert.rejects(deploy(profile, { token:'t', fetch:fake }), /connect\/store\.mjs read back as/);
  assert.equal(salts.length, 1, 'an installed key is kept, never replaced');
  await assert.rejects(deploy({...profile, worker:undefined}, { token:'t', fetch:fake }), /names no Worker/);
  // A cap the zone cannot hold is refused before anything is uploaded (a new Free zone: 200 records).
  const uploads = seen.filter(s => s === 'PUT /workers/scripts/richos-connect').length;
  await assert.rejects(deploy({...profile, capacity:151}, { token:'t', fetch:fake }), /at most 150 Macs can be on/);
  await assert.rejects(deploy({...profile, capacity:1000}, { token:'t', fetch:fake }), /holds 200 DNS records/);
  assert.equal(seen.filter(s => s === 'PUT /workers/scripts/richos-connect').length, uploads);
  const { zoneRoom } = await import('../cli/connect.mjs');
  assert.equal(zoneRoom({plan:{legacy_id:'free'},created_on:'2024-08-31T23:59:59Z'}).room, 950);
  assert.equal(zoneRoom({plan:{legacy_id:'pro'},created_on:'2026-01-01T00:00:00Z'}).room, 3450);
  assert.throws(() => zoneRoom({name:'x.com',plan:{legacy_id:'enterprise'}}), /no known DNS record quota/);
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
  // A push-only setup's refusal comes back as it was said, with its wait, for a live proof to show.
  const refused = await lab('lab-push-setup',dir,async (url,options) => {
    assert.equal((await authenticate(new Request(url,options),options.body)).id,identity.id); assert(url.endsWith('/v1/push/hosts'));
    return Response.json({error:'setup_limit_reached',setupsPerDay:10,retryAfterSeconds:3600},{status:429,headers:{'Retry-After':'3600'}});
  });
  assert.deepEqual(refused,{status:429,retryAfter:'3600',error:'setup_limit_reached',setupsPerDay:10,retryAfterSeconds:3600});
  await assert.rejects(lab('lab-identity','relative-lab-directory'),/storage path must be absolute/);
});



test('obsolete notification route names stay closed', async t => {
  const f=await fixture(t), a=await f.identity();
  for(const [method,path] of [['PUT','/v1/host/notification-device'],['POST','/v1/host/notifications'],['DELETE','/v1/host/notification-device']]) {
    assert.equal((await f.send(await a.request(method,path,'{}'))).status,404);
  }
  assert.equal(f.tunnels.size,0);
});
