#!/usr/bin/env bash
# Exercise scripts/richmeet_key.py without creating a key or opening a browser.
set -euo pipefail
cd "$(dirname "$0")"
python3 -B - <<'PY'
from pathlib import Path
import subprocess, sys
helper = Path("richmeet_key.py")
compile(helper.read_bytes(), str(helper), "exec")
if sys.platform == "darwin":
    for action, value in (("open", "https://example.org/host#" + "A"*32),
                          ("sign", "RICHMEET-HOST-V2\nhttps://example.org\n123\n" + "A"*32 + "\nPOST\n/api/create\n" + "0"*64)):
        result = subprocess.run([sys.executable, "-B", str(helper), action],
                                input=value, text=True, capture_output=True, timeout=5)
        assert result.returncode and not result.stdout
        assert result.stderr.strip() == "RichMeet could not complete the Mac request."
PY

# scripts/richmeet.mjs client contract with no network or UI.
node --input-type=module <<'JS'
import assert from 'node:assert/strict'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {mkdtempSync, readFileSync, writeFileSync, rmSync, statSync} from 'node:fs'
import {meeting} from './richmeet.mjs'
import childProcess from 'node:child_process'
import {syncBuiltinESMExports} from 'node:module'
import {generateKeyPairSync} from 'node:crypto'
const root = mkdtempSync(join(tmpdir(),'meet-'))
process.env.RICHOS_APP_STATE = root
const path = join(root,'review.png')
const spec = {name:'Example Host',title:'Planning',start:new Date(Date.now()+1800000).toISOString(),end:new Date(Date.now()+3600000).toISOString(),
  opening:{title:'Agenda'},guests:[{name:'Pat',opening:{title:'Welcome'}},{name:'Sam'}]}
const calls = []
const host = {name:spec.name,title:spec.title,role:'Director',detail:'Room 2'}
let update
let first, fail = true, final = Date.parse(spec.end)
const send = async (step,data) => {
  calls.push(step)
  if(step === 'list') return {active:['id']}
  if(step === 'claim') assert.match(data.recovery,/^[a-f0-9]{64}$/)
  if(step === 'create'){
    first ??= data.operation
    assert.equal(first,data.operation)
    return {id:'id'}
  }
  if(step === 'publish'){
    if(data.partial){update=data.cards;assert.ok(!data.cards.b);return {path:'/example/qqqqq-wwwwww'}}
    assert.equal(data.cards.a.personal,true)
    assert.equal(data.cards.b.personal,false)
    if(fail){fail=false;throw Error('Lost reply')}
    return {path:'/example/qqqqq-wwwwww'}
  }
  if(step === 'move') {
    final=data.final
    return {final}
  }
  if(step === 'details' && data.id === 'id' && calls.at(-2)==='move') throw Error('Lost readback')
  if(step === 'details') return {version:1,final,cards:{host,group:{name:'Everyone',asset:'photo',detail:'Keep this'},a:{name:'Pat'},b:{name:'Sam'}}}
  if(step === 'ticket')return {ticket:'s'.repeat(32)}
}
try {
  // Empty meeting history must not mean forgetting the name set in RichOS.
  process.env.RICHOS_APP_STATE = join(root,'engine-state')
  const config = join(root,'config.json')
  const unnamed = {title:spec.title,end:spec.end}
  for (const value of ['{', '{"user_name":"  "}', '{"user_name":18}', '{"account":"Somebody Else"}']) {
    writeFileSync(config,value)
    assert.deepEqual(await meeting('list',{},send),{meetings:[]})
    await assert.rejects(meeting('prepare',unnamed,send))
  }
  writeFileSync(config,JSON.stringify({user_name:'  Ana Lima  ',account:'Private data'}))
  assert.deepEqual(await meeting('list',{},send),{hostName:'Ana Lima',meetings:[]})
  const instant = await meeting('prepare',unnamed,send)
  assert.equal(instant.cards.host.name,'Ana Lima')
  assert.equal(instant.firstName,'Ana')
  assert.equal((await meeting('prepare',spec,send)).cards.host.name,spec.name)
  assert.deepEqual(calls,[])
  process.env.RICHOS_APP_STATE = root
  await assert.rejects(meeting('prepare',{...spec,guests:[{},{},{}]},send))
  for (const opening of [undefined,{quiet:true}]) {
    const welcome = await meeting('prepare',{...spec,opening},send)
    assert.deepEqual(welcome.cards.group,{name:'Everyone',personal:false,quiet:true})
    assert.equal(welcome.cards.a.title,'Welcome')
    assert.equal(welcome.cards.b.personal,false)
  }
  const privateWelcome = await meeting('prepare',{...spec,guests:[{name:'Pat',opening:{quiet:true}}]},send)
  assert.deepEqual(privateWelcome.cards.a,{name:'Pat',personal:true,quiet:true})
  await assert.rejects(meeting('prepare',{...spec,opening:{quiet:true,title:'Conflicting note'}},send))
  const legacy = await meeting('prepare',{...spec,start:undefined},send)
  assert.equal(legacy.start,undefined)
  const {reference,start} = await meeting('prepare',spec,send)
  assert.equal(start,spec.start)
  for (const bad of [spec.end, 'tomorrow','2026-12-23T12:00:00',null])
    await assert.rejects(meeting('prepare',{...spec,start:bad},send),/start/)
  await assert.rejects(meeting('publish',{reference},send))
  await assert.rejects(meeting('open',{reference},send))
  writeFileSync(path,'first')
  const media = await meeting('prepare',{...spec,opening:{title:'Show',file:path}},send,undefined,()=>({body:Buffer.from('fixture')}))
  writeFileSync(path,'changed')
  await assert.rejects(meeting('publish',{reference:media.reference,approved:true},send),/changed/)
  assert.deepEqual(calls,[])
  const approved = {reference,approved:true}
  await assert.rejects(meeting('publish',approved,send),/Lost reply/)
  const published = await meeting('publish',approved,send)
  assert.equal(published.link,'https://meet.richos.ceo/example/qqqqq-wwwwww')
  assert.deepEqual(await meeting('publish',approved,send),published)
  assert.equal(calls.filter(v=>v==='create').length,2)
  assert.equal(statSync(join(root,'richmeet','recovery')).mode & 0o777,0o600)
  const hint = join(root,'richmeet','launch.json')
  process.env.RICHOS_APP_SCOPE = join(root,'scope.json')
  writeFileSync(process.env.RICHOS_APP_SCOPE, JSON.stringify({binding:{entity_id:'example'}}))
  const result = await meeting('open',{reference},async (step,data)=>{
    if(step === 'ticket')assert.deepEqual(data,{id:'id',start:Date.parse(spec.start),final})
    return send(step,data)
  },(action,url)=>{
    assert.equal(action,'open')
    assert.equal(url,'https://meet.richos.ceo/host#'+'s'.repeat(32))
  })
  assert.deepEqual(result,{opened:true})
  const launch = JSON.parse(readFileSync(hint,'utf8'))
  assert.deepEqual(launch,{at:launch.at,company:'example',reference})
  assert.ok(launch.at <= Date.now())
  assert.equal(statSync(hint).mode & 0o777,0o600)
  writeFileSync(hint,JSON.stringify({...launch,reference:'x'.repeat(32)}))
  await meeting('open',{reference},send,()=>{})
  assert.deepEqual(Object.keys(JSON.parse(readFileSync(hint,'utf8'))),['at'])
  writeFileSync(process.env.RICHOS_APP_SCOPE,'{}')
  await meeting('open',{reference},send,()=>{})
  assert.throws(()=>statSync(hint),{code:'ENOENT'})
  const {link} = published
  for (const busy of [false,true]) {
    const activity = await meeting('activity',{},async (name,data) => {
      assert.equal(name,'activity')
      assert.deepEqual(data,{})
      return {busy,ignored:'no extra data in the response'}
    })
    assert.deepEqual(activity,{busy})
  }
  await assert.rejects(meeting('activity',{},async()=>({busy:'false'})))
  await assert.rejects(meeting('activity',{},async()=>{throw Error('offline')}))
  let queries = 0
  const ended = async name => {
    assert.equal(name,'list')
    queries++
    return {active:[]}
  }
  assert.deepEqual(await meeting('list',{},ended), {meetings:[]})
  assert.equal(queries,1)
  await assert.rejects(meeting('publish',approved,ended),/ended/)
  await assert.rejects(meeting('list',{},async()=>{throw Error('offline')}))
  await assert.rejects(meeting('list',{},async()=>({})))
  assert.doesNotMatch(JSON.stringify(await meeting('list',{},send)),/"id":/)
  assert.deepEqual((await meeting('list',{},send)).meetings[0].guests,['Pat','Sam'])
  assert.equal((await meeting('list',{},send)).meetings[0].host,spec.name)
  const saved = readFileSync(join(root,'richmeet',reference),'utf8')
  const {host:_,...older} = JSON.parse(saved)
  writeFileSync(join(root,'richmeet',reference),JSON.stringify(older))
  assert.ok(!JSON.stringify(await meeting('list',{},send)).includes('"host"'))
  writeFileSync(join(root,'richmeet',reference),saved)
  assert.deepEqual(await meeting('open',{link},send,()=>{}),{opened:true})
  await assert.rejects(meeting('change',{link,guests:[{name:'Patty'}]},send),/Pat.*Sam/)
  await assert.rejects(meeting('change',{link,guests:[{name:'Lee',add:true}]},send),/two guests/)
  const replace = await meeting('change',{link,guests:[{name:'Sam',remove:true},{name:'Lee',add:true}]},send)
  assert.ok(Object.values(replace.cards).some(c=>c?.name==='Lee'))
  const welcomeOnly = await meeting('change',{link,opening:{quiet:true}},send)
  assert.deepEqual(welcomeOnly.cards.group,{name:'Everyone',personal:false,quiet:true})
  const clear = await meeting('change',{link,opening:{title:'Text',file:null,detail:null}},send)
  assert.ok(!clear.cards.group.asset && !clear.cards.group.detail)
  const change = await meeting('change',{link,opening:{title:'New agenda'},guests:spec.guests},send)
  assert.equal(change.cards.group.asset,'photo')
  assert.equal(change.cards.group.detail,'Keep this')
  assert.equal((await meeting('publish',{reference:change.reference,approved:true},send)).link,link)
  assert.equal((await meeting('list',{},send)).meetings.length,1)
  assert.ok(!update.host)
  const rename = await meeting('change',{link,title:'  Budget review  '},send)
  const renamed = {...host,title:'Budget review'}
  assert.deepEqual(rename.cards,{host:renamed})
  await assert.rejects(meeting('publish',{reference:rename.reference},send))
  assert.equal((await meeting('list',{},send)).meetings[0].title,spec.title)
  assert.equal((await meeting('publish',{reference:rename.reference,approved:true},send)).link,link)
  assert.deepEqual(update,{host:renamed})
  const listed = (await meeting('list',{},send)).meetings[0]
  assert.equal(listed.title,renamed.title)
  assert.equal(listed.start,spec.start)
  assert.equal(listed.end,spec.end)
  assert.deepEqual(listed.guests,['Pat','Sam'])
  Object.assign(host,renamed)
  for(const title of ['',null,'x'.repeat(97)]) await assert.rejects(meeting('change',{link,title},send))
  const both = await meeting('change',{link,title:'Next year',opening:{title:'Welcome'}},send)
  assert.equal(both.cards.host.title,'Next year')
  assert.equal(both.cards.group.title,'Welcome')
  assert.equal(both.cards.group.asset,'photo')
  const end = new Date(Date.now()+7200000).toISOString()
  await assert.rejects(meeting('move',{link,end},send))
  await assert.rejects(meeting('move',{link,start:end,end,approved:true},send),/start/)
  const moved = await meeting('move',{link,start:spec.end,end,approved:true},send)
  assert.equal(moved.link,link)
  assert.equal(moved.start,spec.end)
  assert.equal((await meeting('list',{},send)).meetings[0].start,spec.end)
  const later = new Date(Date.now()+9000000).toISOString()
  await meeting('move',{link,end:later,approved:true},send)
  assert.equal((await meeting('list',{},send)).meetings[0].start,undefined)
  assert.equal((await meeting('list',{},send)).meetings[0].end,later)
  await assert.rejects(meeting('cancel',{link},send))
  for (const target of [{link},{reference}]) assert.deepEqual(await meeting('cancel',{...target,approved:true},send),{canceled:true,guests:['Pat','Sam']})
  await assert.rejects(meeting('open',{reference},send))
  assert.equal((await meeting('list',{},send)).meetings.length,0)
  assert.deepEqual(await meeting('activity',{},async()=>assert.fail('no open meetings')),{busy:false})
  for(let i=0;i<65;i++)await meeting('activity',{},async()=>assert.fail('no open meetings'))
  const health = await meeting('diagnostics',{})
  assert.equal(health.recent.filter(row=>row[1]==='activity').length,1)
  assert.ok(health.recent.some(row=>row[2]==='publish' && row[3]==='error'))
  assert.doesNotMatch(JSON.stringify(health),/Example|Pat|\/host|ssss|Planning/)

  // A fresh host needs a useful retry time even if an older server returns no body.
  const original = {exec:childProcess.execFileSync,fetch:globalThis.fetch}
  try {
    childProcess.execFileSync = () => generateKeyPairSync('ec',{namedCurve:'prime256v1'}).privateKey
      .export({format:'der',type:'pkcs8'}).toString('base64url')
    syncBuiltinESMExports()
    globalThis.fetch = async () => new Response(null,{status:429,headers:{'X-RichMeet-Limit':'claims'}})
    const fresh = await meeting('prepare',spec)
    await assert.rejects(meeting('publish',{reference:fresh.reference,approved:true}),/new host limit\. Try again after midnight UTC\./)
    const approved = {reference:fresh.reference,approved:true}
    await meeting('publish',approved,async step=>({
      claim:{},create:{id:'live'},publish:{path:'/example/wwwww-qqqqqq'}
    })[step])
    globalThis.fetch = async () => new Response(null,{status:409})
    await assert.rejects(meeting('cancel',approved),{
      code:'RICHMEET_IN_PROGRESS',message:'The meeting is in progress. End it from the host page.'
    })
    const diagnosticRows=(await meeting('diagnostics',{})).recent
    assert.equal(diagnosticRows.at(-1)[5],'in_progress')
    assert.ok(diagnosticRows.some(r=>r[2]==='claim' && r[5]==='rate_limit'))
    for (const [limit,reason] of [['minute','Too many requests. Try again in a minute.'],['ended','This meeting has ended.']]) {
      globalThis.fetch=async url=>url.endsWith('/list') ? Response.json({active:['live']}) :
        new Response(null,{status:429,headers:{'X-RichMeet-Limit':limit}})
      const reference=fresh.reference
      assert.deepEqual(await meeting('update',{match:{reference},cancel:true,onlyCall:true}),
        {stage:'refused',reference,reason})
    }
    const useKey=childProcess.execFileSync
    for(const [expected,code] of [['keychain',1],['keychain_timeout','ETIMEDOUT']]){
      childProcess.execFileSync=()=>{throw Object.assign(new Error('PRIVATE key detail'),{code})}
      syncBuiltinESMExports()
      await assert.rejects(meeting('cancel',approved))
      assert.equal((await meeting('diagnostics',{})).recent.at(-1)[5],expected)
    }
    childProcess.execFileSync=useKey
    syncBuiltinESMExports()
    for(const [expected,err] of [['network',new TypeError('PRIVATE connection')],
                                ['timeout',new DOMException('PRIVATE timeout','TimeoutError')],
                                ['invalid_reply',new SyntaxError('PRIVATE document')]]){
      globalThis.fetch=async()=>({ok:true,json:async()=>{throw err}})
      await assert.rejects(meeting('cancel',approved))
      assert.equal((await meeting('diagnostics',{})).recent.at(-1)[5],expected)
    }
    const file=join(root,'richmeet','health.json')
    assert.doesNotMatch(readFileSync(file,'utf8'),/PRIVATE/)
    const at=Date.now()
    const event=[at,'list','list','ok',7]
    writeFileSync(file,JSON.stringify([
      [at-7*86400000-1,...event.slice(1)], [at+60000,...event.slice(1)],
      [at,'open','ticket','error',5,'private title'],[at,'open','ticket','error',-4],
      [at,'https://example.invalid','ticket','error',25],event
    ]))
    assert.deepEqual((await meeting('diagnostics',{})).recent,[event])
    writeFileSync(file,' '.repeat(16385)+JSON.stringify([event]))
    assert.deepEqual((await meeting('diagnostics',{})).recent,[])
    for(let i=0;i<80;i++)await meeting('list',{},send)
    assert.equal((await meeting('diagnostics',{})).recent.length,64)
    assert.ok(statSync(file).size<=16384)
    const {mkdirSync,symlinkSync,readdirSync}=await import('node:fs')
    rmSync(file)
    symlinkSync(path,file)
    assert.deepEqual((await meeting('diagnostics',{})).recent,[])
    rmSync(file)
    mkdirSync(file)
    await meeting('list',{},send)
    assert.equal(readdirSync(join(root,'richmeet')).filter(f=>f.startsWith('health.json.')).length,0)
  } finally {
    globalThis.fetch = original.fetch
    childProcess.execFileSync = original.exec
    syncBuiltinESMExports()
  }
} finally { rmSync(root,{force:true,recursive:true}) }
JS
