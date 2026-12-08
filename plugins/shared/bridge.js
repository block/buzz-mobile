const bridge = (() => {
  const pending = new Map();
  const listeners = new Map();
  let seq = 0;
  window.__buzzHost = {
    reply(id, ok, value) {
      const p = pending.get(id);
      if (!p) return;
      pending.delete(id);
      ok ? p.resolve(value) : p.reject(new Error(String(value)));
    },
    event(subId, event) { listeners.get(subId)?.(event); },
    snapshot(subId, snapshot) { listeners.get(subId)?.(snapshot); },
  };
  const call = (method, params = {}) => new Promise((resolve, reject) => {
    const id = ++seq;
    pending.set(id, { resolve, reject });
    BuzzHost.postMessage(JSON.stringify({ id, method, params }));
  });
  const listen = (method) => async (filter, listener) => {
    const subId = `s${++seq}`;
    listeners.set(subId, listener);
    await call(method, { subId, filter });
    return () => { listeners.delete(subId); call("unsubscribe", { subId }); };
  };
  // subscribe(filter, onEvent): live events.
  // sync(filter, onSnapshot): the host's NIP-AR sync of the current head of
  // each matching artifact; onSnapshot gets {status, events, error} whole.
  return { call, subscribe: listen("subscribe"), sync: listen("sync") };
})();
export { bridge };
