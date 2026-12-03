/**
 * Popup Script
 * Handles UI interactions and communicates with background worker
 */

// DOM Elements
const connectionStatus = document.getElementById('connectionStatus');
const exportedCount = document.getElementById('exportedCount');
const lastSync = document.getElementById('lastSync');
const downloadFolder = document.getElementById('downloadFolder');
const exportLimit = document.getElementById('exportLimit');
const formatMarkdown = document.getElementById('formatMarkdown');
const includeAboveBranchedFrom = document.getElementById('includeAboveBranchedFrom');
const formatJson = document.getElementById('formatJson');
const btnExportNew = document.getElementById('btnExportNew');
const btnExportCurrent = document.getElementById('btnExportCurrent');
const btnExportAll = document.getElementById('btnExportAll');
const btnCancelProcess = document.getElementById('btnCancelProcess');
const btnClearHistory = document.getElementById('btnClearHistory');
const btnClearLog = document.getElementById('btnClearLog');
const btnPopout = document.getElementById('btnPopout');
const progressSection = document.getElementById('progressSection');
const progressFill = document.getElementById('progressFill');
const progressText = document.getElementById('progressText');
const logOutput = document.getElementById('logOutput');

/**
 * Check if running in a popup or a window
 */
function handlePopout() {
    chrome.windows.create({
        url: chrome.runtime.getURL('modules/gpt-exporter/panel.html'),
        type: 'popup',
        width: 420,
        height: 650,
        focused: true
    });
    // Close the popup
    if (window === window.top) window.close();
}

const jobStatus = document.getElementById('jobStatus');
const btnResume = document.getElementById('btnResume');
const btnPauseProcess = document.getElementById('btnPauseProcess');
const btnEndExport = document.getElementById('btnEndExport');
const auditPanel = document.getElementById('jobListingAudit');
let state;
let auditJob;
let refresh;
let pendingRefresh = false;
let pendingAction = null;
let currentAvailable = false;
const loggedEvents = new Set();

/**
 * Add entry to visible log
 */
function log(message, type = 'info', at = Date.now()) {
    const entry = document.createElement('div');
    entry.className = `log-entry ${type}`;
    const time = new Date(at).toLocaleTimeString();
    entry.textContent = `[${time}] ${message}`;
    logOutput.appendChild(entry);
    while (logOutput.children.length > 500) logOutput.firstChild.remove();
    logOutput.scrollTop = logOutput.scrollHeight;
}

/**
 * Clear log
 */
function clearLog() {
    logOutput.innerHTML = '';
}

/**
 * Send message to background script with logging
 */
async function sendMessage(message) {
    try {
        return await chrome.runtime.sendMessage({ target: 'sw', module: 'gptExporter', ...message })
            || { error: 'No response from RichOS Helper.' };
    } catch (error) {
        return { error: error.message };
    }
}

/**
 * Load settings from storage
 */
async function loadSettings() {
    const result = await chrome.runtime.sendMessage({ target: 'sw', type: 'core:get-settings' });
    const settings = result.settings?.gptExporter || {};

    downloadFolder.value = settings.downloadFolder || '';
    exportLimit.value = settings.exportLimit || '';
    // Default unchecked: exports omit content above the "Branched from"
    // divider unless the user opts back in.
    includeAboveBranchedFrom.checked = settings.includeAboveBranchedFrom || false;
}

/**
 * Save settings to storage
 */
async function saveSettings() {
    const settings = {
        downloadFolder: downloadFolder.value.trim(),
        exportLimit: parseInt(exportLimit.value) || 0,
        includeAboveBranchedFrom: includeAboveBranchedFrom.checked
    };
    await chrome.runtime.sendMessage({ target: 'sw', type: 'core:update-settings', moduleId: 'gptExporter', patch: settings });
    return settings;
}

/**
 * Format relative time
 */
function formatRelativeTime(dateString) {
    if (!dateString) return 'Never';

    const date = new Date(dateString);
    const now = new Date();
    const diffMs = now - date;
    const diffMins = Math.floor(diffMs / 60000);
    const diffHours = Math.floor(diffMs / 3600000);
    const diffDays = Math.floor(diffMs / 86400000);

    if (diffMins < 1) return 'Just now';
    if (diffMins < 60) return `${diffMins}m ago`;
    if (diffHours < 24) return `${diffHours}h ago`;
    if (diffDays < 7) return `${diffDays}d ago`;

    return date.toLocaleDateString();
}

/**
 * Update connection status display
 */
async function updateConnectionStatus() {
    const result = await sendMessage({ action: 'checkConnection' });
    connectionStatus.classList.toggle('connected', Boolean(result.connected));
    connectionStatus.classList.toggle('disconnected', !result.connected);
    connectionStatus.querySelector('.status-text').textContent = result.connected ? 'ChatGPT tab ready' : 'ChatGPT tab unavailable';
    updateButtons();
}

async function updateCurrentConversationAvailability() {
    const result = await sendMessage({ action: 'getCurrentConversationTarget' });
    currentAvailable = Boolean(result.available && result.conversationId);
    btnExportCurrent.title = currentAvailable ? 'Export the active ChatGPT conversation'
        : (result.reason || 'Open the ChatGPT conversation you want to export');
    updateButtons();
}

/**
 * Update stats display
 */
async function updateStats() {
    const stats = await sendMessage({ action: 'getStats' });

    if (stats && !stats.error) {
        exportedCount.textContent = stats.totalExported || 0;
        lastSync.textContent = formatRelativeTime(stats.lastSyncTime);
    }
}

/**
 * Get selected formats and settings
 */
function getExportOptions() {
    return {
        formats: {
            markdown: formatMarkdown.checked,
            json: formatJson.checked,
            includeAboveBranchedFrom: includeAboveBranchedFrom.checked
        },
        downloadFolder: downloadFolder.value.trim(),
        limit: parseInt(exportLimit.value) || 0
    };
}

/**
 * Show progress UI
 */
function showProgress(phase, current, total) {
    progressSection.classList.remove('hidden');

    let phaseText = '';
    let percent = 0;

    switch (phase) {
        case 'fetching_list':
            phaseText = `Fetching conversation list... ${current}/${total || '?'}`;
            percent = total ? (current / total) * 25 : 10;
            break;
        case 'fetching_conversations':
            phaseText = `Downloading conversations... ${current}/${total}`;
            percent = 25 + (current / total) * 45;
            break;
        case 'exporting':
            phaseText = `Preparing files... ${current}/${total}`;
            percent = 70 + (current / total) * 15;
            break;
        case 'zipping':
            phaseText = `Creating ZIP archive... ${total} files`;
            percent = 90;
            break;
        case 'complete':
            phaseText = `Export complete! ${total} files`;
            percent = 100;
            break;
        case 'saving':
            phaseText = 'Saving export... waiting for Chrome to finish';
            percent = 95;
            break;
        default:
            phaseText = 'Processing...';
            percent = 50;
    }

    progressFill.style.width = `${Math.min(percent, 100)}%`;
    progressText.textContent = phaseText;
}

/**
 * Hide progress UI
 */
function hideProgress() {
    progressSection.classList.add('hidden');
    progressFill.style.width = '0%';
}

function updateButtons() {
    const canStart = connectionStatus.classList.contains('connected') && state && (!state.error || state.status)
        && !state.canCancel && !pendingAction;
    btnExportNew.disabled = btnExportAll.disabled = !canStart;
    btnExportCurrent.disabled = !canStart || !currentAvailable;
    for (const [button, available] of [
        [btnResume, state?.canResume], [btnEndExport, state?.canEnd],
        [btnCancelProcess, state?.canCancel], [btnPauseProcess, state?.isRunning]
    ]) {
        button.classList.toggle('hidden', !available);
        button.disabled = !available || Boolean(pendingAction);
    }
    btnResume.textContent = state?.partial ? 'Export Remaining' : state?.finishingEarly ? 'Retry Saving' : 'Resume Export';
}

async function showListingAudit(job) {
    if (!job.listingComplete || job.id === auditJob) return;
    auditJob = job.id;
    const { audit, error } = await sendMessage({ action: 'getListingAudit', jobId: job.id });
    if (state?.id !== job.id) return;
    if (error) { log(error, 'error'); return; }
    if (!audit || !(audit.projectEntries || audit.mainEntries)) return;
    document.getElementById('listingAuditCounts').textContent =
        `${audit.projectEntries} project entries + ${audit.mainEntries} main entries. ${audit.uniqueConversations} unique chats, ${audit.repeatedEntries} repeated entries and ${audit.inBothLists} chats in both lists.`;
    document.getElementById('listingAuditExamples').textContent =
        audit.examples.map(example => example.title || 'Untitled').join(' · ');
    auditPanel.classList.remove('hidden');
}

function renderCountdown() {
    const retryAt = state?.finishingEarly ? 0 : state?.resumeAt || state?.cooldownUntil;
    const seconds = Math.max(0, Math.ceil(((retryAt || 0) - Date.now()) / 1000));
    document.getElementById('jobRetryTime').textContent = seconds > 0 && (state.isRunning || state.status === 'paused')
        ? `${state.isRunning ? 'Resuming' : 'Next request available'} in ${seconds} seconds`
        : ['waiting', 'cooldown'].includes(state?.status) ? 'Resuming…' : '';
}

function renderJob(job) {
    const previous = state;
    state = job;
    // The worker has finished switching from fetching to saving. Let the user stop the save.
    if (pendingAction?.action === 'endAndExport' && job.finishingEarly && job.isRunning) {
        pendingAction = null;
    }
    if (job.id !== previous?.id) {
        auditPanel.classList.add('hidden');
        auditJob = null;
        loggedEvents.clear();
    }
    jobStatus.classList.toggle('hidden', !job.status);
    jobStatus.dataset.status = job.status || '';
    updateButtons();
    if (!job.status) { hideProgress(); return; }

    const titles = {
        running: 'Export in progress', cooldown: 'ChatGPT rate limit',
        waiting: job.error ? 'Waiting to retry' : 'Scheduled pause', paused: 'Export paused',
        partial: 'Partial export saved', complete: 'Export complete', cancelled: 'Export cancelled'
    };
    document.getElementById('jobStatusTitle').textContent = job.status === 'complete' && job.excluded
        ? 'Export finished with exceptions' : titles[job.status];
    const pending = !job.listingComplete && job.canCancel ? '?' : job.pending;
    document.getElementById('jobCounts').textContent = `${job.listed} listed · ${job.projects} projects · ${job.fetched} fetched · ${pending} pending · ${job.saved} saved · ${job.excluded} skipped`;
    const result = job.status === 'partial'
        ? `${job.remaining} conversations remain. Choose Export Remaining to continue.`
        : job.status === 'complete'
            ? (job.saved ? `${job.saved} conversations saved.` : 'No conversations to save.')
            : job.finishingEarly ? 'Saving fetched conversations in one ZIP.' : job.activity;
    const detail = job.error && ['waiting', 'cooldown'].includes(job.status) && job.activity
        ? `${job.activity}. ${job.error}` : job.error || result;
    document.getElementById('jobMessage').textContent =
        [detail, job.exceptionsReport ? `See ${job.exceptionsReport}.` : null].filter(Boolean).join(' ');
    document.getElementById('jobPacing').textContent = job.canCancel
        ? `Request spacing ${job.spacingMs / 1000} seconds · Backoff stage ${job.retryLevel}` : '';
    renderCountdown();

    if (job.canCancel) {
        const phase = ['paused', 'cooldown', 'waiting'].includes(job.phase)
            ? (job.finishingEarly || job.listingComplete && job.processed >= job.total ? 'exporting'
                : job.listingComplete ? 'fetching_conversations' : 'fetching_list')
            : job.phase;
        showProgress(phase, phase === 'fetching_list' ? job.listed : job.processed, job.total);
    } else hideProgress();

    for (const event of job.events || []) {
        if (!loggedEvents.has(event.id)) {
            log(event.message, event.type, event.at);
            loggedEvents.add(event.id);
        }
    }
    if (loggedEvents.size > 200) {
        const retained = new Set(job.events.map(event => event.id));
        for (const id of loggedEvents) if (!retained.has(id)) loggedEvents.delete(id);
    }
    void showListingAudit(job);
    if (previous?.status !== job.status && ['complete', 'partial'].includes(job.status)) void updateStats();
}

function checkExportState() {
    if (refresh) { pendingRefresh = true; return refresh; }
    refresh = (async () => {
        do {
            pendingRefresh = false;
            const job = await sendMessage({ action: 'getExportState' });
            if (job.error && !job.status) {
                if (state?.error !== job.error) log(job.error, 'error');
                state = job;
                updateButtons();
            } else renderJob(job);
        } while (pendingRefresh);
    })().finally(() => { refresh = null; });
    return refresh;
}

async function runAction(message) {
    pendingAction = message;
    updateButtons();
    const operation = sendMessage(message);
    // Long-running exports remain controllable while the request is in flight.
    if (!['pauseExport', 'cancelExport', 'endAndExport'].includes(message.action)) {
        pendingAction = null;
    }
    try {
        const result = await operation;
        if (result.error) log(result.error, 'error');
    } finally {
        if (pendingAction === message) pendingAction = null;
        await checkExportState();
    }
}

async function handleExport(action) {
    const options = getExportOptions();
    if (!options.formats.markdown && !options.formats.json) {
        log('Select at least one export format.', 'error');
        return;
    }
    await saveSettings();
    await runAction({ action, ...options });
}

async function handleClearHistory() {
    if (!confirm('Clear all export history? Downloaded files will be kept.')) return;
    const result = await sendMessage({ action: 'clearHistory' });
    log(result.error || 'Export history cleared', result.error ? 'error' : 'success');
    if (!result.error) await updateStats();
}

chrome.runtime.onMessage.addListener(message => {
    if (message.module === 'gptExporter' && message.type === 'gpt:progress') void checkExportState();
});

downloadFolder.addEventListener('change', saveSettings);
exportLimit.addEventListener('change', saveSettings);
includeAboveBranchedFrom.addEventListener('change', saveSettings);
btnExportNew.addEventListener('click', () => handleExport('exportNewUpdated'));
btnExportCurrent.addEventListener('click', () => handleExport('exportCurrentConversation'));
btnExportAll.addEventListener('click', () => handleExport('exportAll'));
btnResume.addEventListener('click', () => runAction({ action: 'resumeExport' }));
btnPauseProcess.addEventListener('click', () => runAction({ action: 'pauseExport' }));
btnEndExport.addEventListener('click', () => runAction({ action: 'endAndExport' }));
btnCancelProcess.addEventListener('click', () => {
    if (confirm('Cancel this export and discard its pending progress? Downloaded files will be kept.')) {
        return runAction({ action: 'cancelExport' });
    }
});
btnClearHistory.addEventListener('click', handleClearHistory);
btnClearLog.addEventListener('click', clearLog);
btnPopout.addEventListener('click', handlePopout);

async function updateAccess() {
    const enabled = await chrome.permissions.contains({ origins: ['https://chatgpt.com/*'] });
    document.getElementById('btnEnableAccess').hidden = enabled;
    document.getElementById('accessHint').hidden = enabled;
    if (enabled) await updateConnectionStatus();
    else {
        connectionStatus.classList.remove('connected');
        connectionStatus.classList.add('disconnected');
        connectionStatus.querySelector('.status-text').textContent = 'Access disabled';
        updateButtons();
    }
    await updateCurrentConversationAvailability();
}

document.addEventListener('DOMContentLoaded', async () => {
    await Promise.all([loadSettings(), checkExportState(), updateAccess(), updateStats()]);
});

// The optional permission request must be made directly from this gesture.
document.getElementById('btnEnableAccess').addEventListener('click', async () => {
    await chrome.permissions.request({ origins: ['https://chatgpt.com/*'] });
    await updateAccess();
});
chrome.tabs?.onActivated?.addListener(updateAccess);
chrome.tabs?.onUpdated?.addListener((id, change) => { if (change.url) void updateAccess(); });
chrome.windows.onFocusChanged?.addListener(updateAccess);
document.getElementById('btnExportHistory').addEventListener('click', async () => {
    const result = await sendMessage({ action: 'exportMigration' });
    if (result.error) { log(result.error, 'error'); return; }
    const url = URL.createObjectURL(new Blob([JSON.stringify(result.data, null, 2)], { type: 'application/json' }));
    const link = document.createElement('a');
    link.href = url; link.download = 'gpt-exporter-settings-history.json'; link.click();
    setTimeout(() => URL.revokeObjectURL(url), 60000);
});
document.getElementById('historyFile').addEventListener('change', async event => {
    const file = event.target.files?.[0];
    if (!file) return;
    try {
        const result = await sendMessage({ action: 'importMigration', data: JSON.parse(await file.text()) });
        if (result.error) throw new Error(result.error);
        await loadSettings(); await updateStats();
        log('Settings and history imported', 'success');
    } catch (error) { log(error.message, 'error'); }
    event.target.value = '';
});
// Update the countdown locally. Poll only active exports as a fallback for a lost notification.
setInterval(() => {
    if (state?.isRunning && !refresh) void checkExportState();
    renderCountdown();
}, 1000);
