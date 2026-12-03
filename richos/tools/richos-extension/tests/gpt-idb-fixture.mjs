/** Small IndexedDB fixture for exporter routing tests. Browser smoke covers actual transactions. */
export function createIndexedDB() {
  const stores = new Map();
  let version = 0;

  function transaction() {
    const tx = {
      objectStore(name) {
        const store = stores.get(name);
        const keyOf = key => JSON.stringify(key);
        function cursor(keysOnly) {
          const entries = [...store.values()];
          let index = 0;
          const request = {};
          const step = () => {
            const row = entries[index++];
            request.result = row && {
              key: row.key,
              value: keysOnly ? undefined : structuredClone(row.value),
              continue() { enqueue(request, step); }
            };
          };
          return enqueue(request, step);
        }
        return {
          get(key) { return operation(() => structuredClone(store.get(keyOf(key))?.value)); },
          put(value, key) { return operation(() => { store.set(keyOf(key), { key, value: structuredClone(value) }); return key; }); },
          delete(key) { return operation(() => store.delete(keyOf(key))); },
          clear() { return operation(() => store.clear()); },
          openCursor() { return cursor(false); },
          openKeyCursor() { return cursor(true); }
        };
      }
    };
    let pending = 0;
    function enqueue(request, work) {
      pending++;
      queueMicrotask(() => {
        work();
        request.onsuccess?.();
        if (--pending === 0) tx.oncomplete?.();
      });
      return request;
    }
    function operation(work) {
      const request = {};
      return enqueue(request, () => { request.result = work(); });
    }
    queueMicrotask(() => { if (!pending) tx.oncomplete?.(); });
    return tx;
  }

  const db = {
    createObjectStore(name) {
      stores.set(name, new Map());
      return transaction().objectStore(name);
    },
    transaction
  };
  return {
    open(name, requested = version || 1) {
      const request = {};
      queueMicrotask(() => {
        request.result = db;
        if (requested <= version) { request.onsuccess?.(); return; }
        const oldVersion = version;
        version = requested;
        request.transaction = transaction();
        request.transaction.oncomplete = () => request.onsuccess?.();
        request.onupgradeneeded?.({ oldVersion });
      });
      return request;
    }
  };
}
