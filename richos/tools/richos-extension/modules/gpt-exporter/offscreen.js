/** Own only export workers and export URLs. Recorder lifetime is managed in core. */
const urls = new Set();
const workers = new Map();
export function busy() { return urls.size > 0 || workers.size > 0; }
export function handleExportFile(message) {
  if (message.module !== 'gptExporter') return undefined;
  if (message.action === 'revoke-blob-url') {
    if (urls.delete(message.url)) URL.revokeObjectURL(message.url);
    return Promise.resolve({ success: true });
  }
  if (message.action === 'abort-packaging') {
    for (const entry of workers.values()) {
      if (entry.jobId === message.jobId) entry.abort();
    }
    return Promise.resolve({ success: true });
  }
  if (!['create-blob-url', 'create-zip-blob-url', 'create-saved-archive'].includes(message.action)) return undefined;
  return new Promise(resolve => {
    const worker = new Worker(new URL('./packaging-worker.js', import.meta.url), { type: 'module' });
    const finish = result => {
      if (!workers.delete(worker)) return;
      clearTimeout(timer);
      worker.terminate();
      resolve(result);
    };
    workers.set(worker, { jobId: message.jobId,
      abort: () => finish({ success: false, error: 'Export packaging stopped.' }) });
    const timer = setTimeout(() => finish({ success: false, error: 'Export packaging timed out. Progress is saved.' }), 120000);
    worker.onerror = () => finish({ success: false, error: 'Export packaging worker failed.' });
    worker.onmessage = ({ data: { blob, error, ...receipt } }) => {
      if (!workers.has(worker)) return;
      if (error || !blob) return finish({ success: false, error: error || 'Packaging returned no file.' });
      const url = URL.createObjectURL(blob);
      urls.add(url);
      finish({ success: true, url, ...receipt });
    };
    try { worker.postMessage(message); }
    catch { finish({ success: false, error: 'Could not start export packaging.' }); }
  });
}
