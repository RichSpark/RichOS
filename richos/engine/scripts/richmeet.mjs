// RichMeet host client. Only the guest address belongs in calendar events.
import {createHash, createPublicKey, createPrivateKey, generateKeyPairSync, sign, randomBytes} from 'node:crypto'
import {execFileSync} from 'node:child_process'
import {existsSync, openSync, closeSync, constants, fstatSync, readSync, mkdirSync, realpathSync, readdirSync, readFileSync, writeFileSync, renameSync, rmSync, lstatSync} from 'node:fs'
import {join, isAbsolute, extname} from 'node:path'
import {fileURLToPath, pathToFileURL} from 'node:url'

const origin = 'https://meet.richos.ceo'
const running = () => Object.assign(new Refusal('The meeting is in progress. End it from the host page.'),
  {code:'RICHMEET_IN_PROGRESS'})
const bin = fileURLToPath(new URL('../runtime/bin/', import.meta.url))
const key = fileURLToPath(new URL('./richmeet_key.py', import.meta.url))
const random = () => randomBytes(24).toString('base64url')
const digest = bytes => createHash('sha256').update(bytes).digest('hex')
const valid = value => typeof value === 'string' && /^[\w-]{32}$/.test(value)
const max = 50 * 1024 ** 2
class Refusal extends Error {}
function check(condition, reason = 'Invalid meeting details.') {
  if (!condition) throw new Refusal(reason)
}
function invoke(action, input) {
  return execFileSync(join(bin, 'python3'), ['-B', key, action],
    {input, encoding:'utf8', timeout:30000, stdio:['pipe','pipe','pipe']}).trim()
}

// Use the stable macOS tool identity across runtime upgrades. Service and
// password use restricted alphabets because the interactive tool reads stdin.
function hostKey(create) {
  const service = 'ceo.richos.richmeet.' + digest(realpathSync(process.env.RICHOS_APP_STATE))
  const security = (args,input) => execFileSync('/usr/bin/security', args, {
    timeout:5000,killSignal:'SIGKILL',stdio:['pipe','pipe','pipe'],encoding:'utf8',input
  }).trim()
  const read = () => security(['find-generic-password','-a','host','-s',service,'-w'])
  let encoded
  try { encoded = read() }
  catch (error) {
    if (error.status !== 44 || !create) throw error
    const key = generateKeyPairSync('ec',{namedCurve:'prime256v1'}).privateKey
    const password = key.export({format:'der',type:'pkcs8'}).toString('base64url')
    // Never overwrite a key another first-use request might have just saved.
    try { security(['-i'],'add-generic-password -a host -s '+service+' -w '+password+'\n') }
    catch (failure) { if (failure.status !== 45) throw failure }
    encoded = read()
  }
  return createPrivateKey({key:Buffer.from(encoded,'base64url'),format:'der',type:'pkcs8'})
}

async function request(action, data) {
  let privateKey
  try { privateKey = hostKey(action === 'claim') }
  catch (error) {
    error.failure = error.code === 'ETIMEDOUT' ? 'keychain_timeout' : 'keychain'
    throw error
  }
  const publicKey = createPublicKey(privateKey).export({type:'spki',format:'der'}).toString('base64url')
  const path = '/api/' + action
  const body = JSON.stringify(data)
  const time = String(Date.now()), nonce = random()
  const signed = ['RICHMEET-HOST-V2', origin, time, nonce, 'POST', path, digest(body)].join('\n')
  const signature = sign('sha256',Buffer.from(signed),privateKey).toString('base64url')
  const response = await fetch(origin + path, {
    method:'POST', redirect:'error', signal:AbortSignal.timeout(action==='activity'?2500:20000), body,
    headers:{'Content-Type':'application/json','X-Public':publicKey,'X-Nonce':nonce,
      'X-Time':time,'X-Signature':signature}
  })
  if (!response.ok) {
    if (action === 'cancel' && response.status === 409)
      throw running()
    const limits = new Map([
      ['claims','This network has reached today’s new host limit. Try again after midnight UTC.'],
      ['daily','The daily request limit has been reached. Try again after midnight UTC.'],
      ['minute','Too many requests. Try again in a minute.'],
      ['count','End an unused meeting before creating another.'],
      ['date','Choose an end date within 18 months.'],
      ['storage','Media storage is full. You can still use a text opening.'],
      ['account','Free some space or use a text opening.'],
      ['ended','This meeting has ended.']
    ])
    const failure=response.status===429?'rate_limit':response.status>=500?'service':
      response.status===401||response.status===403?'permission':'request'
    throw Object.assign(new Refusal(limits.get(response.headers.get('X-RichMeet-Limit')) ||
      (response.status === 429 ? 'RichMeet is busy. Please try again later.' :
        'RichMeet could not complete the request. Retry with the same meeting reference.')),{failure})
  }
  try { return await response.json() }
  catch (error) {
    error.failure = error.name === 'TimeoutError' ? 'timeout' :
      error instanceof SyntaxError ? 'invalid_reply' : 'network'
    throw error
  }
}

function directory(path) {
  mkdirSync(path, {recursive:true, mode:0o700})
  const stat = lstatSync(path)
  check(stat.isDirectory() && stat.uid === process.getuid() && !(stat.mode & 0o077), 'Private meeting folder unavailable.')
  return path
}
function save(path, data) {
  const tmp = path + '.' + random()
  writeFileSync(tmp, JSON.stringify(data), {mode:0o600, flag:'wx'})
  try { renameSync(tmp, path) }
  catch (error) { rmSync(tmp,{force:true}); throw error }
}
// One local hint for the next browser prompt. Never store the browser ticket.
function rememberLaunch(dir,reference) {
  const path = join(dir,'launch.json')
  try {
    const company = JSON.parse(readFileSync(process.env.RICHOS_APP_SCOPE,'utf8')).binding.entity_id
    check(typeof company === 'string' && company.length > 0)
    const at = Date.now()
    let last
    try { last = JSON.parse(readFileSync(path,'utf8')) } catch {}
    const conflict = last && at - last.at < 120000 && (last.reference !== reference || last.company !== company)
    save(path,conflict ? {at} : {at,company,reference})
  } catch {
    try { rmSync(path,{force:true}) } catch {}
  }
}

function recovery(root) {
  const path = join(root, 'recovery')
  try { writeFileSync(path, random(), {flag:'wx', mode:0o600}) }
  catch (error) { if (error.code !== 'EEXIST') throw error }
  const stat = lstatSync(path)
  check(stat.isFile() && stat.uid === process.getuid() && !(stat.mode & 0o077))
  const code = readFileSync(path, 'utf8')
  check(valid(code))
  return digest(code)
}

function fileBytes(path) {
  const stat = lstatSync(path)
  check(stat.isFile() && stat.size > 0 && stat.size <= max, 'Choose a local file up to 50 MB.')
  return readFileSync(path)
}
function text(value, size = 48) {
  check(typeof value === 'string' && value.trim() && value.length <= size)
  return value.trim()
}
// Only the end governs link lifetime on the server. Older local records can lack a start.
function startTime(value, final) {
  if (value === undefined) return
  const at = Date.parse(value)
  check(typeof value === 'string' && /T.*(Z|[+-]\d\d:\d\d)$/.test(value) && at < final,
    'Supply the start with its time zone, before the meeting end.')
  return new Date(at).toISOString()
}
function prepare(input, root, revision, preview = render, current = {}) {
  const final = Date.parse(input.end)
  check(/T.*(Z|[+-]\d\d:\d\d)$/.test(input.end) && final > Date.now(), 'Supply the future meeting end with its time zone.')
  const start = startTime(input.start,final)
  const guests = input.guests ?? []
  check(Array.isArray(guests) && guests.length <= 2, 'Invite up to two guests.')
  const host = {name:text(input.name), title:text(input.title,96)}
  const firstName = text(input.firstName ?? host.name.split(/\s+/)[0])
  check(/^\p{L}[\p{L}\p{M}'’. -]*$/u.test(firstName))
  const cards = revision ? {} : {host}, files = {}
  let total = 0
  function add(slot, name, opening) {
    const card = cards[slot] = {name, personal:slot !== 'group' && !!opening}
    if (!opening) return
    if (opening.quiet === true) {
      check(Object.keys(opening).length === 1, 'Choose the quiet welcome or an opening.')
      card.quiet = true
      return
    }
    const old = current[slot]
    card.title = text(opening.title ?? old?.title,96)
    const detail = Object.hasOwn(opening,'detail') ? opening.detail : old?.detail
    if (detail) card.detail = text(detail,260)
    if (!Object.hasOwn(opening,'file') && old?.asset) {
      check(!(old.files?.length > 1 || old.line),'Edit this slideshow or caption in the browser to keep it intact.')
      card.asset = old.asset
      card.files = old.files
      card.quiet = old.quiet
    }
    if (!Object.hasOwn(opening,'file') || opening.file === null) return
    check(typeof opening.file === 'string' && isAbsolute(opening.file))
    const type = new Map([['.png','image/png'],['.webp','image/webp'],['.jpeg','image/jpeg'],
      ['.jpg','image/jpeg'],['.mp4','video/mp4']]).get(extname(opening.file).toLowerCase())
    check(type, 'Use a PNG, WebP, JPEG or MP4.')
    const bytes = fileBytes(opening.file)
    total += preview({file:opening.file,type,hash:digest(bytes)},root).body.length
    check(total <= max, 'Use up to 50 MB of openings in total.')
    files[slot] = {file:opening.file, type, hash:digest(bytes)}
  }
  if (revision && host.title !== revision.title) cards.host = {...current.host,title:host.title}
  check(!revision || input.opening || guests.length || cards.host, 'Choose a new meeting title, opening or guest to change.')
  if (!revision || input.opening) add('group', 'Everyone', input.opening ?? {quiet:true})
  const names = new Set()
  guests.forEach((guest,i) => {
    const name = text(guest.name)
    check(!names.has(name),'Use a distinct full name for each guest.')
    names.add(name)
    if (!revision) return add(['a','b'][i],name,guest.opening)
    const matches = Object.entries(revision.names).filter(([,v])=>v === name)
    check(matches.length <= 1, 'Choose the guest in the browser.')
    if (guest.add === true) check(!matches.length && !guest.remove,'This guest is already listed or marked for removal.')
    else check(matches.length === 1,'Use an exact guest name. Current guests: '+JSON.stringify(Object.values(revision.names)))
    const slot = matches[0]?.[0] ?? ('guest'+digest(random()).slice(0,32))
    if (guest.remove === true) {
      check(matches.length === 1)
      cards[slot] = null
      delete revision.names[slot]
    } else {
      if (matches.length && !Object.hasOwn(guest,'opening')) return
      add(slot,name,guest.opening)
      revision.names[slot] = name
    }
  })
  if (revision) check(Object.keys(revision.names).length <= 2,'Invite up to two guests.')
  check(Object.keys(cards).length,'Choose an opening or guest to change.')
  const reference = random()
  save(join(root,reference), {firstName, start, final, cards, files, operation:random(), revision})
  return {reference, firstName, start, end:input.end, cards, browserDraft:!!revision?.draft,
    media:Object.fromEntries(Object.entries(files).map(([k,v]) => [k,v.file]))}
}

function render(source, dir) {
  let {file, type, hash} = source
  let body = fileBytes(file)
  check(digest(body) === hash, 'The opening has changed. Review it again.')
  const movie = type === 'video/mp4'
  const format = movie ? 'mov' : 'image2pipe'
  let output
  const copy = join(dir,random()+'.source')
  try {
    // Work only on the exact bytes that were reviewed. Decode still images
    // with auto-rotation before writing new pixels without source metadata.
    writeFileSync(copy,body,{flag:'wx',mode:0o600})
    const ffmpeg = join(bin,'ffmpeg')
    const input = ['-v','error','-nostdin','-protocol_whitelist','file','-f',format,'-i',copy]
    // Reduce the alpha plane to its minimum in ffmpeg, including single-pixel transparency.
    const transparency = !movie && type !== 'image/jpeg' && !/^lavfi\.signalstats\.YMIN=255$/m.test(execFileSync(ffmpeg,[...input,
      '-vf','format=rgba,alphaextract,scale=in_range=full:out_range=full,format=yuv444p,' +
      'signalstats,metadata=mode=print:key=lavfi.signalstats.YMIN:file=-','-frames:v','1','-f','null','-'],
      {timeout:30000,encoding:'utf8',stdio:['ignore','pipe','ignore']}))
    output = join(dir, random()+(movie ? '.mp4' : transparency ? '.png' : '.jpg'))
    const image = transparency ? ['-c:v','png','-pix_fmt','rgba'] : ['-c:v','mjpeg','-q:v','2']
    execFileSync(ffmpeg, [...input,'-map','0:v:0','-an','-map_metadata','-1','-map_metadata:s:v','-1','-map_chapters','-1',
      ...(movie ? ['-c:v','copy','-movflags','+faststart'] : ['-vf','sidedata=mode=delete','-frames:v','1',...image]),
      output],{timeout:90000,stdio:'ignore'})
    body = fileBytes(output)
    return {body,type:movie ? type : transparency ? 'image/png' : 'image/jpeg'}
  } finally { if (output) rmSync(output,{force:true}); rmSync(copy,{force:true}) }
}

async function upload(id, slot, source, dir, using, send) {
  const {body,type} = render(source,dir)
  const checksum = digest(body)
  const permit = await send('upload',{id, slot:digest(slot), hash:checksum, size:body.length,
    operation:digest(slot+checksum), type, using})
  if (!permit.ready) {
    const put = await fetch(origin+'/upload',{method:'PUT', body, redirect:'error',
      signal:AbortSignal.timeout(120000), headers:{Authorization:'Bearer '+permit.token,'Content-Type':type}})
    check(put.ok, 'The opening could not be uploaded. Check the file and retry this meeting.')
  }
  return permit.asset
}

const actions = ['prepare','publish','open','list','activity','move','change','cancel','update']
const stages = [...actions,'details','claim','create','upload','ticket','calendar','review','candidates']
// RichDoctor accepts only these finite values, including older five-field rows.
// Never persist exception strings, request data, names or identifiers.
const week = 7*86400000, maxHealth = 16384, maxRows = 64
const failures = ['in_progress','rate_limit','permission','request','service','timeout','network',
  'keychain','keychain_timeout','invalid_reply']
function history(dir) {
  try {
    const fd = openSync(join(dir,'health.json'),constants.O_RDONLY|constants.O_NOFOLLOW|constants.O_NONBLOCK)
    let data
    try {
      const stat = fstatSync(fd)
      if (!stat.isFile() || stat.size > maxHealth) return []
      data = Buffer.alloc(stat.size)
      if (readSync(fd,data,0,data.length,0) !== stat.size) return []
    } finally { closeSync(fd) }
    const now = Date.now()
    return JSON.parse(data.toString('utf8')).slice(-maxRows).filter(row =>
      Array.isArray(row) && (row.length===5 || row.length===6 && failures.includes(row[5])) &&
      Number.isSafeInteger(row[0]) && row[0]>=now-week && row[0]<=now &&
      actions.includes(row[1]) && stages.includes(row[2]) && ['ok','refused','error'].includes(row[3]) &&
      Number.isSafeInteger(row[4]) && row[4]>=0 && row[4]<=86400000)
  } catch { return [] }
}

export async function meeting(action, input, send = request, open = invoke, preview = render, calendarOptions) {
  check(isAbsolute(process.env.RICHOS_APP_STATE || ''), 'Use RichMeet from RichOS.')
  const dir = directory(join(process.env.RICHOS_APP_STATE,'richmeet'))
  if (action === 'diagnostics') return {version:2, recent:history(dir)}
  check(actions.includes(action))
  const start = performance.now()
  let stage = action, outcome = 'ok', failure, reference
  try {
    if (action === 'update') {
      const mark = name => { stage = name }
      const client = (name,data) => {
        mark(name)
        return meeting(name,data,send,open,preview)
      }
      const requested = updateRequest(input)
      const {meetings} = await client('list',{})
      check(meetings.length,'No active meetings on this Mac.')
      const matches = matchingCalls(meetings,requested)
      if (matches.length !== 1) {
        mark('candidates')
        const candidates = matches.length ? matches : meetings
        return {stage:'candidates',matched:matches.length>0,meetings:candidates.map(({reference,title,guests,start,end})=>
          ({reference,title,guests,start,end}))}
      }
      const [call] = matches
      check(call.link && valid(call.reference))
      reference = call.reference
      const result = await update(call,requested,client,dir,calendarOptions,mark)
      if (['refused','event-cannot-be-changed'].includes(result.stage)) outcome = 'refused'
      return {...result,reference}
    }
    return await run(action,input,async (name,data) => {
      stage = name
      const result = await send(name,data)
      stage = action
      return result
    },open,dir,preview)
  } catch (error) {
    outcome = error instanceof Refusal ? 'refused' : 'error'
    if (error?.code==='RICHMEET_IN_PROGRESS') failure='in_progress'
    else if (failures.includes(error?.failure)) failure=error.failure
    else if (error?.name==='TimeoutError') failure='timeout'
    else if (error instanceof TypeError && error.message==='fetch failed') failure='network'
    if (action === 'update') return {stage:'refused',...(reference && {reference}),reason:error instanceof Refusal ? error.message :
      'Could not verify the meeting or calendar. Check the current state before retrying.'}
    throw error
  } finally {
    const row = [Date.now(),action,stage,outcome,Math.round(performance.now()-start)]
    if(failure)row.push(failure)
    try {
      const prior=history(dir)
      // One long call must not evict diagnostic history from real operations.
      const keep=action==='activity'?prior.filter(entry=>entry[1]!=='activity'):prior
      save(join(dir,'health.json'),[...keep.slice(1-maxRows),row])
    } catch {}
  }
}

const generic = new Set([
  'call','meeting','video','my','our','the','with','for','and','about','a','an',
  'on','from','to','in','of','at','this','that','by','between','regarding'
])
function normalized(value) {
  const folded = value.toLowerCase().normalize('NFD').replace(/\p{M}/gu,'')
    .replace(/['’]s(?![\p{L}\p{N}])/gu,'').replace(/['’‘ʼ]/gu,'')
  return (folded.match(/[\p{L}\p{N}]+/gu) ?? []).join(' ')
}

function titleWords(title) {
  const words = title.split(' ')
  while (['video','call','meeting'].includes(words.at(-1))) words.pop()
  return words.filter((word,i)=>{
    if (!generic.has(word)) return true
    // A short name can also appear in a title clue, e.g. "with An Nguyen".
    if (words[i-1] === 'with' && word.length <= 2) return true
    // Keep labels such as "Series A funding" and final words such as
    // "In" in "Check In", even when followed by "call".
    if (!i || generic.has(words[i-1])) return false
    return word === 'a' || word === 'an' || i === words.length-1
  })
}

function guestNames(clue) {
  // JS word boundaries would split accented names such as Anděla.
  const separator = /[&,/]|(?<![\p{L}\p{M}\p{N}])(?:and|with|plus)(?![\p{L}\p{M}\p{N}])/iu
  return clue.split(separator).map(part=>{
    // Remove wording around a name, never stop words inside it. "An"
    // and "To" can be the only difference between two guests.
    const name = normalized(part)
      .replace(/^(?:(?:my|our|the|this|that|a) )?(?:video )?(?:call|meeting)\b(?: (?:from|for|to|about)\b)? */,'')
      .replace(/ (?:at|in|on) (?:(?:the|this|that) )?(?:video )?(?:call|meeting)$/,'')
    return name.split(' ').filter(Boolean)
  }).filter(words=>words.length)
}

// Compare the existing instant in the requested zone. A repeated local hour
// can match two calls and a skipped hour cannot match either side of the gap.
function startMatcher({day,time,zone}) {
  if (!day && !time) {
    check(!zone,'Supply a day or time with the time zone.')
    return () => true
  }
  if (day) check(/^\d{4}-\d\d-\d\d$/.test(day) && Number.isFinite(Date.parse(day)) &&
    new Date(day).toISOString().slice(0,10) === day,'Supply the current day as YYYY-MM-DD.')
  if (time) check(/^(?:[01]\d|2[0-3]):[0-5]\d$/.test(time),'Supply the current time as HH:MM.')
  let formatter
  try {
    formatter = new Intl.DateTimeFormat('en-CA',{timeZone:zone,year:'numeric',month:'2-digit',day:'2-digit',
      hour:'2-digit',minute:'2-digit',hourCycle:'h23'})
  } catch {
    throw new Refusal('Supply a valid time zone.')
  }
  return start => {
    const at = Date.parse(start)
    if (!Number.isFinite(at)) return false
    const parts = Object.fromEntries(formatter.formatToParts(at).map(({type,value})=>[type,value]))
    return (!day || day === parts.year+'-'+parts.month+'-'+parts.day) &&
      (!time || time === parts.hour+':'+parts.minute)
  }
}

function matchesGuests(call,names) {
  if (!names.length) return true
  const fits = (name,field) => name.every(word=>field.includes(word))
  // Only guestless bookings can use the title as evidence of a guest.
  if (!call.guests?.length) {
    const words = normalized(call.title ?? '').split(' ')
    return names.every(name=>fits(name,words))
  }
  const guests = call.guests.map(value=>normalized(value).split(' '))
  if (names.length === 1) return guests.some(guest=>fits(names[0],guest))
  // RichMeet supports two guests. Try both orders without reusing one.
  if (names.length !== 2 || guests.length !== 2) return false
  return (fits(names[0],guests[0]) && fits(names[1],guests[1])) ||
    (fits(names[0],guests[1]) && fits(names[1],guests[0]))
}

function matchingCalls(meetings,{match,matchesStart}) {
  const link = match.link?.trim().replace(/^https:\/\//i,'')
  const title = normalized(match.title ?? '')
  const names = guestNames(match.guest ?? '')
  if ((match.title && !title) || (match.guest && !names.length)) return []

  const eligible = meetings.filter(call=>{
    if (link !== undefined && 'https://'+link !== call.link) return false
    if (match.reference && match.reference !== call.reference) return false
    return matchesStart(call.start) && matchesGuests(call,names)
  })
  if (!title) return eligible

  // Only the requested title gets exact priority, including "Video call".
  const exact = eligible.filter(call=>normalized(call.title ?? '') === title)
  if (exact.length) return exact

  // A title clue can also describe the topic and participants together.
  const required = titleWords(title)
  if (!required.length) return names.length ? eligible : []
  return eligible.filter(call=>{
    const words = new Set(normalized([call.title,...(call.guests ?? [])].join(' ')).split(' '))
    return required.every(word=>words.has(word))
  })
}

function updateRequest(input) {
  const fields = (obj,keys) => obj && typeof obj === 'object' && !Array.isArray(obj) &&
    Object.keys(obj).every(k=>keys.includes(k))
  check(fields(input,['match','title','start','end','cancel','onlyCall']) &&
    fields(input.match,['title','guest','link','reference','day','time','zone']), 'Supply a meeting match and the requested changes.')
  const {match,cancel,onlyCall} = input
  for (const value of Object.values(match)) check(typeof value === 'string' && value.trim())
  check(onlyCall === undefined || typeof onlyCall === 'boolean')
  const changes = {action:cancel ? 'cancel' : 'edit'}
  if (cancel !== undefined) check(cancel === true && input.title === undefined &&
    input.start === undefined && input.end === undefined, 'Cancel separately from a rename or move.')
  else {
    if (input.title !== undefined) {
      changes.title = text(input.title,96)
      check(!/[\p{Cc}\p{Cf}]/u.test(changes.title))
    }
    if (input.start !== undefined || input.end !== undefined) {
      const time = value => {
        check(typeof value === 'string' && /^\d{4}-\d\d-\d\dT\d\d:\d\d(:\d\d(\.000)?)?(Z|[+-]\d\d:\d\d)$/.test(value) &&
          Number.isFinite(Date.parse(value)) && new Date(value.slice(0,10)).toISOString().startsWith(value.slice(0,10)),
          'Supply both start and end with time zones.')
        return value.replace('.000','')
      }
      changes.start = time(input.start)
      changes.end = time(input.end)
      check(Date.parse(changes.start)<Date.parse(changes.end) && Date.parse(changes.end)>Date.now(),
        'Supply a future meeting end after the start.')
    }
    check(changes.title || changes.start,'Supply a new title, start and end or cancel.')
  }
  return {match,changes,onlyCall,matchesStart:startMatcher(match)}
}

async function update(call,{changes,onlyCall},client,dir,options,mark) {
  // The bundled engine carries the service under service/, the checkout beside engine/.
  const base = existsSync(new URL('../service/',import.meta.url)) ? '../service/' : '../../'
  const workspace = new URL(base+'tools/richos-service/lib/workspace/',import.meta.url)
  const {changeCall} = await import(new URL('richmeet-review.js',workspace))
  let event = 'only-call'
  if (!onlyCall) {
    mark('calendar')
    const {prepareCallUpdate} = await import(new URL('calendar-event.js',workspace))
    const result = await prepareCallUpdate(call,changes,{...options,meeting:client})
    if (result.stage) {
      mark(result.stage === 'review' ? 'review' : 'calendar')
      return result
    }
    check(['none','no-calendar'].includes(result.event))
    event = result.event
  }
  // Use the button's apply path, including draft protection and partial results.
  const result = await changeCall(changes,call,client,(error,renamed)=>{
    // Only forward explicit refusals. Transport errors and lost replies
    // still need the uncertainty handling below.
    if (error?.failure === 'service') return
    if (error instanceof Refusal || ['request','permission','rate_limit'].includes(error?.failure)) {
      const reason = (renamed ? 'The meeting was renamed. ' : '') + error.message
      throw Object.assign(new Refusal(reason),{failure:error.failure})
    }
  })
  if (result === 'call-running') throw running()
  check(result !== 'call-conflict','There are unapproved browser edits. Nothing changed.')
  check(result !== 'rename-only','The meeting was renamed. The move could not be confirmed. Check the meeting before retrying.')
  check(result === 'done','The meeting change could not be confirmed. Check the meeting before retrying.')
  const {link,title,host,guests,start,final,canceled} = JSON.parse(readFileSync(join(dir,call.reference),'utf8'))
  if (changes.action === 'cancel' && canceled) return {stage:'updated',event,canceled:true,guests:guests ?? []}
  check(!canceled && link === call.link && changes.action === 'edit')
  return {stage:'updated',event,meeting:{reference:call.reference,link,title,host,guests,start,end:new Date(final).toISOString()}}
}

// Use only the name the user set in RichOS. An empty call history is normal.
function configuredHost() {
  const state = process.env.RICHOS_APP_STATE
  if (!state.endsWith('/engine-state')) return
  try {
    const {user_name} = JSON.parse(readFileSync(join(state,'..','config.json'),'utf8'))
    return text(user_name?.trim())
  } catch { return undefined }
}

async function run(action,input,send,open,dir,preview) {
  if (action === 'prepare') {
    const name = input.name ?? configuredHost()
    check(name !== undefined,'Ask what name guests should see.')
    return prepare({...input,name},dir,undefined,preview)
  }
  const read = reference => {
    check(valid(reference))
    return JSON.parse(readFileSync(join(dir,reference),'utf8'))
  }
  function records() {
    return readdirSync(dir).filter(valid).flatMap(reference => {
      const {id,link,title,host,guests,start,final,canceled} = read(reference)
      if (!link || canceled || !Number.isSafeInteger(final) || !Number.isFinite(new Date(final).getTime()) || final + 86400000 < Date.now()) return []
      return [{id,reference,link,title,host,guests,start,end:new Date(final).toISOString()}]
    }).sort((a,b) => (a.start ?? a.end).localeCompare(b.start ?? b.end))
  }
  async function activeMeetings() {
    const {active} = await send('list',{})
    check(Array.isArray(active) && active.every(id=>typeof id === 'string'), 'Could not verify active calls. Please try again.')
    return new Set(active)
  }
  // Only the update gate asks this question. Keep names, links, meeting
  // references and times off the wire and out of the result.
  if (action === 'activity') {
    if (!records().length) return {busy:false}
    const {busy} = await send('activity',{})
    check(typeof busy === 'boolean')
    return {busy}
  }
  if (action === 'list') {
    const local = records()
    const hostName = configuredHost()
    const active = local.length ? await activeMeetings() : new Set()
    return {...(hostName && {hostName}),meetings:local.flatMap(({id,...row})=>active.has(id) ? [row] : [])}
  }
  let reference = input.reference ?? records().find(row => row.link === input.link)?.reference
  check(valid(reference),'No matching meeting on this Mac.')
  let item = read(reference)
  if (item.publishedAs) {
    reference = item.publishedAs
    item = read(reference)
  }
  check(!input.link || input.link === item.link)
  const path = join(dir,reference)
  if (item.canceled && action === 'cancel') return {canceled:true,guests:item.guests ?? []}
  check(!item.canceled,'This meeting was canceled.')
  if (['change','move','cancel'].includes(action)) {
    check(item.link && item.id,'Publish the meeting first.')
    const {id,link} = item
    if (action === 'change') {
      const {version,final,cards,draft} = await send('details',{id})
      const names = Object.fromEntries(Object.entries(cards).filter(([k,v])=>!['group','host'].includes(k)&&v.name)
        .map(([k,v])=>[k,v.name]))
      const start = item.final === final ? item.start : undefined
      save(path,{...item,start,final,guests:Object.values(names)})
      return prepare({title:cards.host.title,...input,name:cards.host.name,start,end:new Date(final).toISOString()},
        dir, {reference,id,version,names,draft,host:cards.host.name,title:cards.host.title},preview,cards)
    }
    check(input.approved === true,'Review the change first.')
    if (action === 'cancel') {
      await send('cancel',{id})
      save(path,{canceled:true,link,guests:item.guests})
      return {canceled:true,guests:item.guests ?? []}
    }
    const final = Date.parse(input.end)
    check(/T.*(Z|[+-]\d\d:\d\d)$/.test(input.end) && final > Date.now(), 'Supply the future meeting end with its time zone.')
    const start = startTime(input.start,final)
    const moved = await send('move',{id,final,operation:random()})
    save(path,{...item,start:moved.final === final ? start : undefined,final:moved.final})
    const details = await send('details',{id}).catch(()=>moved)
    const actualStart = details.final === final ? start : undefined
    if (details.final !== moved.final) save(path,{...item,start:actualStart,final:details.final})
    return {reference,link,start:actualStart,end:new Date(details.final).toISOString()}
  }
  if (action === 'open') {
    check(item.link && item.id, 'Publish the meeting first.')
    // Only the signed request carries the locally recorded start. Older
    // records can still open with just their meeting ID.
    const start = Date.parse(item.start)
    const schedule = Number.isSafeInteger(start) && start < item.final ? {start,final:item.final} : {}
    const {ticket} = await send('ticket',{id:item.id,...schedule})
    check(valid(ticket))
    open('open',origin+'/host#'+ticket)
    rememberLaunch(dir,reference)
    return {opened:true}
  }
  check(action === 'publish' && input.approved === true, 'Review and approve the meeting first.')
  if (item.link) check((await activeMeetings()).has(item.id),'This meeting has ended.')
  if (!item.link) {
    const {firstName, final, operation, cards, files} = item
    check(final > Date.now(), 'The scheduled end has passed.')
    for (const source of Object.values(files))
      check(digest(fileBytes(source.file)) === source.hash, 'An opening changed. Review it again.')
    let start = item.start
    const revision = item.revision
    if (revision) {
      check(!revision.draft || input.replaceDraft === true,'Confirm replacement of pending browser edits first.')
      const current = read(revision.reference)
      start = current.start
      check(!current.canceled && current.id === revision.id && current.final === final,
        'This meeting changed. Prepare the opening again.')
    } else await send('claim',{firstName,recovery:recovery(dir)})
    const {id} = revision ?? await send('create',{operation,final})
    const using = []
    for (const [slot,source] of Object.entries(files)) {
      const asset = await upload(id,slot,source,dir,using,send)
      cards[slot].asset = asset
      using.push(asset)
    }
    const data = {id,version:revision?.version ?? 0,cards,...(revision ? {partial:true,replaceDraft:revision.draft} : {final})}
    const result = await send('publish',{...data,operation:digest(JSON.stringify(data))})
    check(/^\/[^/?#\\]+\/[a-z0-9]{5}-[a-z0-9]{6}$/.test(result.path))
    item.link = origin + result.path
    const record = {id,link:item.link,start,final,title:cards.host?.title ?? revision?.title,host:revision?.host ?? cards.host.name,
      guests:revision ? Object.values(revision.names) : [cards.a,cards.b].filter(Boolean).map(c=>c.name)}
    if (revision) {
      reference = revision.reference
      save(join(dir,reference),record)
      save(path,{publishedAs:reference})
    } else save(path,record)
  }
  return {reference,link:item.link}
}

if (process.argv[1] && pathToFileURL(process.argv[1]).href === import.meta.url) {
  try { console.log(JSON.stringify(await meeting(process.argv[2],JSON.parse(readFileSync(0,'utf8'))))) }
  catch (error) {
    console.error(error instanceof Refusal ? error.message : 'RichMeet could not complete the request. Check the meeting details, connection and Mac Keychain.')
    process.exitCode = 1
  }
}
