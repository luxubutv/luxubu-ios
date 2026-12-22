// LuXuBu TV LG webOS Backend Client (v1.0.3 / Build 4):
// Primary <-> Standby auto-failover, pure-JS SHA-256 Device ID, hoisted M3U parser,
// Film4K SWR cache + bounded concurrency queue, HH 3D & Cinema 8 (NguonC) direct + cross-HLS + gateway resolvers,
// short-TTL resolved stream URL cache, hardened TTL/ETag access & permission cache,
// 8-Cinema unified search + dedicated HH 3D search, scoped libraries & per-series resume.

import { normalizeClearKey } from './dash-cenc.js';
import { getLgDeviceInfo } from './webos-bridge.js';
import {
  cleanMovieTitle,
  extractSeasonAndEpisode,
  isVietnameseVoiceoverOrDubbed,
  normalizeAndSortEpisodes,
  normalizeAsciiLower,
  sanitizeSubtitle,
} from './episode-model.js';

export { cleanMovieTitle, isVietnameseVoiceoverOrDubbed, normalizeAsciiLower, sanitizeSubtitle };

export const PRIMARY_HOST = 'luxubu-free-test.tvluxubu.workers.dev';
export const STANDBY_HOST = 'luxubu-free-test.luxubutv.workers.dev';
export const APP_PACKAGE = 'app.luxubu.webos';
export const APP_VERSION_NAME = 'webOS-1.0.3';
export const APP_VERSION_CODE = 4;
export const ACCESS_CACHE_FRESH_MS = 5 * 60 * 1000;
export const ACCESS_CACHE_OFFLINE_GRACE_MS = 30 * 60 * 1000;
export const RESOLVED_STREAM_TTL_MS = 3 * 60 * 1000;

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

// Tiny pure-JS SHA-256 (works on Tizen 3.0+ file:// origin where WebCrypto subtle is unavailable)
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
  PAID_TOKEN: 'lxb_webos_paid_token',
  SESSION_TYPE: 'lxb_webos_session_type',
  SERVER_MODE: 'lxb_webos_server_mode',
  ENGINE_PREF: 'lxb_webos_engine_pref',
  FAVORITES: 'lxb_webos_favorites_v1',
  RECENT: 'lxb_webos_recent_v1',
  RESUMES: 'lxb_webos_resumes_v1',
  SERIES_RESUMES: 'lxb_webos_series_resumes_v1',
  SOURCES_META: 'lxb_webos_sources_meta_v2',
  ACCESS_CACHE: 'lxb_webos_access_cache_v1',
  FILM4K_SWR: 'lxb_webos_film4k_swr_v1',
};

function safeGet(k, defVal) {
  try { const v = localStorage.getItem(k); return v !== null ? v : defVal; } catch (e) { return defVal; }
}
function safeSet(k, v) {
  try { localStorage.setItem(k, v); return true; } catch (e) { return false; }
}
function safeRemove(k) {
  try { localStorage.removeItem(k); } catch (e) {}
}

export function getOrCreateDeviceId() {
  const existing = safeGet(STORAGE.DEVICE_ID, '');
  if (/^[a-f0-9]{64}$/.test(existing)) return existing;
  const info = getLgDeviceInfo();
  const seed = info.udid ? ('luxubu-webos:' + info.udid) : ('luxubu-webos:' + Date.now() + ':' + Math.random() + ':' + (typeof navigator !== 'undefined' ? navigator.userAgent : 'tv'));
  const id = sha256Hex(seed);
  safeSet(STORAGE.DEVICE_ID, id);
  return id;
}

export function getServerMode() {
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

let standbyGuestToken = '';

export function getPaidSessionToken() {
  const t = safeGet(STORAGE.PAID_TOKEN, '');
  return /^[a-f0-9]{64}$/.test(t) ? t : '';
}
export function getSessionType() {
  return safeGet(STORAGE.SESSION_TYPE, '') === 'paid' ? 'paid' : 'guest';
}
export function getSessionToken(host) {
  const targetHost = host || activeHost;
  if (targetHost === PRIMARY_HOST) {
    const paid = getPaidSessionToken();
    if (paid) return paid;
  } else if (targetHost === STANDBY_HOST && standbyGuestToken && /^[a-f0-9]{64}$/.test(standbyGuestToken)) {
    return standbyGuestToken;
  }
  const t = safeGet(STORAGE.TOKEN, '');
  return /^[a-f0-9]{64}$/.test(t) ? t : getPaidSessionToken();
}
export function saveSessionToken(t, sessionType, host) {
  if (typeof t !== 'string' || !/^[a-f0-9]{64}$/.test(t.trim())) return;
  const clean = t.trim();
  const st = String(sessionType || '').toLowerCase();
  const isStandby = host === STANDBY_HOST;
  if (st === 'paid') {
    standbyGuestToken = '';
    safeSet(STORAGE.PAID_TOKEN, clean);
    safeSet(STORAGE.TOKEN, clean);
    safeSet(STORAGE.SESSION_TYPE, 'paid');
    return;
  }
  const hasPaid = !!getPaidSessionToken();
  if (isStandby && hasPaid && (st === 'guest' || !st)) {
    // Preserve persisted Paid (VIP/Standard) token on disk during Standby failover!
    standbyGuestToken = clean;
    return;
  }
  safeSet(STORAGE.TOKEN, clean);
  if (st === 'guest') {
    if (!isStandby) {
      standbyGuestToken = '';
      safeRemove(STORAGE.PAID_TOKEN);
      safeSet(STORAGE.SESSION_TYPE, 'guest');
    }
  }
}

if (safeGet(STORAGE.SERVER_MODE, 'auto') !== 'auto') {
  safeSet(STORAGE.SERVER_MODE, 'auto');
}

const DEFAULT_HH3D_SITES = [
  { id: 'yanhh3d', name: 'YanHH3D (4K)', origin: 'https://yanhh3d.ee', listPath: '/yanhh3d-moi-cap-nhat' },
  { id: 'hoathinh3d', name: 'HoatHinh3D (4K)', origin: 'https://hoathinh3d.ee', listPath: '/moi-cap-nhat' },
  { id: 'hhkungfu', name: 'HHKungFu (4K)', origin: 'https://hhkungfu.ee', listPath: '/moi-cap-nhat' },
  { id: 'hhpanda', name: 'HHPanda (4K)', origin: 'https://hhpanda.st', listPath: '/moi-cap-nhat' },
];
const DEFAULT_NGUONC_ORIGIN = 'https://phim.nguonc.com';

let activeHost = PRIMARY_HOST;
let retryPrimaryAfter = 0;
let film4kOrigin = 'https://film4k.pl';
let film4kGroupNames = {};
let film4kDisplayLimits = {};
let hh3dSites = DEFAULT_HH3D_SITES.slice();
let nguoncOrigin = DEFAULT_NGUONC_ORIGIN;
let nguoncMenus = [];
let sourcesCatalogRev = '';
let sourcesEtag = '';
let authorizedMovieProviders = {};
let authorizedSourceIds = {};
let hasFetchedSources = false;
let sourceTickets = {}; // sourceId -> signed url
let cachedSourcesList = [];
let lastAccessSnapshot = null;

// Short-TTL resolved stream URL cache (Task 3 & Task 1: avoids redundant resolution on Highlights/Ok.ru/HH3D/Cinema 8)
const resolvedStreamCache = {};
const resolvedStreamLru = [];
const RESOLVED_STREAM_CACHE_MAX = 64;

export function getCachedResolvedStream(key) {
  const k = String(key || '').trim();
  if (!k) return null;
  const entry = resolvedStreamCache[k];
  if (!entry) return null;
  if (Date.now() > entry.expiresAt) {
    delete resolvedStreamCache[k];
    return null;
  }
  const idx = resolvedStreamLru.indexOf(k);
  if (idx >= 0) {
    resolvedStreamLru.splice(idx, 1);
    resolvedStreamLru.push(k);
  }
  return entry.value;
}

export function setCachedResolvedStream(key, value, ttlMs) {
  const k = String(key || '').trim();
  if (!k || !value) return;
  const ttl = (typeof ttlMs === 'number' && ttlMs > 0) ? ttlMs : RESOLVED_STREAM_TTL_MS;
  resolvedStreamCache[k] = { value: value, expiresAt: Date.now() + ttl };
  const idx = resolvedStreamLru.indexOf(k);
  if (idx >= 0) resolvedStreamLru.splice(idx, 1);
  resolvedStreamLru.push(k);
  while (resolvedStreamLru.length > RESOLVED_STREAM_CACHE_MAX) {
    const oldest = resolvedStreamLru.shift();
    if (oldest) delete resolvedStreamCache[oldest];
  }
}

export function clearResolvedStreamCache() {
  Object.keys(resolvedStreamCache).forEach(function (k) { delete resolvedStreamCache[k]; });
  resolvedStreamLru.length = 0;
}

function normalizeOriginUrl(raw) {
  const s = String(raw || '').trim().replace(/\/+$/, '');
  if (!/^https?:\/\//i.test(s)) return '';
  try {
    const u = new URL(s);
    return u.protocol + '//' + u.host;
  } catch (e) {
    return '';
  }
}

function hydratePersistedSourcesMeta() {
  try {
    const raw = safeGet(STORAGE.SOURCES_META, '');
    if (!raw) return;
    const obj = JSON.parse(raw);
    if (!obj || typeof obj !== 'object') return;
    if (typeof obj.film4kOrigin === 'string' && normalizeOriginUrl(obj.film4kOrigin)) {
      film4kOrigin = normalizeOriginUrl(obj.film4kOrigin);
    }
    if (obj.film4kGroupNames && typeof obj.film4kGroupNames === 'object') {
      film4kGroupNames = obj.film4kGroupNames;
    }
    if (obj.film4kDisplayLimits && typeof obj.film4kDisplayLimits === 'object') {
      film4kDisplayLimits = obj.film4kDisplayLimits;
    }
    if (Array.isArray(obj.hh3dSites) && obj.hh3dSites.length > 0) {
      hh3dSites = obj.hh3dSites;
    }
    if (typeof obj.nguoncOrigin === 'string' && normalizeOriginUrl(obj.nguoncOrigin)) {
      nguoncOrigin = normalizeOriginUrl(obj.nguoncOrigin);
    }
    if (Array.isArray(obj.nguoncMenus)) {
      nguoncMenus = obj.nguoncMenus;
    }
    if (typeof obj.sources_catalog_rev === 'string') sourcesCatalogRev = obj.sources_catalog_rev;
    if (typeof obj.sources_etag === 'string') sourcesEtag = obj.sources_etag;
  } catch (e) {}
}

function persistSourcesMeta() {
  safeSet(STORAGE.SOURCES_META, JSON.stringify({
    film4kOrigin: film4kOrigin,
    film4kGroupNames: film4kGroupNames,
    film4kDisplayLimits: film4kDisplayLimits,
    hh3dSites: hh3dSites,
    nguoncOrigin: nguoncOrigin,
    nguoncMenus: nguoncMenus,
    sources_catalog_rev: sourcesCatalogRev,
    sources_etag: sourcesEtag,
    updatedAt: Date.now(),
  }));
}

hydratePersistedSourcesMeta();

export function clearAllowance(clearToken) {
  authorizedMovieProviders = {};
  authorizedSourceIds = {};
  hasFetchedSources = true;
  sourceTickets = {};
  cachedSourcesList = [];
  lastAccessSnapshot = null;
  sourcesCatalogRev = '';
  sourcesEtag = '';
  safeRemove(STORAGE.ACCESS_CACHE);
  if (clearToken) {
    standbyGuestToken = '';
    safeRemove(STORAGE.TOKEN);
    safeRemove(STORAGE.PAID_TOKEN);
    safeRemove(STORAGE.SESSION_TYPE);
  }
  persistSourcesMeta();
}

export function saveCachedAccessSnapshot(access, sources) {
  try {
    const list = Array.isArray(sources) ? sources : cachedSourcesList;
    if (access && typeof access === 'object') lastAccessSnapshot = access;
    if (Array.isArray(sources) && sources.length) cachedSourcesList = sources.slice();
    if (!lastAccessSnapshot || !lastAccessSnapshot.ok || !list.length) return;
    safeSet(STORAGE.ACCESS_CACHE, JSON.stringify({
      access: lastAccessSnapshot,
      sources: list,
      authorizedMovieProviders: authorizedMovieProviders,
      authorizedSourceIds: authorizedSourceIds,
      sourceTickets: sourceTickets,
      etag: sourcesEtag,
      catalogRev: sourcesCatalogRev,
      savedAt: Date.now(),
    }));
  } catch (e) {}
}

export function loadCachedAccessSnapshot(maxAgeMs) {
  const limit = (typeof maxAgeMs === 'number' && maxAgeMs > 0) ? maxAgeMs : ACCESS_CACHE_OFFLINE_GRACE_MS;
  try {
    const raw = safeGet(STORAGE.ACCESS_CACHE, '');
    if (!raw) return null;
    const snap = JSON.parse(raw);
    if (!snap || typeof snap !== 'object' || !snap.access || !Array.isArray(snap.sources) || !snap.sources.length) return null;
    const age = Date.now() - (Number(snap.savedAt) || 0);
    if (age < 0 || age > limit) return null;
    return Object.assign({}, snap, { ageMs: age, isFresh: age <= ACCESS_CACHE_FRESH_MS });
  } catch (e) {
    return null;
  }
}

export function hydrateAuthorizedFromSnapshot(snap) {
  if (!snap || !snap.access || !Array.isArray(snap.sources) || !snap.sources.length) return false;
  authorizedMovieProviders = (snap.authorizedMovieProviders && typeof snap.authorizedMovieProviders === 'object')
    ? Object.assign({}, snap.authorizedMovieProviders)
    : {};
  authorizedSourceIds = (snap.authorizedSourceIds && typeof snap.authorizedSourceIds === 'object')
    ? Object.assign({}, snap.authorizedSourceIds)
    : {};
  sourceTickets = (snap.sourceTickets && typeof snap.sourceTickets === 'object')
    ? Object.assign({}, snap.sourceTickets)
    : {};
  cachedSourcesList = snap.sources.slice();
  lastAccessSnapshot = snap.access;
  if (typeof snap.etag === 'string' && snap.etag) sourcesEtag = snap.etag;
  if (typeof snap.catalogRev === 'string' && snap.catalogRev) sourcesCatalogRev = snap.catalogRev;
  hasFetchedSources = true;
  return true;
}

export function getCachedSourcesList() { return cachedSourcesList.slice(); }

export function classifyAccessError(errOrData) {
  if (!errOrData) return 'Không thể xác thực quyền truy cập. Vui lòng thử lại.';
  const rawMsg = typeof errOrData === 'string'
    ? errOrData
    : String((errOrData && errOrData.message) || (errOrData && errOrData.error) || '');
  const code = String((errOrData && (errOrData.reason || errOrData.code || errOrData.status)) || '').toLowerCase();
  const low = normalizeAsciiLower(rawMsg + ' ' + code);

  if (low.indexOf('network') >= 0 || low.indexOf('timeout') >= 0 || low.indexOf('offline') >= 0 || low.indexOf('khong ket noi') >= 0) {
    return 'Không có kết nối mạng hoặc máy chủ đang bận. Vui lòng kiểm tra Wi-Fi/LAN trên TV.';
  }
  if (low.indexOf('het han') >= 0 || low.indexOf('expired') >= 0) {
    return rawMsg || 'Mã kích hoạt đã hết hạn. Vui lòng gia hạn hoặc nhập mã mới.';
  }
  if (low.indexOf('thu hoi') >= 0 || low.indexOf('vo hieu') >= 0 || low.indexOf('revoked') >= 0 || low.indexOf('disabled') >= 0 || low.indexOf('bi khoa') >= 0) {
    return rawMsg || 'Mã kích hoạt đã bị thu hồi hoặc tạm khóa.';
  }
  if (low.indexOf('gioi han') >= 0 || low.indexOf('thiet bi') >= 0 || low.indexOf('device_limit') >= 0 || low.indexOf('max device') >= 0) {
    return rawMsg || 'Mã kích hoạt đã đạt giới hạn số thiết bị.';
  }
  if (low.indexOf('khong hop le') >= 0 || low.indexOf('khong dung') >= 0 || low.indexOf('invalid') >= 0 || low.indexOf('not found') >= 0) {
    return rawMsg || 'Mã kích hoạt không đúng. Vui lòng kiểm tra lại.';
  }
  if (low.indexOf('quyen') >= 0 || low.indexOf('vip') >= 0 || low.indexOf('restricted') >= 0 || low.indexOf('forbidden') >= 0) {
    return rawMsg || 'Nguồn này đang bị giới hạn hoặc yêu cầu mã kích hoạt cao hơn.';
  }
  return rawMsg || 'Không thể xác thực mã kích hoạt lúc này.';
}

export function getActiveHost() { return activeHost; }
export function getFilm4kOrigin() { return film4kOrigin; }
export function getNguoncOrigin() { return nguoncOrigin; }
export function getHh3dSites() { return hh3dSites.slice(); }
export function getSourcesCatalogRev() { return sourcesCatalogRev; }
export function getSourcesEtag() { return sourcesEtag; }
export function getSourceTicketUrl(sourceId) { return sourceTickets[sourceId] || ''; }
export function hasAuthorizedSourcesLoaded() { return hasFetchedSources; }
export function getAuthorizedMovieProviders() { return hasFetchedSources ? Object.keys(authorizedMovieProviders) : []; }
export function isMovieProviderAuthorized(prov) {
  if (!prov || !hasFetchedSources) return false;
  return !!authorizedMovieProviders[prov];
}
export function isSourceAuthorized(sourceId) {
  if (!sourceId || !hasFetchedSources) return false;
  return !!authorizedSourceIds[sourceId];
}
export function isChannelAuthorized(ch, fallbackSourceId) {
  if (!hasFetchedSources || !ch) return false;
  if (ch.searchProvider) return !!authorizedMovieProviders[ch.searchProvider];
  const rawUrl = String(ch.url || '');
  const epUrl = String(ch.episodesUrl || '');
  if (ch.isHh3d || isHh3dWatchUrl(rawUrl)) return !!authorizedSourceIds['movie-hh3d-test'];
  if (ch.isNguonc || isNguoncWatchUrl(rawUrl)) return !!authorizedSourceIds['movie-nguonc-test'] || !!authorizedMovieProviders['nguonc'];
  if (rawUrl.indexOf('film4k') >= 0 || epUrl.indexOf('movie-film4k') >= 0) {
    return !!authorizedSourceIds['movie-film4k-test'] || !!authorizedMovieProviders['film4k'];
  }
  const sid = String(ch.sourceId || fallbackSourceId || '');
  if (sid) return !!authorizedSourceIds[sid];
  return false;
}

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
      let etag = '';
      let cl = '';
      try { ct = xhr.getResponseHeader('Content-Type') || ''; } catch (e) {}
      try { etag = xhr.getResponseHeader('ETag') || ''; } catch (e) {}
      try { cl = xhr.getResponseHeader('Content-Length') || ''; } catch (e) {}
      resolve({
        status: xhr.status,
        text: opts.responseType === 'arraybuffer' ? '' : (xhr.responseText || ''),
        buffer: opts.responseType === 'arraybuffer' ? xhr.response : null,
        url: xhr.responseURL || url,
        contentType: ct,
        etag: etag,
        contentLength: cl ? Number(cl) : -1,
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

function buildAccessPayload(action, code, skipUpdate, fresh, tokenOverride) {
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
  if (fresh) payload.fresh = true;
  if (code) payload.code = String(code).trim();
  const tok = tokenOverride !== undefined ? tokenOverride : getSessionToken();
  if (tok) payload.token = tok;
  return JSON.stringify(payload);
}

export async function postAccess(action, code, skipUpdate, fresh) {
  const hosts = candidateHosts();
  let lastErr = null;
  for (let i = 0; i < hosts.length; i++) {
    const host = hosts[i];
    // For Standby check, prefer sending Paid token first so synced paid bindings stay VIP/Standard.
    const sendTok = host === STANDBY_HOST ? (getPaidSessionToken() || getSessionToken(host)) : getSessionToken(host);
    const body = buildAccessPayload(action, code, skipUpdate, !!fresh, sendTok);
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
        if (data.token) saveSessionToken(data.token, data.sessionType, host);
        else if (data.ok === true && String(data.sessionType || '').toLowerCase() === 'paid' && sendTok) {
          saveSessionToken(sendTok, 'paid', host);
        } else if (data.ok === true && String(data.sessionType || '').toLowerCase() === 'guest' && host === PRIMARY_HOST) {
          standbyGuestToken = '';
          safeRemove(STORAGE.PAID_TOKEN);
          safeSet(STORAGE.SESSION_TYPE, 'guest');
        }
        if (data.ok === false) {
          const explicitRevokeOrExpire = data.revoked === true
            || /h[eế]t\s*h[aạ]n|thu\s*h[oồ]i|v[oô]\s*hi[eệ]u|b[iị]\s*kh[oó]a|expired|revoked/i.test(String(data.message || '') + ' ' + String(data.reason || ''));
          if (action !== 'activate' && host === PRIMARY_HOST) {
            safeRemove(STORAGE.PAID_TOKEN);
            safeSet(STORAGE.SESSION_TYPE, 'guest');
            clearAllowance(false);
          } else if (action !== 'activate' && host === STANDBY_HOST) {
            // Standby non-destructive guard: do NOT wipe a valid paid user's allowance on Standby
            // unless Standby explicitly confirms revocation/expiry (Standby D1 sync may lag after activation).
            if (explicitRevokeOrExpire || !getPaidSessionToken()) {
              clearAllowance(false);
            }
          } else if (action === 'activate') {
            // Failed activation attempt should NOT wipe an existing valid session!
          }
        } else if (data.ok === true) {
          lastAccessSnapshot = data;
        }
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

async function refreshTokenOnHost(host, fresh) {
  try {
    const sendTok = host === STANDBY_HOST ? (getPaidSessionToken() || getSessionToken(host)) : getSessionToken(host);
    const res = await httpRequest('POST', 'https://' + host + '/getlink/access-api.php', {
      body: buildAccessPayload('check', '', true, !!fresh, sendTok),
      headers: { 'Content-Type': 'application/json' },
      timeout: 10000,
    });
    const d = JSON.parse(res.text);
    if (d && d.ok && d.token) {
      saveSessionToken(d.token, d.sessionType, host);
      return d.token;
    }
  } catch (e) {}
  return getSessionToken(host);
}

export function applyHh3dConfig(cfg) {
  if (!cfg || typeof cfg !== 'object') return;
  if (Array.isArray(cfg.sites) && cfg.sites.length > 0) {
    // Strictly replace active HH 3D site list so sites removed/disabled in Admin are deleted immediately.
    const next = [];
    const seen = {};
    for (let i = 0; i < cfg.sites.length; i++) {
      const s = cfg.sites[i];
      if (!s || typeof s !== 'object') continue;
      if (s.enabled === false) continue;
      const id = String(s.id || '').trim().toLowerCase().replace(/[^a-z0-9_-]/g, '');
      const origin = normalizeOriginUrl(s.origin);
      if (!id || !origin || seen[id]) continue;
      seen[id] = true;
      next.push({
        id: id,
        name: String(s.name || id.toUpperCase()).trim(),
        origin: origin,
        listPath: String(s.listPath || '/moi-cap-nhat').trim(),
      });
    }
    if (next.length > 0) {
      hh3dSites = next;
    }
  }
}

export function applyNguoncConfig(cfg) {
  if (!cfg || typeof cfg !== 'object') return;
  if (typeof cfg.origin === 'string') {
    const orig = normalizeOriginUrl(cfg.origin);
    if (orig) nguoncOrigin = orig;
  }
  if (Array.isArray(cfg.menus)) {
    nguoncMenus = cfg.menus.filter(function (m) { return m && m.id; }).map(function (m) {
      return {
        id: String(m.id || '').trim().toLowerCase(),
        name: String(m.name || '').trim(),
        origin: normalizeOriginUrl(m.origin) || nguoncOrigin,
        listPath: String(m.listPath || '').trim(),
      };
    });
  }
}

export async function fetchSources(forceFresh) {
  const deviceId = getOrCreateDeviceId();
  const hosts = candidateHosts();
  let lastErr = null;
  for (let i = 0; i < hosts.length; i++) {
    const host = hosts[i];
    const url = 'https://' + host + '/getlink/sources.php?sportsBackend=1&movieFull=1&youtube=1&embed3d=1' + (forceFresh ? '&fresh=1' : '');
    try {
      let tok = getSessionToken(host);
      const reqHeaders = { 'X-Device': deviceId, 'X-Access-Token': tok };
      if (!forceFresh && sourcesEtag && cachedSourcesList.length > 0) {
        reqHeaders['If-None-Match'] = sourcesEtag;
      }
      let res = await httpRequest('GET', url, {
        headers: reqHeaders,
        timeout: 15000,
      });
      if (res.status === 304 && cachedSourcesList.length > 0) {
        markSuccess(host);
        hasFetchedSources = true;
        saveCachedAccessSnapshot(lastAccessSnapshot, cachedSourcesList);
        return cachedSourcesList.slice();
      }
      if ((res.status === 401 || res.status === 403) && res.text.trim().startsWith('{')) {
        tok = await refreshTokenOnHost(host, !!forceFresh);
        res = await httpRequest('GET', url, {
          headers: { 'X-Device': deviceId, 'X-Access-Token': tok },
          timeout: 15000,
        });
        if ((res.status === 401 || res.status === 403) && res.text.trim().startsWith('{')) {
          markSuccess(host);
          clearAllowance(false);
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
          if (typeof obj.film4kOrigin === 'string' && normalizeOriginUrl(obj.film4kOrigin)) {
            film4kOrigin = normalizeOriginUrl(obj.film4kOrigin);
          }
          if (obj.film4kGroupNames && typeof obj.film4kGroupNames === 'object') {
            film4kGroupNames = obj.film4kGroupNames;
          }
          if (obj.film4kDisplayLimits && typeof obj.film4kDisplayLimits === 'object') {
            film4kDisplayLimits = obj.film4kDisplayLimits;
          }
          if (obj.hh3dConfig && typeof obj.hh3dConfig === 'object') {
            applyHh3dConfig(obj.hh3dConfig);
          }
          if (obj.nguoncConfig && typeof obj.nguoncConfig === 'object') {
            applyNguoncConfig(obj.nguoncConfig);
          }
          if (obj.catalogRevision !== undefined && obj.catalogRevision !== null) {
            sourcesCatalogRev = String(obj.catalogRevision);
          } else if (obj.revision !== undefined && obj.revision !== null) {
            sourcesCatalogRev = String(obj.revision);
          }
          if (obj.etag || res.etag) {
            sourcesEtag = String(obj.etag || res.etag || '');
          }

          const nextAuthorized = {};
          const nextSourceIds = {};
          const nextTickets = {};
          const mapped = obj.sources.map(function (s) {
            const id = String(s.id || '');
            const rawName = String(s.name || id);
            const rawUrl = String(s.url || '');
            const lid = id.toLowerCase();
            const lname = rawName.toLowerCase();
            const nname = normalizeVi(rawName);
            const isFilm4k = lid === 'movie-film4k-test' || rawUrl.indexOf('id=movie-film4k-test') >= 0;
            const isHh3d = lid === 'movie-hh3d-test' || rawUrl.indexOf('id=movie-hh3d-test') >= 0;
            const isNguonc = lid === 'movie-nguonc-test' || rawUrl.indexOf('id=movie-nguonc-test') >= 0;
            const isYoutubeSource = lid === 'highlight-test' || lid === 'karaoke-test' || lid === 'phimai-test'
              || lname === 'highlight' || lname === 'karaoke' || lname === 'phim ai';
            const isMovie = !isYoutubeSource && !isHh3d && (isFilm4k || isNguonc || lid.indexOf('movie') >= 0 || nname.indexOf('rap phim') >= 0 || nname.indexOf('phim') >= 0);
            const isSports = !isYoutubeSource && (lid.indexOf('sport') >= 0 || nname.indexOf('the thao') >= 0 || rawUrl.toLowerCase().indexOf('bongda') >= 0);
            const isTivi = lid.indexOf('tivi') >= 0 || nname === 'tivi';
            let movieProvider = '';
            if (isHh3d) movieProvider = 'hh3d';
            else if (isNguonc) movieProvider = 'nguonc';
            else if (isFilm4k) movieProvider = 'film4k';
            else if (lid.indexOf('vsmov') >= 0) movieProvider = 'vs';
            else if (lid.indexOf('kk') >= 0) movieProvider = 'kk';
            else if (lid.indexOf('mam') >= 0) movieProvider = 'mam';
            else if (lid.indexOf('hihi') >= 0) movieProvider = 'hihi';
            else if (lid.indexOf('np') >= 0 || lid.indexOf('nguonphim') >= 0) movieProvider = 'np';
            else if (lid.indexOf('cobe') >= 0) movieProvider = 'cobe';

            nextSourceIds[id] = true;
            if (rawUrl) nextTickets[id] = rawUrl;
            if (isMovie && movieProvider) nextAuthorized[movieProvider] = true;

            let displayName = rawName;
            if (/nguonc|ngu[oồ]n\s*phim/i.test(displayName)) {
              const cleaned = sanitizeSubtitle(displayName);
              displayName = cleaned || (isNguonc ? 'RẠP PHIM 8' : 'RẠP PHIM 5');
            }

            let searchUrl = s.searchUrl || '';
            if (!searchUrl && movieProvider && ['hihi', 'np', 'cobe', 'film4k'].indexOf(movieProvider) >= 0) {
              searchUrl = 'https://' + host + '/getlink/extra-search.php?provider=' + movieProvider;
            }
            return {
              id: id,
              name: displayName,
              url: rawUrl,
              isFilm4k: isFilm4k,
              isHh3d: isHh3d,
              isNguonc: isNguonc,
              isMovie: isMovie,
              isSports: isSports,
              isTivi: isTivi,
              isYoutubeSource: isYoutubeSource,
              movieProvider: movieProvider,
              searchUrl: searchUrl,
            };
          });
          authorizedMovieProviders = nextAuthorized;
          authorizedSourceIds = nextSourceIds;
          hasFetchedSources = true;
          sourceTickets = nextTickets;
          cachedSourcesList = mapped.slice();
          persistSourcesMeta();
          saveCachedAccessSnapshot(lastAccessSnapshot, mapped);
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
      let tok = getSessionToken(host);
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

// MARK: - Hoisted Precompiled M3U Parser Regexes
const M3U_ATTR_RE = /([a-zA-Z0-9_-]+)="([^"]*)"/g;

function findTitleComma(line) {
  let inQ = false;
  for (let i = 0; i < line.length; i++) {
    const c = line[i];
    if (c === '"') inQ = !inQ;
    else if (c === ',' && !inQ) return i;
  }
  return -1;
}

export function parseM3U(raw) {
  const lines = String(raw || '').replace(/\r\n/g, '\n').replace(/\r/g, '\n').split('\n');
  const channels = [];
  let pending = null;
  let idx = 0;

  for (let i = 0; i < lines.length; i++) {
    const line = lines[i].trim();
    if (!line) continue;
    if (line.indexOf('#EXTINF:') === 0) {
      const ci = findTitleComma(line);
      const head = ci >= 0 ? line.slice(0, ci) : line;
      const name = ci >= 0 ? line.slice(ci + 1).trim() : '';
      const attrs = {};
      M3U_ATTR_RE.lastIndex = 0;
      let m;
      while ((m = M3U_ATTR_RE.exec(head)) !== null) attrs[m[1].toLowerCase()] = m[2];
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
    const isHh3dItem = isHh3dWatchUrl(cleanUrl) || isHh3dEpUrl(cleanUrl);
    const isNguoncItem = isNguoncWatchUrl(cleanUrl) || isNguoncEpUrl(cleanUrl);
    let siteId = '';
    let siteName = '';
    if (isHh3dItem) {
      siteId = extractUrlParam(cleanUrl, 'site').toLowerCase();
      siteName = getHh3dSiteDisplayName(siteId, p.group);
    }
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
      isHh3d: isHh3dItem,
      isNguonc: isNguoncItem,
      siteId: siteId,
      siteName: siteName,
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

// MARK: - Lightweight Source Stats Pings (Film4K, HH 3D, NguonC)
const lastSourcePingAt = {};

export function sendSourceStatsPing(sourceUrl, bytes, sourceTag) {
  try {
    if (!sourceUrl || typeof sourceUrl !== 'string') return;
    if (sourceUrl.indexOf('ping=1') >= 0) return;
    const isTracked = sourceUrl.indexOf('id=movie-film4k-test') >= 0
      || sourceUrl.indexOf('id=movie-hh3d-test') >= 0
      || sourceUrl.indexOf('id=movie-nguonc-test') >= 0;
    if (!isTracked) return;
    const key = sourceTag || (sourceUrl.indexOf('hh3d') >= 0 ? 'hh3d' : sourceUrl.indexOf('nguonc') >= 0 ? 'nguonc' : 'film4k');
    const nowMs = Date.now();
    if (lastSourcePingAt[key] && (nowMs - lastSourcePingAt[key]) < 60000) return;
    lastSourcePingAt[key] = nowMs;
    let targetUrl = sourceUrl;
    try {
      const parsed = new URL(sourceUrl);
      if (isBackendHost(parsed.host)) {
        targetUrl = 'https://' + activeHost + parsed.pathname + (parsed.search || '');
      }
    } catch (e) {}
    const sep = targetUrl.indexOf('?') >= 0 ? '&' : '?';
    const pingBytes = Math.max(0, Math.min(10000000, Math.floor(Number(bytes) || 4096)));
    const pingUrl = targetUrl + sep + 'ping=1&bytes=' + pingBytes;
    httpRequest('GET', pingUrl, { timeout: 6000 }).catch(function () {});
  } catch (e) {}
}

// MARK: - HH 3D & Cinema 8 (NguonC) Resolvers (Direct + Masked Worker Gateway Fallback)
const HH3D_ANCHOR_RE = /<a\b([^>]*href="([^"]+)"[^>]*)>([\s\S]*?)<\/a>/gi;
const HH3D_SERVER_BTN_RE = /<([a-z0-9]+)\b([^>]*data-type="([^"]+)"[^>]*)>([\s\S]*?)<\/\1>/gi;
const HH3D_ACTIVE_PID_RE = /<a\b[^>]*class="[^"]*\bactive\b[^"]*"[^>]*data-post-id="(\d+)"[^>]*>/i;
const HH3D_MOVIE_INFO_ID_RE = /MovieInfo\s*=\s*\{\s*id:\s*(\d+)/;
const HH3D_ANY_PID_RE = /data-post-id="(\d+)"/i;
const HH3D_ACTIVE_EP_RE = /<a\b[^>]*class="[^"]*\bactive\b[^"]*"[^>]*data-ep="([^"]+)"[^>]*>/i;
const HH3D_ANY_EP_RE = /data-ep="([^"]+)"/i;
const HH3D_ANY_SV_RE = /data-sv="(\d+)"/i;
const HH3D_PATH_SV_RE = /-sv(\d+)\.html/i;
const HH3D_PATH_EP_SLUG_RE = /(tap-[a-z0-9._-]+?)(?:-sv\d+)?(?:\.html)?$/i;
const HH3D_PLAYER_PHP_RE = /url\s*:\s*['"]([^'"]*player\.php)['"]/;
const HH3D_IFRAME_SRC_RE = /<iframe\b[^>]+src=["']([^"']+)["']/gi;
const HH3D_OG_POSTER_RE = /<meta[^>]+property="og:image"[^>]+content="([^"]+)"/i;
const HH3D_TAG_RE = /<[^>]+>/g;
const HH3D_EP_NUM_RE = /(\d+(?:\.\d+)?)/;
const HH3D_HALIM_SERVER_SPLIT_RE = /(?=<div\b[^>]*class="[^"]*\bhalim-server\b)/i;
const HH3D_HALIM_SERVER_NAME_RE = /<span\b[^>]*class="[^"]*\bhalim-server-name\b[^"]*"[^>]*>([\s\S]*?)<\/span>/i;
const HH3D_VIETSUB_RE = /(?:vietsub|phu\s*de|\bsub\b)/i;
const HH3D_ARTICLE_RE = /<article\b[^>]*>[\s\S]*?<\/article>/gi;
const HH3D_FLW_SPLIT_RE = /(?=<div\b[^>]*class="[^"]*\bflw-item\b)/i;
const HH3D_HALIM_THUMB_RE = /<a\b[^>]*class="[^"]*halim-thumb[^"]*"[^>]*>/i;
const HH3D_FLW_LINK_RE = /<a\b[^>]*class="[^"]*(?:film-poster-ahref|dynamic-name)[^"]*"[^>]*>/i;
const HH3D_HREF_ATTR_RE = /\bhref="([^"]+)"/i;
const HH3D_TITLE_ATTR_RE = /\btitle="([^"]+)"/i;
const HH3D_H2H3_TITLE_RE = /<(?:h2|h3)\b[^>]*class="[^"]*(?:entry-title|film-name)[^"]*"[^>]*>([\s\S]*?)<\/(?:h2|h3)>/i;
const HH3D_IMG_DATASRC_RE = /<img\b[^>]*\bdata-(?:lazy-)?src="([^"]+)"/i;
const HH3D_IMG_SRC_RE = /<img\b[^>]*\bsrc="([^"]+)"/i;
const HH3D_STATUS_BADGE_RE = /<(?:span|div)\b[^>]*class="[^"]*(?:\bstatus\b|tick-rate|\bepisode\b)[^"]*"[^>]*>([\s\S]*?)<\/(?:span|div)>/i;
const EMBED_M3U8_RE = /(?:["']|\bfile\s*:\s*["']|\bsource\s*:\s*["'])(https?:\/\/[^"'\\\s<>]+\.m3u8(?:\?[^"'\\\s<>]*)?)/i;

// Movie-keyed LRU cache for NguonC (holds up to 32 movies, each with ALL 350+ episodes intact without evicting Ep 1/2/3)
const NGUONC_MOVIE_CACHE_MAX = 32;
const nguoncMovieCache = {};
const nguoncMovieLru = [];

function putNguoncMovieCache(slug, entry) {
  const key = String(slug || '').toLowerCase();
  if (!key) return;
  const idx = nguoncMovieLru.indexOf(key);
  if (idx >= 0) nguoncMovieLru.splice(idx, 1);
  nguoncMovieLru.push(key);
  nguoncMovieCache[key] = entry;
  while (nguoncMovieLru.length > NGUONC_MOVIE_CACHE_MAX) {
    const oldest = nguoncMovieLru.shift();
    if (oldest) delete nguoncMovieCache[oldest];
  }
}

function getNguoncMovieCache(slug) {
  const key = String(slug || '').toLowerCase();
  if (!key || !nguoncMovieCache[key]) return null;
  const idx = nguoncMovieLru.indexOf(key);
  if (idx >= 0) {
    nguoncMovieLru.splice(idx, 1);
    nguoncMovieLru.push(key);
  }
  return nguoncMovieCache[key];
}

export function isHh3dWatchUrl(url) {
  const s = String(url || '').toLowerCase();
  return s.indexOf('hh3d.luxubu.local/watch') >= 0 || s.indexOf('/getlink/hh3d-watch') >= 0;
}

export function isHh3dEpUrl(url) {
  return String(url || '').toLowerCase().indexOf('hh3d.luxubu.local/ep') >= 0;
}

export function isNguoncWatchUrl(url) {
  const s = String(url || '').toLowerCase();
  return s.indexOf('nguonc.luxubu.local/watch') >= 0 || s.indexOf('/getlink/nguonc-watch') >= 0;
}

export function isNguoncEpUrl(url) {
  return String(url || '').toLowerCase().indexOf('nguonc.luxubu.local/ep') >= 0;
}

export function isEmbed3dUrl(url) {
  return isHh3dWatchUrl(url) || isHh3dEpUrl(url) || isNguoncWatchUrl(url) || isNguoncEpUrl(url);
}

function extractUrlParam(rawUrl, key) {
  try {
    const u = new URL(rawUrl);
    return (u.searchParams.get(key) || '').trim();
  } catch (e) {
    return '';
  }
}

function unescapeHtml(s) {
  return String(s || '')
    .replace(/&amp;/g, '&')
    .replace(/&quot;/g, '"')
    .replace(/&#039;/g, "'")
    .replace(/&#39;/g, "'")
    .replace(/&lt;/g, '<')
    .replace(/&gt;/g, '>')
    .replace(/&nbsp;/g, ' ');
}

function cleanHtmlText(raw) {
  return unescapeHtml(String(raw || '').replace(HH3D_TAG_RE, ' ')).replace(/\s+/g, ' ').trim();
}

function getHh3dSiteById(siteId) {
  const sid = String(siteId || '').trim().toLowerCase();
  if (!sid) return null;
  for (let i = 0; i < hh3dSites.length; i++) {
    if (hh3dSites[i].id === sid) return hh3dSites[i];
  }
  const baseSid = sid.replace(/-top$/i, '');
  for (let i = 0; i < hh3dSites.length; i++) {
    if (hh3dSites[i].id === baseSid) return hh3dSites[i];
  }
  return null;
}

function getHh3dSiteDisplayName(siteId, fallbackGroup) {
  const s = getHh3dSiteById(siteId);
  if (s && s.name) return s.name;
  return sanitizeSubtitle(fallbackGroup || '') || '';
}

export function rewriteHh3dUrlForSite(siteId, rawUrl) {
  const s = String(rawUrl || '').trim();
  if (!s) return '';
  const site = getHh3dSiteById(siteId);
  if (!site || !site.origin) return s;
  try {
    const orig = new URL(s);
    const target = new URL(site.origin);
    return target.protocol + '//' + target.host + orig.pathname + (orig.search || '');
  } catch (e) {
    return s;
  }
}

function normalizeEmbedCandidate(raw) {
  let s = unescapeHtml(raw).trim();
  if (s.indexOf('//') === 0) s = 'https:' + s;
  return /^https?:\/\//i.test(s) ? s : '';
}

function buildHh3dLocalEpUrl(siteId, epUrl) {
  return 'https://hh3d.luxubu.local/ep?site=' + encodeURIComponent(siteId || '') + '&ep=' + encodeURIComponent(epUrl || '');
}

function buildHh3dFallbackUrl(host, mode, siteId, targetUrl, serverType) {
  const ticket = sourceTickets['movie-hh3d-test'] || '';
  let rawQuery = '';
  if (ticket) {
    try {
      const tu = new URL(ticket);
      const q = (tu.search || '').replace(/^\?/, '');
      if (q.indexOf('sig=') >= 0) rawQuery = q;
    } catch (e) {}
  }
  let url = 'https://' + host + '/getlink/hh3d-fallback.php?' + (rawQuery ? (rawQuery + '&') : '') + 'mode=' + encodeURIComponent(mode);
  if (siteId) url += '&site=' + encodeURIComponent(String(siteId).trim().toLowerCase());
  if (mode === 'episodes') {
    url += '&movie=' + encodeURIComponent(String(targetUrl || '').trim());
  } else {
    url += '&ep=' + encodeURIComponent(String(targetUrl || '').trim());
    if (serverType) url += '&type=' + encodeURIComponent(String(serverType).trim());
  }
  return url;
}

function buildNguoncFallbackUrl(host, mode, paramValue) {
  const ticket = sourceTickets['movie-nguonc-test'] || '';
  let rawQuery = '';
  if (ticket) {
    try {
      const tu = new URL(ticket);
      const q = (tu.search || '').replace(/^\?/, '');
      if (q.indexOf('sig=') >= 0) rawQuery = q;
    } catch (e) {}
  }
  let url = 'https://' + host + '/getlink/nguonc-fallback.php?' + (rawQuery ? (rawQuery + '&') : '') + 'mode=' + encodeURIComponent(mode);
  if (mode === 'episodes') url += '&slug=' + encodeURIComponent(String(paramValue || '').trim());
  else url += '&q=' + encodeURIComponent(String(paramValue || '').trim());
  return url;
}

async function fetchGatewayJson(urlBuilder) {
  const deviceId = getOrCreateDeviceId();
  const hosts = candidateHosts();
  let lastErr = null;
  for (let i = 0; i < hosts.length; i++) {
    const host = hosts[i];
    const target = urlBuilder(host);
    try {
      let tok = getSessionToken(host);
      let res = await httpRequest('GET', target, {
        headers: { 'X-Device': deviceId, 'X-Access-Token': tok },
        timeout: 16000,
      });
      if ((res.status === 401 || res.status === 403) && res.text.trim().indexOf('{') === 0) {
        tok = await refreshTokenOnHost(host);
        res = await httpRequest('GET', target, {
          headers: { 'X-Device': deviceId, 'X-Access-Token': tok },
          timeout: 16000,
        });
      }
      if (res.status >= 200 && res.status < 300 && res.text) {
        markSuccess(host);
        return JSON.parse(res.text);
      }
      if (host === PRIMARY_HOST) markPrimaryFailed();
    } catch (err) {
      lastErr = err;
      if (host === PRIMARY_HOST) markPrimaryFailed();
    }
  }
  throw lastErr || new Error('Fallback gateway unavailable');
}

function cleanHh3dEpLabel(innerHtml, lowerPath) {
  let label = cleanHtmlText(innerHtml);
  const ascii = normalizeAsciiLower(label);
  if (!label || label.length > 60
    || ascii.indexOf('xem phim') >= 0
    || ascii.indexOf('xem ngay') >= 0
    || ascii.indexOf('xem vietsub') >= 0
    || ascii.indexOf('xem thuyet minh') >= 0
    || ascii.indexOf('xem long tieng') >= 0
    || ascii.indexOf('binh luan') >= 0
    || ascii.indexOf('chia se') >= 0) {
    const sm = HH3D_PATH_EP_SLUG_RE.exec(lowerPath);
    if (!sm) return '';
    label = 'Tập ' + sm[1].replace(/^tap-/i, '');
  }
  if (/^\d+(?:\.\d+)?$/.test(label)) label = 'Tập ' + label;
  return label;
}

function extractHh3dEpNum(label) {
  const m = HH3D_EP_NUM_RE.exec(String(label || ''));
  if (!m) return -1;
  const n = Number(m[1]);
  return Number.isFinite(n) ? n : -1;
}

function buildHh3dEpIdentityKey(num, lowerPath, label) {
  if (num >= 0) {
    if (Math.abs(num - Math.round(num)) < 0.0001) return 'n:' + Math.round(num);
    return 'n:' + num;
  }
  const sm = HH3D_PATH_EP_SLUG_RE.exec(lowerPath || '');
  if (sm) return 's:' + sm[1].toLowerCase();
  return 'l:' + normalizeAsciiLower(label);
}

function sortEpisodesByNumberAsc(eps) {
  return normalizeAndSortEpisodes(eps, { dedupe: true });
}

export function pickPreferredServerType(servers, requestedType) {
  const req = String(requestedType || '').trim();
  if (!Array.isArray(servers) || !servers.length) return req;
  if (req) {
    const lowReq = req.toLowerCase();
    for (let i = 0; i < servers.length; i++) {
      const t = String(servers[i].type || '');
      if (t.toLowerCase() === lowReq) return t;
    }
    // Match composite svN:type fallback across episodes on Halim sites
    const colon = req.indexOf(':');
    if (colon > 0 && colon + 1 < req.length) {
      const baseType = req.slice(colon + 1).toLowerCase();
      for (let i = 0; i < servers.length; i++) {
        const t = String(servers[i].type || '');
        if (t.toLowerCase() === baseType || t.toLowerCase().slice(-(baseType.length + 1)) === (':' + baseType)) {
          return t;
        }
      }
    }
    // Match NguonC emb:<serverLabel>|<embedUrl> by server label across episodes
    if (req.indexOf('emb:') === 0) {
      const bar = req.indexOf('|');
      const prefLabel = bar > 4 ? req.slice(4, bar).toLowerCase() : '';
      if (prefLabel) {
        for (let i = 0; i < servers.length; i++) {
          const lbl = String(servers[i].label || '').toLowerCase();
          if (lbl === prefLabel) return String(servers[i].type || req);
        }
      }
    } else {
      // Match plain server label (e.g. from Episode Picker tab)
      for (let i = 0; i < servers.length; i++) {
        const lbl = String(servers[i].label || '').toLowerCase();
        if (lbl === lowReq) return String(servers[i].type || req);
      }
    }
  }
  // Default priority: Vietnamese Voiceover (Thuyết minh) / Dubbed (Lồng tiếng) first
  for (let i = 0; i < servers.length; i++) {
    const t = String(servers[i].type || '');
    const lbl = String(servers[i].label || '');
    if (isVietnameseVoiceoverOrDubbed(lbl) || isVietnameseVoiceoverOrDubbed(t)) return t;
  }
  return String(servers[0].type || req);
}

function parseHh3dEpisodesHtml(siteId, html, finalUrl) {
  let origin = '';
  try {
    const u = new URL(finalUrl);
    origin = u.protocol + '//' + u.host;
  } catch (e) {}
  const body = String(html || '');
  let poster = '';
  const pm = HH3D_OG_POSTER_RE.exec(body);
  if (pm && pm[1]) poster = absHttpUrl(unescapeHtml(pm[1]).trim(), origin);

  const rawEps = [];
  if (body.toLowerCase().indexOf('halim-server') >= 0) {
    const blocks = body.split(HH3D_HALIM_SERVER_SPLIT_RE);
    const byKey = {};
    const keyOrder = [];
    const keyIsDub = {};
    let halimSections = 0;
    for (let i = 0; i < blocks.length; i++) {
      const blk = blocks[i];
      if (blk.toLowerCase().indexOf('halim-server-name') < 0) continue;
      const nm = HH3D_HALIM_SERVER_NAME_RE.exec(blk);
      if (!nm) continue;
      halimSections++;
      const secName = cleanHtmlText(nm[1]);
      const isDub = isVietnameseVoiceoverOrDubbed(secName);
      HH3D_ANCHOR_RE.lastIndex = 0;
      let m;
      while ((m = HH3D_ANCHOR_RE.exec(blk)) !== null) {
        const href = unescapeHtml(m[2]).trim();
        const inner = m[3];
        let full = absHttpUrl(href, origin);
        const hi = full.indexOf('#');
        if (hi >= 0) full = full.slice(0, hi);
        if (!/^https?:\/\//i.test(full)) continue;
        let path = '';
        try { path = new URL(full).pathname.toLowerCase(); } catch (e) { continue; }
        const isEp = path.indexOf('/tap-') >= 0
          || (path.indexOf('/xem-phim-') >= 0 && path.slice(-5) === '.html')
          || (path.indexOf('/watch-') >= 0 && path.slice(-5) === '.html');
        if (!isEp) continue;
        const label = cleanHh3dEpLabel(inner, path);
        if (!label) continue;
        const num = extractHh3dEpNum(label);
        const epKey = buildHh3dEpIdentityKey(num, path, label);
        if (!byKey[epKey]) {
          keyOrder.push(epKey);
          byKey[epKey] = { name: label, rawUrl: full };
          keyIsDub[epKey] = isDub;
        } else if (isDub && !keyIsDub[epKey]) {
          byKey[epKey] = { name: label, rawUrl: full };
          keyIsDub[epKey] = true;
        }
      }
    }
    if (halimSections > 0 && keyOrder.length > 0) {
      for (let i = 0; i < keyOrder.length; i++) rawEps.push(byKey[keyOrder[i]]);
    }
  }

  if (!rawEps.length) {
    const seen = {};
    HH3D_ANCHOR_RE.lastIndex = 0;
    let m;
    while ((m = HH3D_ANCHOR_RE.exec(body)) !== null) {
      const href = unescapeHtml(m[2]).trim();
      const inner = m[3];
      let full = absHttpUrl(href, origin);
      const hi = full.indexOf('#');
      if (hi >= 0) full = full.slice(0, hi);
      if (!/^https?:\/\//i.test(full)) continue;
      let path = '';
      try { path = new URL(full).pathname.toLowerCase(); } catch (e) { continue; }
      const isEp = path.indexOf('/tap-') >= 0
        || (path.indexOf('/xem-phim-') >= 0 && path.slice(-5) === '.html')
        || (path.indexOf('/watch-') >= 0 && path.slice(-5) === '.html');
      if (!isEp || seen[full]) continue;
      let label = cleanHh3dEpLabel(inner, path);
      if (!label) continue;
      const svTab = HH3D_PATH_SV_RE.exec(path);
      if (svTab && svTab[1] !== '1' && label.toLowerCase().indexOf('sv') < 0 && !isVietnameseVoiceoverOrDubbed(label)) {
        label += ' (SV' + svTab[1] + ')';
      }
      seen[full] = true;
      rawEps.push({ name: label, rawUrl: full });
    }
  }

  const rawMapped = rawEps.map(function (it, i) {
    return {
      id: 'hh3d-' + i,
      name: it.name,
      server: 'Server 1',
      url: buildHh3dLocalEpUrl(siteId, it.rawUrl),
      isEmbed3d: true,
      siteId: siteId,
    };
  });
  const episodes = normalizeAndSortEpisodes(rawMapped, { dedupe: true });

  return {
    ok: episodes.length > 0,
    poster: poster,
    siteId: siteId,
    siteName: getHh3dSiteDisplayName(siteId, ''),
    isHh3d: true,
    viaFallback: false,
    episodes: episodes,
    firstUrl: episodes[0] ? episodes[0].url : '',
  };
}

export async function fetchHh3dEpisodes(watchUrl) {
  const siteId = extractUrlParam(watchUrl, 'site').toLowerCase();
  const rawMovie = extractUrlParam(watchUrl, 'movie');
  const movieUrl = rewriteHh3dUrlForSite(siteId, rawMovie);
  if (!movieUrl) throw new Error('Thiếu URL phim 3D');

  sendSourceStatsPing(sourceTickets['movie-hh3d-test'], 4096, 'hh3d');

  let directErr = null;
  try {
    const r = await httpRequest('GET', movieUrl, { timeout: 10000 });
    if (r.status >= 200 && r.status < 300 && r.text) {
      const parsed = parseHh3dEpisodesHtml(siteId, r.text, r.url || movieUrl);
      if (parsed.episodes && parsed.episodes.length > 0) return parsed;
    }
  } catch (e) {
    directErr = e;
  }

  // Masked Worker gateway fallback (/getlink/hh3d-fallback.php)
  const data = await fetchGatewayJson(function (host) {
    return buildHh3dFallbackUrl(host, 'episodes', siteId, movieUrl, '');
  });
  const rawList = Array.isArray(data && data.episodes) ? data.episodes : [];
  const wrapped = [];
  for (let i = 0; i < rawList.length; i++) {
    const ep = rawList[i];
    if (!ep || !ep.url) continue;
    wrapped.push({
      id: 'hh3d-' + i,
      name: String(ep.name || ('Tập ' + (i + 1))),
      server: 'Server 1',
      url: buildHh3dLocalEpUrl(siteId, ep.url),
      isEmbed3d: true,
      siteId: siteId,
    });
  }
  const sorted = sortEpisodesByNumberAsc(wrapped);
  if (!sorted.length) {
    throw directErr || new Error((data && data.error) || 'Không tải được danh sách tập 3D');
  }
  return {
    ok: true,
    poster: (data && data.poster) || '',
    siteId: siteId,
    siteName: getHh3dSiteDisplayName(siteId, ''),
    isHh3d: true,
    viaFallback: true,
    episodes: sorted,
    firstUrl: sorted[0].url,
  };
}

function buildHalimCompositeServers(html, chapterSt, baseServers) {
  if (!html || !Array.isArray(baseServers) || !baseServers.length) return baseServers || [];
  if (html.toLowerCase().indexOf('halim-server') < 0) return baseServers;
  for (let i = 0; i < baseServers.length; i++) {
    const t = String(baseServers[i].type || '');
    const lbl = String(baseServers[i].label || '');
    if (isVietnameseVoiceoverOrDubbed(lbl) || isVietnameseVoiceoverOrDubbed(t) || HH3D_VIETSUB_RE.test(normalizeAsciiLower(lbl))) {
      return baseServers;
    }
  }
  const epNorm = String(chapterSt || '').trim().toLowerCase();
  const epNumOnly = epNorm.replace(/^tap-/i, '');
  const blocks = html.split(HH3D_HALIM_SERVER_SPLIT_RE);
  const foundTabs = [];
  const seenSv = {};
  for (let i = 0; i < blocks.length; i++) {
    const blk = blocks[i];
    if (blk.toLowerCase().indexOf('halim-server-name') < 0) continue;
    const nm = HH3D_HALIM_SERVER_NAME_RE.exec(blk);
    if (!nm) continue;
    const secName = cleanHtmlText(nm[1]);
    if (!secName) continue;
    let matchedSv = '';
    HH3D_ANCHOR_RE.lastIndex = 0;
    let am;
    while ((am = HH3D_ANCHOR_RE.exec(blk)) !== null) {
      const attrs = am[1];
      const href = unescapeHtml(am[2]).trim().toLowerCase();
      const epM = HH3D_ANY_EP_RE.exec(attrs);
      const aEp = epM ? epM[1].toLowerCase() : '';
      const aEpNum = aEp.replace(/^tap-/i, '');
      const epMatch = !epNorm
        || (aEp && (aEp === epNorm || aEpNum === epNumOnly))
        || (epNumOnly && (href.indexOf('/tap-' + epNumOnly + '-') >= 0 || href.indexOf('/tap-' + epNumOnly + '.') >= 0));
      if (!epMatch) continue;
      const svM = HH3D_ANY_SV_RE.exec(attrs) || HH3D_PATH_SV_RE.exec(href);
      if (svM && svM[1]) { matchedSv = svM[1]; break; }
    }
    if (!matchedSv || seenSv[matchedSv]) continue;
    seenSv[matchedSv] = true;
    const isDub = isVietnameseVoiceoverOrDubbed(secName);
    const ascii = normalizeAsciiLower(secName);
    const disp = isDub ? (ascii.indexOf('long tieng') >= 0 ? 'Lồng Tiếng' : 'Thuyết Minh') : (HH3D_VIETSUB_RE.test(ascii) ? 'Vietsub' : secName);
    foundTabs.push({ sv: matchedSv, label: disp, isDub: isDub });
  }
  if (foundTabs.length < 2) return baseServers;
  foundTabs.sort(function (a, b) { return (a.isDub === b.isDub) ? 0 : (a.isDub ? -1 : 1); });
  const composite = [];
  for (let ti = 0; ti < foundTabs.length; ti++) {
    for (let bi = 0; bi < baseServers.length; bi++) {
      const bt = String(baseServers[bi].type || '');
      const bl = String(baseServers[bi].label || bt);
      if (!bt) continue;
      composite.push({ type: 'sv' + foundTabs[ti].sv + ':' + bt, label: foundTabs[ti].label + ' · ' + bl });
    }
  }
  return composite.length ? composite : baseServers;
}

async function resolveHh3dEmbedDirect(epUrl, requestedType) {
  const res = await httpRequest('GET', epUrl, { timeout: 10000 });
  if (res.status < 200 || res.status >= 300 || !res.text) throw new Error('HTTP ' + res.status);
  const finalUrl = res.url || epUrl;
  const u = new URL(finalUrl);
  const origin = u.protocol + '//' + u.host;
  const path = u.pathname;
  const html = res.text;

  let servers = [];
  const seenTypes = {};
  HH3D_SERVER_BTN_RE.lastIndex = 0;
  let sm;
  while ((sm = HH3D_SERVER_BTN_RE.exec(html)) !== null) {
    const svType = unescapeHtml(sm[3]).trim();
    const svLabel = cleanHtmlText(sm[4]);
    if (!svType || seenTypes[svType.toLowerCase()]) continue;
    seenTypes[svType.toLowerCase()] = true;
    servers.push({ type: svType, label: svLabel || svType });
  }

  const pickFirst = function (re, s) { const m = re.exec(s); return m && m[1] ? unescapeHtml(m[1]).trim() : ''; };
  const postId = pickFirst(HH3D_ACTIVE_PID_RE, html) || pickFirst(HH3D_MOVIE_INFO_ID_RE, html) || pickFirst(HH3D_ANY_PID_RE, html);
  const urlSlug = pickFirst(HH3D_PATH_EP_SLUG_RE, path);
  let chapterSt = pickFirst(HH3D_ACTIVE_EP_RE, html);
  if (!chapterSt && urlSlug) {
    const numOnly = urlSlug.replace(/^tap-/i, '');
    if (html.indexOf('data-ep="' + urlSlug + '"') >= 0) chapterSt = urlSlug;
    else if (html.indexOf('data-ep="' + numOnly + '"') >= 0) chapterSt = numOnly;
    else chapterSt = urlSlug;
  }
  if (!chapterSt) chapterSt = pickFirst(HH3D_ANY_EP_RE, html);

  const svNum = pickFirst(HH3D_PATH_SV_RE, path) || pickFirst(HH3D_ANY_SV_RE, html) || '1';
  const playerPhpRaw = pickFirst(HH3D_PLAYER_PHP_RE, html);
  const playerPhp = playerPhpRaw ? absHttpUrl(playerPhpRaw, origin) : (origin + '/player/player.php');

  servers = buildHalimCompositeServers(html, chapterSt, servers);
  let chosenType = pickPreferredServerType(servers, requestedType) || 'pro';
  let embedUrl = '';

  if (html.indexOf('dox_ajax_player') >= 0 && postId && chapterSt) {
    const tryTypes = [chosenType];
    for (let i = 0; i < servers.length; i++) {
      if (servers[i].type && tryTypes.indexOf(servers[i].type) < 0 && (isVietnameseVoiceoverOrDubbed(servers[i].label) || isVietnameseVoiceoverOrDubbed(servers[i].type))) {
        tryTypes.push(servers[i].type);
      }
    }
    for (let i = 0; i < servers.length; i++) {
      if (servers[i].type && tryTypes.indexOf(servers[i].type) < 0) tryTypes.push(servers[i].type);
    }
    const maxAttempts = Math.min(tryTypes.length, 4);
    for (let ai = 0; ai < maxAttempts; ai++) {
      const candType = tryTypes[ai];
      let reqSv = svNum;
      let ajaxType = candType;
      if (/^sv(\d+):(.+)$/i.test(candType)) {
        const cm = /^sv(\d+):(.+)$/i.exec(candType);
        reqSv = cm[1];
        ajaxType = cm[2];
      }
      try {
        const ajaxUrl = playerPhp + '?action=dox_ajax_player&post_id=' + encodeURIComponent(postId)
          + '&chapter_st=' + encodeURIComponent(chapterSt)
          + '&type=' + encodeURIComponent(ajaxType)
          + '&sv=' + encodeURIComponent(reqSv);
        const ares = await httpRequest('GET', ajaxUrl, { timeout: 10000 });
        HH3D_IFRAME_SRC_RE.lastIndex = 0;
        const im = HH3D_IFRAME_SRC_RE.exec(ares.text || '');
        if (im && im[1]) {
          const cand = normalizeEmbedCandidate(im[1]);
          if (cand) {
            embedUrl = cand;
            chosenType = candType;
            break;
          }
        }
      } catch (e) {}
    }
  }

  if (!embedUrl) {
    HH3D_IFRAME_SRC_RE.lastIndex = 0;
    let im;
    while ((im = HH3D_IFRAME_SRC_RE.exec(html)) !== null) {
      const cand = normalizeEmbedCandidate(im[1]);
      if (cand && cand.toLowerCase().indexOf('google') < 0 && cand.toLowerCase().indexOf('facebook') < 0) {
        embedUrl = cand;
        break;
      }
    }
  }

  const urlHint = extractHh3dEpisodeHintFromUrl(finalUrl);
  const chosenSrvObj = servers.find(function (s) { return s.type === chosenType; });
  const preferDub = isVietnameseVoiceoverOrDubbed((chosenSrvObj && chosenSrvObj.label) || chosenType);

  return {
    ok: !!embedUrl,
    epUrl: finalUrl,
    embedUrl: embedUrl,
    m3u8Url: '',
    pageMode: !embedUrl,
    selectedType: chosenType,
    movieSlug: urlHint.slug,
    epNum: urlHint.epNum,
    epName: chapterSt || '',
    preferDub: preferDub,
    servers: servers,
    viaFallback: false,
  };
}

export async function resolveHh3dEmbed(rawEpUrl, requestedType) {
  let siteId = '';
  let epTarget = String(rawEpUrl || '').trim();
  if (isHh3dEpUrl(epTarget)) {
    siteId = extractUrlParam(epTarget, 'site').toLowerCase();
    epTarget = extractUrlParam(epTarget, 'ep');
  }
  const epUrl = rewriteHh3dUrlForSite(siteId, epTarget);
  if (!epUrl) return { ok: false, error: 'Thiếu URL tập 3D', servers: [] };

  sendSourceStatsPing(sourceTickets['movie-hh3d-test'], 4096, 'hh3d');

  let directErr = null;
  try {
    const direct = await resolveHh3dEmbedDirect(epUrl, requestedType);
    if (direct && direct.embedUrl) return direct;
  } catch (e) {
    directErr = e;
  }

  // Fallback via masked Worker gateway (/getlink/hh3d-fallback.php)
  try {
    const data = await fetchGatewayJson(function (host) {
      return buildHh3dFallbackUrl(host, 'resolve', siteId, epUrl, requestedType || '');
    });
    if (data && typeof data === 'object') {
      const servers = Array.isArray(data.servers) ? data.servers : [];
      const urlHint = extractHh3dEpisodeHintFromUrl(data.epUrl || epUrl);
      const selType = data.selectedType || requestedType || '';
      const chosenSrvObj = servers.find(function (s) { return s.type === selType; });
      return {
        ok: !!(data.embedUrl || data.m3u8Url),
        epUrl: data.epUrl || epUrl,
        embedUrl: data.embedUrl || '',
        m3u8Url: data.m3u8Url || data.m3u8 || '',
        pageMode: !data.embedUrl && !data.m3u8Url,
        selectedType: selType,
        movieSlug: urlHint.slug,
        epNum: urlHint.epNum,
        epName: '',
        preferDub: isVietnameseVoiceoverOrDubbed((chosenSrvObj && chosenSrvObj.label) || selType),
        servers: servers,
        viaFallback: true,
      };
    }
  } catch (e) {}

  return {
    ok: false,
    epUrl: epUrl,
    embedUrl: '',
    m3u8Url: '',
    pageMode: true,
    servers: [],
    error: (directErr && directErr.message) || 'Không lấy được link phát 3D.',
  };
}

export async function fetchNguoncEpisodes(watchUrl) {
  let slug = extractUrlParam(watchUrl, 'slug').toLowerCase();
  if (!slug && watchUrl && String(watchUrl).indexOf('://') < 0) {
    slug = String(watchUrl).trim().toLowerCase();
  }
  if (!slug) throw new Error('Thiếu mã phim Rạp 8');

  sendSourceStatsPing(sourceTickets['movie-nguonc-test'], 4096, 'nguonc');

  const origin = nguoncOrigin || DEFAULT_NGUONC_ORIGIN;
  const apiUrl = origin + '/api/film/' + encodeURIComponent(slug);
  let root = null;
  let viaFallback = false;
  let directErr = null;
  try {
    const r = await httpRequest('GET', apiUrl, { timeout: 10000 });
    if (r.status >= 200 && r.status < 300 && r.text) {
      root = JSON.parse(r.text);
    }
  } catch (e) {
    directErr = e;
  }

  if (!root) {
    try {
      root = await fetchGatewayJson(function (host) {
        return buildNguoncFallbackUrl(host, 'episodes', slug);
      });
      viaFallback = true;
    } catch (e) {
      if (!directErr) directErr = e;
    }
  }

  if (!root || typeof root !== 'object') {
    throw directErr || new Error('Không tải được danh sách tập Rạp 8');
  }

  const movie = (root.movie && typeof root.movie === 'object') ? root.movie : null;
  const title = cleanMovieTitle((movie && movie.name) || root.title || slug);
  const poster = (movie && (movie.thumb_url || movie.poster_url)) || root.poster || '';
  const rawServers = (movie && Array.isArray(movie.episodes)) ? movie.episodes
    : (Array.isArray(root.servers) ? root.servers : []);

  const serversByEpKey = {};
  const episodes = [];

  for (let si = 0; si < rawServers.length; si++) {
    const sv = rawServers[si];
    if (!sv || typeof sv !== 'object') continue;
    const svName = sanitizeSubtitle(cleanHtmlText(sv.server_name || '')) || ('Server ' + (si + 1));
    const items = Array.isArray(sv.items) ? sv.items : [];
    for (let ei = 0; ei < items.length; ei++) {
      const it = items[ei];
      if (!it || typeof it !== 'object') continue;
      const epNameRaw = cleanHtmlText(it.name || ('Tập ' + (ei + 1)));
      const epSlug = String(it.slug || '').trim().toLowerCase();
      const embed = String(it.embed || '').trim();
      const m3u8 = String(it.m3u8 || it.link_m3u8 || '').trim();
      const validEmbed = /^https?:\/\//i.test(embed) ? embed : '';
      const validM3u8 = /^https?:\/\//i.test(m3u8) ? m3u8 : '';
      if (!validEmbed && !validM3u8) continue;

      const epKey = epSlug || normalizeAsciiLower(epNameRaw) || ('ep-' + (ei + 1));
      if (!serversByEpKey[epKey]) serversByEpKey[epKey] = [];
      const embToken = 'emb:' + svName + '|' + (validEmbed || validM3u8);
      const exists = serversByEpKey[epKey].some(function (x) { return x.type === embToken; });
      if (!exists) {
        serversByEpKey[epKey].push({
          type: embToken,
          label: svName,
          embed: validEmbed,
          m3u8: validM3u8,
        });
      }
      const dispName = /^\d+(?:\.\d+)?$/.test(epNameRaw) ? ('Tập ' + epNameRaw) : epNameRaw;
      const localUrl = 'https://nguonc.luxubu.local/ep?slug=' + encodeURIComponent(slug) + '&ep=' + encodeURIComponent(epKey) + '&sv=' + encodeURIComponent(svName);
      episodes.push({
        id: 'nc-' + si + '-' + epKey,
        name: dispName,
        server: svName,
        epKey: epKey,
        embed: validEmbed,
        m3u8: validM3u8,
        url: localUrl,
        isEmbed3d: true,
      });
    }
  }

  const normalizedEpisodes = normalizeAndSortEpisodes(episodes, { dedupe: true });

  // Persist entire movie map in movie-keyed LRU (handles 350+ eps without evicting Ep 1/2/3!)
  putNguoncMovieCache(slug, {
    title: title,
    poster: poster,
    serversByEpKey: serversByEpKey,
    at: Date.now(),
  });

  if (!normalizedEpisodes.length) {
    throw new Error('Phim chưa có tập phát trên Rạp 8.');
  }

  return {
    ok: true,
    title: title,
    poster: poster,
    isNguonc: true,
    viaFallback: viaFallback,
    episodes: normalizedEpisodes,
    firstUrl: normalizedEpisodes[0].url,
  };
}

export async function resolveNguoncEmbed(rawEpUrl, requestedType) {
  const slug = extractUrlParam(rawEpUrl, 'slug').toLowerCase();
  let epKey = extractUrlParam(rawEpUrl, 'ep').toLowerCase();
  const svParam = extractUrlParam(rawEpUrl, 'sv');
  if (!slug) return { ok: false, error: 'Thiếu mã phim Rạp 8', servers: [] };

  sendSourceStatsPing(sourceTickets['movie-nguonc-test'], 4096, 'nguonc');

  let cached = getNguoncMovieCache(slug);
  let svList = (cached && cached.serversByEpKey && cached.serversByEpKey[epKey]) || null;
  let viaFallback = false;

  if (!svList || !svList.length) {
    try {
      const reloaded = await fetchNguoncEpisodes('https://nguonc.luxubu.local/watch?slug=' + encodeURIComponent(slug));
      viaFallback = !!reloaded.viaFallback;
      if (!epKey && reloaded.episodes && reloaded.episodes.length) {
        epKey = reloaded.episodes[0].epKey || extractUrlParam(reloaded.episodes[0].url, 'ep').toLowerCase();
      }
      cached = getNguoncMovieCache(slug);
      svList = (cached && cached.serversByEpKey && cached.serversByEpKey[epKey]) || null;
    } catch (e) {}
  }

  if (!svList || !svList.length) {
    return {
      ok: false,
      epUrl: nguoncOrigin + '/phim/' + slug,
      embedUrl: '',
      m3u8Url: '',
      pageMode: true,
      servers: [],
      error: 'Không tìm thấy máy chủ phát cho tập này.',
    };
  }

  const effectivePref = requestedType || svParam || '';
  const chosenToken = pickPreferredServerType(svList, effectivePref);
  let chosenObj = svList.find(function (x) { return x.type === chosenToken; }) || svList[0];

  // If the selected server has no direct m3u8, check if an alternate server with matching audio provides one
  if (chosenObj && !chosenObj.m3u8) {
    const wantDub = isVietnameseVoiceoverOrDubbed(chosenObj.label || effectivePref);
    const altM3u8 = svList.find(function (x) {
      return x.m3u8 && isVietnameseVoiceoverOrDubbed(x.label) === wantDub;
    }) || svList.find(function (x) { return !!x.m3u8; });
    if (altM3u8 && !requestedType) chosenObj = altM3u8;
  }

  let embedUrl = (chosenObj && chosenObj.embed) || '';
  let m3u8Url = (chosenObj && chosenObj.m3u8) || '';
  if (!embedUrl && chosenToken.indexOf('emb:') === 0) {
    const bar = chosenToken.indexOf('|');
    if (bar > 4) embedUrl = chosenToken.slice(bar + 1).trim();
  }

  const epMeta = extractSeasonAndEpisode(epKey.replace(/-/g, ' '), 0);

  return {
    ok: !!(m3u8Url || embedUrl),
    epUrl: nguoncOrigin + '/phim/' + slug,
    embedUrl: embedUrl,
    m3u8Url: m3u8Url,
    pageMode: !embedUrl && !m3u8Url,
    selectedType: chosenObj ? chosenObj.type : chosenToken,
    movieTitle: (cached && cached.title) || slug.replace(/-/g, ' '),
    movieSlug: slug,
    epNum: epMeta.epNum,
    epName: epKey,
    preferDub: isVietnameseVoiceoverOrDubbed((chosenObj && chosenObj.label) || effectivePref),
    servers: svList.map(function (x) { return { type: x.type, label: x.label, embed: x.embed, m3u8: x.m3u8 }; }),
    viaFallback: viaFallback,
  };
}

// Fast best-effort direct .m3u8 extractor from embed URL (gives smooth native HLS.js on TV whenever CORS allows!)
export async function tryExtractDirectM3u8FromEmbed(embedUrl) {
  const s = String(embedUrl || '').trim();
  if (!s || !/^https?:\/\//i.test(s)) return '';
  if (/\.m3u8($|\?)/i.test(s)) return s;
  try {
    const r = await httpRequest('GET', s, { timeout: 3500 });
    if (r.status >= 200 && r.status < 300 && r.text) {
      if (r.text.trim().indexOf('#EXTM3U') === 0) return r.url || s;
      const m = EMBED_M3U8_RE.exec(r.text);
      if (m && m[1]) return m[1].replace(/\\\//g, '/');
    }
  } catch (e) {}
  return '';
}

// MARK: - Task 1: Direct-HLS Cross-Source Fallback Resolver for Tizen TV
// On Samsung Tizen (file:// origin), streamfree.vip (HH 3D) returns HTTP 400 without site Referer and
// embed*.streamc.xyz (Cinema 8) returns HTTP 403 without Referer + uses ES2020 JS incompatible with Tizen < 6.0.
// This resolver algorithmically matches the movie title/slug & episode number against CORS-enabled direct-HLS
// catalogs (KKPhim phimapi.com + OPhim ophim1.com) so HH 3D & Cinema 8 play natively on HLS.js & AVPlay!

const CROSS_HLS_BLOCKED_EMBED_RE = /(?:^|\.)(?:streamfree\.vip|streamc\.xyz|hydrax\.net|abyss\.to|short\.ink)$/i;
const crossHlsMovieCache = {};
const crossHlsMovieLru = [];
const CROSS_HLS_MOVIE_CACHE_MAX = 32;
const CROSS_HLS_MOVIE_TTL_MS = 30 * 60 * 1000;

export function isTizenBlockedEmbedHost(embedUrl) {
  try {
    const host = new URL(String(embedUrl || '')).hostname.toLowerCase();
    return CROSS_HLS_BLOCKED_EMBED_RE.test(host);
  } catch (e) {
    return false;
  }
}

export function extractHh3dEpisodeHintFromUrl(epUrl) {
  let slug = '';
  let epNum = -1;
  try {
    const p = new URL(String(epUrl || '')).pathname.toLowerCase();
    const parts = p.split('/').filter(Boolean);
    for (let i = 0; i < parts.length; i++) {
      const seg = parts[i].replace(/\.html$/i, '');
      const tm = /(?:^|-)tap-0*(\d+(?:\.\d+)?)(?:-|$)/i.exec(seg);
      if (tm && tm[1]) {
        const n = Number(tm[1]);
        if (Number.isFinite(n)) epNum = n;
      }
      if (!slug && seg.indexOf('xem-phim-') === 0) {
        slug = seg.replace(/^xem-phim-/, '').replace(/-tap-\d+.*$/, '').replace(/-sv\d+$/, '');
      } else if (!slug && seg.indexOf('watch-') === 0) {
        slug = seg.replace(/^watch-/, '').replace(/-tap-\d+.*$/, '').replace(/-sv\d+$/, '');
      } else if (!slug && i === 0 && seg.indexOf('tap-') !== 0) {
        slug = seg.replace(/-tap-\d+.*$/, '').replace(/-sv\d+$/, '');
      }
    }
  } catch (e) {}
  return { slug: slug, epNum: epNum };
}

export function stripEpisodeProgressForSearch(rawTitle) {
  let s = cleanMovieTitle(rawTitle || '');
  let prev = '';
  let guard = 0;
  while (s !== prev && guard < 5) {
    prev = s;
    guard++;
    // Strip HH 3D / M3U progress suffixes like "(Tập 172/180 [4K])", "(Full 38/38)", "[Tập 45]", "(4K)"
    s = s.replace(/\s*\(\s*(?:t[aậ]p\b|ep\b|full\b|ho[aà]n\s*t[aấ]t|4k\b|2k\b|hd\b|fhd\b|vietsub|thuy[eế]t\s*minh|l[oồ]ng\s*ti[eế]ng)[^)]*\)\s*$/i, '').trim();
    s = s.replace(/\s*\[\s*(?:t[aậ]p\b|ep\b|full\b|ho[aà]n\s*t[aấ]t|4k\b|2k\b|hd\b|fhd\b|vietsub|thuy[eế]t\s*minh|l[oồ]ng\s*ti[eế]ng)[^\]]*\]\s*$/i, '').trim();
    s = s.replace(/\s*[-–—|·]\s*t[aậ]p\s*\d+(?:\s*\/\s*\d+)?.*$/i, '').trim();
  }
  return s || cleanMovieTitle(rawTitle || '');
}

export function scoreCrossTitleMatch(queryTitle, candName, candOrigin) {
  const q = normalizeVi(stripEpisodeProgressForSearch(queryTitle || ''));
  if (!q) return 0;
  const cands = [
    normalizeVi(stripEpisodeProgressForSearch(candName || '')),
    normalizeVi(stripEpisodeProgressForSearch(candOrigin || '')),
  ].filter(Boolean);
  let best = 0;
  const qTokens = q.split(' ').filter(function (t) { return t.length > 0; });
  for (let i = 0; i < cands.length; i++) {
    const c = cands[i];
    if (!c) continue;
    if (c === q) return 100;
    if (c.indexOf(q) === 0 || q.indexOf(c) === 0) {
      const lenRatio = Math.min(c.length, q.length) / Math.max(c.length, q.length);
      if (lenRatio >= 0.6) best = Math.max(best, Math.round(78 + lenRatio * 18));
    }
    const cTokens = c.split(' ').filter(function (t) { return t.length > 0; });
    if (qTokens.length && cTokens.length) {
      let inter = 0;
      for (let qi = 0; qi < qTokens.length; qi++) {
        if (cTokens.indexOf(qTokens[qi]) >= 0) inter++;
      }
      const coverageQ = inter / qTokens.length;
      const jaccard = inter / (qTokens.length + cTokens.length - inter);
      if (coverageQ >= 0.8 && jaccard >= 0.55) {
        best = Math.max(best, Math.round(64 + jaccard * 32));
      }
    }
  }
  return best;
}

function putCrossHlsMovieCache(key, value) {
  if (!key) return;
  crossHlsMovieCache[key] = { value: value, expiresAt: Date.now() + CROSS_HLS_MOVIE_TTL_MS };
  const idx = crossHlsMovieLru.indexOf(key);
  if (idx >= 0) crossHlsMovieLru.splice(idx, 1);
  crossHlsMovieLru.push(key);
  while (crossHlsMovieLru.length > CROSS_HLS_MOVIE_CACHE_MAX) {
    const oldest = crossHlsMovieLru.shift();
    if (oldest) delete crossHlsMovieCache[oldest];
  }
}

function getCrossHlsMovieCache(key) {
  const entry = crossHlsMovieCache[key];
  if (!entry) return null;
  if (Date.now() > entry.expiresAt) {
    delete crossHlsMovieCache[key];
    return null;
  }
  return entry.value;
}

function extractPhimApiEpisodes(detailObj, providerLabel) {
  const out = [];
  const groups = Array.isArray(detailObj && detailObj.episodes) ? detailObj.episodes : [];
  for (let i = 0; i < groups.length; i++) {
    const g = groups[i] || {};
    const srvName = sanitizeSubtitle(String(g.server_name || ('Server ' + (i + 1))));
    const items = Array.isArray(g.server_data) ? g.server_data : [];
    for (let j = 0; j < items.length; j++) {
      const it = items[j] || {};
      const m3u8 = String(it.link_m3u8 || '').trim();
      if (!/^https?:\/\//i.test(m3u8)) continue;
      const name = String(it.name || it.slug || ('Tập ' + (j + 1)));
      const meta = extractSeasonAndEpisode(name, j);
      out.push({
        name: name,
        slug: String(it.slug || '').toLowerCase(),
        server: srvName,
        isDub: isVietnameseVoiceoverOrDubbed(srvName),
        url: m3u8,
        epNum: meta.epNum,
        isFull: meta.isFull,
        providerLabel: providerLabel,
      });
    }
  }
  return out;
}

export function pickMatchedDirectHlsEpisode(catalogEps, opts) {
  if (!Array.isArray(catalogEps) || !catalogEps.length) return null;
  const wantNum = (opts && typeof opts.epNum === 'number' && opts.epNum >= 0) ? opts.epNum : -1;
  const wantNameNorm = normalizeAsciiLower((opts && opts.epName) || '');
  const preferDub = !!(opts && opts.preferDub);

  let matches = [];
  if (wantNum >= 0) {
    matches = catalogEps.filter(function (e) {
      return e.epNum >= 0 && Math.abs(e.epNum - wantNum) < 0.001;
    });
  }
  if (!matches.length && wantNameNorm) {
    matches = catalogEps.filter(function (e) {
      const en = normalizeAsciiLower(e.name);
      return en === wantNameNorm || e.slug === wantNameNorm || (wantNameNorm.indexOf('full') >= 0 && e.isFull);
    });
  }
  if (!matches.length && wantNum < 0 && catalogEps.length <= 4) {
    // Single movie ("Full")
    matches = catalogEps.filter(function (e) { return e.isFull; });
    if (!matches.length) matches = [catalogEps[0]];
  }
  if (!matches.length) return null;

  matches.sort(function (a, b) {
    const aPref = (a.isDub === preferDub) ? 0 : 1;
    const bPref = (b.isDub === preferDub) ? 0 : 1;
    if (aPref !== bPref) return aPref - bPref;
    return a.isDub === b.isDub ? 0 : (a.isDub ? -1 : 1);
  });

  const best = matches[0];
  return {
    url: best.url,
    serverLabel: best.server,
    providerLabel: best.providerLabel,
    matchedEpName: best.name,
    alternates: matches.slice(1).map(function (x) { return { url: x.url, serverLabel: x.server, providerLabel: x.providerLabel }; }),
  };
}

export async function resolveDirectHlsFallbackForEmbed(opts) {
  opts = opts || {};
  const reqFn = typeof opts.httpFn === 'function' ? opts.httpFn : httpRequest;
  const cleanTitle = stripEpisodeProgressForSearch(opts.title || '');
  const rawSlug = String(opts.slug || '').trim().toLowerCase().replace(/[^a-z0-9-]/g, '');
  const epMeta = extractSeasonAndEpisode(opts.epName || '', 0);
  const wantNum = (typeof opts.epNum === 'number' && opts.epNum >= 0) ? opts.epNum : epMeta.epNum;
  const preferDub = !!opts.preferDub;

  const movieCacheKey = normalizeVi(cleanTitle) || rawSlug;
  if (!movieCacheKey) return null;

  const epCacheKey = 'emb_hls:' + movieCacheKey + '|ep:' + wantNum + '|dub:' + (preferDub ? '1' : '0');
  const cachedEp = getCachedResolvedStream(epCacheKey);
  if (cachedEp && cachedEp.url) return cachedEp;

  let catalogEps = getCrossHlsMovieCache(movieCacheKey);

  if (!catalogEps) {
    const fetchJson = async function (url, timeoutMs) {
      try {
        const r = await reqFn('GET', url, { timeout: timeoutMs || 5500 });
        if (r && r.status >= 200 && r.status < 300 && r.text) return JSON.parse(r.text);
      } catch (e) {}
      return null;
    };

    const collected = [];
    // Phase 1: Fast direct slug lookup (exact hit for Cinema 8 / NguonC slugs!)
    if (rawSlug) {
      const directPair = await Promise.all([
        fetchJson('https://phimapi.com/phim/' + encodeURIComponent(rawSlug), 4500),
        fetchJson('https://ophim1.com/phim/' + encodeURIComponent(rawSlug), 4500),
      ]);
      if (directPair[0] && directPair[0].status !== false) {
        const eps = extractPhimApiEpisodes(directPair[0], 'KKPhim HLS');
        for (let i = 0; i < eps.length; i++) collected.push(eps[i]);
      }
      if (directPair[1] && directPair[1].status !== false) {
        const eps = extractPhimApiEpisodes(directPair[1], 'OPhim HLS');
        for (let i = 0; i < eps.length; i++) collected.push(eps[i]);
      }
    }

    // Phase 2: Algorithmic title search across KKPhim + OPhim (works for HH 3D & differently-slugged Cinema 8 titles!)
    if (!collected.length && cleanTitle) {
      const encQ = encodeURIComponent(cleanTitle);
      const searchPair = await Promise.all([
        fetchJson('https://phimapi.com/v1/api/tim-kiem?keyword=' + encQ + '&limit=8', 5000),
        fetchJson('https://ophim1.com/v1/api/tim-kiem?keyword=' + encQ, 5000),
      ]);

      const pickBestCandidate = function (items, apiBase, label) {
        if (!Array.isArray(items) || !items.length) return null;
        let bestItem = null;
        let bestScore = 0;
        for (let i = 0; i < items.length; i++) {
          const it = items[i];
          if (!it || !it.slug) continue;
          const sc = scoreCrossTitleMatch(cleanTitle, it.name || it.title || '', it.origin_name || '');
          if (sc > bestScore) {
            bestScore = sc;
            bestItem = it;
          }
        }
        return (bestItem && bestScore >= 65) ? { slug: String(bestItem.slug).trim(), apiBase: apiBase, label: label, score: bestScore } : null;
      };

      const kkItems = (searchPair[0] && searchPair[0].data && searchPair[0].data.items) || [];
      const opItems = (searchPair[1] && searchPair[1].data && searchPair[1].data.items) || [];
      const candidates = [
        pickBestCandidate(kkItems, 'https://phimapi.com/phim/', 'KKPhim HLS'),
        pickBestCandidate(opItems, 'https://ophim1.com/phim/', 'OPhim HLS'),
      ].filter(Boolean);

      if (candidates.length) {
        const details = await Promise.all(candidates.map(function (c) {
          return fetchJson(c.apiBase + encodeURIComponent(c.slug), 5500).then(function (d) {
            return d ? extractPhimApiEpisodes(d, c.label) : [];
          });
        }));
        for (let i = 0; i < details.length; i++) {
          for (let j = 0; j < details[i].length; j++) collected.push(details[i][j]);
        }
      }
    }

    catalogEps = collected;
    if (catalogEps.length) {
      putCrossHlsMovieCache(movieCacheKey, catalogEps);
    }
  }

  const picked = pickMatchedDirectHlsEpisode(catalogEps, {
    epNum: wantNum,
    epName: opts.epName || '',
    preferDub: preferDub,
  });
  if (picked && picked.url) {
    setCachedResolvedStream(epCacheKey, picked, RESOLVED_STREAM_TTL_MS);
    return picked;
  }
  return null;
}

function parseHh3dSearchHtml(siteId, siteName, origin, html) {
  const out = [];
  if (!html) return out;
  const bodyIdx = html.toLowerCase().indexOf('<body');
  const body = bodyIdx >= 0 ? html.slice(bodyIdx) : html;
  const seen = {};

  const pushBlock = function (rawHref, anchorTag, block) {
    let fullUrl = absHttpUrl(unescapeHtml(rawHref).trim(), origin);
    const hi = fullUrl.indexOf('#');
    if (hi >= 0) fullUrl = fullUrl.slice(0, hi);
    fullUrl = fullUrl.replace(/\/+$/, '');
    if (!/^https?:\/\//i.test(fullUrl)) return;
    let lowPath = '';
    try { lowPath = new URL(fullUrl).pathname.toLowerCase(); } catch (e) { return; }
    if (!lowPath || lowPath === '/' || lowPath.indexOf('/the-loai/') >= 0 || lowPath.indexOf('/tag/') >= 0
      || lowPath.indexOf('/category/') >= 0 || lowPath.indexOf('/page/') >= 0
      || lowPath.indexOf('/author/') >= 0 || lowPath.indexOf('/tap-') >= 0) return;
    if (seen[fullUrl]) return;
    seen[fullUrl] = true;

    let title = '';
    const tm = HH3D_TITLE_ATTR_RE.exec(anchorTag);
    if (tm && tm[1]) title = cleanHtmlText(tm[1]);
    if (!title) {
      const hm = HH3D_H2H3_TITLE_RE.exec(block);
      if (hm && hm[1]) title = cleanHtmlText(hm[1]);
    }
    if (!title) return;

    let poster = '';
    const dm = HH3D_IMG_DATASRC_RE.exec(block);
    if (dm && dm[1]) poster = absHttpUrl(unescapeHtml(dm[1]).trim(), origin);
    if (!poster || poster.indexOf('data:') === 0) {
      const im = HH3D_IMG_SRC_RE.exec(block);
      if (im && im[1]) {
        const cand = absHttpUrl(unescapeHtml(im[1]).trim(), origin);
        if (cand && cand.indexOf('data:') !== 0) poster = cand;
      }
    }
    const bm = HH3D_STATUS_BADGE_RE.exec(block);
    const badge = bm && bm[1] ? cleanHtmlText(bm[1]) : '';
    const watchUrl = 'https://hh3d.luxubu.local/watch?site=' + encodeURIComponent(siteId) + '&movie=' + encodeURIComponent(fullUrl);
    out.push({
      id: 'hh3d-s-' + siteId + '-' + out.length,
      name: title,
      logo: poster,
      group: siteName,
      searchBadge: badge ? (siteName + ' · ' + badge) : siteName,
      url: watchUrl,
      episodesUrl: '',
      isHh3d: true,
      siteId: siteId,
      siteName: siteName,
      isInfoCard: false,
    });
  };

  HH3D_ARTICLE_RE.lastIndex = 0;
  let art;
  while ((art = HH3D_ARTICLE_RE.exec(body)) !== null) {
    const block = art[0];
    const lm = HH3D_HALIM_THUMB_RE.exec(block);
    if (!lm) continue;
    const hm = HH3D_HREF_ATTR_RE.exec(lm[0]);
    if (!hm) continue;
    pushBlock(hm[1], lm[0], block);
  }

  if (!out.length && body.toLowerCase().indexOf('flw-item') >= 0) {
    const parts = body.split(HH3D_FLW_SPLIT_RE);
    for (let i = 0; i < parts.length; i++) {
      if (parts[i].toLowerCase().indexOf('flw-item') < 0) continue;
      const block = parts[i].slice(0, 2600);
      const lm = HH3D_FLW_LINK_RE.exec(block);
      if (!lm) continue;
      const hm = HH3D_HREF_ATTR_RE.exec(lm[0]);
      if (!hm) continue;
      pushBlock(hm[1], lm[0], block);
    }
  }
  return out;
}

export async function searchHh3dMovies(query, siteFilter, localChannels) {
  const q = String(query || '').trim();
  if (!q) return { items: [], failedSites: [] };
  const filter = String(siteFilter || 'all').trim().toLowerCase();
  const targets = hh3dSites.filter(function (s) {
    return filter === 'all' || s.id === filter;
  });

  const settled = await Promise.all(targets.map(function (site) {
    const url = site.origin + '/?s=' + encodeURIComponent(q);
    return httpRequest('GET', url, { timeout: 8000 })
      .then(function (r) {
        if (r.status >= 200 && r.status < 300 && r.text) {
          return { site: site, ok: true, rows: parseHh3dSearchHtml(site.id, site.name, site.origin, r.text) };
        }
        return { site: site, ok: false, rows: [] };
      })
      .catch(function () {
        return { site: site, ok: false, rows: [] };
      });
  }));

  const items = [];
  const seen = {};
  const failedSites = [];
  for (let i = 0; i < settled.length; i++) {
    if (!settled[i].ok) {
      failedSites.push(settled[i].site.name);
      continue;
    }
    for (let j = 0; j < settled[i].rows.length; j++) {
      const it = settled[i].rows[j];
      const key = it.siteId + '|' + it.url;
      if (!seen[key]) {
        seen[key] = true;
        items.push(it);
      }
    }
  }

  // Merge/fallback with local HH 3D M3U catalog matches (important on Smart TVs when a 3D site blocks CORS)
  if (Array.isArray(localChannels) && localChannels.length) {
    const nq = normalizeVi(q);
    for (let i = 0; i < localChannels.length; i++) {
      const ch = localChannels[i];
      if (!ch || ch.isInfoCard) continue;
      const chSiteId = (ch.siteId || extractUrlParam(ch.url, 'site') || '').toLowerCase();
      if (filter !== 'all' && chSiteId && chSiteId !== filter && chSiteId.replace(/-top$/, '') !== filter) continue;
      if (normalizeVi(ch.name).indexOf(nq) < 0) continue;
      const key = chSiteId + '|' + ch.url;
      if (seen[key]) continue;
      seen[key] = true;
      items.push(Object.assign({}, ch, {
        searchBadge: ch.siteName || ch.group || 'HH 3D',
        isHh3d: true,
      }));
    }
  }

  return { items: items, failedSites: items.length ? [] : failedSites };
}

// MARK: - Film4k (Rạp Phim 7) Direct Resolver, Local SWR Cache & Bounded Queue
const F4K_GROUPS = [
  ['film4k-hot', 'PHIM HOT', '/api/home?browse=1&sort=views'],
  ['film4k-single', 'PHIM LẺ', '/api/home?type=movie'],
  ['film4k-series', 'PHIM BỘ', '/api/home?type=tv'],
  ['film4k-4k', 'PHIM 4K', '/api/home?browse=1&res=4K'],
  ['film4k-single-tm', 'PHIM LẺ THUYẾT MINH', '/api/home?type=movie&track=tm'],
  ['film4k-series-tm', 'PHIM BỘ THUYẾT MINH', '/api/home?type=tv&track=tm'],
];
const FILM4K_SWR_FRESH_MS = 15 * 60 * 1000;
const FILM4K_SWR_MAX_AGE_MS = 24 * 60 * 60 * 1000;
const FILM4K_CACHE_STORAGE_KEY = 'https://luxubu-swr.local/film4k-playlist.m3u';
let f4kWatchCache = {};
let f4kMemorySwr = null; // { text, rev, at }

async function readFilm4kSwrCache() {
  if (f4kMemorySwr && f4kMemorySwr.text) return f4kMemorySwr;
  try {
    if (typeof caches !== 'undefined' && caches && typeof caches.open === 'function') {
      const c = await caches.open('luxubu-swr-v1');
      const resp = await c.match(FILM4K_CACHE_STORAGE_KEY);
      if (resp) {
        const text = await resp.text();
        const at = Number(resp.headers.get('X-Lxb-At') || 0);
        const rev = resp.headers.get('X-Lxb-Rev') || '';
        if (text && text.indexOf('#EXTM3U') === 0) {
          f4kMemorySwr = { text: text, rev: rev, at: at };
          return f4kMemorySwr;
        }
      }
    }
  } catch (e) {}
  try {
    const raw = safeGet(STORAGE.FILM4K_SWR, '');
    if (raw) {
      const parsed = JSON.parse(raw);
      if (parsed && typeof parsed.text === 'string' && parsed.text.indexOf('#EXTM3U') === 0) {
        f4kMemorySwr = { text: parsed.text, rev: String(parsed.rev || ''), at: Number(parsed.at || 0) };
        return f4kMemorySwr;
      }
    }
  } catch (e) {}
  return null;
}

async function writeFilm4kSwrCache(text, rev) {
  if (!text || text.indexOf('#EXTM3U') !== 0) return;
  const entry = { text: text, rev: String(rev || ''), at: Date.now() };
  f4kMemorySwr = entry;
  try {
    if (typeof caches !== 'undefined' && caches && typeof caches.open === 'function') {
      const c = await caches.open('luxubu-swr-v1');
      await c.put(FILM4K_CACHE_STORAGE_KEY, new Response(text, {
        headers: {
          'Content-Type': 'text/plain; charset=utf-8',
          'X-Lxb-At': String(entry.at),
          'X-Lxb-Rev': entry.rev,
        },
      }));
      return;
    }
  } catch (e) {}
  // Safe localStorage fallback with size guard so we never blow 5MB quota
  if (text.length <= 1800000) {
    safeSet(STORAGE.FILM4K_SWR, JSON.stringify(entry));
  }
}

// Bounded non-dropping concurrency worker pool (replaces 78-XHR burst on Smart TVs!)
export async function runBoundedQueue(tasks, maxConcurrency) {
  const limit = Math.max(1, Math.min(Number(maxConcurrency) || 5, tasks.length || 1));
  const results = new Array(tasks.length);
  let cursor = 0;
  const workers = [];
  for (let w = 0; w < limit; w++) {
    workers.push((async function () {
      while (cursor < tasks.length) {
        const idx = cursor++;
        try {
          results[idx] = await tasks[idx]();
        } catch (e) {
          results[idx] = null;
        }
      }
    })());
  }
  await Promise.all(workers);
  return results;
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
  const groupSpecs = F4K_GROUPS.map(function (g) {
    const label = (film4kGroupNames[g[0]] && String(film4kGroupNames[g[0]]).trim()) || g[1];
    const rawLim = Number(film4kDisplayLimits[g[0]]);
    const cap = Number.isFinite(rawLim) && rawLim >= 1 ? Math.min(300, Math.floor(rawLim)) : 100;
    const pagesCount = Math.max(1, Math.min(13, Math.ceil(cap / 24)));
    return { key: g[0], label: label, path: g[2], cap: cap, pagesCount: pagesCount, pages: new Array(pagesCount) };
  });

  // Flatten all page fetches into a bounded concurrency queue (concurrency 5, never drops a page!)
  const jobs = [];
  for (let gi = 0; gi < groupSpecs.length; gi++) {
    const spec = groupSpecs[gi];
    const sep = spec.path.indexOf('?') >= 0 ? '&page=' : '?page=';
    for (let pn = 1; pn <= spec.pagesCount; pn++) {
      (function (gRef, pageIdx, reqUrl) {
        jobs.push(function () {
          return httpRequest('GET', reqUrl, { timeout: 14000 }).then(function (r) {
            gRef.pages[pageIdx] = r.status === 200 ? JSON.parse(r.text) : null;
          }).catch(function () {
            gRef.pages[pageIdx] = null;
          });
        });
      })(spec, pn - 1, ori + spec.path + sep + pn);
    }
  }
  await runBoundedQueue(jobs, 5);

  const groupChunks = groupSpecs.map(function (spec) {
    const seen = {};
    let count = 0;
    let out = '';
    for (let pi = 0; pi < spec.pages.length && count < spec.cap; pi++) {
      const list = spec.pages[pi] && Array.isArray(spec.pages[pi].list) ? spec.pages[pi].list : [];
      for (let i = 0; i < list.length && count < spec.cap; i++) {
        const it = list[i];
        const slug = String((it && it.slug) || '').trim();
        if (!slug || seen[slug]) continue;
        seen[slug] = true;
        count++;
        const title = f4kTitle(it, slug);
        const poster = f4kPoster(it, ori);
        const isSeries = String(it.mediaType || '').toLowerCase() === 'tv' || Number(it.epCount || 0) > 1 || Number(it.epTotal || 0) > 1;
        out += '#EXTINF:-1 tvg-id="film4k-' + slug + '" tvg-logo="' + poster + '" group-title="' + spec.label + '"';
        if (isSeries) out += ' episodes-url="https://' + host + '/getlink/extra-episodes.php?provider=film4k&slug=' + slug + '"';
        out += ',' + title + '\n';
        out += 'https://' + host + '/getlink/extra-play.m3u8?provider=film4k&slug=' + slug + '&ep=first\n';
      }
    }
    return out;
  });

  let m3u = '#EXTM3U\n';
  m3u += '#EXTINF:-1 tvg-id="info-telegram" tvg-logo="https://' + host + '/info/card.png?kind=telegram" group-title="🌈 LUXUBU TV",Telegram @chiaseungdung\nhttps://' + host + '/info/logo.jpg\n';
  m3u += '#EXTINF:-1 tvg-id="info-randomqr" tvg-logo="https://' + host + '/info/card.png?kind=randomqr" group-title="🌈 LUXUBU TV",QUÉT QR ỦNG HỘ\nhttps://' + host + '/info/logo.jpg\n';
  m3u += groupChunks.join('');
  sendSourceStatsPing(sourceUrl, m3u.length, 'film4k');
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
  const title = cleanMovieTitle(f4kTitle(movie, slug));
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
          name: (s > 1 ? 'Phần ' + s + ' · ' : '') + 'Tập ' + n,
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
  const sortedF4kEps = normalizeAndSortEpisodes(episodes, { dedupe: true });
  const entry = { title: title, poster: poster, episodes: sortedF4kEps, links: links, firstUrl: firstUrl, at: Date.now() };
  f4kWatchCache[key] = entry;
  return entry;
}

export async function fetchPlaylistForSource(source, opts) {
  opts = opts || {};
  const isR2Snapshot = typeof source.url === 'string' && source.url.toLowerCase().indexOf('/getlink/film4k-playlist.php') >= 0;
  if (isR2Snapshot) {
    const cached = !opts.forceFresh ? await readFilm4kSwrCache() : null;
    const nowMs = Date.now();
    const revMatches = !sourcesCatalogRev || (cached && cached.rev === sourcesCatalogRev);
    if (cached && cached.text && (nowMs - cached.at) < FILM4K_SWR_MAX_AGE_MS && revMatches) {
      sendSourceStatsPing(source.url, cached.text.length, 'film4k');
      if ((nowMs - cached.at) >= FILM4K_SWR_FRESH_MS) {
        // Stale-while-revalidate in background without blocking TV UI
        fetchBackendText(source.url, true).then(function (freshText) {
          writeFilm4kSwrCache(freshText, sourcesCatalogRev);
        }).catch(function () {});
      }
      return parseM3U(cached.text);
    }
    const text = await fetchBackendText(source.url, true);
    writeFilm4kSwrCache(text, sourcesCatalogRev).catch(function () {});
    sendSourceStatsPing(source.url, text.length, 'film4k');
    return parseM3U(text);
  }
  if (source.isFilm4k) {
    try { return await fetchFilm4kPlaylist(source.url); } catch (e) {}
  }
  const text = await fetchBackendText(source.url, true);
  if (source.isHh3d) sendSourceStatsPing(source.url, 4096, 'hh3d');
  else if (source.isNguonc) sendSourceStatsPing(source.url, 4096, 'nguonc');
  return parseM3U(text);
}

export async function fetchEpisodes(episodesUrl) {
  if (isHh3dWatchUrl(episodesUrl)) {
    return await fetchHh3dEpisodes(episodesUrl);
  }
  if (isNguoncWatchUrl(episodesUrl)) {
    return await fetchNguoncEpisodes(episodesUrl);
  }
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
          if (url) episodes.push({ id: 'ep-' + i + '-' + j, name: it.name || ('Tập ' + (j + 1)), server: ep.server_name || 'Server', url: url });
        }
      }
    }
  }
  const normalizedEpisodes = normalizeAndSortEpisodes(episodes, { dedupe: true });
  return {
    title: cleanMovieTitle(obj.title || obj.name || 'Danh sách tập'),
    poster: obj.poster || '',
    episodes: normalizedEpisodes,
    firstUrl: obj.first || (normalizedEpisodes[0] ? normalizedEpisodes[0].url : ''),
  };
}

// MARK: - Android v1.0.15 Parity Search across ALL 8 Cinemas + YouTube + HH 3D
export const CINEMA_PROVIDERS = [
  { key: 'kk', label: 'Rạp 1 (KKPhim)' },
  { key: 'mam', label: 'Rạp 2 (Mầm Phim)' },
  { key: 'vs', label: 'Rạp 3 (VSMOV)' },
  { key: 'hihi', label: 'Rạp 4 (HiHiPhim)' },
  { key: 'np', label: 'Rạp 5' },
  { key: 'cobe', label: 'Rạp 6 (Cô Bé Phim)' },
  { key: 'film4k', label: 'Rạp 7 (Film4k)' },
  { key: 'nguonc', label: 'Rạp 8' },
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
    nguonc: 'Rạp 8',
    hh3d: 'Hoạt Hình 3D',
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

function makeSearchChannel(provider, slug, title, poster, lang, year, idx, extra) {
  const badge = cinemaShortLabel(provider);
  const metaParts = [badge];
  if (year) metaParts.push(String(year));
  if (lang) metaParts.push(sanitizeSubtitle(String(lang)));
  const cleanMeta = metaParts.filter(Boolean).join(' · ');
  return Object.assign({
    id: 'srch-' + provider + '-' + idx + '-' + slug,
    name: cleanMovieTitle(String(title || slug).trim()),
    logo: poster || '',
    group: cleanMeta,
    searchProvider: provider,
    searchSlug: String(slug || ''),
    searchBadge: cleanMeta,
    episodesUrl: '',
    url: '',
    referer: '',
    origin: '',
    userAgent: '',
    isInfoCard: false,
    isNguonc: provider === 'nguonc',
  }, extra || {});
}

async function searchSingleCinema(provider, q, page) {
  const p = Math.max(1, Number(page) || 1);
  const encQ = encodeURIComponent(q);
  const rows = [];
  let more = false;

  if (provider === 'nguonc') {
    if (p > 1) return { rows: [], more: false };
    const origin = nguoncOrigin || DEFAULT_NGUONC_ORIGIN;
    let d = null;
    try {
      const r = await httpRequest('GET', origin + '/api/films/search?keyword=' + encQ, { timeout: 10000 });
      if (r.status === 200 && r.text) d = JSON.parse(r.text);
    } catch (e) {}
    if (!d) {
      d = await fetchGatewayJson(function (host) {
        return buildNguoncFallbackUrl(host, 'search', q);
      });
    }
    const list = Array.isArray(d && d.items) ? d.items : [];
    const seen = {};
    for (let i = 0; i < list.length; i++) {
      const it = list[i] || {};
      const slug = String(it.slug || '').trim().toLowerCase();
      if (!slug || seen[slug]) continue;
      seen[slug] = true;
      const poster = String(it.thumb_url || it.poster_url || it.poster || '').trim();
      const langParts = [];
      if (it.current_episode) langParts.push(String(it.current_episode));
      if (it.language) langParts.push(String(it.language));
      const watchUrl = 'https://nguonc.luxubu.local/watch?menu=search&slug=' + encodeURIComponent(slug);
      rows.push(makeSearchChannel('nguonc', slug, it.name || it.title || slug, poster, langParts.join(' · '), '', i, { url: watchUrl }));
    }
    return { rows: rows, more: false };
  }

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
    return { rows: rows, more: more };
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
    return { rows: rows, more: more };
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
    return { rows: rows, more: more };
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
        return { rows: rows, more: Boolean(d && d.more) };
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
  return { rows: rows, more: Boolean(d && d.more) };
}

export async function searchAllCinemas(query, scope, page, fallbackLocalChannels) {
  const q = String(query || '').trim();
  if (!q) return { items: [], more: false, errors: [] };
  const p = Math.max(1, Number(page) || 1);
  const allTargets = ['film4k', 'kk', 'mam', 'vs', 'hihi', 'np', 'cobe', 'nguonc'];
  if (!hasFetchedSources) return { items: [], more: false, errors: [] };
  let rawTargets;
  if (Array.isArray(scope)) rawTargets = scope.slice();
  else if (!scope || scope === 'all') rawTargets = allTargets;
  else if (scope === 'rap1_6') rawTargets = ['kk', 'mam', 'vs', 'hihi', 'np', 'cobe'];
  else rawTargets = [scope];

  const targets = rawTargets.filter(function (prov) { return !!authorizedMovieProviders[prov]; });
  if (!targets.length) return { items: [], more: false, errors: [] };

  const settled = await Promise.all(targets.map(function (prov) {
    return searchSingleCinema(prov, q, p)
      .then(function (res) { return { prov: prov, ok: true, rows: res.rows || [], more: !!res.more }; })
      .catch(function (err) {
        if (prov === 'mam' && Array.isArray(fallbackLocalChannels) && fallbackLocalChannels.length && p === 1) {
          const nq = normalizeVi(q);
          const localHits = fallbackLocalChannels.filter(function (c) {
            return c && !c.isInfoCard && normalizeVi(c.name).indexOf(nq) >= 0;
          }).slice(0, 24).map(function (c) {
            return Object.assign({}, c, { searchBadge: 'Rạp 2' });
          });
          if (localHits.length) return { prov: prov, ok: true, rows: localHits, more: false };
        }
        return { prov: prov, ok: false, rows: [], more: false, err: (err && err.message) || 'error' };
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
  return { items: items, more: more, errors: errors };
}

export async function prepareSearchedMovie(ch) {
  const prov = String((ch && ch.searchProvider) || '');
  const slug = String((ch && ch.searchSlug) || '');
  if (!prov || !slug) throw new Error('Thiếu thông tin phim');
  if (!hasFetchedSources || !authorizedMovieProviders[prov]) {
    throw new Error('Nguồn phim này đang ẩn hoặc yêu cầu mã kích hoạt cao hơn.');
  }

  if (prov === 'nguonc') {
    return await fetchNguoncEpisodes('https://nguonc.luxubu.local/watch?slug=' + encodeURIComponent(slug));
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
        eps.push({ id: 'kk-' + i + '-' + j, name: epName, server: srv, url: u });
      }
    }
    const sortedEps = normalizeAndSortEpisodes(eps, { dedupe: true });
    if (!sortedEps.length) throw new Error('Phim chưa có link phát trên Rạp 1.');
    return {
      title: cleanMovieTitle((d && d.movie && d.movie.name) || ch.name),
      poster: (d && d.movie && (d.movie.poster_url || d.movie.thumb_url)) || ch.logo,
      episodes: sortedEps,
      firstUrl: sortedEps[0].url,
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
            name: isSingle ? 'Full' : ((curS > 1 ? 'Phần ' + curS + ' · ' : '') + 'Tập ' + curN),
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
    const sortedMam = normalizeAndSortEpisodes(eps, { dedupe: true });
    if (!sortedMam.length) throw new Error('Phim chưa có link M3U8 trên Rạp 2.');
    return { title: cleanMovieTitle(ch.name), poster: ch.logo, episodes: sortedMam, firstUrl: sortedMam[0].url };
  }

  if (prov === 'vs') {
    const text = await fetchBackendText('https://' + activeHost + '/getlink/vsmov-movie.php?slug=' + encodeURIComponent(slug) + '&version=0', false);
    const obj = JSON.parse(text);
    const eps = [];
    const arr = Array.isArray(obj && obj.episodes) ? obj.episodes : [];
    for (let i = 0; i < arr.length; i++) {
      if (arr[i] && arr[i].url) {
        eps.push({ id: 'vs-' + i, name: arr[i].name || ('Tập ' + (i + 1)), server: arr[i].server || 'Server 1', url: arr[i].url });
      }
    }
    if (!eps.length && obj && obj.first) {
      eps.push({ id: 'vs-0', name: 'Full', server: 'Server 1', url: obj.first });
    }
    const sortedVs = normalizeAndSortEpisodes(eps, { dedupe: true });
    if (!sortedVs.length) throw new Error('Phim chưa có link phát trên Rạp 3.');
    return { title: cleanMovieTitle(obj.title || ch.name), poster: obj.poster || ch.logo, episodes: sortedVs, firstUrl: obj.first || sortedVs[0].url };
  }

  // hihi, np, cobe via /getlink/extra-movie.php
  const text = await fetchBackendText('https://' + activeHost + '/getlink/extra-movie.php?provider=' + encodeURIComponent(prov) + '&slug=' + encodeURIComponent(slug), false);
  const obj = JSON.parse(text);
  const eps = [];
  const arr = Array.isArray(obj && obj.episodes) ? obj.episodes : [];
  for (let i = 0; i < arr.length; i++) {
    if (arr[i] && arr[i].url) {
      eps.push({ id: prov + '-' + i, name: arr[i].name || ('Tập ' + (i + 1)), server: arr[i].server || 'Server 1', url: arr[i].url });
    }
  }
  if (!eps.length && obj && obj.first) {
    eps.push({ id: prov + '-0', name: 'Full', server: 'Server 1', url: obj.first });
  }
  const sortedExtra = normalizeAndSortEpisodes(eps, { dedupe: true });
  if (!sortedExtra.length) throw new Error('Phim chưa có tập phát trên ' + cinemaShortLabel(prov) + '.');
  return { title: cleanMovieTitle(obj.title || ch.name), poster: obj.poster || ch.logo, episodes: sortedExtra, firstUrl: obj.first || sortedExtra[0].url };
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

export async function searchMovies(source, query) {
  const q = String(query || '').trim();
  if (!q) return [];
  const scope = (source && source.movieProvider) ? source.movieProvider : 'all';
  const res = await searchAllCinemas(q, scope, 1);
  return res.items;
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

// MARK: - Scoped Local Favorites, Recents, Per-Episode & Per-Series Resumes
export function getLibraryBucket(sourceOrChannel) {
  if (!sourceOrChannel) return 'default';
  if (typeof sourceOrChannel === 'string') return sourceOrChannel.toLowerCase() || 'default';
  if (sourceOrChannel.bucket) return String(sourceOrChannel.bucket).toLowerCase();
  if (sourceOrChannel.isHh3d || sourceOrChannel.movieProvider === 'hh3d') return 'hh3d';
  if (sourceOrChannel.isNguonc || sourceOrChannel.movieProvider === 'nguonc' || sourceOrChannel.searchProvider === 'nguonc') return 'nguonc';
  if (sourceOrChannel.isFilm4k || sourceOrChannel.movieProvider === 'film4k' || sourceOrChannel.searchProvider === 'film4k') return 'film4k';
  if (sourceOrChannel.movieProvider) return String(sourceOrChannel.movieProvider).toLowerCase();
  if (sourceOrChannel.searchProvider) return String(sourceOrChannel.searchProvider).toLowerCase();
  const u = String(sourceOrChannel.url || sourceOrChannel.episodesUrl || '').toLowerCase();
  if (isHh3dWatchUrl(u) || isHh3dEpUrl(u)) return 'hh3d';
  if (isNguoncWatchUrl(u) || isNguoncEpUrl(u)) return 'nguonc';
  if (u.indexOf('provider=film4k') >= 0 || u.indexOf('film4k') >= 0) return 'film4k';
  if (u.indexOf('vsmov') >= 0) return 'vs';
  if (u.indexOf('provider=hihi') >= 0) return 'hihi';
  if (u.indexOf('provider=np') >= 0) return 'np';
  if (u.indexOf('provider=cobe') >= 0) return 'cobe';
  const sid = String(sourceOrChannel.sourceId || sourceOrChannel.id || '').toLowerCase();
  if (sid.indexOf('hh3d') >= 0) return 'hh3d';
  if (sid.indexOf('nguonc') >= 0) return 'nguonc';
  if (sid.indexOf('film4k') >= 0) return 'film4k';
  if (sid.indexOf('vsmov') >= 0) return 'vs';
  if (sid.indexOf('kk') >= 0) return 'kk';
  if (sid.indexOf('mam') >= 0) return 'mam';
  if (sid.indexOf('hihi') >= 0) return 'hihi';
  if (sid.indexOf('np') >= 0) return 'np';
  if (sid.indexOf('cobe') >= 0) return 'cobe';
  return sid || 'default';
}

function favKey(ch) {
  if (ch && ch.searchProvider && ch.searchSlug) return 'search:' + ch.searchProvider + ':' + ch.searchSlug;
  return (ch && (ch.episodesUrl || ch.url)) || '';
}

export function loadFavorites(bucketOrSource) {
  let list = [];
  try { list = JSON.parse(safeGet(STORAGE.FAVORITES, '[]')) || []; } catch (e) { list = []; }
  if (!bucketOrSource) return list;
  const want = getLibraryBucket(bucketOrSource);
  return list.filter(function (x) { return getLibraryBucket(x) === want; });
}

export function isFavorite(ch) {
  const key = favKey(ch);
  return !!key && loadFavorites().some(function (x) { return favKey(x) === key; });
}

export function toggleFavorite(ch, sourceOrId) {
  const list = loadFavorites();
  const key = favKey(ch);
  const idx = list.findIndex(function (x) { return favKey(x) === key; });
  if (idx >= 0) {
    list.splice(idx, 1);
    safeSet(STORAGE.FAVORITES, JSON.stringify(list));
    return false;
  }
  const sourceId = typeof sourceOrId === 'string' ? sourceOrId : ((sourceOrId && sourceOrId.id) || '');
  const bucket = getLibraryBucket(ch && (ch.searchProvider || ch.isHh3d || ch.isNguonc) ? ch : (sourceOrId || ch));
  list.unshift({
    id: ch.id,
    sourceId: sourceId,
    bucket: bucket,
    name: ch.name,
    url: ch.url,
    logo: ch.logo,
    group: ch.group,
    episodesUrl: ch.episodesUrl || '',
    searchProvider: ch.searchProvider || '',
    searchSlug: ch.searchSlug || '',
    searchBadge: ch.searchBadge || '',
    isHh3d: !!ch.isHh3d,
    isNguonc: !!ch.isNguonc,
    siteId: ch.siteId || '',
    siteName: ch.siteName || '',
    referer: ch.referer || '',
    origin: ch.origin || '',
    userAgent: ch.userAgent || '',
    manifestType: ch.manifestType || '',
    licenseType: ch.licenseType || '',
    clearKeyHex: ch.clearKeyHex || '',
  });
  safeSet(STORAGE.FAVORITES, JSON.stringify(list.slice(0, 250)));
  return true;
}

export function loadRecents(bucketOrSource) {
  let list = [];
  try { list = JSON.parse(safeGet(STORAGE.RECENT, '[]')) || []; } catch (e) { list = []; }
  if (!bucketOrSource) return list;
  const want = getLibraryBucket(bucketOrSource);
  return list.filter(function (x) { return getLibraryBucket(x) === want; });
}

export function recordRecent(ch, sourceOrId) {
  if (!ch || ch.isInfoCard) return;
  const key = favKey(ch);
  const sourceId = typeof sourceOrId === 'string' ? sourceOrId : ((sourceOrId && sourceOrId.id) || '');
  const bucket = getLibraryBucket(ch && (ch.searchProvider || ch.isHh3d || ch.isNguonc) ? ch : (sourceOrId || ch));
  const list = loadRecents().filter(function (x) { return favKey(x) !== key; });
  list.unshift({
    id: ch.id,
    sourceId: sourceId,
    bucket: bucket,
    name: ch.name,
    url: ch.url,
    logo: ch.logo,
    group: ch.group,
    episodesUrl: ch.episodesUrl || '',
    searchProvider: ch.searchProvider || '',
    searchSlug: ch.searchSlug || '',
    searchBadge: ch.searchBadge || '',
    isHh3d: !!ch.isHh3d,
    isNguonc: !!ch.isNguonc,
    siteId: ch.siteId || '',
    siteName: ch.siteName || '',
    referer: ch.referer || '',
    origin: ch.origin || '',
    userAgent: ch.userAgent || '',
    manifestType: ch.manifestType || '',
    licenseType: ch.licenseType || '',
    clearKeyHex: ch.clearKeyHex || '',
  });
  safeSet(STORAGE.RECENT, JSON.stringify(list.slice(0, 150)));
}

export function getSeriesKey(ch) {
  if (!ch) return '';
  if (ch.searchProvider && ch.searchSlug) return 's:' + ch.searchProvider + ':' + ch.searchSlug;
  if (ch.episodesUrl) return 'e:' + sha256Hex(ch.episodesUrl).slice(0, 24);
  if (ch.url && (isHh3dWatchUrl(ch.url) || isNguoncWatchUrl(ch.url))) {
    return 'w:' + sha256Hex(ch.url).slice(0, 24);
  }
  const titleNorm = normalizeAsciiLower(cleanMovieTitle(ch.name || ''));
  return titleNorm ? ('t:' + getLibraryBucket(ch) + ':' + sha256Hex(titleNorm).slice(0, 20)) : '';
}

export function loadSeriesResume(seriesKey) {
  if (!seriesKey) return null;
  try {
    const map = JSON.parse(safeGet(STORAGE.SERIES_RESUMES, '{}')) || {};
    return map[seriesKey] || null;
  } catch (e) {
    return null;
  }
}

export function saveSeriesResume(seriesKey, info) {
  if (!seriesKey || !info) return;
  try {
    const map = JSON.parse(safeGet(STORAGE.SERIES_RESUMES, '{}')) || {};
    const prev = map[seriesKey] || {};
    const watched = Array.isArray(prev.watchedUrls) ? prev.watchedUrls.slice() : [];
    const epUrl = String(info.epUrl || prev.epUrl || '');
    if (epUrl && watched.indexOf(epUrl) < 0) {
      watched.push(epUrl);
      if (watched.length > 400) watched.shift();
    }
    map[seriesKey] = {
      epId: String(info.epId || prev.epId || ''),
      epName: String(info.epName || prev.epName || ''),
      epUrl: epUrl,
      server: String(info.server || prev.server || ''),
      pos: Number.isFinite(Number(info.pos)) ? Math.floor(Number(info.pos)) : (prev.pos || 0),
      dur: Number.isFinite(Number(info.dur)) ? Math.floor(Number(info.dur)) : (prev.dur || 0),
      watchedUrls: watched,
      at: Date.now(),
    };
    const keys = Object.keys(map);
    if (keys.length > 120) {
      keys.sort(function (a, b) { return (map[b].at || 0) - (map[a].at || 0); });
      const keep = {};
      for (let i = 0; i < 120; i++) keep[keys[i]] = map[keys[i]];
      safeSet(STORAGE.SERIES_RESUMES, JSON.stringify(keep));
      return;
    }
    safeSet(STORAGE.SERIES_RESUMES, JSON.stringify(map));
  } catch (e) {}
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
