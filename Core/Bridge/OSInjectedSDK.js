(() => {
  'use strict';
  const port = window.webkit.messageHandlers.orbBridge;
  const invoke = async (module, action, params = {}) => {
    try {
      return await port.postMessage({module, action, params});
    } catch (reason) {
      throw new Error(reason?.message || String(reason));
    }
  };
  const api = {
    invoke,
    storage: Object.freeze({
      get: key => invoke('storage', 'get', {key}),
      set: (key, value) => invoke('storage', 'set', {key, value}),
      append: (key, value) => invoke('storage', 'append', {key, value}),
      delete: key => invoke('storage', 'delete', {key})
    }),
    net: Object.freeze({fetch: url => invoke('net', 'fetch', {url})}),
    device: Object.freeze({
      haptic: () => invoke('device', 'haptic'),
      notify: (title, body, seconds) => invoke('device', 'notify', {title, body, seconds}),
      share: text => invoke('device', 'share', {text})
    }),
    health: Object.freeze({getSummary: () => invoke('health', 'getSummary')})
  };
  Object.defineProperty(window, 'OrbBridge', {value: Object.freeze(api)});
})();
