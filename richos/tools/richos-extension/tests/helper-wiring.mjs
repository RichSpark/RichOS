import assert from 'node:assert/strict';
import { KEYS } from '../core/constants.js';

const stored = {
  [KEYS.settings]: { callCapture: { armMode: 'manual' }, gptExporter: { format: 'markdown' } },
  [KEYS.sessionIndex]: [{ sessionId: 'retained-call', exportPending: true }],
};
const local = {
  async get(key) { return structuredClone({ [key]: stored[key] }); },
  async set(values) { Object.assign(stored, structuredClone(values)); },
};
const listeners = new Set();
const unusedEvent = { addListener() {} };
let offscreen = false;

async function sendMessage(message) {
  for (const handler of listeners) {
    let respond;
    const reply = new Promise(resolve => { respond = resolve; });
    if (handler(message, {}, respond) === true) return reply;
  }
  return undefined;
}

globalThis.chrome = {
  runtime: {
    onMessage: { addListener(handler) { listeners.add(handler); } },
    onInstalled: unusedEvent,
    onStartup: unusedEvent,
    async getContexts() { return offscreen ? [{}] : []; },
    sendMessage,
  },
  tabs: {
    onUpdated: unusedEvent, onCreated: unusedEvent, onRemoved: unusedEvent, onReplaced: unusedEvent,
    async query() { return []; },
  },
  alarms: { create() {}, onAlarm: unusedEvent },
  downloads: { async setUiOptions() {} },
  storage: { local, session: { async get() { return {}; } } },
  offscreen: {
    async createDocument() { offscreen = true; },
    async closeDocument() { offscreen = false; },
  },
  permissions: { async contains() { return false; } },
};
globalThis.indexedDB = {
  open() {
    const result = { transaction: () => ({ objectStore: () => ({
      getAll() {
        const request = { result: [] };
        queueMicrotask(() => request.onsuccess());
        return request;
      },
    }) }) };
    const request = { result };
    queueMicrotask(() => request.onsuccess());
    return request;
  },
};

await import('../core/offscreen.js');
await import('../background.js');
const status = await sendMessage({ target: 'sw', type: 'core:get-status' });
assert.deepEqual(Object.keys(status.modules), ['callCapture']);
assert.equal(status.modules.callCapture.armMode, 'manual');
assert.deepEqual(status.modules.callCapture.pendingExports, stored[KEYS.sessionIndex]);

const blob = await sendMessage({ target: 'offscreen', type: 'core:mint-blob-url', text: 'recording metadata' });
assert.match(blob.url, /^blob:/);
const resourceStatus = () => sendMessage({ target: 'offscreen', type: 'core:resource-status' });
assert.deepEqual(await resourceStatus(), { ok: true, busy: true });
await sendMessage({ target: 'offscreen', type: 'core:revoke-blob-url', url: blob.url });
assert.deepEqual(await resourceStatus(), { ok: true, busy: false });
const recorderStatus = await sendMessage({ target: 'offscreen', type: 'cc:status' });
assert.equal(recorderStatus.active, false);

function element() {
  return { children: [], addEventListener() {}, appendChild(child) { this.children.push(child); } };
}
const nodes = new Map(['modules', 'mic-state', 'mic-grant', 'host-state', 'host-grant', 'alerts'].map(id => [id, element()]));
globalThis.document = { getElementById: id => nodes.get(id), createElement: element };
Object.defineProperty(globalThis, 'navigator', { value: { permissions: { async query() { return { state: 'prompt' }; } } } });

await import('../options/options.js');
await new Promise(resolve => setImmediate(resolve));
assert.deepEqual(nodes.get('modules').children.map(node => node.innerHTML), ['<h2>Call capture</h2>']);
assert.deepEqual(stored[KEYS.settings].gptExporter, { format: 'markdown' });
console.log('PASS Helper exposes only call capture, retains recordings and serves the recorder and options');
