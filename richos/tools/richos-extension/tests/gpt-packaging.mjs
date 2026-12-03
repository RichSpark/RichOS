import assert from 'node:assert/strict';
import { test } from 'node:test';
import { Worker as Thread } from 'node:worker_threads';
import { readFile } from 'node:fs/promises';
import vm from 'node:vm';
const zipPath = new URL('../modules/gpt-exporter/lib/jszip.min.js', import.meta.url);
const zipCode = await readFile(zipPath, 'utf8');
const zipContext = vm.createContext({ setTimeout, clearTimeout, setImmediate, clearImmediate, Uint8Array, Uint16Array, Uint32Array, ArrayBuffer, Blob });
vm.runInContext(zipCode, zipContext);
// Browser Worker facade runs the real packaging source in another thread.
globalThis.Worker = class {
  constructor(url) {
    const bootstrap = `import { parentPort, workerData } from 'node:worker_threads';
      globalThis.self = globalThis;
      globalThis.postMessage = data => parentPort.postMessage(data);
      Promise.all([
        import(workerData.fixture),
        import(workerData.source)
      ]).then(async ([{ createIndexedDB }]) => {
        globalThis.indexedDB = createIndexedDB();
        const { createExportStore } = await import(workerData.store);
        const store = createExportStore();
        parentPort.on('message', async data => {
          const { staged, ...request } = data;
          for (const conversation of staged || []) {
            await store.put({ id: request.jobId }, 'conversation:' + conversation.id, conversation);
          }
          self.onmessage({ data: request });
        });
      }).catch(error => { throw error; });`;
    this.thread = new Thread(new URL('data:text/javascript,' + encodeURIComponent(bootstrap)), {
      workerData: {
        source: String(url),
        fixture: new URL('./gpt-idb-fixture.mjs', import.meta.url).href,
        store: new URL('../modules/gpt-exporter/jobs.js', import.meta.url).href
      }
    });
    this.thread.on('message', data => this.onmessage?.({ data }));
    this.thread.on('error', error => this.onerror?.(error));
  }
  postMessage(data) { this.thread.postMessage(data); }
  terminate() { return this.thread.terminate(); }
};
const { busy, handleExportFile } = await import('../modules/gpt-exporter/offscreen.js');
test('actual packaging worker compresses Unicode project paths without modifying content', { timeout: 10000 }, async () => {
  const files = [{ filename: '中文/Tëster.md', content: '# Text\nRepeated '.repeat(500) }, { filename: 'backup.json', content: '{"ok":true}' }];
  const result = handleExportFile({ module: 'gptExporter', action: 'create-zip-blob-url', files });
  assert.equal(busy(), true);
  const packed = await result;
  assert.equal(packed.success, true, packed.error);
  const bytes = new Uint8Array(await (await fetch(packed.url)).arrayBuffer());
  const zip = await zipContext.JSZip.loadAsync(bytes);
  for (const file of files) assert.equal(await zip.file(file.filename).async('string'), file.content);
  assert.ok(bytes.length < files[0].content.length);
  assert.equal(handleExportFile({ module: 'callCapture', action: 'revoke-blob-url', url: packed.url }), undefined);
  await handleExportFile({ module: 'gptExporter', action: 'revoke-blob-url', url: packed.url });
  assert.equal(busy(), false);
});
test('plain text and base64 file assembly preserve exact bytes', { timeout: 10000 }, async () => {
  for (const input of [{ content: 'Hello 中文', mimeType: 'text/plain' }, { content: 'AAECAw==', isBase64: true, mimeType: 'application/octet-stream' }]) {
    const result = await handleExportFile({ module: 'gptExporter', action: 'create-blob-url', ...input });
    assert.equal(result.success, true);
    const bytes = Buffer.from(await (await fetch(result.url)).arrayBuffer());
    assert.deepEqual(bytes, input.isBase64 ? Buffer.from([0, 1, 2, 3]) : Buffer.from(input.content));
    await handleExportFile({ module: 'gptExporter', action: 'revoke-blob-url', url: result.url });
  }
  assert.equal(busy(), false);
});

test('saved archive puts the exceptions report first and returns a compact receipt', { timeout: 10000 }, async () => {
  const staged = Array.from({ length: 101 }, (_, index) => ({
    id: `test-${index}`, title: `Fixture ${index}`, update_time: 1700000100, mapping: {}
  }));
  const report = { filename: '000_EXCEPTIONS.json', content: '{"skipped":1}' };
  const result = await handleExportFile({ module: 'gptExporter', action: 'create-saved-archive',
    jobId: 'test', ids: staged.map(row => row.id), staged, report, formats: { json: true } });
  assert.equal(result.success, true, result.error);
  try {
    const zip = await zipContext.JSZip.loadAsync(new Uint8Array(await (await fetch(result.url)).arrayBuffer()));
    const files = Object.keys(zip.files);
    assert.equal(files[0], report.filename);
    assert.equal(await zip.file(report.filename).async('string'), report.content);
    assert.equal(files.length, 3, 'large JSON backup has two parts in the same ZIP');
    const parts = await Promise.all(files.slice(1).map(async file => JSON.parse(await zip.file(file).async('string'))));
    assert.equal(parts.reduce((count, part) => count + part.total_conversations, 0), staged.length);
    assert.deepEqual(result.exported, staged.map(({ id, update_time }) => ({ id, update_time })));
    assert.equal(result.fileCount, 3);
  } finally {
    await handleExportFile({ module: 'gptExporter', action: 'revoke-blob-url', url: result.url });
  }
  assert.equal(busy(), false);
});
