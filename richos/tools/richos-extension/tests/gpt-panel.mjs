import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import vm from 'node:vm';
const root = new URL('../modules/gpt-exporter/', import.meta.url);
const html = await readFile(new URL('panel.html', root), 'utf8');
const source = await readFile(new URL('panel.js', root), 'utf8');
const elements = new Map(), messages = [], timers = [], listeners = [], windows = [];
function element() {
  const classes = new Set();
  return { value: '', checked: false, disabled: true, hidden: false, style: {}, dataset: {}, children: [], handlers: {}, textContent: '',
    classList: { add: x => classes.add(x), remove: (...x) => x.forEach(y => classes.delete(y)), contains: x => classes.has(x), toggle: (x, on) => on ? classes.add(x) : classes.delete(x) },
    appendChild(child) { this.children.push(child); }, addEventListener(type, fn) { this.handlers[type] = fn; }, querySelector() { return this; },
    get firstChild() { return this.children[0]; }, remove() {}, click() {} };
}
for (const match of html.matchAll(/id="([^"]+)"/g)) elements.set(match[1], element());
elements.get('formatMarkdown').checked = true;
let initialize, jobStatus = 'running';
let finishingEarly = false;
const archive = Promise.withResolvers();
const pause = Promise.withResolvers();
let resumeAt = Date.now() + 90000;
const audit = { projectEntries: 1, mainEntries: 2, uniqueConversations: 2, repeatedEntries: 1,
  inBothLists: 1, examples: [{ title: 'Fixture' }] };
const chrome = {
  permissions: { async contains() { return true; }, async request() { return true; } },
  runtime: { lastError: null, getURL: p => 'chrome-extension://test/'+p,
    onMessage: { addListener: fn => listeners.push(fn) },
    sendMessage(message, callback) {
      messages.push(message);
      let response;
      if (message.type === 'core:get-settings') response = { settings: { gptExporter: { downloadFolder: '中文', exportLimit: 7, includeAboveBranchedFrom: false } } };
      else if (message.type === 'core:update-settings') response = { ok: true };
      else if (message.action === 'checkConnection') response = { connected: true };
      else if (message.action === 'getCurrentConversationTarget') response = { available: true, conversationId: 'test' };
      else if (message.action === 'getStats') response = { totalExported: 2, lastSyncTime: null };
      else if (message.action === 'getExportState') response = {
        id: 'job', status: jobStatus, phase: jobStatus === 'running' ? (finishingEarly ? 'exporting' : 'saving') : jobStatus,
        current: 1, total: 2, listed: 2, projects: 1, fetched: 1, pending: 1, saved: 0, excluded: 0,
        isRunning: ['running', 'cooldown'].includes(jobStatus), canCancel: jobStatus !== 'complete',
        canResume: jobStatus === 'paused' || jobStatus === 'partial', canEnd: jobStatus === 'cooldown',
        spacingMs: 6100, retryLevel: 0, listingComplete: true, processed: 1,
        resumeAt: jobStatus === 'cooldown' ? resumeAt : null, partial: jobStatus === 'partial', remaining: 1,
        finishingEarly
      };
      else if (message.action === 'getListingAudit') response = { audit };
      else if (message.action === 'endAndExport') return archive.promise;
      else if (message.action === 'pauseExport') return pause.promise;
      else response = { totalExported: 1, success: true };
      if (callback) { queueMicrotask(() => callback(response)); return; }
      return Promise.resolve(response);
    }
  }, windows: { create(options) { windows.push(options); } }
};
const context = vm.createContext({ chrome, document: { getElementById: id => elements.get(id), createElement: element, addEventListener(type, fn) { if (type === 'DOMContentLoaded') initialize = fn; } },
  window: { innerWidth: 420, close() {} }, console: { log() {}, error() {} }, Date, URL, Blob, setTimeout() {}, setInterval(fn) { timers.push(fn); }, alert() {}, confirm() { return true; } });
vm.runInContext(source, context);
await initialize();
assert.equal(elements.get('btnEnableAccess').hidden, true);
assert.equal(elements.get('accessHint').hidden, true);
await elements.get('btnPopout').handlers.click();
assert.equal(windows[0].url, 'chrome-extension://test/modules/gpt-exporter/panel.html');
const beforePoll = elements.get('logOutput').children.length;
await vm.runInContext('checkExportState()', context);
assert.equal(elements.get('logOutput').children.length, beforePoll, 'running-state polling must stay quiet');
assert.equal(elements.get('downloadFolder').value, '中文');
assert.equal(elements.get('exportLimit').value, 7);
assert.equal(elements.get('includeAboveBranchedFrom').checked, false);
assert.equal(elements.get('btnExportAll').disabled, true, 'reopened panel must show existing export');
assert.equal(elements.get('progressText').textContent, 'Saving export... waiting for Chrome to finish');
jobStatus = 'cooldown';
await vm.runInContext('checkExportState()', context);
assert.equal(elements.get('jobStatusTitle').textContent, 'ChatGPT rate limit');
assert.match(elements.get('jobRetryTime').textContent, /Resuming in \d+ seconds/);
assert.equal(elements.get('btnPauseProcess').disabled, false);
assert.equal(elements.get('btnEndExport').disabled, false);
assert.match(elements.get('listingAuditCounts').textContent, /2 unique chats/);
resumeAt = Date.now() + 60000;
await vm.runInContext('checkExportState()', context);
assert.match(elements.get('jobRetryTime').textContent, /Resuming in 60 seconds/);
const pauseButton = elements.get('btnPauseProcess');
const cancelButton = elements.get('btnCancelProcess');
const ending = elements.get('btnEndExport').handlers.click();
await vm.runInContext('checkExportState()', context);
assert.equal(pauseButton.disabled, true, 'pause is locked while switching to the archive');
assert.equal(cancelButton.disabled, true);
finishingEarly = true;
jobStatus = 'running';
await vm.runInContext('checkExportState()', context);
assert.equal(pauseButton.disabled, false, 'pause is available while the archive saves');
assert.equal(cancelButton.disabled, false, 'cancel is available while the archive saves');
const pausing = pauseButton.handlers.click();
archive.resolve({ ending: true });
await ending;
assert.equal(pauseButton.disabled, true, 'an older response cannot unlock a newer action');
assert.equal(cancelButton.disabled, true);
jobStatus = 'paused';
pause.resolve({ success: true });
await pausing;
assert.equal(elements.get('btnResume').disabled, false);
finishingEarly = false;
jobStatus = 'complete';
const idleLogCount = elements.get('logOutput').children.length;
await vm.runInContext('checkExportState()', context);
assert.equal(elements.get('logOutput').children.length, idleLogCount, 'current-target polling must stay quiet');
assert.equal(elements.get('btnExportAll').disabled, false, 'completed job must re-enable reopened controls');
await elements.get('btnExportCurrent').handlers.click();
const start = messages.find(m => m.action === 'exportCurrentConversation');
assert.equal(start.module, 'gptExporter'); assert.equal(start.target, 'sw');
assert.equal(start.downloadFolder, '中文'); assert.equal(start.limit, 7);
assert.equal(start.formats.markdown, true); assert.equal(start.formats.json, false);
assert.equal(start.formats.includeAboveBranchedFrom, false);
const beforeOther = messages.length;
listeners[0]({ module: 'callCapture', type: 'gpt:progress' });
assert.equal(messages.length, beforeOther);
jobStatus = 'partial';
listeners[0]({ module: 'gptExporter', type: 'gpt:progress' });
await vm.runInContext('checkExportState()', context);
assert.equal(elements.get('btnResume').textContent, 'Export Remaining');
await elements.get('btnResume').handlers.click();
assert.ok(messages.some(message => message.action === 'resumeExport'));
assert.ok(html.includes('btnResume') && html.includes('historyFile') && html.includes('btnEnableAccess'));
const css = await readFile(new URL('popup.css', root), 'utf8');
assert.match(css, /\[hidden\]\s*\{\s*display:\s*none\s*!important/);
assert.ok(css.includes('.hidden') && css.includes('.progress-fill'), 'panel ships its own style classes');
console.log('PASS exporter controls, namespaced settings/messages, saving status and popup reopening');
