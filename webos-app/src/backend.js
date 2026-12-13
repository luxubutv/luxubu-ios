// LuXuBu TV LG webOS Backend Client: Primary <-> Standby auto-failover, pure-JS SHA-256 Device ID
// (safe on file:// webOS origins where crypto.subtle is unavailable), M3U parser, Film4k direct resolver.

import { normalizeClearKey } from './dash-cenc.js';
import { getLgDeviceInfo } from './webos-bridge.js';

export const PRIMARY_HOST = 'luxubu-free-test.tvluxubu.workers.dev';
export const STANDBY_HOST = 'luxubu-free-test.luxubutv.workers.dev';
export const APP_PACKAGE = 'app.luxubu.webos';
export const APP_VERSION_NAME = 'webOS-1.0.0';
export const APP_VERSION_CODE = 1;

export function extractYoutubeId(rawUrl) {
  const s = String(rawUrl || '');
  if (!s) return '';
  const patterns = [
    /(?:youtube\.com\/embed\/|youtu\.be\/|youtube\.com\/shorts\/|youtube\.com\/live\/)([A-Za-z0-9_-]{11})/i,
    /[?&]v=([A-Za-z0-9_-]{11})/i,
    /[?&]yt=([A-Za-z0-9_-]{11})/i,
  ];
  if (s.indexOf('highlight-youtube.html') >= 0 || s.indexOf('provider=yt') >= 0) {
    patterns.push(/[?&]event=([A-Za-z0-9_-]{11})/i);
  }
  for (let i = 0; i < patterns.length; i++) {
    const m = patterns[i].exec(s);
    if (m && m[1]) return m[1];
  }
  return '';
}

// Tiny pure-JS SHA-256 (works on webOS 3.0+ file:// origin where WebCrypto subtle is unavailable)
export function sha256Hex(ascii) {
  function rr(v, a) { return (v >>> a) | (v << (32 - a)); }
  const maxWord = Math.pow(2, 32);
  let i, j, result = '';
  const words = [];
  const utf8 = unescape(encodeURIComponent(String(ascii || '')));
  const bitLen = utf8.length * 8;
  const hash = [];
  const k = [];
  let primeCounter = 0;
  const isComposite = {};
  for (let candidate = 2; primeCounter < 64; candidate++) {
    if (!isComposite[candidate]) {
      for (i = 0; i < 313; i += candidate) isComposite[i] = candidate;
      hash[primeCounter] = (Math.pow(candidate, 0.5) * maxWord) | 0;
      k[primeCounter++] = (Math.pow(candidate, 1 / 3) * maxWord) | 0;
    }
  }
  let msg = utf8 + '\x80';
  while ((msg.length % 64) - 56) msg += '\x00';
  for (i = 0; i < msg.length; i++) {
    j = msg.charCodeAt(i);
    words[i >> 2] |= j << (((3 - i) % 4) * 8);
  }
  words[words.length] = (bitLen / maxWord) | 0;
  words[words.length] = bitLen;
  for (j = 0; j < words.length;) {
    const w = words.slice(j, j += 16);
    const oldHash = hash.slice(0);
    for (i = 0; i < 64; i++) {
      const w15 = w[i - 15], w2 = w[i - 2];
      const a = hash[0], e = hash[4];
      const temp1 = hash[7]
        + (rr(e, 6) ^ rr(e, 11) ^ rr(e, 25))
        + ((e & hash[5]) ^ ((~e) & hash[6]))
        + k[i]
        + (w[i] = (i < 16) ? w[i] : (
          w[i - 16]
          + (rr(w15, 7) ^ rr(w15, 18) ^ (w15 >>> 3))
          + w[i - 7]
          + (rr(w2, 17) ^ rr(w2, 19) ^ (w2 >>> 10))
        ) | 0);
      const temp2 = (rr(a, 2) ^ rr(a, 13) ^ rr(a, 22)) + ((a & hash[1]) ^ (a & hash[2]) ^ (hash[1] & hash[2]));
      hash.unshift((temp1 + temp2) | 0);
      hash[4] = (hash[4] + temp1) | 0;
      hash.pop();
    }
    for (i = 0; i < 8; i++) hash[i] = (hash[i] + oldHash[i]) | 0;
  }
  for (i = 0; i < 8; i++) {
    for (j = 3; j + 1; j--) {
      const b = (hash[i] >> (j * 8)) & 255;
      result += ((b < 16) ? '0' : '') + b.toString(16);
    }
  }
  return result;
}

const STORAGE = {
  DEVICE_ID: 'lxb_webos_device_id',
  TOKEN: 'lxb_webos_token',
  SERVER_MODE: 'lxb_webos_server_mode',
  ENGINE_PREF: 'lxb_webos_engine_pref',
  FAVORITES: 'lxb_webos_favorites_v1',
  RECENT: 'lxb_webos_recent_v1',
  RESUMES: 'lxb_webos_resumes_v1',
};

function safeGet(k, defVal) {
  try { const v = localStorage.getItem(k); return v !== null ? v : defVal; } catch (e) { return defVal; }
}
function safeSet(k, v) {
  try { localStorage.setItem(k, v); } catch (e) {}
}

export function getOrCreateDeviceId() {
  const existing = safeGet(STORAGE.DEVICE_ID, '');
  if (/^[a-f0-9]{64}$/.test(existing)) return existing;
  const info = getLgDeviceInfo();
  const seed = info.udid ? ('luxubu-webos:' + info.udid) : ('luxubu-webos:' + Date.now() + ':' + Math.random() + ':' + navigator.userAgent);
  const id = sha256Hex(seed);
  safeSet(STORAGE.DEVICE_ID, id);
  return id;
}

export function getServerMode() {
  // Unified automatic Primary-first failover across all LuXuBu platforms (no manual toggle)
  return 'auto';
}
export function setServerMode() {
  safeSet(STORAGE.SERVER_MODE, 'auto');
  activeHost = PRIMARY_HOST;
  retryPrimaryAfter = 0;
}

export function getEnginePref() {
  const v = safeGet(STORAGE.ENGINE_PREF, 'auto');
  return (v === 'hls' || v === 'native') ? v : 'auto';
}
export function setEnginePref(v) {
  safeSet(STORAGE.ENGINE_PREF, (v === 'hls' || v === 'native') ? v : 'auto');
}

export function getSessionToken() {
  const t = safeGet(STORAGE.TOKEN, '');
  return /^[a-f0-9]{64}$/.test(t) ? t : '';
}
export function saveSessionToken(t) {
  if (typeof t === 'string' && /^[a-f0-9]{64}$/.test(t.trim())) {
    safeSet(STORAGE.TOKEN, t.trim());
  }
}

if (safeGet(STORAGE.SERVER_MODE, 'auto') !== 'auto') {
  safeSet(STORAGE.SERVER_MODE, 'auto');
}
let activeHost = PRIMARY_HOST;
let retryPrimaryAfter = 0;
let film4kOrigin = 'https://film4k.pl';
let film4kGroupNames = {};
let authorizedMovieProviders = {};

export function getActiveHost() { return activeHost; }
export function getFilm4kOrigin() { return film4kOrigin; }
export function getAuthorizedMovieProviders() { return Object.keys(authorizedMovieProviders); }

export function isBackendHost(host) {
  const h = String(host || '').toLowerCase();
  return h === PRIMARY_HOST || h === STANDBY_HOST;
}

function candidateHosts() {
  if (activeHost === STANDBY_HOST && Date.now() < retryPrimaryAfter) return [STANDBY_HOST, PRIMARY_HOST];
  return [PRIMARY_HOST, STANDBY_HOST];
}

function markSuccess(host) {
  activeHost = host;
  retryPrimaryAfter = (host === STANDBY_HOST) ? (Date.now() + 60000) : 0;
}

function markPrimaryFailed() {
  activeHost = STANDBY_HOST;
  retryPrimaryAfter = Date.now() + 60000;
}

export function httpRequest(method, url, opts) {
  opts = opts || {};
  return new Promise(function (resolve, reject) {
    const xhr = new XMLHttpRequest();
    xhr.open(method, url, true);
    xhr.timeout = opts.timeout || 15000;
    if (opts.responseType) xhr.responseType = opts.responseType;
    const hdrs = opts.headers || {};
    Object.keys(hdrs).forEach(function (k) {
      try { xhr.setRequestHeader(k, hdrs[k]); } catch (e) {}
    });
    xhr.onload = function () {
      let ct = '';
      try { ct = xhr.getResponseHeader('Content-Type') || ''; } catch (e) {}
      resolve({
        status: xhr.status,
        text: opts.responseType === 'arraybuffer' ? '' : (xhr.responseText || ''),
        buffer: opts.responseType === 'arraybuffer' ? xhr.response : null,
        url: xhr.responseURL || url,
        contentType: ct,
      });
    };
    xhr.onerror = function () { reject(new Error('Network error: ' + url)); };
    xhr.ontimeout = function () { reject(new Error('Timeout: ' + url)); };
    xhr.send(opts.body || null);
  });
}

export function fetchBinaryBuffer(url, opts) {
  return httpRequest('GET', url, Object.assign({}, opts || {}, { responseType: 'arraybuffer' }));
}

export async function forceRefreshToken() {
  const hosts = candidateHosts();
  for (let i = 0; i < hosts.length; i++) {
    const tok = await refreshTokenOnHost(hosts[i]);
    if (tok && /^[a-f0-9]{64}$/.test(tok)) {
      markSuccess(hosts[i]);
      return tok;
    }
  }
  return getSessionToken();
}

function buildAccessPayload(action, code, skipUpdate) {
  const info = getLgDeviceInfo();
  const payload = {
    action: action === 'activate' ? 'activate' : 'check',
    device: getOrCreateDeviceId(),
    packageName: APP_PACKAGE,
    versionCode: APP_VERSION_CODE,
    webosVersionCode: APP_VERSION_CODE,
    versionName: APP_VERSION_NAME,
    deviceManufacturer: 'LG',
    deviceModel: info.model || 'LG Smart TV',
    deviceKind: 'webos',
    deviceFirmware: info.firmware || 'webOS TV',
  };
  if (skipUpdate) payload.skipUpdate = true;
  if (code) payload.code = String(code).trim();
  const tok = getSessionToken();
  if (tok) payload.token = tok;
  return JSON.stringify(payload);
}

export async function postAccess(action, code, skipUpdate) {
  const body = buildAccessPayload(action, code, skipUpdate);
  const hosts = candidateHosts();
  let lastErr = null;
  for (let i = 0; i < hosts.length; i++) {
    const host = hosts[i];
    try {
      const res = await httpRequest('POST', 'https://' + host + '/getlink/access-api.php', {
        body: body,
        headers: { 'Content-Type': 'application/json' },
        timeout: 12000,
      });
      let data = null;
      try { data = JSON.parse(res.text); } catch (e) {}
      if (data && typeof data === 'object' && (res.status === 200 || data.message)) {
        markSuccess(host);
        if (data.token) saveSessionToken(data.token);
        return data;
      }
      if (host === PRIMARY_HOST) markPrimaryFailed();
    } catch (err) {
      lastErr = err;
      if (host === PRIMARY_HOST) markPrimaryFailed();
    }
  }
  throw lastErr || new Error('Không kết nối được máy chủ LuXuBu TV.');
}

async function refreshTokenOnHost(host) {
  try {
    const res = await httpRequest('POST', 'https://' + host + '/getlink/access-api.php', {
      body: buildAccessPayload('check', '', true),
      headers: { 'Content-Type': 'application/json' },
      timeout: 10000,
    });
    const d = JSON.parse(res.text);
    if (d && d.ok && d.token) {
      saveSessionToken(d.token);
      return d.token;
    }
  } catch (e) {}
  return getSessionToken();
}

export async function fetchSources() {
  const deviceId = getOrCreateDeviceId();
  const hosts = candidateHosts();
  let lastErr = null;
  for (let i = 0; i < hosts.length; i++) {
    const host = hosts[i];
    const url = 'https://' + host + '/getlink/sources.php?sportsBackend=1&movieFull=1&youtube=1';
    try {
      let tok = getSessionToken();
      let res = await httpRequest('GET', url, {
        headers: { 'X-Device': deviceId, 'X-Access-Token': tok },
        timeout: 15000,
      });
      if ((res.status === 401 || res.status === 403) && res.text.trim().startsWith('{')) {
        tok = await refreshTokenOnHost(host);
        res = await httpRequest('GET', url, {
          headers: { 'X-Device': deviceId, 'X-Access-Token': tok },
          timeout: 15000,
        });
        if ((res.status === 401 || res.status === 403) && res.text.trim().startsWith('{')) {
          markSuccess(host);
          let errMsg = 'Yêu cầu mã kích hoạt để xem nguồn này.';
          try {
            const j = JSON.parse(res.text);
            if (j && j.message) errMsg = String(j.message);
          } catch (e) {}
          throw new Error(errMsg);
        }
      }
      if (res.status === 200) {
        const obj = JSON.parse(res.text);
        if (obj && Array.isArray(obj.sources)) {
          markSuccess(host);
          if (typeof obj.film4kOrigin === 'string' && /^https?:\/\//.test(obj.film4kOrigin.trim())) {
            film4kOrigin = obj.film4kOrigin.trim().replace(/\/+$/, '');
          }
          if (obj.film4kGroupNames && typeof obj.film4kGroupNames === 'object') {
            film4kGroupNames = obj.film4kGroupNames;
          }
          const nextAuthorized = {};
          const mapped = obj.sources.map(function (s) {
            const id = String(s.id || '');
            const name = String(s.name || id);
            const rawUrl = String(s.url || '');
            const lid = id.toLowerCase();
            const lname = name.toLowerCase();
            const nname = normalizeVi(name);
            const isFilm4k = lid === 'movie-film4k-test' || rawUrl.indexOf('id=movie-film4k-test') >= 0;
            const isYoutubeSource = lid === 'highlight-test' || lid === 'karaoke-test' || lid === 'phimai-test'
              || lname === 'highlight' || lname === 'karaoke' || lname === 'phim ai';
            const isMovie = !isYoutubeSource && (lid.indexOf('movie') >= 0 || nname.indexOf('rap phim') >= 0 || nname.indexOf('phim') >= 0);
            const isSports = !isYoutubeSource && (lid.indexOf('sport') >= 0 || nname.indexOf('the thao') >= 0 || rawUrl.toLowerCase().indexOf('bongda') >= 0);
            const isTivi = lid.indexOf('tivi') >= 0 || nname === 'tivi';
            let movieProvider = '';
            if (isFilm4k) movieProvider = 'film4k';
            else if (lid.indexOf('vsmov') >= 0) movieProvider = 'vs';
            else if (lid.indexOf('kk') >= 0) movieProvider = 'kk';
            else if (lid.indexOf('mam') >= 0) movieProvider = 'mam';
            else if (lid.indexOf('hihi') >= 0) movieProvider = 'hihi';
            else if (lid.indexOf('np') >= 0 || lid.indexOf('nguonphim') >= 0) movieProvider = 'np';
            else if (lid.indexOf('cobe') >= 0) movieProvider = 'cobe';
            if (isMovie && movieProvider) nextAuthorized[movieProvider] = true;
            let searchUrl = s.searchUrl || '';
            if (!searchUrl && movieProvider && ['hihi', 'np', 'cobe', 'film4k'].indexOf(movieProvider) >= 0) {
              searchUrl = 'https://' + host + '/getlink/extra-search.php?provider=' + movieProvider;
            }
            return { id, name, url: rawUrl, isFilm4k, isMovie, isSports, isTivi, isYoutubeSource, movieProvider, searchUrl };
          });
          authorizedMovieProviders = nextAuthorized;
          return mapped;
        }
      }
      if (host === PRIMARY_HOST) markPrimaryFailed();
    } catch (err) {
      lastErr = err;
      if (host === PRIMARY_HOST) markPrimaryFailed();
    }
  }
  throw lastErr || new Error('Không tải được danh sách nguồn.');
}

export async function fetchBackendText(rawUrl, expectM3u) {
  const deviceId = getOrCreateDeviceId();
  let parsed;
  try { parsed = new URL(rawUrl); } catch (e) { throw new Error('URL không hợp lệ'); }
  if (!isBackendHost(parsed.host)) {
    const r = await httpRequest('GET', rawUrl, { timeout: 18000 });
    if (r.status < 200 || r.status >= 300) throw new Error('HTTP ' + r.status);
    return r.text;
  }
  const pq = parsed.pathname + (parsed.search || '');
  const hosts = candidateHosts();
  let lastErr = null;
  for (let i = 0; i < hosts.length; i++) {
    const host = hosts[i];
    const target = 'https://' + host + pq;
    try {
      let tok = getSessionToken();
      let res = await httpRequest('GET', target, {
        headers: { 'X-Device': deviceId, 'X-Access-Token': tok },
        timeout: 18000,
      });
      if ((res.status === 401 || res.status === 403) && res.text.trim().startsWith('{')) {
        tok = await refreshTokenOnHost(host);
        res = await httpRequest('GET', target, {
          headers: { 'X-Device': deviceId, 'X-Access-Token': tok },
          timeout: 18000,
        });
        if ((res.status === 401 || res.status === 403) && res.text.trim().startsWith('{')) {
          markSuccess(host);
          let errMsg = 'Nguồn này yêu cầu mã kích hoạt hoặc quyền VIP.';
          try {
            const j = JSON.parse(res.text);
            if (j && j.message) errMsg = String(j.message);
          } catch (e) {}
          throw new Error(errMsg);
        }
      }
      if (res.status >= 200 && res.status < 300) {
        if (!expectM3u || res.text.trim().indexOf('#EXTM3U') === 0) {
          markSuccess(host);
          return res.text;
        }
      }
      if (host === PRIMARY_HOST) markPrimaryFailed();
    } catch (err) {
      lastErr = err;
      if (host === PRIMARY_HOST) markPrimaryFailed();
    }
  }
  throw lastErr || new Error('Không tải được dữ liệu từ máy chủ.');
}

// MARK: - M3U Parser
export function parseM3U(raw) {
  const lines = String(raw || '').replace(/\r\n/g, '\n').replace(/\r/g, '\n').split('\n');
  const channels = [];
  let pending = null;
  let idx = 0;

  function findTitleComma(line) {
    let inQ = false;
    for (let i = 0; i < line.length; i++) {
      const c = line[i];
      if (c === '"') inQ = !inQ;
      else if (c === ',' && !inQ) return i;
    }
    return -1;
  }

  for (let i = 0; i < lines.length; i++) {
    const line = lines[i].trim();
    if (!line) continue;
    if (line.indexOf('#EXTINF:') === 0) {
      const ci = findTitleComma(line);
      const head = ci >= 0 ? line.slice(0, ci) : line;
      const name = ci >= 0 ? line.slice(ci + 1).trim() : '';
      const attrs = {};
      const re = /([a-zA-Z0-9_-]+)="([^"]*)"/g;
      let m;
      while ((m = re.exec(head)) !== null) attrs[m[1].toLowerCase()] = m[2];
      pending = {
        tvgId: attrs['tvg-id'] || '',
        logo: attrs['tvg-logo'] || '',
        group: (attrs['group-title'] || 'Khác').trim() || 'Khác',
        episodesUrl: (attrs['episodes-url'] || '').trim(),
        name: name,
        referer: '',
        origin: '',
        userAgent: '',
        manifestType: '',
        licenseType: '',
        clearKeyHex: '',
      };
      continue;
    }
    if (line.indexOf('#EXTVLCOPT:') === 0 && pending) {
      const val = line.slice('#EXTVLCOPT:'.length).trim();
      const lv = val.toLowerCase();
      if (lv.indexOf('http-referrer=') === 0) pending.referer = val.slice('http-referrer='.length).trim();
      else if (lv.indexOf('http-user-referer=') === 0) pending.referer = val.slice('http-user-referer='.length).trim();
      else if (lv.indexOf('http-referer=') === 0) pending.referer = val.slice('http-referer='.length).trim();
      else if (lv.indexOf('http-origin=') === 0) pending.origin = val.slice('http-origin='.length).trim();
      else if (lv.indexOf('http-user-agent=') === 0) pending.userAgent = val.slice('http-user-agent='.length).trim();
      continue;
    }
    if (line.indexOf('#KODIPROP:') === 0 && pending) {
      const val = line.slice('#KODIPROP:'.length).trim();
      const lv = val.toLowerCase();
      if (lv.indexOf('inputstream.adaptive.manifest_type=') === 0) {
        pending.manifestType = val.slice('inputstream.adaptive.manifest_type='.length).trim().toLowerCase();
      } else if (lv.indexOf('inputstream.adaptive.license_type=') === 0) {
        pending.licenseType = val.slice('inputstream.adaptive.license_type='.length).trim().toLowerCase();
      } else if (lv.indexOf('inputstream.adaptive.license_key=') === 0) {
        pending.clearKeyHex = normalizeClearKey(val.slice('inputstream.adaptive.license_key='.length).trim());
      }
      continue;
    }
    if (line.indexOf('#EXTHTTP:') === 0 && pending) {
      try {
        const obj = JSON.parse(line.slice('#EXTHTTP:'.length).trim());
        Object.keys(obj || {}).forEach(function (k) {
          const lk = k.toLowerCase();
          if (lk === 'referer' || lk === 'referrer') pending.referer = String(obj[k] || '');
          else if (lk === 'origin') pending.origin = String(obj[k] || '');
          else if (lk === 'user-agent') pending.userAgent = String(obj[k] || '');
        });
      } catch (e) {}
      continue;
    }
    if (line[0] === '#') continue;

    idx++;
    const p = pending || { tvgId: '', logo: '', group: 'Khác', episodesUrl: '', name: '', referer: '', origin: '', userAgent: '', manifestType: '', licenseType: '', clearKeyHex: '' };
    let cleanUrl = line;
    let ref = p.referer;
    let ori = p.origin;
    let ua = p.userAgent;
    const pipeIdx = cleanUrl.indexOf('|');
    if (pipeIdx > 0) {
      const tail = cleanUrl.slice(pipeIdx + 1);
      cleanUrl = cleanUrl.slice(0, pipeIdx).trim();
      tail.split('&').forEach(function (part) {
        const eq = part.indexOf('=');
        if (eq <= 0) return;
        const k = part.slice(0, eq).trim().toLowerCase();
        let v = part.slice(eq + 1);
        try { v = decodeURIComponent(v); } catch (e) {}
        if ((k === 'referer' || k === 'referrer') && !ref) ref = v;
        else if (k === 'origin' && !ori) ori = v;
        else if (k === 'user-agent' && !ua) ua = v;
      });
    }
    const isInfo = p.tvgId.indexOf('info-') === 0 || cleanUrl.indexOf('/info/logo.jpg') >= 0 || p.group.toUpperCase().indexOf('LUXUBU TV') >= 0;
    channels.push({
      id: (p.tvgId || 'ch') + '-' + idx,
      name: p.name || ('Kênh #' + idx),
      url: cleanUrl,
      logo: p.logo,
      group: p.group,
      episodesUrl: p.episodesUrl,
      referer: ref,
      origin: ori,
      userAgent: ua,
      manifestType: p.manifestType,
      licenseType: p.licenseType,
      clearKeyHex: p.clearKeyHex,
      isInfoCard: isInfo,
    });
    pending = null;
  }

  const groups = [];
  const byGroup = {};
  for (let i = 0; i < channels.length; i++) {
    const ch = channels[i];
    if (!byGroup[ch.group]) {
      byGroup[ch.group] = [];
      groups.push(ch.group);
    }
    byGroup[ch.group].push(ch);
  }
  return { groups, channels, byGroup };
}

// MARK: - Film4k (Rap Phim 7) Direct Resolver + Stats Ping
const F4K_GROUPS = [
  ['film4k-hot', 'PHIM HOT', '/api/home?browse=1&sort=views'],
  ['film4k-single', 'PHIM LẺ', '/api/home?type=movie'],
  ['film4k-series', 'PHIM BỘ', '/api/home?type=tv'],
  ['film4k-4k', 'PHIM 4K', '/api/home?browse=1&res=4K'],
  ['film4k-single-tm', 'PHIM LẺ THUYẾT MINH', '/api/home?type=movie&track=tm'],
  ['film4k-series-tm', 'PHIM BỘ THUYẾT MINH', '/api/home?type=tv&track=tm'],
];
let f4kWatchCache = {};
let lastFilm4kPingAt = 0;

function sendFilm4kStatsPing(sourceUrl, bytes) {
  try {
    if (!sourceUrl || typeof sourceUrl !== 'string') return;
    if (sourceUrl.indexOf('id=movie-film4k-test') < 0 || sourceUrl.indexOf('ping=1') >= 0) return;
    const nowMs = Date.now();
    if (nowMs - lastFilm4kPingAt < 60000) return;
    lastFilm4kPingAt = nowMs;
    let targetUrl = sourceUrl;
    try {
      const parsed = new URL(sourceUrl);
      if (isBackendHost(parsed.host)) {
        targetUrl = 'https://' + activeHost + parsed.pathname + (parsed.search || '');
      }
    } catch (e) {}
    const sep = targetUrl.indexOf('?') >= 0 ? '&' : '?';
    const pingUrl = targetUrl + sep + 'ping=1&bytes=' + Math.max(0, Math.min(10000000, Math.floor(Number(bytes) || 0)));
    httpRequest('GET', pingUrl, { timeout: 6000 }).catch(function () {});
  } catch (e) {}
}

function pickLocalized(val) {
  if (val === null || val === undefined) return '';
  if (typeof val === 'string' || typeof val === 'number') return String(val).trim();
  if (typeof val === 'object') {
    const pref = [val.vi, val.vn, val.en, val.default, val.original];
    for (let i = 0; i < pref.length; i++) {
      if (typeof pref[i] === 'string' && pref[i].trim()) return pref[i].trim();
    }
    const keys = Object.keys(val);
    for (let i = 0; i < keys.length; i++) {
      const v = val[keys[i]];
      if (typeof v === 'string' && v.trim()) return v.trim();
    }
  }
  return '';
}

function f4kPoster(item, ori) {
  if (!item || typeof item !== 'object') return '';
  const keys = ['poster', 'posterUrl', 'thumb', 'thumbnail', 'image', 'backdrop'];
  for (let i = 0; i < keys.length; i++) {
    const v = pickLocalized(item[keys[i]]);
    if (!v) continue;
    if (/^https?:\/\//.test(v)) return v;
    if (v.indexOf('//') === 0) return 'https:' + v;
    if (v[0] === '/') return ori + v;
    return ori + '/' + v;
  }
  return '';
}

function f4kTitle(item, slug) {
  const raw = (item && typeof item === 'object')
    ? (pickLocalized(item.title) || pickLocalized(item.name) || pickLocalized(item.originTitle) || String(slug || ''))
    : String(slug || '');
  return raw.replace(/[\r\n"]+/g, ' ').trim();
}

export async function fetchFilm4kPlaylist(sourceUrl) {
  const ori = film4kOrigin;
  const host = activeHost;
  const groupChunks = await Promise.all(F4K_GROUPS.map(async function (g) {
    const label = (film4kGroupNames[g[0]] && String(film4kGroupNames[g[0]]).trim()) || g[1];
    const sep = g[2].indexOf('?') >= 0 ? '&page=' : '?page=';
    const pages = await Promise.all([1, 2, 3].map(function (p) {
      return httpRequest('GET', ori + g[2] + sep + p, { timeout: 14000 }).then(function (r) {
        return r.status === 200 ? JSON.parse(r.text) : null;
      }).catch(function () { return null; });
    }));
    const seen = {};
    let out = '';
    for (let pi = 0; pi < pages.length; pi++) {
      const list = pages[pi] && Array.isArray(pages[pi].list) ? pages[pi].list : [];
      for (let i = 0; i < list.length; i++) {
        const it = list[i];
        const slug = String((it && it.slug) || '').trim();
        if (!slug || seen[slug]) continue;
        seen[slug] = true;
        const title = f4kTitle(it, slug);
        const poster = f4kPoster(it, ori);
        const isSeries = String(it.mediaType || '').toLowerCase() === 'tv' || Number(it.epCount || 0) > 1 || Number(it.epTotal || 0) > 1;
        out += '#EXTINF:-1 tvg-id="film4k-' + slug + '" tvg-logo="' + poster + '" group-title="' + label + '"';
        if (isSeries) out += ' episodes-url="https://' + host + '/getlink/extra-episodes.php?provider=film4k&slug=' + slug + '"';
        out += ',' + title + '\n';
        out += 'https://' + host + '/getlink/extra-play.m3u8?provider=film4k&slug=' + slug + '&ep=first\n';
      }
    }
    return out;
  }));

  let m3u = '#EXTM3U\n';
  m3u += '#EXTINF:-1 tvg-id="info-telegram" tvg-logo="https://' + host + '/info/card.png?kind=telegram" group-title="🌈 LUXUBU TV",Telegram @chiaseungdung\nhttps://' + host + '/info/logo.jpg\n';
  m3u += '#EXTINF:-1 tvg-id="info-randomqr" tvg-logo="https://' + host + '/info/card.png?kind=randomqr" group-title="🌈 LUXUBU TV",QUÉT QR ỦNG HỘ\nhttps://' + host + '/info/logo.jpg\n';
  m3u += groupChunks.join('');
  sendFilm4kStatsPing(sourceUrl, m3u.length);
  return parseM3U(m3u);
}

export async function fetchFilm4kWatch(slug, forceFresh) {
  const key = film4kOrigin + '|' + slug;
  const cached = f4kWatchCache[key];
  if (!forceFresh && cached && (Date.now() - cached.at) < 1800000) return cached;
  const res = await httpRequest('GET', film4kOrigin + '/api/watch/' + encodeURIComponent(slug), { timeout: 15000 });
  if (res.status < 200 || res.status >= 300) throw new Error('Film4k watch HTTP ' + res.status);
  const data = JSON.parse(res.text);
  const movie = data.movie || {};
  const title = f4kTitle(movie, slug);
  const poster = f4kPoster(movie, film4kOrigin);
  const links = {};
  const episodes = [];
  let firstUrl = '';
  const resolveUrl = function (u) {
    const s = String(u || '').trim();
    if (!s) return '';
    if (/^https?:\/\//.test(s)) return s;
    return film4kOrigin + (s[0] === '/' ? s : '/' + s);
  };
  if (Array.isArray(data.episodes) && data.episodes.length) {
    const sorted = data.episodes.slice().sort(function (a, b) {
      const sa = Number(a.season || 1), sb = Number(b.season || 1);
      return sa !== sb ? sa - sb : Number(a.episode || 0) - Number(b.episode || 0);
    });
    for (let i = 0; i < sorted.length; i++) {
      const e = sorted[i];
      const s = Math.max(1, Number(e.season || 1));
      const n = Number(e.episode || (i + 1));
      const srcs = Array.isArray(e.sources) ? e.sources : [];
      let added = 0;
      for (let j = 0; j < srcs.length; j++) {
        const hls = resolveUrl(srcs[j].url);
        if (!hls) continue;
        added++;
        const epId = s + '-' + n + '-' + added;
        links[epId] = hls;
        if (!firstUrl) firstUrl = hls;
        const lbl = pickLocalized(srcs[j].label);
        episodes.push({
          id: epId,
          name: (s > 1 ? 'Phần ' + s + ' · ' : '') + 'Tập ' + n + (added > 1 && lbl ? ' (' + lbl + ')' : ''),
          server: lbl || ('Server ' + added),
          url: 'https://' + activeHost + '/getlink/extra-play.m3u8?provider=film4k&slug=' + slug + '&ep=' + epId,
        });
      }
    }
  } else {
    const srcs = Array.isArray(data.sources) ? data.sources : [];
    const playable = [];
    for (let i = 0; i < srcs.length; i++) {
      const hls = resolveUrl(srcs[i].url);
      if (hls) playable.push({ url: hls, label: pickLocalized(srcs[i].label) });
    }
    const fb = resolveUrl(movie.hlsUrl);
    if (fb && !playable.some(function (x) { return x.url === fb; })) playable.push({ url: fb, label: 'Server 1' });
    for (let i = 0; i < playable.length; i++) {
      const epId = String(i + 1);
      links[epId] = playable[i].url;
      if (!firstUrl) firstUrl = playable[i].url;
      episodes.push({
        id: epId,
        name: playable.length > 1 ? (playable[i].label || ('Server ' + epId)) : 'Full',
        server: playable[i].label || ('Server ' + epId),
        url: 'https://' + activeHost + '/getlink/extra-play.m3u8?provider=film4k&slug=' + slug + '&ep=' + epId,
      });
    }
  }
  const entry = { title, poster, episodes, links, firstUrl, at: Date.now() };
  f4kWatchCache[key] = entry;
  return entry;
}

export async function fetchPlaylistForSource(source) {
  if (source.isFilm4k) {
    try { return await fetchFilm4kPlaylist(source.url); } catch (e) {}
  }
  const text = await fetchBackendText(source.url, true);
  return parseM3U(text);
}

export async function fetchEpisodes(episodesUrl) {
  let text = '';
  if (typeof episodesUrl === 'string' && episodesUrl.toLowerCase().indexOf('data:') === 0) {
    const comma = episodesUrl.indexOf(',');
    if (comma < 0) throw new Error('Invalid inline episodes');
    const meta = episodesUrl.slice(0, comma).toLowerCase();
    const payload = episodesUrl.slice(comma + 1);
    if (meta.indexOf(';base64') >= 0) {
      const bin = atob(payload.replace(/\s+/g, ''));
      try { text = decodeURIComponent(escape(bin)); } catch (e) { text = bin; }
    } else {
      text = decodeURIComponent(payload);
    }
  } else {
    try {
      const u = new URL(episodesUrl);
      if (isBackendHost(u.host) && u.searchParams.get('provider') === 'film4k' && u.searchParams.get('slug')) {
        return await fetchFilm4kWatch(u.searchParams.get('slug'), false);
      }
    } catch (e) {}
    text = await fetchBackendText(episodesUrl, false);
  }
  const obj = JSON.parse(text);
  const episodes = [];
  if (Array.isArray(obj.episodes)) {
    for (let i = 0; i < obj.episodes.length; i++) {
      const ep = obj.episodes[i];
      if (ep && ep.url) {
        episodes.push({ id: 'ep-' + i, name: ep.name || ('Tập ' + (i + 1)), server: ep.server || 'Server 1', url: ep.url });
      } else if (ep && Array.isArray(ep.server_data)) {
        for (let j = 0; j < ep.server_data.length; j++) {
          const it = ep.server_data[j];
          const url = it.link_m3u8 || it.url || '';
          if (url) episodes.push({ id: 'ep-' + i + '-' + j, name: it.name || ('Tập ' + (j + 1)), server: ep.server_name || 'Server', url });
        }
      }
    }
  }
  return { title: obj.title || obj.name || 'Danh sách tập', poster: obj.poster || '', episodes, firstUrl: obj.first || (episodes[0] ? episodes[0].url : '') };
}

// MARK: - Android-Parity Search across ALL 7 Cinemas + YouTube (Highlight, Phim AI, Karaoke)
export const CINEMA_PROVIDERS = [
  { key: 'kk', label: 'Rạp 1 (KKPhim)' },
  { key: 'mam', label: 'Rạp 2 (Mầm Phim)' },
  { key: 'vs', label: 'Rạp 3 (VSMOV)' },
  { key: 'hihi', label: 'Rạp 4 (HiHiPhim)' },
  { key: 'np', label: 'Rạp 5 (Nguồn Phim)' },
  { key: 'cobe', label: 'Rạp 6 (Cô Bé Phim)' },
  { key: 'film4k', label: 'Rạp 7 (Film4k)' },
];

export function cinemaShortLabel(provider) {
  const map = {
    kk: 'Rạp 1',
    mam: 'Rạp 2',
    vs: 'Rạp 3',
    hihi: 'Rạp 4',
    np: 'Rạp 5',
    cobe: 'Rạp 6',
    film4k: 'Rạp 7',
  };
  return map[provider] || 'Rạp phim';
}

export function normalizeVi(str) {
  let s = String(str || '').toLowerCase();
  try {
    if (typeof s.normalize === 'function') {
      s = s.normalize('NFD').replace(/[\u0300-\u036f]/g, '');
    }
  } catch (e) {}
  return s.replace(/đ/g, 'd').replace(/[^a-z0-9]+/g, ' ').trim();
}

function absHttpUrl(raw, base) {
  const s = String(raw || '').trim();
  if (!s) return '';
  if (/^https?:\/\//i.test(s)) return s;
  if (s.indexOf('//') === 0) return 'https:' + s;
  if (!base) return '';
  return base.replace(/\/+$/, '') + (s[0] === '/' ? s : '/' + s);
}

function makeSearchChannel(provider, slug, title, poster, lang, year, idx) {
  const badge = cinemaShortLabel(provider);
  const metaParts = [badge];
  if (year) metaParts.push(String(year));
  if (lang) metaParts.push(String(lang));
  return {
    id: 'srch-' + provider + '-' + idx + '-' + slug,
    name: String(title || slug).trim(),
    logo: poster || '',
    group: metaParts.join(' · '),
    searchProvider: provider,
    searchSlug: String(slug || ''),
    searchBadge: metaParts.join(' · '),
    episodesUrl: '',
    url: '',
    referer: '',
    origin: '',
    userAgent: '',
    isInfoCard: false,
  };
}

async function searchSingleCinema(provider, q, page) {
  const p = Math.max(1, Number(page) || 1);
  const encQ = encodeURIComponent(q);
  const rows = [];
  let more = false;

  if (provider === 'kk') {
    const r = await httpRequest('GET', 'https://phimapi.com/v1/api/tim-kiem?keyword=' + encQ + '&page=' + p + '&limit=24', { timeout: 12000 });
    if (r.status !== 200) throw new Error('KK HTTP ' + r.status);
    const d = JSON.parse(r.text);
    const data = d && d.data ? d.data : {};
    const cdn = String(data.APP_DOMAIN_CDN_IMAGE || 'https://phimimg.com').replace(/\/+$/, '');
    const list = Array.isArray(data.items) ? data.items : [];
    const seen = {};
    for (let i = 0; i < list.length; i++) {
      const it = list[i] || {};
      const slug = String(it.slug || '').trim();
      if (!slug || seen[slug]) continue;
      seen[slug] = true;
      const poster = absHttpUrl(it.poster_url || it.thumb_url || '', cdn);
      rows.push(makeSearchChannel('kk', slug, it.name || it.origin_name || slug, poster, it.lang || '', it.year || '', i));
    }
    const pag = data.params && data.params.pagination;
    more = !!(pag && p < Number(pag.totalPages || p));
    return { rows, more };
  }

  if (provider === 'mam') {
    const r = await httpRequest('GET', 'https://api.mamphim.site/api/v1/movies/filterV2?q=' + encQ + '&exclude_status=Upcoming&page=' + p + '&limit=24', { timeout: 12000 });
    if (r.status !== 200) throw new Error('MAM HTTP ' + r.status);
    const d = JSON.parse(r.text);
    const res = d && d.result ? d.result : {};
    const list = Array.isArray(res.items) ? res.items : [];
    const seen = {};
    for (let i = 0; i < list.length; i++) {
      const it = list[i] || {};
      const slug = String(it.public_id || it.slug || '').trim();
      if (!slug || seen[slug]) continue;
      seen[slug] = true;
      let poster = String(it.poster_url || it.thumb_url || '');
      if (it.images && Array.isArray(it.images.posters) && it.images.posters.length && it.images.posters[0].path) {
        poster = String(it.images.posters[0].path);
      }
      rows.push(makeSearchChannel('mam', slug, it.title || it.name || slug, absHttpUrl(poster, 'https://api.mamphim.site'), it.lang || '', it.year || '', i));
    }
    more = Boolean(res.has_more) || p < Number(res.totalPages || res.total_pages || p);
    return { rows, more };
  }

  if (provider === 'vs') {
    const r = await httpRequest('GET', 'https://vsmov.com/api/tim-kiem?keyword=' + encQ + '&page=' + p + '&limit=24', { timeout: 12000 });
    if (r.status !== 200) throw new Error('VSMOV HTTP ' + r.status);
    const d = JSON.parse(r.text);
    const list = Array.isArray(d && d.items) ? d.items : [];
    const seen = {};
    for (let i = 0; i < list.length; i++) {
      const it = list[i] || {};
      const slug = String(it.slug || '').trim();
      if (!slug || seen[slug]) continue;
      seen[slug] = true;
      const poster = absHttpUrl(it.poster_url || it.thumb_url || it.poster || '', 'https://vsmov.com');
      rows.push(makeSearchChannel('vs', slug, it.name || it.title || slug, poster, it.lang || '', it.year || '', i));
    }
    const pag = d && d.pagination;
    more = !!(pag && p < Number(pag.totalPages || p));
    return { rows, more };
  }

  if (provider === 'film4k') {
    try {
      const r = await httpRequest('GET', film4kOrigin + '/api/home?q=' + encQ + '&page=' + p, { timeout: 12000 });
      if (r.status === 200) {
        const d = JSON.parse(r.text);
        const list = Array.isArray(d && d.list) ? d.list : [];
        const seen = {};
        for (let i = 0; i < list.length; i++) {
          const it = list[i] || {};
          const slug = String(it.slug || '').trim();
          if (!slug || seen[slug]) continue;
          seen[slug] = true;
          const langParts = [];
          if (it.viDub) langParts.push('Lồng tiếng');
          if (it.viSubs) langParts.push('Vietsub');
          rows.push(makeSearchChannel('film4k', slug, f4kTitle(it, slug), f4kPoster(it, film4kOrigin), langParts.join(' · '), it.year || '', i));
        }
        return { rows, more: Boolean(d && d.more) };
      }
    } catch (e) {}
  }

  // hihi, np, cobe (and film4k fallback) via authenticated backend /getlink/extra-search.php
  const text = await fetchBackendText('https://' + activeHost + '/getlink/extra-search.php?provider=' + encodeURIComponent(provider) + '&q=' + encQ + '&page=' + p, false);
  const d = JSON.parse(text);
  const list = Array.isArray(d && d.items) ? d.items : [];
  const seen = {};
  for (let i = 0; i < list.length; i++) {
    const it = list[i] || {};
    const slug = String(it.slug || '').trim();
    if (!slug || seen[slug]) continue;
    seen[slug] = true;
    rows.push(makeSearchChannel(provider, slug, pickLocalized(it.name) || pickLocalized(it.title) || slug, pickLocalized(it.poster) || '', pickLocalized(it.lang) || '', pickLocalized(it.year) || '', i));
  }
  return { rows, more: Boolean(d && d.more) };
}

export async function searchAllCinemas(query, scope, page, fallbackLocalChannels) {
  const q = String(query || '').trim();
  if (!q) return { items: [], more: false, errors: [] };
  const p = Math.max(1, Number(page) || 1);
  const allTargets = ['film4k', 'kk', 'mam', 'vs', 'hihi', 'np', 'cobe'];
  const allowedKeys = Object.keys(authorizedMovieProviders);
  const rawTargets = (!scope || scope === 'all') ? allTargets : [scope];
  const targets = allowedKeys.length
    ? rawTargets.filter(function (prov) { return !!authorizedMovieProviders[prov]; })
    : rawTargets;
  if (!targets.length) return { items: [], more: false, errors: [] };

  const settled = await Promise.all(targets.map(function (prov) {
    return searchSingleCinema(prov, q, p)
      .then(function (res) { return { prov, ok: true, rows: res.rows || [], more: !!res.more }; })
      .catch(function (err) {
        // On webOS file:// origin, api.mamphim.site lacks CORS headers -> graceful fallback to local Rạp 2 catalog matches
        if (prov === 'mam' && Array.isArray(fallbackLocalChannels) && fallbackLocalChannels.length && p === 1) {
          const nq = normalizeVi(q);
          const localHits = fallbackLocalChannels.filter(function (c) {
            return c && !c.isInfoCard && normalizeVi(c.name).indexOf(nq) >= 0;
          }).slice(0, 24).map(function (c) {
            return Object.assign({}, c, { searchBadge: 'Rạp 2' });
          });
          if (localHits.length) return { prov, ok: true, rows: localHits, more: false };
        }
        return { prov, ok: false, rows: [], more: false, err: (err && err.message) || 'error' };
      });
  }));

  let maxLen = 0;
  let more = false;
  const errors = [];
  for (let i = 0; i < settled.length; i++) {
    if (settled[i].rows.length > maxLen) maxLen = settled[i].rows.length;
    if (settled[i].more) more = true;
    if (!settled[i].ok) errors.push(cinemaShortLabel(settled[i].prov));
  }
  const items = [];
  for (let r = 0; r < maxLen; r++) {
    for (let i = 0; i < settled.length; i++) {
      if (r < settled[i].rows.length) items.push(settled[i].rows[r]);
    }
  }
  return { items, more, errors };
}

export async function prepareSearchedMovie(ch) {
  const prov = String((ch && ch.searchProvider) || '');
  const slug = String((ch && ch.searchSlug) || '');
  if (!prov || !slug) throw new Error('Thiếu thông tin phim');
  const allowedKeys = Object.keys(authorizedMovieProviders);
  if (allowedKeys.length && !authorizedMovieProviders[prov]) {
    throw new Error('Nguồn phim này đang ẩn hoặc yêu cầu mã kích hoạt cao hơn.');
  }

  if (prov === 'film4k') {
    return await fetchFilm4kWatch(slug, false);
  }

  if (prov === 'kk') {
    const r = await httpRequest('GET', 'https://phimapi.com/phim/' + encodeURIComponent(slug), { timeout: 15000 });
    if (r.status !== 200) throw new Error('KKPhim HTTP ' + r.status);
    const d = JSON.parse(r.text);
    const eps = [];
    const groups = Array.isArray(d && d.episodes) ? d.episodes : [];
    for (let i = 0; i < groups.length; i++) {
      const srv = String((groups[i] && groups[i].server_name) || ('Server ' + (i + 1)));
      const sdata = Array.isArray(groups[i] && groups[i].server_data) ? groups[i].server_data : [];
      for (let j = 0; j < sdata.length; j++) {
        const it = sdata[j] || {};
        const u = String(it.link_m3u8 || '').trim();
        if (!/^https?:\/\//i.test(u)) continue;
        const epName = String(it.name || ('Tập ' + (j + 1)));
        eps.push({
          id: 'kk-' + i + '-' + j,
          name: groups.length > 1 ? (epName + ' · ' + srv) : epName,
          server: srv,
          url: u,
        });
      }
    }
    if (!eps.length) throw new Error('Phim chưa có link phát trên Rạp 1.');
    return {
      title: (d && d.movie && d.movie.name) || ch.name,
      poster: (d && d.movie && (d.movie.poster_url || d.movie.thumb_url)) || ch.logo,
      episodes: eps,
      firstUrl: eps[0].url,
    };
  }

  if (prov === 'mam') {
    const versions = [1, 2, 3];
    const verLabels = { 1: 'Vietsub', 2: 'Thuyết minh', 3: 'Lồng tiếng' };
    const eps = [];
    const seenUrls = {};
    for (let vi = 0; vi < versions.length; vi++) {
      const ver = versions[vi];
      let season = 0;
      let number = 0;
      const seenStep = {};
      for (let step = 0; step < 60; step++) {
        const stepKey = season + '|' + number;
        if (seenStep[stepKey]) break;
        seenStep[stepKey] = true;
        const q = 'id=' + encodeURIComponent(slug) + '&ver=' + ver + (season > 0 ? '&season=' + season + '&episode=' + number : '');
        const r = await httpRequest('GET', 'https://api.mamphim.site/api/v1/player/embed?' + q, { timeout: 12000 }).catch(function () { return null; });
        if (!r || r.status !== 200 || !r.text) break;
        const m = /const\s+data\s*=\s*(\{[\s\S]*?\});/.exec(r.text);
        if (!m || !m[1]) break;
        let obj = null;
        try { obj = JSON.parse(m[1]); } catch (e) { break; }
        const epObj = obj && obj.episode;
        const link = String((epObj && epObj.link) || '').trim();
        if (!/^https?:\/\/.*\.m3u8/i.test(link)) break;
        if (!seenUrls[link]) {
          seenUrls[link] = true;
          const sMatch = /jw-season-label[^>]*data-number="(\d+)"/.exec(r.text);
          const curS = season > 0 ? season : (sMatch ? Number(sMatch[1]) : 1);
          const nMatch = /(\d+)(?:[^0-9]*)$/.exec(String((epObj && (epObj.slug || epObj.name)) || ''));
          const curN = number > 0 ? number : (nMatch ? Number(nMatch[1]) : (step + 1));
          const isSingle = obj.isSingleMovie === true && !obj.nextEpisode;
          eps.push({
            id: 'mam-' + ver + '-' + curS + '-' + curN,
            name: isSingle ? ('Full · ' + verLabels[ver]) : ((curS > 1 ? 'P' + curS + ' · ' : '') + 'Tập ' + curN + ' · ' + verLabels[ver]),
            server: verLabels[ver],
            url: link,
          });
        }
        const nxt = obj && obj.nextEpisode;
        if (!nxt || !nxt.season_number || !nxt.episode) break;
        season = Number(nxt.season_number);
        number = Number(nxt.episode);
      }
      if (eps.length >= 2) break;
    }
    if (!eps.length) throw new Error('Phim chưa có link M3U8 trên Rạp 2.');
    return { title: ch.name, poster: ch.logo, episodes: eps, firstUrl: eps[0].url };
  }

  if (prov === 'vs') {
    const text = await fetchBackendText('https://' + activeHost + '/getlink/vsmov-movie.php?slug=' + encodeURIComponent(slug) + '&version=0', false);
    const obj = JSON.parse(text);
    const eps = [];
    const arr = Array.isArray(obj && obj.episodes) ? obj.episodes : [];
    for (let i = 0; i < arr.length; i++) {
      if (arr[i] && arr[i].url) {
        eps.push({ id: 'vs-' + i, name: arr[i].name || ('Tập ' + (i + 1)), server: arr[i].server || 'VSMOV', url: arr[i].url });
      }
    }
    if (!eps.length && obj && obj.first) {
      eps.push({ id: 'vs-0', name: 'Full', server: 'VSMOV', url: obj.first });
    }
    if (!eps.length) throw new Error('Phim chưa có link phát trên Rạp 3.');
    return { title: obj.title || ch.name, poster: obj.poster || ch.logo, episodes: eps, firstUrl: obj.first || eps[0].url };
  }

  // hihi, np, cobe via /getlink/extra-movie.php (returns signed playback tickets)
  const text = await fetchBackendText('https://' + activeHost + '/getlink/extra-movie.php?provider=' + encodeURIComponent(prov) + '&slug=' + encodeURIComponent(slug), false);
  const obj = JSON.parse(text);
  const eps = [];
  const arr = Array.isArray(obj && obj.episodes) ? obj.episodes : [];
  for (let i = 0; i < arr.length; i++) {
    if (arr[i] && arr[i].url) {
      eps.push({ id: prov + '-' + i, name: arr[i].name || ('Tập ' + (i + 1)), server: arr[i].server || cinemaShortLabel(prov), url: arr[i].url });
    }
  }
  if (!eps.length && obj && obj.first) {
    eps.push({ id: prov + '-0', name: 'Full', server: cinemaShortLabel(prov), url: obj.first });
  }
  if (!eps.length) throw new Error('Phim chưa có tập phát trên ' + cinemaShortLabel(prov) + '.');
  return { title: obj.title || ch.name, poster: obj.poster || ch.logo, episodes: eps, firstUrl: obj.first || eps[0].url };
}

export async function searchYoutubeCatalog(source, query) {
  const q = String(query || '').trim();
  if (!q || !source || !source.url) return [];
  const u = new URL(source.url);
  if (isBackendHost(u.host)) u.host = activeHost;
  u.pathname = '/getlink/youtube-search';
  u.searchParams.set('provider', 'yt');
  u.searchParams.set('event', 'search');
  u.searchParams.set('q', q);
  const res = await httpRequest('GET', u.toString(), { timeout: 15000 });
  if (res.status < 200 || res.status >= 300) {
    let msg = 'Tìm kiếm YouTube tạm bận (HTTP ' + res.status + ')';
    try {
      const errObj = JSON.parse(res.text);
      if (errObj && errObj.message) msg = errObj.message;
    } catch (e) {}
    throw new Error(msg);
  }
  const d = JSON.parse(res.text);
  const rows = Array.isArray(d && d.rows) ? d.rows : [];
  return rows.map(function (row, idx) {
    const vid = String((row && row.id) || '').trim();
    const thumb = (row && row.thumbnail) || (vid ? ('https://i.ytimg.com/vi/' + vid + '/hqdefault.jpg') : '');
    const subParts = [];
    if (row && row.channel) subParts.push(String(row.channel));
    if (row && row.duration) subParts.push(String(row.duration));
    return {
      id: 'yt-s-' + idx + '-' + vid,
      name: String((row && row.title) || ('Video #' + (idx + 1))).trim(),
      logo: thumb,
      group: subParts.join(' · ') || 'YouTube',
      searchBadge: subParts.join(' · ') || 'YouTube',
      episodesUrl: '',
      url: String((row && row.page) || (vid ? ('https://www.youtube.com/watch?v=' + vid) : '')),
      referer: '',
      origin: '',
      userAgent: '',
      isInfoCard: false,
    };
  }).filter(function (x) { return !!x.url; });
}

export async function checkWebosUpdate() {
  const hosts = candidateHosts();
  for (let i = 0; i < hosts.length; i++) {
    try {
      const r = await httpRequest('GET', 'https://' + hosts[i] + '/getlink/webos-update.php?versionCode=' + APP_VERSION_CODE, { timeout: 10000 });
      if (r.status === 200) return JSON.parse(r.text);
    } catch (e) {}
  }
  return null;
}

// MARK: - Local Favorites, Recents & Resumes
export function loadFavorites() {
  try { return JSON.parse(safeGet(STORAGE.FAVORITES, '[]')) || []; } catch (e) { return []; }
}
function favKey(ch) {
  if (ch && ch.searchProvider && ch.searchSlug) return 'search:' + ch.searchProvider + ':' + ch.searchSlug;
  return (ch && (ch.episodesUrl || ch.url)) || '';
}
export function isFavorite(ch) {
  const key = favKey(ch);
  return !!key && loadFavorites().some(function (x) { return favKey(x) === key; });
}
export function toggleFavorite(ch, sourceId) {
  const list = loadFavorites();
  const key = favKey(ch);
  const idx = list.findIndex(function (x) { return favKey(x) === key; });
  if (idx >= 0) {
    list.splice(idx, 1);
    safeSet(STORAGE.FAVORITES, JSON.stringify(list));
    return false;
  }
  list.unshift({ id: ch.id, sourceId, name: ch.name, url: ch.url, logo: ch.logo, group: ch.group, episodesUrl: ch.episodesUrl || '', searchProvider: ch.searchProvider || '', searchSlug: ch.searchSlug || '', searchBadge: ch.searchBadge || '', referer: ch.referer || '', origin: ch.origin || '', userAgent: ch.userAgent || '', manifestType: ch.manifestType || '', licenseType: ch.licenseType || '', clearKeyHex: ch.clearKeyHex || '' });
  safeSet(STORAGE.FAVORITES, JSON.stringify(list.slice(0, 150)));
  return true;
}

export function loadRecents() {
  try { return JSON.parse(safeGet(STORAGE.RECENT, '[]')) || []; } catch (e) { return []; }
}
export function recordRecent(ch, sourceId) {
  if (!ch || ch.isInfoCard) return;
  const key = favKey(ch);
  const list = loadRecents().filter(function (x) { return favKey(x) !== key; });
  list.unshift({ id: ch.id, sourceId, name: ch.name, url: ch.url, logo: ch.logo, group: ch.group, episodesUrl: ch.episodesUrl || '', searchProvider: ch.searchProvider || '', searchSlug: ch.searchSlug || '', searchBadge: ch.searchBadge || '', referer: ch.referer || '', origin: ch.origin || '', userAgent: ch.userAgent || '', manifestType: ch.manifestType || '', licenseType: ch.licenseType || '', clearKeyHex: ch.clearKeyHex || '' });
  safeSet(STORAGE.RECENT, JSON.stringify(list.slice(0, 80)));
}

export function loadResume(url) {
  try {
    const map = JSON.parse(safeGet(STORAGE.RESUMES, '{}')) || {};
    const rec = map[sha256Hex(url).slice(0, 20)];
    return rec && Number.isFinite(rec.pos) ? rec.pos : 0;
  } catch (e) { return 0; }
}
export function saveResume(url, pos, dur) {
  if (!url || !Number.isFinite(pos) || !Number.isFinite(dur) || dur < 60 || pos < 10) return;
  try {
    const map = JSON.parse(safeGet(STORAGE.RESUMES, '{}')) || {};
    const k = sha256Hex(url).slice(0, 20);
    if (pos >= dur * 0.95) {
      delete map[k];
    } else {
      map[k] = { pos: Math.floor(pos), dur: Math.floor(dur), at: Date.now() };
      const keys = Object.keys(map);
      if (keys.length > 200) {
        keys.sort(function (a, b) { return (map[b].at || 0) - (map[a].at || 0); });
        const keep = {};
        for (let i = 0; i < 200; i++) keep[keys[i]] = map[keys[i]];
        safeSet(STORAGE.RESUMES, JSON.stringify(keep));
        return;
      }
    }
    safeSet(STORAGE.RESUMES, JSON.stringify(map));
  } catch (e) {}
}
