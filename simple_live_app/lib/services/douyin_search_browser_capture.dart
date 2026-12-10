import 'dart:convert';

import 'package:simple_live_core/simple_live_core.dart';

/// 只采集搜索所需的浏览器字段，不保存搜索词、签名或完整请求地址。
class DouyinSearchBrowserCapture {
  DouyinSearchBrowserCapture._();

  static const allowedKeys = DouyinSearchBrowser.allowedKeys;

  static Map<String, String> sanitize(dynamic value) =>
      DouyinSearchBrowser.sanitize(value);

  /// 在网页 SDK 初始化前安装；仅观察同源搜索请求，不改变其参数或返回值。
  static final installScript = '''
(() => {
  if (location.origin !== 'https://www.douyin.com' || window.__simpleLiveSearchCapture) return;
  const allowed = new Set(${jsonEncode(allowedKeys.toList())});
  const state = {params: {}};
  const remember = (input) => {
    try {
      const url = new URL(input && input.url ? input.url : String(input), location.href);
      if (url.origin !== location.origin ||
          !['/aweme/v1/web/live/search/', '/aweme/v1/web/discover/search/'].includes(url.pathname)) return;
      for (const [key, value] of url.searchParams) {
        if (allowed.has(key) && value) state.params[key] = value;
      }
    } catch (_) {}
  };
  state.remember = remember;
  window.__simpleLiveSearchCapture = state;
  if (typeof window.fetch === 'function') {
    const original = window.fetch;
    window.fetch = function(input) {
      remember(input);
      return original.apply(this, arguments);
    };
  }
  const originalOpen = XMLHttpRequest.prototype.open;
  XMLHttpRequest.prototype.open = function(method, url) {
    remember(url);
    return originalOpen.apply(this, arguments);
  };
  try {
    new PerformanceObserver((list) => {
      for (const entry of list.getEntries()) remember(entry.name);
    }).observe({type: 'resource', buffered: true});
  } catch (_) {}
})();
''';

  static const readScript = r'''
(() => {
  if (location.origin !== 'https://www.douyin.com') return {};
  const state = window.__simpleLiveSearchCapture;
  if (state) {
    for (const entry of performance.getEntriesByType('resource')) state.remember(entry.name);
  }
  const nav = navigator;
  const browserPlatform = /Windows NT/.test(nav.userAgent) ? 'Win32' : nav.platform;
  const network = nav.connection || nav.mozConnection || nav.webkitConnection || {};
  const result = {
    userAgent: nav.userAgent,
    screen_width: String(screen.width),
    screen_height: String(screen.height),
    browser_language: nav.language || 'zh-CN',
    browser_platform: browserPlatform,
    browser_online: String(nav.onLine),
    cookie_enabled: String(nav.cookieEnabled),
    browserInfo: [innerWidth, innerHeight, outerWidth, outerHeight,
      screen.availWidth, screen.availHeight, screen.width, screen.height, browserPlatform].join('|')
  };
  const put = (key, value) => {
    if (value !== undefined && value !== null && String(value)) result[key] = String(value);
  };
  put('cpu_core_num', nav.hardwareConcurrency);
  put('device_memory', nav.deviceMemory);
  put('downlink', network.downlink);
  put('effective_type', network.effectiveType);
  put('round_trip_time', network.rtt);
  const chrome = nav.userAgent.match(new RegExp('Chrome/([0-9.]+)'));
  if (chrome) {
    result.browser_name = 'Chrome';
    result.engine_name = 'Blink';
    result.browser_version = result.engine_version = chrome[1];
  }
  const windows = nav.userAgent.match(new RegExp('Windows NT ([0-9.]+)'));
  if (windows) {
    result.os_name = 'Windows';
    result.os_version = windows[1] === '10.0' ? '10' : windows[1];
  }
  // 查询串中的字段由官方 SDK 生成，优先于环境推导值。
  Object.assign(result, state ? state.params : {});
  if (!result.webid) {
    try {
      const tea = JSON.parse(localStorage.getItem('__tea_cache_tokens_6383') || '{}');
      if (tea && /^[0-9]+$/.test(String(tea.web_id || ''))) result.webid = String(tea.web_id);
    } catch (_) {}
  }
  // msToken 有时只存于浏览器存储，不出现在 Cookie 中。
  if (!result.msToken) {
    for (const storeName of ['localStorage', 'sessionStorage']) {
      try {
        const token = window[storeName].getItem('xmst') || window[storeName].getItem('msToken');
        if (token && token.length <= 4096) { result.msToken = token; break; }
      } catch (_) {}
    }
  }
  return result;
})();
''';
}
