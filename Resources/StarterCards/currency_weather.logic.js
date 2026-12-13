(() => {
  'use strict';
  const cities = {
    tokyo: {name: '东京', currency: 'JPY', latitude: 35.6762, longitude: 139.6503},
    seoul: {name: '首尔', currency: 'KRW', latitude: 37.5665, longitude: 126.9780},
    singapore: {name: '新加坡', currency: 'SGD', latitude: 1.3521, longitude: 103.8198},
    paris: {name: '巴黎', currency: 'EUR', latitude: 48.8566, longitude: 2.3522}
  };
  const rateFormat = new Intl.NumberFormat('zh-CN', {maximumFractionDigits: 6});
  let rate;
  let currencyFormat;

  function weatherDescription(code) {
    if (code === 0) return ['晴朗', 'clear'];
    if (code === 1 || code === 2) return ['局部多云', 'cloudy'];
    if (code === 3) return ['阴天', 'cloudy'];
    if (code === 45 || code === 48) return ['有雾', 'cloudy'];
    if ([71, 73, 75, 77, 85, 86].includes(code)) return ['降雪', 'cloudy'];
    if (code >= 95) return ['雷阵雨', 'rain'];
    if (code >= 51 && code <= 82) return ['降雨', 'rain'];
    return ['天气状况暂无', 'cloudy'];
  }

  function convert(amount) {
    if (!rate || !Number.isFinite(amount) || amount < 0 || amount > 1e9) return '—';
    return currencyFormat.format(amount * rate);
  }

  async function fetchWeather(city, view) {
    const query = 'latitude=' + city.latitude + '&longitude=' + city.longitude +
      '&timezone=auto&current=temperature_2m,weather_code,wind_speed_10m';
    const result = await OrbBridge.invoke('net', 'fetch', {url: 'https://api.open-meteo.com/v1/forecast?' + query});
    const current = result?.current;
    if (!current || !Number.isFinite(current.temperature_2m)) throw new Error('暂无当地天气');
    const [description, sky] = weatherDescription(current.weather_code);
    const wind = Number.isFinite(current.wind_speed_10m) ? ' · 风速 ' + current.wind_speed_10m + ' km/h' : '';
    const localTime = typeof current.time === 'string' ? '当地 ' + current.time.replace('T', ' ') + ' · ' : '';
    view.temperature = Math.round(current.temperature_2m) + '°C';
    view.condition = description + wind;
    view.sky = sky;
    view.weatherNote = localTime + 'Open-Meteo';
  }

  async function fetchRate(city, view) {
    const result = await OrbBridge.invoke('net', 'fetch', {url: 'https://api.frankfurter.dev/v2/rates?base=CNY&quotes=' + city.currency});
    const entry = Array.isArray(result) && result.find(row => row?.quote === city.currency && Number.isFinite(row.rate) && row.rate > 0);
    if (!entry) throw new Error('暂无该货币的参考汇率');
    rate = entry.rate;
    currencyFormat = new Intl.NumberFormat('zh-CN', {style: 'currency', currency: city.currency, currencyDisplay: 'code'});
    view.rateLabel = '1 CNY ≈ ' + rateFormat.format(rate) + ' ' + city.currency;
    view.rateNote = (entry.date ? entry.date + ' · ' : '') + 'Frankfurter 参考汇率';
  }

  globalThis.OrbLogic = {
    async handleEvent(event, payload) {
      if (event === 'convert') return {converted: convert(payload.amount)};
      if (event !== 'init' && event !== 'refresh') throw new Error('未知天气与汇率事件');
      if (!Object.prototype.hasOwnProperty.call(cities, payload.city)) throw new Error('未知目的地');
      const city = cities[payload.city];
      const view = {
        weatherTitle: city.name + ' · 当前天气', sky: 'cloudy',
        temperature: '—', condition: '', rateNote: '数据来源：Frankfurter'
      };
      rate = null;
      try {
        await fetchWeather(city, view);
      } catch (error) {
        view.weatherNote = '天气暂不可用：' + error.message;
      }
      try {
        await fetchRate(city, view);
      } catch (error) {
        view.rateLabel = '汇率暂不可用：' + error.message;
      }
      view.converted = convert(payload.amount);
      return view;
    }
  };
})();
