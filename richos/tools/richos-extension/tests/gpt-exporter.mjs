import assert from 'node:assert/strict';
import { test } from 'node:test';
import { setTimeout as delay } from 'node:timers/promises';
import { readFile } from 'node:fs/promises';
import vm from 'node:vm';
import { isChatGPTPage } from '../modules/gpt-exporter/sites.js';
import { validateMigration, validateDownloadPath } from '../modules/gpt-exporter/migration.js';
import { shouldAutoArm, isExcludedCapturePage } from '../modules/call-capture/platforms.js';

import { createIndexedDB } from './gpt-idb-fixture.mjs';

globalThis.indexedDB = createIndexedDB();
const realNow = Date.now;
const realSetTimeout = setTimeout;
let timeAdvance = 0;
Date.now = () => realNow() + timeAdvance;
globalThis.setTimeout = (callback, ms, ...args) => {
  if (ms >= 500 && ms <= 25_000) {
    timeAdvance += ms;
    return realSetTimeout(callback, 0, ...args);
  }
  return realSetTimeout(callback, ms, ...args);
};
const alarms = new Map();
let alarmWrites = 0;
let onAlarm;
const storage = { 'richos.settings': { callCapture: { enabled: true }, core: { notifyOnFailure: true } } };
const downloads = [], listeners = [], generated = [], requests = [];
let rateLimit = false, failItem = null, blockedItem = null;
let recording = true, offscreen = false, closeCount = 0, allowed = true, account = 'test-user:personal', count = 1;
const conversations = Array.from({ length: 4 }, (_, i) => ({
  id: `1234567${i}-1234-5678-9abc-def012345678`, conversation_id: `1234567${i}-1234-5678-9abc-def012345678`,
  title: `Test ${i}`, create_time: 1700000000, update_time: 1700000100, mapping: {}
}));
const tab = { id: 7, active: true, lastAccessed: 1, url: `https://chatgpt.com/c/${conversations[0].id}` };
globalThis.chrome = {
  alarms: {
    onAlarm: { addListener(fn) { onAlarm = fn; } },
    async get(name) { return alarms.get(name); },
    async create(name, { when }) {
      alarmWrites++;
      alarms.set(name, { name, scheduledTime: when });
    },
    async clear(name) { return alarms.delete(name); }
  },
  permissions: { async contains() { return allowed; } },
  storage: { local: { async get(key) { return { [key]: structuredClone(storage[key]) }; }, async set(data) { Object.assign(storage, structuredClone(data)); } } },
  runtime: { id: 'test', getURL: path => `chrome-extension://test/${path}`, async getPlatformInfo() { return {}; }, async getContexts() { return offscreen ? [{}] : []; }, async sendMessage(message) {
    if (message.type === 'core:resource-status') return { ok: true, busy: recording };
    if (message.action?.startsWith('create-')) {
      generated.push(message);
      return { success: true, url: `blob:${generated.length}`,
        exported: (message.ids || []).map(id => conversations.find(c => c.id === id)),
        fileCount: (message.ids?.length || 0) + Number(Boolean(message.report)) };
    }
    return { ok: true, success: true };
  } },
  offscreen: { async createDocument() { offscreen = true; }, async closeDocument() { offscreen = false; closeCount++; } },
  scripting: { async executeScript() {} },
  tabs: { async query() { return [tab]; }, async get(id) {
    if (id !== tab.id) throw new Error('The tab no longer exists');
    return tab;
  }, async sendMessage(id, message) {
    assert.equal(id, tab.id);
    assert.equal(message.module, 'gptExporterBridge');
    requests.push(message);
    if (message.action === 'ping' || message.action === 'abortExportRequests') return { success: true };
    if (message.action === 'getAccountContext') return { accountKey: account };
    if (rateLimit) { rateLimit = false; return { error: 'Rate limited', status: 429, retryAfter: '90' }; }
    if (message.action === 'getProjectsList') return { items: [] };
    if (message.action === 'getConversationsList') return { items: message.offset === 0 ? conversations.slice(0, count) : [] };
    if (message.action === 'getConversation') {
      if (message.id === failItem) return { error: 'Missing', status: 404 };
      if (message.id === blockedItem) return new Promise(() => {});
      return structuredClone(conversations.find(c => c.id === message.id));
    }
    throw new Error('Unexpected request');
  } },
  downloads: { onChanged: { addListener(fn) { listeners.push(fn); } }, async download(options) {
    const item = { id: downloads.length + 1, state: 'in_progress', exists: true, options };
    downloads.push(item); return item.id;
  }, async search({ id }) { return downloads.filter(x => x.id === id); }, async cancel(id) { finish(id, 'interrupted', 'USER_CANCELED'); } }
};
function finish(id, state, error) {
  Object.assign(downloads[id - 1], { state, error });
  listeners.forEach(fn => fn({ id, state: { current: state }, error: { current: error } }));
}
const { gptExporterModule: module } = await import('../modules/gpt-exporter/controller.js');
const { createExportStore } = await import('../modules/gpt-exporter/jobs.js');
const { getJob } = createExportStore();
const { acquireOffscreen, closeOffscreen } = await import('../core/offscreen-host.js');
const sender = { id: 'test', url: 'chrome-extension://test/popup/popup.html' };
const send = msg => module.onMessage(msg, sender);
async function until(fn, timeout = 2000) {
  const end = realNow() + timeout;
  while (!fn()) { if (realNow() > end) throw new Error('Fixture timed out'); await delay(10); }
}
const history = () => Object.keys(storage['richos.gptExporter.history']?.exportedConversations || {});
const start = (action, formats = { markdown: true }, limit = 1) => send({ action, formats, limit });

test('website boundaries exclude ChatGPT from every capture mode', () => {
  assert.equal(isChatGPTPage('https://chatgpt.com/c/test'), true);
  for (const url of ['http://chatgpt.com/', 'https://chatgpt.com.evil.test/', 'https://zoom.us/wc/123456789']) assert.equal(isChatGPTPage(url), false);
  for (const url of ['https://chatgpt.com/', 'https://chat.openai.com/']) {
    assert.ok(isExcludedCapturePage(url));
    assert.equal(shouldAutoArm({ url, audible: true, openedAt: 1 }, { armMode: 'auto', armUnknownAudible: true, armDelayMs: 0 }, 100).arm, false);
  }
});
for (const action of ['exportCurrentConversation', 'exportAll', 'exportNewUpdated']) {
  test(`${action} waits for completion, retains retry and cannot close recording`, { timeout: 10000 }, async () => {
    storage['richos.gptExporter.history'] = { exportedConversations: {}, lastSyncTime: null };
    const firstId = downloads.length + 1;
    const running = start(action);
    await until(() => downloads.length === firstId);
    assert.deepEqual(history(), []);
    assert.equal((await module.getStatus()).isRunning, true);
    assert.match((await start(action)).error, /already running/);
    finish(firstId, 'interrupted', 'FILE_FAILED');
    assert.match((await running).error, /FILE_FAILED/);
    assert.deepEqual(history(), []);
    assert.equal(closeCount, 0);
    const beforeRequests = requests.filter(x => x.action === 'getConversation').length;
    const resumed = send({ action: 'resumeExport' });
    await until(() => downloads.length === firstId + 1);
    assert.equal(requests.filter(x => x.action === 'getConversation').length, beforeRequests, 'resume reuses fetched output');
    finish(firstId + 1, 'complete');
    const resumedResult = await resumed;
    assert.equal(resumedResult.totalExported, 1, JSON.stringify(resumedResult));
    assert.deepEqual(history(), [conversations[0].id]);
    assert.equal((await getJob()).status, 'complete');
    assert.equal(closeCount, 0, 'export completion must not close an active recorder');
  });
}
test('partial multi-format save resumes only its unfinished file', { timeout: 10000 }, async () => {
  storage['richos.gptExporter.history'] = { exportedConversations: {}, lastSyncTime: null };
  const id = downloads.length + 1;
  const result = start('exportCurrentConversation', { markdown: true, json: true });
  await until(() => downloads.length === id); finish(id, 'complete');
  await until(() => downloads.length === id + 1); finish(id + 1, 'interrupted', 'FILE_NO_SPACE');
  assert.match((await result).error, /FILE_NO_SPACE/); assert.deepEqual(history(), []);
  const retry = send({ action: 'resumeExport' });
  await until(() => downloads.length === id + 2);
  assert.equal(downloads[id + 1].options.filename, downloads[id].options.filename);
  finish(id + 2, 'complete'); assert.equal((await retry).totalExported, 1);
  assert.deepEqual(history(), [conversations[0].id]);
});
test('ZIP completion acknowledges every conversation only after save', { timeout: 30000 }, async () => {
  storage['richos.gptExporter.history'] = { exportedConversations: {}, lastSyncTime: null };
  count = 4;
  const id = downloads.length + 1;
  const result = start('exportAll', { markdown: true }, 4);
  await until(() => downloads.length === id, 20000);
  assert.ok(downloads[id - 1].options.filename.endsWith('.zip'));
  assert.deepEqual(history(), []); finish(id, 'complete');
  assert.equal((await result).totalExported, 4); assert.equal(history().length, 4); count = 1;
});
test('pause and forced recorder recovery leave an export resumable', { timeout: 10000 }, async () => {
  const id = downloads.length + 1;
  const result = start('exportCurrentConversation');
  await until(() => downloads.length === id);
  assert.equal((await send({ action: 'pauseExport' })).success, true);
  assert.match((await result).error, /paused by user/);
  assert.equal((await getJob()).status, 'paused');
  const next = send({ action: 'resumeExport' });
  await until(() => downloads.length === id + 1);
  await closeOffscreen({ force: true });
  assert.match((await next).error, /Recorder recovery reset/);
  assert.equal((await getJob()).status, 'paused');
});

test('resume rejects changed account and page without mutating recording settings', async () => {
  account = 'other-user:personal';
  assert.match((await send({ action: 'resumeExport' })).error, /account or workspace changed/);
  account = 'test-user:personal';
  tab.url = 'https://chatgpt.com.evil.test/';
  assert.match((await send({ action: 'resumeExport' })).error, /Open chatgpt.com/);
  tab.url = `https://chatgpt.com/c/${conversations[0].id}`;
  assert.deepEqual(storage['richos.settings'].callCapture, { enabled: true });
  assert.equal((await send({ action: 'cancelExport' })).success, true);
  assert.equal((await getJob()).status, 'cancelled');
});
test('End & Export makes one partial ZIP and continuation fetches pending chats first', { timeout: 5000 }, async () => {
  count = 4;
  failItem = conversations[0].id;
  // Hold the next request until End & Export can act on the committed prefix.
  blockedItem = conversations[2].id;
  const before = requests.length;
  const running = start('exportAll', { markdown: true }, 4);
  await until(() => requests.slice(before).some(request => request.id === blockedItem));
  const checkpoint = await send({ action: 'getExportState' });
  assert.equal(checkpoint.fetched, 1);
  assert.equal(checkpoint.excluded, 1);
  const nextId = downloads.length + 1;
  const ending = send({ action: 'endAndExport' });
  await until(() => downloads.length === nextId);
  const archive = generated.at(-1);
  assert.equal(archive.action, 'create-saved-archive');
  assert.equal(archive.report.filename, '000_EXCEPTIONS.json');
  assert.deepEqual(JSON.parse(archive.report.content).exceptions.map(item => item.id), [failItem]);
  assert.deepEqual(archive.ids, [conversations[1].id]);
  finish(nextId, 'complete');
  assert.equal((await ending).partial, true);
  await running;
  blockedItem = null;
  const continuedAt = requests.length;
  const continuation = send({ action: 'resumeExport' });
  await until(() => downloads.length === nextId + 1);
  assert.deepEqual(requests.slice(continuedAt).filter(request => request.action === 'getConversation').map(request => request.id),
    [conversations[2].id, conversations[3].id, conversations[0].id]);
  finish(nextId + 1, 'complete');
  assert.equal((await continuation).totalExported, 2);
  assert.equal((await send({ action: 'getExportState' })).excluded, 1);
  count = 1;
  failItem = null;
});

test('rate limit waits for Retry-After and the startup alarm resumes on a restored tab', { timeout: 5000 }, async () => {
  rateLimit = true;
  const result = await start('exportAll');
  assert.equal(result.deferred, true);
  const state = await send({ action: 'getExportState' });
  assert.equal(state.status, 'cooldown');
  assert.ok(state.resumeAt >= Date.now() + 89_000);
  const calls = requests.length;
  assert.equal((await send({ action: 'checkConnection' })).connected, true);
  assert.deepEqual(requests.slice(calls).map(request => request.action), ['ping']);
  assert.equal([...alarms.values()][0].scheduledTime, state.resumeAt);
  alarms.clear();
  tab.id += 1;
  const writesBeforeBoot = alarmWrites;
  // Cold boot, onInstalled and onStartup all call the same initializer.
  await Promise.all([module.init(), module.init(), module.init()]);
  assert.equal(alarmWrites, writesBeforeBoot + 1);
  const [alarm] = alarms.values();
  assert.equal(alarm.scheduledTime, state.resumeAt);
  timeAdvance += state.resumeAt - Date.now();
  const originalId = downloads.length + 1;
  const firstRequest = requests.length;
  const wake = onAlarm(alarm).then(() => { if (downloads.length !== originalId) throw new Error('Alarm did not start a download'); });
  await Promise.race([until(() => downloads.length === originalId), wake]);
  finish(originalId, 'complete');
  await wake;
  const job = await getJob();
  assert.equal(job.status, 'complete');
  assert.equal(job.tabId, tab.id);
  assert.equal(requests[firstRequest].action, 'getAccountContext');
});

test('a restored tab in a different workspace pauses before fetching', async () => {
  rateLimit = true;
  assert.equal((await start('exportCurrentConversation')).deferred, true);
  const previousAccount = account;
  account = 'test-user:other-workspace';
  tab.id += 1;
  const [alarm] = alarms.values();
  timeAdvance += alarm.scheduledTime - Date.now();
  const firstRequest = requests.length;
  try {
    await onAlarm(alarm);
    assert.deepEqual(requests.slice(firstRequest).map(request => request.action), ['getAccountContext']);
    const job = await getJob();
    assert.equal(job.status, 'paused');
    assert.equal(job.accountKey, previousAccount);
    assert.match(job.error, /account or workspace changed/);
  } finally {
    account = previousAccount;
    await send({ action: 'cancelExport' });
  }
});

test('version 1 checkpoint upgrades cached conversations, output receipts and settings', async () => {
  const prior = createIndexedDB();
  const open = prior.open('richos-gpt-exporter', 1);
  open.onupgradeneeded = () => {
    open.result.createObjectStore('jobs');
    open.result.createObjectStore('cache');
    open.transaction.objectStore('jobs').put({
      id: 'legacy', options: { action: 'exportCurrentConversation', formats: { markdown: true }, downloadFolder: 'Archive' },
      contextKey: 'test-user:personal', startedAt: 100, nextRequestAt: 200, total: 1, tabId: 7,
      status: 'running', files: [{ filename: 'fixture.md', content: 'data' }],
      outputs: { 'Archive/fixture.md': { id: 42, path: 'Archive/fixture.md' } }
    }, 'current');
    open.transaction.objectStore('cache').put(conversations[0],
      JSON.stringify({ action: 'getConversation', id: conversations[0].id }));
  };
  await new Promise(resolve => { open.onsuccess = resolve; });
  const upgraded = createExportStore(prior);
  const job = await upgraded.getJob();
  assert.equal(job.status, 'paused');
  assert.equal(job.folder, 'Archive');
  assert.equal(job.accountKey, 'test-user:personal');
  assert.equal(job.rate.nextRequestAt, 200);
  assert.equal(job.target.conversationId, conversations[0].id);
  assert.deepEqual(await upgraded.get(job, `conversation:${conversations[0].id}`), conversations[0]);
  assert.equal((await upgraded.get(job, 'download:0:Archive/fixture.md')).id, 42);
  assert.deepEqual(await upgraded.get(job, 'legacy:ids'), [conversations[0].id]);
});

test('permission denial and page-origin messages cannot start exports', async () => {
  allowed = false;
  assert.match((await start('exportAll')).error, /Enable ChatGPT access/);
  allowed = true;
  assert.match((await module.onMessage({ action: 'exportAll' }, { id: 'test', url: 'https://chatgpt.com/', tab })).error, /RichOS Helper/);
});
test('explicit migration preserves call settings and rejects malicious paths/history', async () => {
  const data = { gpt_exporter_settings: { downloadFolder: 'Tëster/中文', exportLimit: 5 },
    gpt_exporter_sync_data: { exportedConversations: { [conversations[0].id]: { exportedAt: '2026-10-02T12:00:00Z', updateTime: '2026-10-01T12:00:00Z' } }, lastSyncTime: null } };
  assert.equal((await send({ action: 'importMigration', data })).success, true);
  assert.equal(storage['richos.settings'].gptExporter.downloadFolder, 'Tëster/中文');
  assert.deepEqual(storage['richos.settings'].callCapture, { enabled: true });
  assert.deepEqual((await send({ action: 'exportMigration' })).data.history, storage['richos.gptExporter.history']);
  for (const path of ['../x', '/x', 'C:/x', 'a/../x', 'a\\x', 'x\0y']) assert.throws(() => validateDownloadPath(path));
  assert.equal(validateDownloadPath('Tëster/中文 [ok].md'), 'Tëster/中文 [ok].md');
  assert.throws(() => validateMigration({ history: { exportedConversations: JSON.parse('{"__proto__":{}}') } }));
});
test('shared document leases survive routine closure and forced recovery notifies its owner', async () => {
  recording = false;
  let reset = false;
  const release = await acquireOffscreen('gptExporter', () => { reset = true; });
  assert.equal(await closeOffscreen(), false);
  assert.equal(reset, false);
  await closeOffscreen({ force: true }); assert.equal(reset, true);
  await release();
});
test('content bridge installs once, runs only on ChatGPT and ignores other modules', async () => {
  const source = await readFile(new URL('../modules/gpt-exporter/content.js', import.meta.url), 'utf8');
  const handlers = [], calls = [];
  const context = vm.createContext({ location: { origin: 'https://chatgpt.com' }, window: { location: { href: 'https://chatgpt.com/' } },
    document: { cookie: '', querySelectorAll: () => [] }, console, AbortController, setTimeout, clearTimeout,
    chrome: { runtime: { id: 'test', onMessage: { addListener: fn => handlers.push(fn) } } },
    fetch: async url => { calls.push(url); return { ok: true, json: async () => ({ accessToken: 'synthetic-token', user: { id: 'synthetic-user' } }) }; }
  });
  vm.runInContext(source, context); vm.runInContext(source, context);
  assert.equal(handlers.length, 1);
  assert.equal(handlers[0]({ module: 'callCapture', action: 'ping' }, {}, () => {}), false);
  const request = message => new Promise(resolve => handlers[0](
    { module: 'gptExporterBridge', ...message }, { id: 'test' }, resolve));
  assert.equal((await request({ action: 'ping' })).success, true);
  assert.equal(calls.length, 0, 'panel polling makes no ChatGPT requests');
  assert.equal((await request({ action: 'getAccountContext' })).accountKey, 'synthetic-user:personal');
  const denied = await request({ action: 'getConversation', accountKey: 'different:personal', id: 'test' });
  assert.match(denied.error, /account or workspace changed/);
  assert.equal(calls.length, 1);
  const other = vm.createContext({ location: { origin: 'https://meet.google.com' } });
  vm.runInContext(source, other); assert.equal(other.__richosGptExporterBridgeV2, undefined);
});

test('core registry routes exporter separately and retains an active call warning', async () => {
  const registry = await import('../core/registry.js');
  registry.registerModule({ id: 'callCapture', defaults: { enabled: true }, getStatus: async () => ({ active: true, level: 'red', reasons: [{ code: 'disk-write-failed' }] }) });
  registry.registerModule(module);
  const status = await registry.routeMessage({ type: 'core:get-status' }, sender);
  assert.equal(status.modules.callCapture.level, 'red');
  assert.ok(status.modules.gptExporter);
  assert.equal((await registry.routeMessage({ module: 'gptExporter', action: 'getStats' }, sender)).totalExported, history().length);
  const before = structuredClone(storage['richos.settings'].callCapture);
  await registry.routeMessage({ type: 'core:update-settings', moduleId: 'gptExporter', patch: { exportLimit: 9 } }, sender);
  assert.deepEqual(storage['richos.settings'].callCapture, before);
  assert.equal((await registry.routeMessage({ type: 'core:get-status' }, sender)).modules.callCapture.level, 'red');
});
