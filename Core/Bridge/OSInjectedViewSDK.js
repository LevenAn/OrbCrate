(() => {
  'use strict';
  const port = window.webkit.messageHandlers.orbView;
  const dispatch = async (event, payload = {}) => {
    try {
      return await port.postMessage({event, payload});
    } catch (reason) {
      throw new Error(reason?.message || String(reason));
    }
  };
  Object.defineProperty(window, 'OrbView', {value: Object.freeze({dispatch})});
})();
