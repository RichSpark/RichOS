import { configuredPush } from './apns.mjs';
import { configuredFcm, FCM_TOKEN } from './fcm.mjs';
// A binding's platform. Rows written before schema 3 have no platform column value and are APNs.
export const platformOf = binding => binding?.platform === 'fcm' ? 'fcm' : 'apns';
// APNs registrations keep their schema-2 shape; `platform: "apns"` is optional so an older Mac is
// unchanged. FCM registrations name the platform, carry an Android application ID as `topic`, and
// have no APNs environment.
const shapes = { apns:['revision','generation','deviceHash','token','environment','topic','route','platform'],
  fcm:['revision','generation','deviceHash','token','topic','route','platform'] };
const deliverable = (env, data, platform) => platform === 'fcm'
  ? FCM_TOKEN.test(data.token || '') && configuredFcm(env,data)
  : /^[a-f0-9]{32,512}$/.test(data.token || '') && ['sandbox','production'].includes(data.environment) && configuredPush(env,data);
const hex = value => typeof value === 'string' && /^[a-f0-9]{64}$/.test(value);
const validPreview = value => value == null || (exact(value,['v','nonce','body']) && value.v===1 && /^[A-Za-z0-9_-]{16}$/.test(value.nonce || '') && /^[A-Za-z0-9_-]{22,1302}$/.test(value.body || ''));
const revision = value => Number.isSafeInteger(value) && value > 0;
const exact = (data, keys) => data && typeof data === 'object' && !Array.isArray(data) && Object.keys(data).every(k=>keys.includes(k));
// A notification the push service could not take is retried until JOB_LIFETIME after the Mac handed
// it over, so a push outage of a few hours delays "Rich has replied", never drops it. A sent one is
// kept SENT_KEPT so a Mac's repeat of it is recognized and never sent twice. One Mac may have
// HOST_QUEUE notifications on record at once.
export const JOB_LIFETIME = 6 * 3_600_000, SENT_KEPT = 3_600_000, HOST_QUEUE = 100;
// Waits between one Mac's retries: 2, 4, 8 minutes, then every RETRY_EVERY until it expires.
export const RETRY_EVERY = 900_000;
// Three sends in a row to one push service that ask for a retry mean it is down: the run leaves the
// rest of that service's notifications untouched and first in line for the next run.
export const DOWN_AFTER = 3;
// Sends to one Mac per run. Each send waits at most 10 s (apns.mjs, fcm.mjs, plus one FCM token), so
// a Mac's sends end well inside its 120-second lease and no other run can take the lease and send
// them again before they are recorded.
export const HOST_SENDS = 6;
const SELECT_DUE = "SELECT host_id FROM push_jobs WHERE state='pending' AND next_at<=? ORDER BY next_at LIMIT 200";
export class Notifications {
  constructor(store, apns, env, fcm) { this.store=store; this.apns=apns; this.env=env; this.fcm=fcm; }
  binding(id) { return this.store.statement('SELECT * FROM push_bindings WHERE host_id=?',id).first(); }
  async register(host, data) {
    const platform = data?.platform === undefined ? 'apns' : data.platform;
    if (!['apns','fcm'].includes(platform) || !exact(data,shapes[platform]) || !revision(data.revision)
      || data.generation !== host.generation || !['connect','tailnet'].includes(data.route)
      || (data.token !== null && (!hex(data.deviceHash) || !deliverable(this.env,data,platform)))) return {status:400,error:'invalid_registration'};
    if (data.token !== null && data.route === 'connect' && (!host.desired || host.phase !== 'active' || host.device_key_hash !== data.deviceHash)) return {status:409,error:'pairing_changed'};
    const old=await this.binding(host.id);
    if (old && data.revision < old.revision) return {status:409,error:'registration_changed'};
    if (old && data.revision === old.revision) {
      const same = old.token === data.token && old.device_hash === (data.token ? data.deviceHash : null)
        && old.generation === data.generation && (data.token === null || (platformOf(old) === platform
          && old.environment === (platform === 'fcm' ? null : data.environment) && old.topic === data.topic && old.route === data.route));
      return same ? {status:200,hostId:host.id,revision:old.revision} : {status:409,error:'registration_changed'};
    }
    await this.store.db.batch([
      this.store.statement('DELETE FROM push_jobs WHERE host_id=?',host.id),
      this.store.statement(`INSERT INTO push_bindings(host_id,revision,device_hash,token,environment,topic,route,generation,updated_at,platform) VALUES(?,?,?,?,?,?,?,?,?,?)
        ON CONFLICT(host_id) DO UPDATE SET revision=excluded.revision,device_hash=excluded.device_hash,token=excluded.token,environment=excluded.environment,topic=excluded.topic,route=excluded.route,generation=excluded.generation,updated_at=excluded.updated_at,platform=excluded.platform`,
      host.id,data.revision,data.token ? data.deviceHash : null,data.token,data.token && platform === 'apns' ? data.environment : null,data.token ? data.topic : null,data.route,data.generation,this.store.now(),data.token ? platform : null),
    ]);
    return {status:200,hostId:host.id,revision:data.revision};
  }
  invalidation(id) {
    return [this.store.statement('UPDATE push_bindings SET token=NULL,device_hash=NULL,updated_at=? WHERE host_id=?',this.store.now(),id),
      this.store.statement('DELETE FROM push_jobs WHERE host_id=?',id)];
  }
  async invalidate(id) { await this.store.db.batch(this.invalidation(id)); }
  valid(host,binding) {
    return binding?.token && binding.generation===host.generation && (binding.route==='tailnet' ||
      (host.desired && host.phase==='active' && binding.device_hash===host.device_key_hash));
  }
  async enqueue(host,data) {
    if (!exact(data,['eventRef','threadRef','revision','deviceHash','preview']) || !hex(data.eventRef) || !hex(data.threadRef) || !hex(data.deviceHash) || !revision(data.revision) || !validPreview(data.preview)) return {status:400,error:'invalid_event'};
    const binding=await this.binding(host.id);
    if (!this.valid(host,binding) || binding.revision!==data.revision || binding.device_hash!==data.deviceHash) return {status:409,error:'pairing_changed'};
    const now=this.store.now();
    await this.store.statement('DELETE FROM push_jobs WHERE expires_at<=?',now).run();
    await this.store.statement(`INSERT OR IGNORE INTO push_jobs(host_id,event_ref,thread_ref,revision,expires_at,next_at,preview)
      SELECT ?,?,?,?,?,?,? WHERE (SELECT count(*) FROM push_jobs WHERE host_id=?) < ?`,host.id,data.eventRef,data.threadRef,data.revision,now+JOB_LIFETIME,now,data.preview ? JSON.stringify(data.preview) : null,host.id,HOST_QUEUE).run();
    const job=await this.store.statement('SELECT * FROM push_jobs WHERE host_id=? AND event_ref=?',host.id,data.eventRef).first();
    if (!job) return {status:429,error:'queue_full'};
    if (job.thread_ref!==data.threadRef || job.revision!==data.revision || job.preview!==(data.preview ? JSON.stringify(data.preview) : null)) return {status:409,error:'event_conflict'};
    const result=await this.deliver(host,binding,job);
    return {status:202,accepted:true,delivery:result || {outcome:job.state}};
  }
  // Caller holds the same host lease used for revocation and token rotation.
  async deliver(host,binding,job) {
    const {result,writes}=await this.attempt(host,binding,job);
    if (writes.length) await this.store.db.batch(writes);
    return result;
  }
  // One send, and the D1 statements that record it; the caller runs them, under the same lease.
  async attempt(host,binding,job) {
    const now=this.store.now();
    if (job.state!=='pending' || job.next_at>now || job.expires_at<=now) return {writes:[]};
    if (!this.valid(host,binding) || job.revision!==binding.revision) return {writes:this.invalidation(host.id)};
    // Dispatch by the registration's platform; a sender that is not wired is a configuration failure.
    const sender=platformOf(binding)==='fcm' ? this.fcm : this.apns;
    const result=sender ? await sender.send(binding,job) : {outcome:'configuration',code:'sender'}, {outcome}=result;
    if (outcome==='invalid') return {result,writes:this.invalidation(host.id)};
    const attempts=job.attempts+1, state=outcome==='sent' ? 'sent' : outcome==='retry' ? 'pending' : 'failed';
    return {result,writes:[this.store.statement('UPDATE push_jobs SET state=?,attempts=?,next_at=?,expires_at=? WHERE host_id=? AND event_ref=?',
      state,attempts,now+Math.min(RETRY_EVERY,60000*2**attempts),state==='sent' ? Math.min(job.expires_at,now+SENT_KEPT) : job.expires_at,host.id,job.event_ref)]};
  }
  // The scheduled run's retries, oldest due first, one Mac at a time under its lease: 3 D1 queries
  // a Mac (lease, one batch read, one batch write with the release) however many it sends.
  // `budget.fits(queries, subrequests)` says whether that much more fits the invocation and
  // `budget.spend(subrequests)` records sends (connect-worker.mjs).
  async reconcile(budget = {fits:()=>true,spend:()=>{}}) {
    if (!budget.fits(2,1)) return;
    const now=this.store.now();
    await this.store.statement('DELETE FROM push_jobs WHERE expires_at<=?',now).run();
    const due=(await this.store.statement(SELECT_DUE,now).all()).results;
    if (!due.length) return;
    budget.spend(1); // An FCM access token, at most once a run.
    const down=new Map(), isDown=platform=>(down.get(platform)||0)>=DOWN_AFTER;
    for (const id of new Set(due.map(row=>row.host_id))) {
      if (!budget.fits(3,1) || (isDown('apns') && isDown('fcm'))) break;
      const lease=await this.store.lease(id); if (!lease) continue;
      const writes=[];
      try {
        const [hosts,bindings,jobs]=(await this.store.db.batch([
          this.store.statement('SELECT * FROM hosts WHERE id=?',id),
          this.store.statement('SELECT * FROM push_bindings WHERE host_id=?',id),
          this.store.statement("SELECT * FROM push_jobs WHERE host_id=? AND state='pending' AND next_at<=? ORDER BY next_at",id,now),
        ])).map(answer=>answer.results || []);
        const host=hosts[0], binding=bindings[0] || null, platform=platformOf(binding);
        for (const job of host ? jobs.slice(0, HOST_SENDS) : []) {
          if (isDown(platform) || !budget.fits(0,1)) break;
          budget.spend(1);
          const {result,writes:recorded}=await this.attempt(host,binding,job);
          writes.push(...recorded);
          if (!result || result.outcome==='invalid') break; // Invalidated: the Mac's jobs are deleted.
          down.set(platform,result.outcome==='retry' ? (down.get(platform)||0)+1 : 0);
        }
      } finally {
        await this.store.db.batch([...writes,this.store.statement('UPDATE hosts SET lease_id=NULL,lease_until=0 WHERE id=? AND lease_id=?',id,lease)]);
      }
    }
  }
}
