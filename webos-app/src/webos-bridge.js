// Lightweight LG webOS TV Bridge (supports native PalmServiceBridge + webOSTV.js + browser fallback).
// Zero external dependencies; safe on LG webOS 3.0 - webOS 25 and desktop Chromium testing.

const HW_CACHE_KEY = 'lxb_webos_hw_info_v1';

let cachedHw = {
  udid: '',
  model: 'LG Smart TV',
  firmware: 'webOS TV',
  sdkVersion: '',
  uhd: false,
};

try {
  const raw = localStorage.getItem(HW_CACHE_KEY);
  if (raw) {
    const parsed = JSON.parse(raw);
    if (parsed && typeof parsed === 'object') {
      cachedHw = Object.assign(cachedHw, parsed);
    }
  }
} catch (e) {}

function saveHwCache() {
  try { localStorage.setItem(HW_CACHE_KEY, JSON.stringify(cachedHw)); } catch (e) {}
}

export function isWebOsTV() {
  try {
    if (typeof window.PalmServiceBridge !== 'undefined') return true;
    if (window.webOS && (window.webOS.platform || window.webOS.deviceInfo)) return true;
    return /Web0S|webOS|NetCast|LGE/i.test(String(navigator.userAgent || ''));
  } catch (e) {
    return false;
  }
}

export function getLgDeviceInfo() {
  return Object.assign({}, cachedHw);
}

function callLunaOnce(uri, params, timeoutMs) {
  return new Promise(function (resolve) {
    let settled = false;
    const finish = function (val) {
      if (settled) return;
      settled = true;
      resolve(val);
    };
    const tm = setTimeout(function () { finish(null); }, timeoutMs || 500);
    try {
      if (window.webOS && window.webOS.service && typeof window.webOS.service.request === 'function') {
        const idx = uri.lastIndexOf('/');
        const baseUri = idx > 0 ? uri.slice(0, idx) : uri;
        const method = idx > 0 ? uri.slice(idx + 1) : '';
        window.webOS.service.request(baseUri, {
          method: method,
          parameters: params || {},
          onSuccess: function (res) { clearTimeout(tm); finish(res || null); },
          onFailure: function () { clearTimeout(tm); finish(null); },
        });
        return;
      }
      if (typeof window.PalmServiceBridge === 'function') {
        const bridge = new window.PalmServiceBridge();
        bridge.onservicecallback = function (msg) {
          clearTimeout(tm);
          try { finish(JSON.parse(msg)); } catch (e) { finish(null); }
          try { bridge.cancel(); } catch (e) {}
        };
        bridge.call(uri, JSON.stringify(params || {}));
        return;
      }
    } catch (e) {}
    clearTimeout(tm);
    finish(null);
  });
}

export function initWebOsDeviceInfo() {
  return new Promise(function (resolve) {
    let done = false;
    const finish = function () {
      if (done) return;
      done = true;
      // Detect UHD capability from screen or UA Chrome version as fallback
      try {
        if (!cachedHw.uhd && window.screen && (window.screen.width >= 3840 || window.screen.height >= 2160)) {
          cachedHw.uhd = true;
        }
      } catch (e) {}
      saveHwCache();
      resolve(getLgDeviceInfo());
    };
    const guard = setTimeout(finish, 750);

    try {
      const ua = String(navigator.userAgent || '');
      const chM = /Chrome\/(\d+)/i.exec(ua);
      if (chM && Number(chM[1]) > 0 && cachedHw.firmware === 'webOS TV') {
        const ch = Number(chM[1]);
        const approxOs = ch >= 108 ? 'webOS 24+' : ch >= 94 ? 'webOS 23' : ch >= 87 ? 'webOS 22' : ch >= 79 ? 'webOS 6.0' : ch >= 68 ? 'webOS 5.0' : ch >= 53 ? 'webOS 4.0' : 'webOS 3.x';
        cachedHw.firmware = approxOs + ' (Chrome ' + ch + ')';
      }
    } catch (e) {}

    const tasks = [];
    if (window.webOS && typeof window.webOS.deviceInfo === 'function') {
      tasks.push(new Promise(function (res) {
        try {
          window.webOS.deviceInfo(function (info) {
            if (info && typeof info === 'object') {
              if (info.modelName) cachedHw.model = String(info.modelName);
              if (info.version) cachedHw.firmware = 'webOS ' + String(info.version);
              if (info.sdkVersion) cachedHw.sdkVersion = String(info.sdkVersion);
              if (info.uhd === true || info.uhd8K === true || Number(info.screenWidth) >= 3840) {
                cachedHw.uhd = true;
              }
            }
            res();
          });
        } catch (e) { res(); }
      }));
    }

    tasks.push(callLunaOnce('luna://com.webos.service.tv.systemproperty/getSystemInfo', {
      keys: ['modelName', 'firmwareVersion', 'UHD', 'sdkVersion'],
    }, 600).then(function (res) {
      if (res && typeof res === 'object') {
        if (res.modelName) cachedHw.model = String(res.modelName);
        if (res.sdkVersion) cachedHw.sdkVersion = String(res.sdkVersion);
        if (res.firmwareVersion) {
          cachedHw.firmware = (res.sdkVersion ? ('webOS ' + res.sdkVersion + ' · ') : 'webOS ') + String(res.firmwareVersion);
        }
        if (res.UHD === 'true' || res.UHD === true) cachedHw.uhd = true;
      }
    }));

    tasks.push(callLunaOnce('luna://com.webos.service.sm/deviceid/getIDs', {
      idType: ['LGUDID'],
    }, 600).then(function (res) {
      if (res && Array.isArray(res.idList)) {
        for (let i = 0; i < res.idList.length; i++) {
          const it = res.idList[i];
          if (it && it.idValue) {
            cachedHw.udid = String(it.idValue).trim();
            break;
          }
        }
      }
    }));

    Promise.all(tasks).then(function () {
      clearTimeout(guard);
      finish();
    }).catch(function () {
      clearTimeout(guard);
      finish();
    });
  });
}

export function exitWebOsApp() {
  try {
    if (window.webOS && typeof window.webOS.platformBack === 'function') {
      try { window.close(); } catch (e) {}
      setTimeout(function () {
        try { window.webOS.platformBack(); } catch (e) {}
      }, 80);
      return;
    }
  } catch (e) {}
  try { window.close(); } catch (e) {}
  callLunaOnce('luna://com.webos.applicationManager/closeByAppId', { id: 'com.luxubu.tv' }, 400).catch(function () {});
}

let magicCursorVisible = false;

export function isMagicRemoteVisible() {
  return magicCursorVisible;
}

export function initMagicRemoteCursor(onChange) {
  document.addEventListener('cursorStateChange', function (ev) {
    const vis = !!(ev && ev.detail && ev.detail.visibility);
    magicCursorVisible = vis;
    if (typeof onChange === 'function') {
      try { onChange(vis); } catch (e) {}
    }
  }, false);
}
