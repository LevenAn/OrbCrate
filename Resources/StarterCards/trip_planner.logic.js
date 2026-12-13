(() => {
  'use strict';
  const storageKey = 'wishlist.v1';
  const starter = {
    places: [{id: 'kyoto', name: '京都'}, {id: 'dali', name: '大理'}, {id: 'lisbon', name: '里斯本'}],
    vote: null
  };
  let state;

  function snapshot(message = '') {
    return {places: state.places, vote: state.vote, message};
  }

  globalThis.OrbLogic = {
    async handleEvent(event, payload) {
      if (event === 'init') {
        const stored = await OrbBridge.invoke('storage', 'get', {key: storageKey});
        if (stored !== null && (!stored || !Array.isArray(stored.places) || !stored.places.every(
          place => place && typeof place.id === 'string' && typeof place.name === 'string'
        ))) {
          throw new Error('已保存的心愿单格式无效');
        }
        state = stored || starter;
        return snapshot();
      }
      if (!state) throw new Error('心愿单还未载入');
      let next;
      let message;
      if (event === 'add') {
        const name = typeof payload.name === 'string' ? payload.name.trim() : '';
        if (!name || name.length > 32) throw new Error('请输入 1 至 32 个字符');
        if (state.places.length >= 40) throw new Error('最多可保存 40 个目的地。');
        if (state.places.some(place => place.name === name)) throw new Error('心愿单已有这个目的地。');
        const id = Date.now().toString(36) + '-' + Math.random().toString(36).slice(2);
        next = {places: [...state.places, {id, name}], vote: state.vote};
        message = '已添加 ' + name;
      } else if (event === 'vote' || event === 'remove') {
        const place = state.places.find(candidate => candidate.id === payload.id);
        if (!place) throw new Error('该目的地已移除');
        const selected = state.vote === place.id;
        if (event === 'vote') {
          next = {places: state.places, vote: selected ? null : place.id};
          message = selected ? '已撤回投票' : '已投票给 ' + place.name;
        } else {
          next = {places: state.places.filter(candidate => candidate.id !== place.id), vote: selected ? null : state.vote};
          message = '已移除 ' + place.name;
        }
      } else {
        throw new Error('未知心愿单事件');
      }
      try {
        await OrbBridge.invoke('storage', 'set', {key: storageKey, value: next});
      } catch (error) {
        throw new Error('保存失败：' + error.message);
      }
      state = next;
      return snapshot(message);
    }
  };
})();
