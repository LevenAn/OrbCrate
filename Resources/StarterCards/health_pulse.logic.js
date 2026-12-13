(() => {
  'use strict';
  const dateFormat = new Intl.DateTimeFormat('zh-CN', {month: 'long', day: 'numeric', weekday: 'long'});
  const numberFormat = new Intl.NumberFormat('zh-CN', {maximumFractionDigits: 0});
  const format = value => Number.isFinite(value) ? numberFormat.format(value) : '—';

  globalThis.OrbLogic = {
    async handleEvent(event) {
      const date = dateFormat.format(new Date());
      if (event === 'init') {
        return {date, steps: '—', heart: '—', message: '首次读取时，在右上角「权限」开启健康数据，然后按下方按钮。'};
      }
      if (event !== 'read') throw new Error('未知健康事件');
      const summary = await OrbBridge.invoke('health', 'getSummary', {});
      let message;
      if (summary.status === 'ok') {
        message = '来自 Apple 健康 · 今天 00:00 至当前';
      } else if (summary.status === 'noData') {
        message = '今天暂时没有可读取的记录。可在「健康」App 检查数据和来源。';
      } else {
        message = '当前无法读取健康数据。请检查系统的健康授权并重试。';
      }
      return {date, steps: format(summary.steps), heart: format(summary.averageBPM), message};
    }
  };
})();
