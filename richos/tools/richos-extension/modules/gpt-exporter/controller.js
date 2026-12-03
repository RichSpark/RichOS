/** GPT Exporter module. Recorder state and storage stay in call capture. */
import { getModuleSettings, updateModuleSettings } from '../../core/settings.js';
import { validateMigration } from './migration.js';
import { clearHistory, getStats, getSyncData } from './sync/tracker.js';
import {
  ORIGINS, currentTarget, discoveryAudit, editHistory, exportStatus, requestTab,
  restoreExports, resumeExport, selectedTab, startExport, stopExport
} from './runtime.js';

const actions = { exportAll: 'all', exportNewUpdated: 'new', exportCurrentConversation: 'current' };
const permitted = () => chrome.permissions.contains({ origins: ORIGINS });

export const gptExporterModule = {
  id: 'gptExporter', label: 'ChatGPT export',
  defaults: { downloadFolder: '', exportLimit: 0, includeAboveBranchedFrom: false },
  settingsSchema: { title: 'ChatGPT export', fields: [
    { key: 'downloadFolder', type: 'text', label: 'Download folder', help: 'Subfolder in Downloads. Leave empty for the existing default.' },
    { key: 'exportLimit', type: 'number', min: 0, label: 'Export limit', help: '0 exports all eligible conversations.' },
    { key: 'includeAboveBranchedFrom', type: 'boolean', label: 'Include content above the Branched from divider' }
  ] },
  init: restoreExports,
  async getStatus() {
    const state = await exportStatus();
    return { enabled: await permitted(), isRunning: state.isRunning,
      job: state.status ? { status: state.status, phase: state.phase, error: state.error } : null };
  },
  async onMessage(message, sender) {
    // Detached windows and embedded panels are both extension documents.
    if (sender?.id !== chrome.runtime.id || !String(sender.url || '').startsWith(chrome.runtime.getURL(''))) {
      return { error: 'Exporter requests must come from RichOS Helper.' };
    }
    try {
      if (Object.hasOwn(actions, message.action)) return await startExport(actions[message.action], message);
      switch (message.action) {
        case 'resumeExport': return await resumeExport();
        case 'pauseExport': return await stopExport('pause');
        case 'cancelExport': return await stopExport('cancel');
        case 'endAndExport': return await stopExport('end');
        case 'getExportState': return await exportStatus();
        case 'getListingAudit': return { audit: await discoveryAudit(message.jobId) };
        case 'getStats': return await getStats();
        case 'clearHistory': return await editHistory(async () => {
          await clearHistory();
          return { success: true };
        });
        case 'getSettings': return await getModuleSettings('gptExporter');
        case 'checkConnection': {
          if (!await permitted()) return { connected: false };
          try {
            const ping = await requestTab(await selectedTab(), { action: 'ping' });
            return { connected: Boolean(ping?.success) };
          } catch {
            return { connected: false };
          }
        }
        case 'getCurrentConversationTarget': {
          try { return { available: true, ...await currentTarget() }; }
          catch (error) { return { available: false, reason: error.message }; }
        }
        case 'exportMigration': return { data: { format: 'richos-gpt-exporter-migration', version: 1,
          settings: await getModuleSettings('gptExporter'), history: await getSyncData() } };
        case 'importMigration': return await editHistory(async () => {
          const data = validateMigration(message.data);
          await updateModuleSettings('gptExporter', data.settings);
          await chrome.storage.local.set({ 'richos.gptExporter.history': data.history });
          return { success: true };
        });
        default: return { error: 'Unknown exporter action.' };
      }
    } catch (error) {
      return { error: error.message };
    }
  }
};
