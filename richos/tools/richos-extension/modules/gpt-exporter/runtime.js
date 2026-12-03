import { acquireOffscreen, callOffscreen, closeOffscreen } from '../../core/offscreen-host.js';
import { buildExportFiles } from './export/files.js';
import { createDownloadManager } from './lib/downloads.js';
import { createExportRunner, recordJobEvent, ZIP_THRESHOLD } from './lib/export-job.js';
import { parseChatGPTConversationUrl } from './lib/chatgpt-url.js';
import { createExportStore } from './jobs.js';
import { validateDownloadPath } from './migration.js';
import { isChatGPTPage } from './sites.js';
import { filterNeedingExport, getStats, markMultipleExported } from './sync/tracker.js';

export const ORIGINS = ['https://chatgpt.com/*'];
const BRIDGE = 'gptExporterBridge';
const MODULE = 'gptExporter';
const JOB_ALARM = 'richos.gptExporter.resume';
const AUTOMATIC = ['running', 'waiting', 'cooldown'];
const TERMINAL = ['complete', 'partial', 'cancelled'];
const store = createExportStore();

let activeRun;
let pendingControl;
let restoration;

export async function selectedTab() {
  const tabs = (await chrome.tabs.query({ url: ORIGINS })).filter(tab => isChatGPTPage(tab.url));
  const tab = tabs.filter(tab => tab.active).sort((a, b) => (b.lastAccessed || 0) - (a.lastAccessed || 0))[0] || tabs[0];
  if (!tab) throw new Error('Open chatgpt.com to export conversations.');
  return tab;
}

function conversationTarget(tab) {
  const parsed = isChatGPTPage(tab?.url) && parseChatGPTConversationUrl(tab.url);
  return parsed ? { ...parsed, tabId: tab.id } : null;
}

export async function currentTarget() {
  const [focused] = await chrome.tabs.query({ active: true, lastFocusedWindow: true });
  const target = conversationTarget(focused);
  if (target) return target;
  const matches = (await chrome.tabs.query({ active: true })).map(conversationTarget).filter(Boolean);
  if (matches.length === 1) return matches[0];
  throw new Error(matches.length ? 'Focus the ChatGPT conversation you want to export.'
    : 'Open the ChatGPT conversation you want to export.');
}

async function pinnedTab(tabId) {
  const tab = await chrome.tabs.get(tabId).catch(() => null);
  if (!isChatGPTPage(tab?.url)) {
    throw Object.assign(new Error('The original ChatGPT tab is gone or left chatgpt.com.'), { blocking: true });
  }
  return tab;
}

async function restoredTabId(tabId) {
  const tab = await chrome.tabs.get(tabId).catch(() => null);
  return isChatGPTPage(tab?.url) ? tab.id : (await selectedTab()).id;
}

export async function requestTab(tab, message, signal) {
  signal?.throwIfAborted();
  const request = { ...message, module: BRIDGE };
  try {
    return await chrome.tabs.sendMessage(tab.id, request, { frameId: 0 });
  } catch (error) {
    signal?.throwIfAborted();
    // A vanished receiver can be installed. A closed reply channel could
    // mean the old receiver already sent the backend request.
    if (!error.message.includes('Receiving end does not exist')) throw error;
    await chrome.scripting.executeScript({ target: { tabId: tab.id }, files: ['modules/gpt-exporter/content.js'] });
    signal?.throwIfAborted();
    return chrome.tabs.sendMessage(tab.id, request, { frameId: 0 });
  }
}

function projectKey(id) {
  return id?.match(/^g-p-[a-f0-9]{32}/)?.[0] || id;
}

async function projects(request, report = async () => {}) {
  const items = new Map();
  const seen = new Set();
  const add = entries => {
    for (const item of entries || []) {
      const id = projectKey(item.gizmo?.id || item.id);
      if (id) items.set(id, item);
    }
  };
  let cursor = null;
  do {
    const response = await request({ action: 'getProjectsList', cursor }, true, [404]);
    if (response.status === 404) {
      const fallback = await request({ action: 'getProjectsList', source: 'discovery' }, true, [404]);
      if (!fallback.error) add(fallback.items);
      break;
    }
    add(response.items);
    await report(items.size);
    cursor = response.cursor;
    if (cursor && seen.has(cursor)) throw new Error('Project pagination repeated a cursor. Export paused.');
    seen.add(cursor);
  } while (cursor);
  if (!items.size) add((await request({ action: 'getProjectsList', source: 'dom' })).items);
  return items;
}

async function discover(job, request, report) {
  if (job.kind === 'current') {
    if (!job.target) throw new Error('This interrupted export predates saved chat targets. Cancel it and export the original chat again.');
    const { conversationId, projectId } = job.target;
    if (!projectId) return [{ id: conversationId }];
    const project = (await projects(request)).get(projectKey(projectId));
    return [{ id: conversationId, _projectId: projectId,
      _projectName: project?.gizmo?.display?.name || project?.display?.name || projectId }];
  }

  // Project entries win when an ID also appears in the main listing.
  const all = new Map();
  const fetchLimit = job.kind === 'new' && job.limit && (await getStats()).totalExported > 0
    ? Math.max(job.limit * 3, job.limit + 100) : job.limit;
  const projectList = await projects(request, count => report(0, count));
  for (const [id, project] of projectList) {
    const projectId = project.gizmo?.id || project.id || id;
    const projectName = project.gizmo?.display?.name || project.display?.name || projectId;
    const seen = new Set();
    let cursor = '0';
    do {
      const response = await request({ action: 'getProjectConversations', projectId, cursor });
      if (!Array.isArray(response.items)) throw new Error('Invalid project conversation list. Export paused.');
      for (const item of response.items) {
        if (item.id && !all.has(item.id)) all.set(item.id, { ...item, _projectId: projectId, _projectName: projectName });
      }
      await report(all.size, projectList.size);
      cursor = response.cursor;
      if (cursor && seen.has(cursor)) throw new Error('Conversation pagination repeated a cursor. Export paused.');
      seen.add(cursor);
    } while (cursor && (!fetchLimit || all.size < fetchLimit));
    if (fetchLimit && all.size >= fetchLimit) break;
  }

  const seenPages = new Set();
  for (let offset = 0; !fetchLimit || all.size < fetchLimit; offset += 28) {
    const response = await request({ action: 'getConversationsList', offset, limit: 28 });
    if (!Array.isArray(response.items)) throw new Error('Invalid conversation list. Export paused.');
    if (!response.items.length) break;
    const ids = JSON.stringify(response.items.map(item => item.id));
    if (seenPages.has(ids)) throw new Error('The main conversation listing repeated a page. Export paused.');
    seenPages.add(ids);
    for (const item of response.items) {
      if (item.id && !all.has(item.id)) all.set(item.id, item);
    }
    await report(all.size, projectList.size);
  }
  const meta = [...all.values()];
  return job.kind === 'new' ? filterNeedingExport(meta) : meta;
}

function notify() {
  // The UI reads the checkpoint. No conversation data is broadcast.
  chrome.runtime.sendMessage({ type: 'gpt:progress', module: MODULE }).catch(() => {});
}

export function stateFromJob(job) {
  if (!job) return { isRunning: Boolean(activeRun), phase: null };
  const lastOutput = job.results.at(-1);
  const unfinished = !TERMINAL.includes(job.status);
  return {
    id: job.id, status: job.status, phase: job.phase, isRunning: AUTOMATIC.includes(job.status),
    current: job.phase === 'fetching_list' ? job.listed || 0 : job.cursor, total: job.total,
    fetched: job.fetched, pending: job.status === 'cancelled' ? 0 : Math.max(0, job.total - job.cursor),
    saved: job.saved, processed: job.cursor, excluded: job.exceptions.length,
    failed: Number(job.status === 'paused' && Boolean(job.error) && !job.error.startsWith('Export paused by user')),
    exceptionsReport: job.exceptionsReportSaved && lastOutput
      ? (lastOutput.exceptionsReport ? `${lastOutput.exceptionsReport} inside ${lastOutput.filename}` : lastOutput.filename) : null,
    error: job.error, resumeAt: job.resumeAt, cooldownUntil: job.rate.cooldownUntil,
    retryLevel: job.rate.level, spacingMs: job.rate.spacingMs, events: job.events,
    listed: job.listed || 0, projects: job.projects || 0, activity: job.activity,
    listingComplete: Boolean(job.metaSaved), partial: job.status === 'partial',
    finishingEarly: Boolean(job.finishEarly), remaining: Math.max(0, job.total - job.saved),
    canEnd: unfinished && !job.finishEarly && job.fetched > 0 && job.phase !== 'exporting' && !job.saving,
    canResume: job.status === 'paused' || job.status === 'partial', canCancel: unfinished
  };
}

function stopError(mode) {
  const [code, message] = {
    cancel: ['EXPORT_CANCELLED', 'Export cancelled by user. Downloaded files are kept.'],
    end: ['EXPORT_END', 'Ending fetches and exporting saved conversations.'],
    pause: ['EXPORT_PAUSED', 'Export paused by user. Progress is saved.']
  }[mode];
  return Object.assign(new Error(message), { code });
}

function exporterOffscreen(message) {
  return callOffscreen({ module: MODULE, ...message });
}

const manager = createDownloadManager({
  downloads: chrome.downloads,
  revokeBlobUrl: url => url && exporterOffscreen({ action: 'revoke-blob-url', url })
});

function outputPath(job, filename) {
  const folder = job.folder.replace(/^[/\\]+|[/\\]+$/g, '');
  return validateDownloadPath(folder ? `${folder}/${filename}` : filename);
}

async function saveOutput(job, filename, message, signal) {
  signal.throwIfAborted();
  const path = outputPath(job, filename);
  const key = `download:${job.saved}:${path}`;
  const receipt = await store.get(job, key);
  const item = receipt && (await chrome.downloads.search({ id: receipt.id })).find(item => item.id === receipt.id);
  if (item?.state === 'complete' && item.exists !== false && receipt.output) {
    if (receipt.url) await exporterOffscreen({ action: 'revoke-blob-url', url: receipt.url });
    return receipt.output;
  }

  const makeBlob = item?.state !== 'in_progress' || !receipt.output;
  const abortPackaging = () => {
    void exporterOffscreen({ action: 'abort-packaging', jobId: job.id });
    manager.cancelPending();
  };
  signal.addEventListener('abort', abortPackaging, { once: true });
  let release;
  let url;
  let delegated = false;
  // Large ZIPs and Chrome saves can outlast the MV3 worker's idle window.
  const keepAlive = setInterval(() => {
    void chrome.runtime.getPlatformInfo().catch(() => {});
  }, 20_000);
  try {
    let output = receipt?.output;
    if (makeBlob) {
      release = await acquireOffscreen(MODULE, () => activeRun?.controller.abort(
        new Error('Recorder recovery reset the export document. Resume to retry saving.')));
      signal.throwIfAborted();
      const response = await exporterOffscreen({ ...message, jobId: job.id });
      if (!response?.success) {
        signal.throwIfAborted();
        throw new Error(response?.error || 'The archive builder did not respond. Your progress is saved.');
      }
      const { url: blobUrl, success, ...outputReceipt } = response;
      url = blobUrl;
      output = outputReceipt;
    }
    signal.throwIfAborted();
    // Legacy receipts have no packaging result. Rebuild that result but still
    // reuse the completed download if its file exists.
    if (item?.state === 'complete' && item.exists !== false) return output;
    const existingId = item?.state === 'in_progress' ? item.id : undefined;
    const startedAt = existingId === undefined ? Date.now() : receipt.startedAt;
    delegated = true;
    await manager.download(url, path, {
      existingId,
      isCancelled: () => signal.aborted,
      waitTimeoutMs: Math.max(1, 600_000 - (Date.now() - startedAt)),
      onStarted: id => store.put(job, key, { id, url: existingId === undefined ? url : receipt.url, startedAt, output })
    });
    return output;
  } finally {
    clearInterval(keepAlive);
    signal.removeEventListener('abort', abortPackaging);
    const urls = new Set([!delegated && url, receipt?.url].filter(Boolean));
    await Promise.all([...urls].map(url => exporterOffscreen({ action: 'revoke-blob-url', url })));
    await release?.().catch(() => {});
    if (!release && receipt?.url) await closeOffscreen().catch(() => {});
  }
}

function reportFile(job, exported) {
  return {
    filename: '000_EXCEPTIONS.json', mimeType: 'application/json',
    content: JSON.stringify({ jobId: job.id, generatedAt: new Date().toISOString(),
      requested: job.total, exported, notExported: job.exceptions.length, exceptions: job.exceptions }, null, 2)
  };
}

async function acknowledge(conversations) {
  await markMultipleExported(conversations.map(c => ({
    id: c.conversation_id || c.id,
    updateTime: typeof c.update_time === 'number' ? new Date(c.update_time * 1000).toISOString()
      : c.update_time || new Date().toISOString()
  })));
}

async function matchingLegacyFiles(job, ids) {
  const oldIds = new Set(await store.get(job, 'legacy:ids'));
  if (oldIds.size !== ids.length || !ids.every(id => oldIds.has(id))) return null;
  return store.get(job, 'legacy:files');
}

async function saveFiles(files, job, signal) {
  if (files.length > ZIP_THRESHOLD) {
    const date = new Date(job.startedAt).toISOString().slice(0, 10);
    const filename = `ChatGPT_Export_${date}.zip`;
    await saveOutput(job, filename, { action: 'create-zip-blob-url', files }, signal);
    return [{ type: 'zip', filename, fileCount: files.length }];
  }
  const results = [];
  for (const file of files) {
    await saveOutput(job, file.filename, { ...file, action: 'create-blob-url' }, signal);
    results.push({ type: file.mimeType === 'text/markdown' ? 'markdown' : 'json', filename: file.filename });
  }
  return results;
}

const runner = createExportRunner({
  store, discover, notify,
  send: async (message, signal) => requestTab(await pinnedTab(activeRun.tabId), message, signal),
  schedule: when => chrome.alarms.create(JOB_ALARM, { when }),
  async finishBatch(batch, job, signal) {
    // A stored plan fixes JSON filenames across midnight and preserves 1.1 receipts.
    let files = await store.get(job, 'output:files')
      || await matchingLegacyFiles(job, batch.map(c => c.conversation_id || c.id));
    if (!files) {
      files = buildExportFiles(batch, job.formats);
      await store.put(job, 'output:files', files);
    }
    const results = await saveFiles(files, job, signal);
    signal.throwIfAborted();
    await acknowledge(batch);
    return results;
  },
  async finishArchive(metas, job, signal) {
    const legacy = !job.finishEarly && !job.exceptions.length
      ? await matchingLegacyFiles(job, metas.map(({ id }) => id)) : null;
    if (legacy?.length > ZIP_THRESHOLD) {
      const [result] = await saveFiles(legacy, job, signal);
      const batch = await Promise.all(metas.map(({ id }) => store.get(job, `conversation:${id}`)));
      signal.throwIfAborted();
      await acknowledge(batch);
      return result;
    }
    const filename = `ChatGPT_Export_${job.id.slice(0, 8)}.zip`;
    const report = job.exceptions.length && !job.exceptionsReportSaved ? reportFile(job, job.saved + metas.length) : null;
    const { exported, fileCount } = await saveOutput(job, filename, {
      action: 'create-saved-archive', ids: metas.map(({ id }) => id), formats: job.formats, report
    }, signal);
    signal.throwIfAborted();
    if (exported.length) await acknowledge(exported);
    return { type: 'zip', filename, fileCount, exceptionsReport: report?.filename };
  },
  async finishExceptions(job, signal) {
    const file = reportFile(job, job.saved);
    await saveOutput(job, file.filename, { ...file, action: 'create-blob-url' }, signal);
    return { type: 'exceptions', filename: file.filename };
  }
});

async function requireAccess() {
  if (!await chrome.permissions.contains({ origins: ORIGINS })) {
    throw new Error('Enable ChatGPT access before exporting.');
  }
}

async function execute(job, { rebindTab = false } = {}) {
  const controller = new AbortController();
  const run = { controller, tabId: job.tabId, jobId: job.id };
  activeRun = run;
  run.promise = (async () => {
    try {
      // If Chrome terminates the worker between checkpoints, this wakes it again.
      await chrome.alarms.create(JOB_ALARM, { when: Date.now() + 120_000 });
      if (!job.finishEarly) {
        await requireAccess();
        // Chrome can restore the original site in a tab with a new ID.
        // The runner verifies account and workspace before resuming.
        if (rebindTab) run.tabId = job.tabId = await restoredTabId(job.tabId);
      }
      const { job: checkpoint, ...result } = await runner.run(job, { signal: controller.signal });
      if (!AUTOMATIC.includes((checkpoint || job).status)) {
        await chrome.alarms.clear(JOB_ALARM).catch(() => {});
      }
      if (['complete', 'partial'].includes(job.status)) await store.clearResponses().catch(() => {});
      return result;
    } catch (error) {
      job.status = job.phase = 'paused';
      job.error = error.message;
      job.resumeAt = null;
      await store.save(job);
      await chrome.alarms.clear(JOB_ALARM);
      notify();
      return { error: error.message };
    } finally {
      activeRun = null;
    }
  })();
  return run.promise;
}

function control(work) {
  if (pendingControl) return Promise.reject(new Error('An export action is already in progress.'));
  pendingControl = Promise.resolve().then(work).finally(() => { pendingControl = null; });
  return pendingControl;
}

export function startExport(kind, message) {
  return control(async () => {
    if (activeRun) throw new Error('An export is already running.');
    await requireAccess();
    const formats = message.formats;
    if (!formats?.markdown && !formats?.json) throw new Error('Select at least one export format.');
    const folder = (message.downloadFolder || '').trim().replace(/^[/\\]+|[/\\]+$/g, '');
    if (folder) validateDownloadPath(`${folder}/export`);
    const target = kind === 'current' ? await currentTarget() : null;
    const tabId = target?.tabId ?? (await selectedTab()).id;
    const limit = kind !== 'current' && Number.isSafeInteger(message.limit) ? Math.max(0, message.limit) : 0;
    const job = await runner.create({ kind, formats, folder, limit, target, tabId, startedAt: Date.now() });
    notify();
    // Release admission immediately so the panel can pause or cancel this run.
    return { run: execute(job) };
  }).then(({ run }) => run);
}

async function resume(job) {
  if (job.status === 'partial') {
    const excluded = new Set(job.exceptions.map(item => item.id));
    const saved = new Set(job.meta.filter(item => !excluded.has(item.id)).slice(0, job.saved).map(item => item.id));
    const remaining = job.meta.filter(item => !saved.has(item.id));
    const meta = [...remaining.filter(item => !excluded.has(item.id)), ...remaining.filter(item => excluded.has(item.id))];
    return runner.create({ kind: 'remaining', meta, formats: job.formats, folder: job.folder, limit: 0,
      accountKey: job.accountKey, tabId: await restoredTabId(job.tabId),
      listed: meta.length, projects: job.projects, startedAt: Date.now() });
  }
  job.rate.consecutive429 = 0;
  job.transient = null;
  job.authRetry = null;
  return job;
}

export function resumeExport() {
  return control(async () => {
    if (activeRun) throw new Error('An export is already running.');
    const job = await store.getJob();
    if (!job || !stateFromJob(job).canResume) throw new Error('No paused or partial export to resume.');
    if (!job.finishEarly) await requireAccess();
    return { run: execute(await resume(job), { rebindTab: true }) };
  }).then(({ run }) => run);
}

export function stopExport(mode) {
  return control(async () => {
    let job = await store.getJob();
    const state = stateFromJob(job);
    if (!state.canCancel || (mode === 'end' && !state.canEnd)) {
      throw new Error(mode === 'end' ? 'No fetched conversations are available to export.' : 'No unfinished export.');
    }
    const reason = stopError(mode);
    const run = activeRun;
    if (run) {
      run.controller.abort(reason);
      if (run.tabId) await chrome.tabs.sendMessage(run.tabId, {
        module: BRIDGE, action: 'abortExportRequests', jobId: run.jobId
      }, { frameId: 0 }).catch(() => {});
      manager.cancelPending();
      await run.promise;
    }
    job = await store.getJob();
    if (['complete', 'partial'].includes(job.status)) return { success: true };
    for (const receipt of await store.getDownloads(job)) {
      const items = await chrome.downloads.search({ id: receipt.id }).catch(() => []);
      if (items.some(item => item.state === 'in_progress')) await chrome.downloads.cancel(receipt.id).catch(() => {});
      if (receipt.url) await exporterOffscreen({ action: 'revoke-blob-url', url: receipt.url });
    }
    job.status = job.phase = mode === 'cancel' ? 'cancelled' : 'paused';
    job.error = mode === 'pause' ? reason.message : null;
    job.activity = reason.message;
    job.resumeAt = null;
    if (mode === 'end') job.finishEarly = true;
    if (job.events.at(-1)?.message !== reason.message) recordJobEvent(job, reason.message);
    await store.save(job);
    await chrome.alarms.clear(JOB_ALARM);
    if (mode === 'cancel') await store.clearResponses();
    notify();
    return mode === 'end' ? { run: execute(job) } : { success: true };
  }).then(result => result.run || result);
}

export function editHistory(work) {
  return control(async () => {
    const job = await store.getJob(false);
    if (activeRun || stateFromJob(job).canCancel) throw new Error('Finish or cancel the export first.');
    return work();
  });
}

export async function exportStatus() {
  return stateFromJob(await store.getJob(false));
}

export async function discoveryAudit(jobId) {
  const job = await store.getJob(false);
  return job?.id === jobId && job.metaSaved ? store.getDiscoveryAudit(job) : null;
}

export function restoreExports() {
  if (restoration) return restoration;
  // Chrome may deliver onInstalled or onStartup while the cold boot is still
  // restoring checkpoints. Join that restoration and wait for any user action.
  restoration = (async () => {
    while (pendingControl) await pendingControl.catch(() => {});
    await control(async () => {
      if (activeRun) return;
      const job = await store.getJob(false);
      if (!job || !AUTOMATIC.includes(job.status)) return;
      if (!await chrome.alarms.get(JOB_ALARM)) {
        await chrome.alarms.create(JOB_ALARM, { when: Math.max(Date.now() + 1000, job.resumeAt || 0,
          job.finishEarly ? 0 : job.rate.cooldownUntil) });
      }
    });
  })().finally(() => { restoration = null; });
  return restoration;
}

// Register during service-worker evaluation so Chrome can deliver the alarm
// after eviction. The job and the cooldown survive worker restarts.
chrome.alarms.onAlarm.addListener(alarm => {
  if (alarm.name !== JOB_ALARM) return;
  return (async () => {
    if (pendingControl || activeRun) {
      await chrome.alarms.create(JOB_ALARM, { when: Date.now() + 120_000 });
      return;
    }
    const result = await control(async () => {
      const job = await store.getJob();
      return job && AUTOMATIC.includes(job.status) ? { run: execute(job, { rebindTab: true }) } : {};
    });
    await result.run;
  })().catch(error => console.warn('[RichOS Helper] Export alarm failed', error.message));
});
