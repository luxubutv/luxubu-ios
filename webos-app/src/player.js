// Quad-Engine Player for LG webOS Smart TVs (webOS 3.0 - webOS 25, v1.0.3 / Build 4):
//  - Unified State Machine: idle -> resolving -> loading -> playing <-> buffering -> error
//  - Engine 1: YouTube HTTPS Embed Wrapper (https://tvluxubu.pages.dev/yt-player.html?v=<id>) with postMessage Remote Control
//  - Engine 2: hls.js + UnifiedWebOSLoader (APNG raWa + fake-PNG 67B unwrap, T-table DASH ClearKey + accurate ABR timing,
//              async parallel seg#0 health pre-probe + dead #EXT-X-MAP audio removal, silent freeze watchdog, subtitle dedup)
//  - Engine 3: Embed3D / Cinema 8 Direct-HLS Cross-Fallback + Fullscreen Iframe Embed with blocked-host watchdog
//  - Engine 4: LG webOS Native HTML5 <video> Hardware Pipeline (Starfish/uMediaServer — bypasses XHR CORS + hardware 4K decode)

import { isApngUrl, unwrapPngArrayBuffer } from './png-unwrap.js';
import {
  buildDashMasterHls,
  buildDashMediaHls,
  clearPinnedMpdUrl,
  computeMpdCacheTtlMs,
  decryptInitArrayBuffer,
  decryptMediaArrayBuffer,
  getCachedMpd,
  getOrCoalesceMpd,
  getPinnedMpdUrl,
  getTrackCrypto,
  parseClearKeyMap,
  parseMpdXml,
  setCachedMpd,
  setTrackCrypto,
} from './dash-cenc.js';
import {
  extractYoutubeId,
  fetchBinaryBuffer,
  fetchFilm4kWatch,
  forceRefreshToken,
  getActiveHost,
  getCachedResolvedStream,
  getEnginePref,
  httpRequest,
  isBackendHost,
  isHh3dEpUrl,
  isHh3dWatchUrl,
  isNguoncEpUrl,
  isNguoncWatchUrl,
  isTizenBlockedEmbedHost,
  loadResume,
  resolveDirectHlsFallbackForEmbed,
  resolveHh3dEmbed,
  resolveNguoncEmbed,
  sanitizeSubtitle,
  saveResume,
  setCachedResolvedStream,
  tryExtractDirectM3u8FromEmbed,
} from './backend.js';
import { getLgDeviceInfo } from './webos-bridge.js';

export const PLAYER_STATES = {
  IDLE: 'idle',
  RESOLVING: 'resolving',
  LOADING: 'loading',
  PLAYING: 'playing',
  BUFFERING: 'buffering',
  ERROR: 'error',
};

const SUB_PREF_KEY = 'lxb_webos_sub_pref';
const EMBED_BLOCKED_TIMEOUT_MS = 6500;
const LOAD_WATCHDOG_MS = 16000;

export function getSavedSubtitlePref() {
  try {
    const v = localStorage.getItem(SUB_PREF_KEY);
    return v ? String(v) : 'vi';
  } catch (e) {
    return 'vi';
  }
}

export function saveSubtitlePref(pref) {
  try {
    localStorage.setItem(SUB_PREF_KEY, String(pref || 'vi'));
  } catch (e) {}
}

export function normalizeSubtitleLangKey(lang, label) {
  const l = String(lang || '').trim().toLowerCase();
  const n = String(label || '').trim().toLowerCase();
  if (/^vi|vie|vn/.test(l) || /phụ đề vn|tiếng việt|vietnamese/.test(n)) return 'vi';
  if (/^en|eng/.test(l) || /english|tiếng anh/.test(n)) return 'en';
  if (/^zh|zho|chi|cmn/.test(l) || /trung|chinese/.test(n)) return 'zh';
  if (/^ko|kor/.test(l) || /hàn|korean/.test(n)) return 'ko';
  if (/^ja|jpn/.test(l) || /nhật|japanese/.test(n)) return 'ja';
  if (l) return l.split('-')[0];
  return n || 'other';
}

export function buildDeduplicatedSubtitleList(hlsTracks, activeIdx, extTracks) {
  const out = [];
  const seenUri = {};
  const labelCounts = {};
  const list = Array.isArray(hlsTracks) ? hlsTracks : [];
  for (let i = 0; i < list.length; i++) {
    const t = list[i];
    if (!t) continue;
    const uri = String(t.url || (Array.isArray(t.attrs) ? '' : (t.attrs && t.attrs.URI)) || '').trim();
    const baseLabel = cleanSubtitleName(t.name || t.lang || ('Phụ đề #' + (i + 1)));
    const langKey = normalizeSubtitleLangKey(t.lang, baseLabel);
    if (uri && seenUri[uri]) continue;
    if (uri) seenUri[uri] = true;
    labelCounts[baseLabel] = (labelCounts[baseLabel] || 0) + 1;
    const label = labelCounts[baseLabel] > 1 ? (baseLabel + ' #' + labelCounts[baseLabel]) : baseLabel;
    out.push({
      index: i,
      label: label,
      lang: t.lang || langKey,
      langKey: langKey,
      active: i === activeIdx,
      source: 'hls',
    });
  }
  const exts = Array.isArray(extTracks) ? extTracks : [];
  for (let i = 0; i < exts.length; i++) {
    const et = exts[i];
    if (!et) continue;
    const baseLabel = cleanSubtitleName(et.label || et.language || ('Phụ đề ngoài #' + (i + 1)));
    const langKey = normalizeSubtitleLangKey(et.language, baseLabel);
    labelCounts[baseLabel] = (labelCounts[baseLabel] || 0) + 1;
    const label = labelCounts[baseLabel] > 1 ? (baseLabel + ' #' + labelCounts[baseLabel]) : baseLabel;
    out.push({
      index: 'ext:' + i,
      label: label,
      lang: et.language || langKey,
      langKey: langKey,
      active: activeIdx < 0 && !!et.showing,
      source: 'ext',
    });
  }
  return out;
}

export function pickPreferredSubtitleIndex(tracks, pref) {
  if (!Array.isArray(tracks) || !tracks.length) return -1;
  if (pref === 'off') return -1;
  const target = pref || 'vi';
  for (let i = 0; i < tracks.length; i++) {
    const t = tracks[i];
    if (!t) continue;
    const key = t.langKey || normalizeSubtitleLangKey(t.lang, t.name || t.label);
    if (key === target) return i;
  }
  if (target !== 'vi') {
    for (let i = 0; i < tracks.length; i++) {
      const t = tracks[i];
      if (!t) continue;
      const key = t.langKey || normalizeSubtitleLangKey(t.lang, t.name || t.label);
      if (key === 'vi') return i;
    }
  }
  return -1;
}

const YT_PLAYER_ORIGIN = 'https://tvluxubu.pages.dev';
const DASH_VIRTUAL_HOST = 'https://lxb-dash.invalid';
const SEG0_HEALTHY_MIN_BYTES = 256;
const SEG0_HEAD_TIMEOUT_MS = 320;
const SEG0_VARIANT_TIMEOUT_MS = 750;
const SEG0_BUDGET_MS = 1100;
const STUB_WINDOW_MS = 5 * 60 * 1000;

const YT_QUALITY_MAP = {
  highres: 'UHD 4K+',
  hd2160: 'UHD 4K',
  hd1440: 'QHD 2K',
  hd1080: 'FHD 1080p',
  hd720: 'HD 720p',
  large: 'SD 480p',
  medium: 'SD 360p',
  small: 'SD 240p',
  tiny: 'SD 144p',
};

// Hoisted precompiled regexes for M3U/HLS parsing (zero per-line RegExp allocation)
const M3U_ATTR_RE_CACHE = {};
const AUDIO_MEDIA_RE = /^#EXT-X-MEDIA:.*TYPE=AUDIO/i;
const GROUP_ID_ATTR_RE = /\bGROUP-ID="([^"]+)"/i;
const URI_ATTR_RE = /\bURI="([^"]+)"/;
const EXT_X_MAP_URI_RE = /#EXT-X-MAP:[^\r\n]*URI="([^"]+)"/i;
const DEFAULT_ATTR_RE = /\bDEFAULT=(?:YES|NO)\b/gi;
const AUTOSELECT_ATTR_RE = /\bAUTOSELECT=(?:YES|NO)\b/gi;
const DOLBY_LINE_RE = /\b(?:e?ac-?3|ec-?3|eac3)\b|(?:GROUP-ID|AUDIO)="aud-(?:e?ac3|ec3|ac3)"/i;

function extractM3uAttr(line, attr) {
  let pair = M3U_ATTR_RE_CACHE[attr];
  if (!pair) {
    pair = {
      q: new RegExp('(?:^|,)' + attr + '="([^"]*)"'),
      u: new RegExp('(?:^|,)' + attr + '=([^,"]*)'),
    };
    M3U_ATTR_RE_CACHE[attr] = pair;
  }
  const mq = pair.q.exec(line);
  if (mq) return mq[1];
  const mu = pair.u.exec(line);
  return mu ? mu[1].trim() : '';
}

const LANG_DISPLAY_MAP = {
  vi: 'Tiếng Việt', vie: 'Tiếng Việt', vn: 'Tiếng Việt',
  en: 'English', eng: 'English',
  zh: 'Tiếng Trung', zho: 'Tiếng Trung', chi: 'Tiếng Trung', cmn: 'Tiếng Trung',
  ko: 'Tiếng Hàn', kor: 'Tiếng Hàn',
  ja: 'Tiếng Nhật', jpn: 'Tiếng Nhật',
  th: 'Tiếng Thái', tha: 'Tiếng Thái',
  fr: 'Français', fre: 'Français', fra: 'Français',
  es: 'Español', spa: 'Español',
  de: 'Deutsch', deu: 'Deutsch', ger: 'Deutsch',
  ru: 'Русский', rus: 'Русский',
};

function expandLangCode(raw) {
  const s = String(raw || '').trim();
  if (!s) return '';
  const low = s.toLowerCase().replace(/[_-].*$/, '');
  if (LANG_DISPLAY_MAP[low] && s.length <= 5) return LANG_DISPLAY_MAP[low];
  return s;
}

export function cleanSubtitleName(name) {
  let s = String(name || '');
  const hasBrand = /film4k/i.test(s);
  s = s.replace(/(?:\s*[-–—|·/:•]\s*|\s*[\[(]\s*)?(?:https?:\/\/)?(?:www\.)?film4k\.[a-z0-9.-]+(?:\s*[\])])?/gi, '').trim();
  s = sanitizeSubtitle(s);
  if (hasBrand || !s || /vietnamese|tiếng việt|^vi$|^vie$/i.test(s)) return 'Phụ đề VN';
  return expandLangCode(s);
}

export function cleanAudioName(name) {
  let s = String(name || '');
  s = s.replace(/(?:\s*[-–—|·/:•]\s*|\s*[\[(]\s*)?(?:https?:\/\/)?(?:www\.)?film4k\.[a-z0-9.-]+(?:\s*[\])])?/gi, '').trim();
  s = sanitizeSubtitle(s);
  if (!s || /^und$/i.test(s)) return 'Âm thanh mặc định';
  return expandLangCode(s);
}

function srtToVtt(srtText) {
  const cleaned = String(srtText || '').replace(/^\uFEFF/, '').replace(/\r\n/g, '\n').replace(/\r/g, '\n').trim();
  if (!cleaned) return '';
  if (/^WEBVTT/i.test(cleaned)) return cleaned;
  const converted = cleaned.replace(/(\d{2}:\d{2}:\d{2}),(\d{3})/g, '$1.$2');
  return 'WEBVTT\n\n' + converted + '\n';
}

export function formatQualityBadge(h) {
  const n = Number(h) || 0;
  if (n >= 2100) return 'UHD 4K';
  if (n >= 1400) return 'QHD 2K';
  if (n >= 1000) return 'FHD 1080p';
  if (n >= 700) return 'HD 720p';
  if (n >= 460) return 'SD 480p';
  if (n >= 340) return 'SD 360p';
  if (n >= 220) return 'SD 240p';
  if (n > 0) return 'SD ' + n + 'p';
  return 'Auto';
}

export function isFilm4kRelated(channel, rawUrl, streamUrl) {
  const parts = [
    String(rawUrl || ''),
    String(streamUrl || ''),
    String((channel && channel.url) || ''),
    String((channel && channel.episodesUrl) || ''),
    String((channel && channel.searchProvider) || ''),
    String((channel && channel.movieProvider) || ''),
  ].join(' ').toLowerCase();
  return parts.indexOf('film4k') >= 0
    || parts.indexOf('/apng/') >= 0
    || parts.indexOf('tiktokcdn') >= 0
    || (channel && channel.isFilm4k === true);
}

function resolveRelativeUrl(baseUrl, rel) {
  const s = String(rel || '').trim();
  if (!s) return '';
  if (/^https?:\/\//i.test(s)) return s;
  try { return new URL(s, baseUrl).toString(); } catch (e) { return s; }
}

function extractMapUrl(playlistUrl, text) {
  const m = EXT_X_MAP_URI_RE.exec(String(text || ''));
  return m && m[1] ? resolveRelativeUrl(playlistUrl, m[1]) : '';
}

function extractFirstSegmentUrl(playlistUrl, text) {
  const lines = String(text || '').split(/\r?\n/);
  for (let i = 0; i < lines.length; i++) {
    const ln = lines[i].trim();
    if (!ln || ln[0] === '#') continue;
    return resolveRelativeUrl(playlistUrl, ln);
  }
  return '';
}

async function headContentLength(url, timeoutMs) {
  try {
    const r = await httpRequest('HEAD', url, { timeout: timeoutMs || SEG0_HEAD_TIMEOUT_MS });
    if (r.status === 404 || r.status === 410) return 0;
    if (r.status >= 200 && r.status < 400 && Number.isFinite(r.contentLength) && r.contentLength >= 0) {
      return r.contentLength;
    }
  } catch (e) {}
  return -1;
}

async function defaultMediaPlaylistHealthProbe(playlistUrl) {
  try {
    const r = await httpRequest('GET', playlistUrl, { timeout: SEG0_VARIANT_TIMEOUT_MS });
    if (r.status < 200 || r.status >= 300 || !r.text) return -1;
    const base = r.url || playlistUrl;
    const mapUrl = extractMapUrl(base, r.text);
    if (mapUrl) {
      const mapLen = await headContentLength(mapUrl, SEG0_HEAD_TIMEOUT_MS);
      if (mapLen >= 0 && mapLen <= SEG0_HEALTHY_MIN_BYTES) return mapLen;
    }
    const seg0Url = extractFirstSegmentUrl(base, r.text);
    if (!seg0Url) return -1;
    return await headContentLength(seg0Url, SEG0_HEAD_TIMEOUT_MS);
  } catch (e) {
    return -1;
  }
}

export async function sanitizeMasterAudioByMapHealth(masterM3u8, baseUrl, customProbe) {
  const text = String(masterM3u8 || '');
  if (!text || text.toUpperCase().indexOf('TYPE=AUDIO') < 0) return text;
  const probeFn = typeof customProbe === 'function' ? customProbe : defaultMediaPlaylistHealthProbe;
  const eol = text.indexOf('\r\n') >= 0 ? '\r\n' : '\n';
  const lines = text.split(/\r?\n/);

  const groupIndices = {};
  for (let i = 0; i < lines.length; i++) {
    const t = lines[i].trim();
    if (!AUDIO_MEDIA_RE.test(t)) continue;
    const gm = GROUP_ID_ATTR_RE.exec(t);
    const um = URI_ATTR_RE.exec(t);
    if (!gm || !um) continue;
    const gid = gm[1];
    if (!groupIndices[gid]) groupIndices[gid] = [];
    groupIndices[gid].push(i);
  }

  const dropLines = {};
  const promoteLines = {};
  const gids = Object.keys(groupIndices);
  for (let gi = 0; gi < gids.length; gi++) {
    const idxs = groupIndices[gids[gi]];
    if (idxs.length < 2) continue;
    let defPos = 0;
    for (let k = 0; k < idxs.length; k++) {
      if (lines[idxs[k]].toUpperCase().indexOf('DEFAULT=YES') >= 0) { defPos = k; break; }
    }
    const defLineIdx = idxs[defPos];
    const um0 = URI_ATTR_RE.exec(lines[defLineIdx]);
    if (!um0) continue;
    const defSize = await probeFn(resolveRelativeUrl(baseUrl, um0[1]));
    if (defSize < 0 || defSize > SEG0_HEALTHY_MIN_BYTES) continue;

    let healthyLineIdx = -1;
    const deadInGroup = [defLineIdx];
    const probeOthers = [];
    for (let k = 0; k < idxs.length; k++) {
      if (k === defPos) continue;
      const lineIdx = idxs[k];
      const um = URI_ATTR_RE.exec(lines[lineIdx]);
      if (!um) continue;
      probeOthers.push({ lineIdx: lineIdx, url: resolveRelativeUrl(baseUrl, um[1]) });
    }
    const sizes = await Promise.all(probeOthers.map(function (x) {
      return probeFn(x.url).catch(function () { return -1; });
    }));
    for (let k = 0; k < probeOthers.length; k++) {
      const sz = sizes[k];
      if (sz > SEG0_HEALTHY_MIN_BYTES) {
        if (healthyLineIdx < 0) healthyLineIdx = probeOthers[k].lineIdx;
      } else if (sz >= 0) {
        deadInGroup.push(probeOthers[k].lineIdx);
      }
    }
    if (healthyLineIdx >= 0) {
      for (let d = 0; d < deadInGroup.length; d++) dropLines[deadInGroup[d]] = true;
      promoteLines[healthyLineIdx] = true;
    }
  }

  if (!Object.keys(dropLines).length && !Object.keys(promoteLines).length) return text;
  const out = [];
  for (let i = 0; i < lines.length; i++) {
    if (dropLines[i]) continue;
    let ln = lines[i];
    if (promoteLines[i]) {
      DEFAULT_ATTR_RE.lastIndex = 0;
      AUTOSELECT_ATTR_RE.lastIndex = 0;
      ln = DEFAULT_ATTR_RE.test(ln) ? ln.replace(DEFAULT_ATTR_RE, 'DEFAULT=YES') : (ln + ',DEFAULT=YES');
      ln = AUTOSELECT_ATTR_RE.test(ln) ? ln.replace(AUTOSELECT_ATTR_RE, 'AUTOSELECT=YES') : (ln + ',AUTOSELECT=YES');
    }
    out.push(ln);
  }
  return out.join(eol);
}

export async function reorderMasterBySeg0Health(masterM3u8, baseUrl, customProbe, budgetMs) {
  const text = String(masterM3u8 || '');
  if (!text || text.indexOf('#EXT-X-STREAM-INF:') < 0) return text;
  const probeFn = typeof customProbe === 'function' ? customProbe : defaultMediaPlaylistHealthProbe;
  const eol = text.indexOf('\r\n') >= 0 ? '\r\n' : '\n';
  const lines = text.split(/\r?\n/);

  const headerLines = [];
  const variants = [];
  const trailingLines = [];
  let seenVariant = false;
  let i = 0;
  while (i < lines.length) {
    const trimmed = lines[i].trim();
    if (trimmed.indexOf('#EXT-X-STREAM-INF:') === 0) {
      seenVariant = true;
      const block = [lines[i]];
      i++;
      let uri = '';
      while (i < lines.length) {
        const t2 = lines[i].trim();
        block.push(lines[i]);
        i++;
        if (t2.length > 0 && t2[0] !== '#') {
          uri = t2;
          break;
        }
      }
      variants.push({ origIndex: variants.length, lines: block, uri: uri, seg0Bytes: -1 });
    } else {
      if (!seenVariant) headerLines.push(lines[i]);
      else trailingLines.push(lines[i]);
      i++;
    }
  }
  if (variants.length < 2) return text;

  const probeCount = Math.min(variants.length, 6);
  const maxBudget = Math.max(250, Number(budgetMs) || SEG0_BUDGET_MS);
  const probes = [];
  for (let v = 0; v < probeCount; v++) {
    (function (vb) {
      if (!vb.uri) return;
      const absUri = resolveRelativeUrl(baseUrl, vb.uri);
      probes.push(
        probeFn(absUri).then(function (sz) {
          if (typeof sz === 'number' && Number.isFinite(sz)) vb.seg0Bytes = sz;
        }).catch(function () {})
      );
    })(variants[v]);
  }
  await Promise.race([
    Promise.all(probes),
    new Promise(function (resolve) { setTimeout(resolve, maxBudget); }),
  ]);

  const tierOf = function (vb) {
    if (vb.seg0Bytes > SEG0_HEALTHY_MIN_BYTES) return 0;
    if (vb.seg0Bytes >= 0) return 2;
    return 1;
  };

  let anyDiffer = false;
  const firstTier = tierOf(variants[0]);
  for (let v = 1; v < variants.length; v++) {
    if (tierOf(variants[v]) !== firstTier) { anyDiffer = true; break; }
  }
  if (!anyDiffer) return text;

  variants.sort(function (a, b) {
    const ta = tierOf(a), tb = tierOf(b);
    if (ta !== tb) return ta - tb;
    return a.origIndex - b.origIndex;
  });

  const out = headerLines.slice();
  for (let v = 0; v < variants.length; v++) {
    for (let k = 0; k < variants[v].lines.length; k++) out.push(variants[v].lines[k]);
  }
  for (let t = 0; t < trailingLines.length; t++) out.push(trailingLines[t]);
  return out.join(eol);
}

function b64uEncode(str) {
  let bin = '';
  try { bin = unescape(encodeURIComponent(String(str || ''))); } catch (e) { bin = String(str || ''); }
  return btoa(bin).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
}

function b64uDecode(str) {
  let s = String(str || '').replace(/-/g, '+').replace(/_/g, '/');
  while (s.length % 4) s += '=';
  const bin = atob(s);
  try { return decodeURIComponent(escape(bin)); } catch (e) { return bin; }
}

function makeDashVirtualUrl(kind, params) {
  const parts = [];
  Object.keys(params).forEach(function (k) {
    if (params[k] !== undefined && params[k] !== null && params[k] !== '') {
      parts.push(k + '=' + b64uEncode(params[k]));
    }
  });
  return DASH_VIRTUAL_HOST + '/' + kind + '?' + parts.join('&');
}

function parseDashVirtualUrl(urlStr) {
  if (!urlStr || urlStr.indexOf(DASH_VIRTUAL_HOST + '/') !== 0) return null;
  const rest = urlStr.slice(DASH_VIRTUAL_HOST.length + 1);
  const qIdx = rest.indexOf('?');
  const kind = qIdx >= 0 ? rest.slice(0, qIdx) : rest;
  const query = qIdx >= 0 ? rest.slice(qIdx + 1) : '';
  const out = { kind: kind };
  query.split('&').forEach(function (pair) {
    const eq = pair.indexOf('=');
    if (eq <= 0) return;
    try { out[pair.slice(0, eq)] = b64uDecode(pair.slice(eq + 1)); } catch (e) {}
  });
  return out;
}

async function fetchAndParseMpd(originalUrl, allowCache) {
  if (allowCache) {
    const cached = getCachedMpd(originalUrl);
    if (cached) return cached;
  }
  const doFetch = async function () {
    const target = allowCache ? getPinnedMpdUrl(originalUrl) : originalUrl;
    try {
      const r = await httpRequest('GET', target, { timeout: 14000 });
      if (r.status >= 200 && r.status < 300) {
        const parsed = parseMpdXml(r.text, r.url || target);
        if (parsed) {
          setCachedMpd(originalUrl, parsed, computeMpdCacheTtlMs(parsed));
          return parsed;
        }
      }
    } catch (e) {
      if (target === originalUrl) throw e;
    }
    if (target !== originalUrl) {
      clearPinnedMpdUrl(originalUrl);
      const r2 = await httpRequest('GET', originalUrl, { timeout: 14000 });
      if (r2.status >= 200 && r2.status < 300) {
        const parsed2 = parseMpdXml(r2.text, r2.url || originalUrl);
        if (parsed2) {
          setCachedMpd(originalUrl, parsed2, computeMpdCacheTtlMs(parsed2));
          return parsed2;
        }
      }
    }
    throw new Error('Không phân tích được luồng DASH (.mpd)');
  };
  return allowCache ? getOrCoalesceMpd(originalUrl, doFetch) : doFetch();
}

function makeStats(len, t0, tEndOverride) {
  const now = (typeof tEndOverride === 'number' && tEndOverride >= t0)
    ? tEndOverride
    : ((typeof performance !== 'undefined' && performance.now) ? performance.now() : Date.now());
  return {
    aborted: false,
    loaded: len,
    total: len,
    chunkCount: 1,
    bwEstimate: 0,
    loading: { start: t0, first: now, end: now },
    parsing: { start: 0, end: 0 },
    buffering: { start: 0, first: 0, end: 0 },
  };
}

function msSupports(mime) {
  try {
    if (typeof window !== 'undefined' && window.MediaSource && typeof window.MediaSource.isTypeSupported === 'function') {
      return !!window.MediaSource.isTypeSupported(mime);
    }
  } catch (e) {}
  return true;
}

function isUhdWebOsDevice() {
  try {
    const hw = getLgDeviceInfo();
    if (hw && hw.uhd) return true;
    const chM = /Chrome\/(\d+)/i.exec(String(navigator.userAgent || ''));
    if (chM && Number(chM[1]) >= 68) return true;
  } catch (e) {}
  return false;
}

export function cleanMasterPlaylistForWebOS(rawText) {
  const text = String(rawText || '');
  if (text.indexOf('#EXT-X-STREAM-INF') < 0 && text.indexOf('#EXT-X-MEDIA') < 0) return text;
  const eol = text.indexOf('\r\n') >= 0 ? '\r\n' : '\n';
  const lines = text.split(/\r?\n/);

  const hasNonDolbyStream = lines.some(function (l) {
    return l.indexOf('#EXT-X-STREAM-INF:') === 0 && !DOLBY_LINE_RE.test(l);
  });
  const hasStereoAudio = lines.some(function (l) {
    return l.indexOf('#EXT-X-MEDIA:') === 0 && /TYPE=AUDIO/i.test(l) && /GROUP-ID="aud"/i.test(l);
  });

  const cleaned = [];
  let skipNextUri = false;
  let selectedViSub = false;
  for (let i = 0; i < lines.length; i++) {
    let line = lines[i];
    const trimmed = line.trim();
    if (skipNextUri && trimmed && trimmed[0] !== '#') {
      skipNextUri = false;
      continue;
    }
    skipNextUri = false;

    if (trimmed.indexOf('#EXT-X-MEDIA:') === 0) {
      if (/TYPE=AUDIO/i.test(trimmed)) {
        const gid = extractM3uAttr(trimmed, 'GROUP-ID').toLowerCase();
        const nameAttr = extractM3uAttr(trimmed, 'NAME');
        if ((hasNonDolbyStream || hasStereoAudio) && (DOLBY_LINE_RE.test(trimmed) || gid.indexOf('ec3') >= 0 || gid.indexOf('ac3') >= 0 || /eac3|ec-3|ac-3/i.test(nameAttr))) {
          continue;
        }
        if (nameAttr && /film4k|ngu[oồ]n\s*phim|nguonc/i.test(nameAttr)) {
          line = line.replace(/NAME="[^"]*"/, 'NAME="' + cleanAudioName(nameAttr) + '"');
        }
      } else if (/TYPE=SUBTITLES/i.test(trimmed)) {
        const nameAttr = extractM3uAttr(trimmed, 'NAME');
        const langAttr = extractM3uAttr(trimmed, 'LANGUAGE');
        if (nameAttr && /film4k|ngu[oồ]n\s*phim|nguonc/i.test(nameAttr)) {
          line = line.replace(/NAME="[^"]*"/, 'NAME="' + cleanSubtitleName(nameAttr) + '"');
        }
        const isVi = /^(?:vie|vi)$/i.test(langAttr) || /vietnamese|tiếng việt|phụ đề vn|^vi$/i.test(nameAttr);
        const makeDef = isVi && !selectedViSub;
        if (makeDef) selectedViSub = true;
        DEFAULT_ATTR_RE.lastIndex = 0;
        if (DEFAULT_ATTR_RE.test(line)) {
          line = line.replace(DEFAULT_ATTR_RE, 'DEFAULT=' + (makeDef ? 'YES' : 'NO'));
        } else {
          line += ',DEFAULT=' + (makeDef ? 'YES' : 'NO');
        }
        if (makeDef) {
          AUTOSELECT_ATTR_RE.lastIndex = 0;
          if (AUTOSELECT_ATTR_RE.test(line)) {
            line = line.replace(AUTOSELECT_ATTR_RE, 'AUTOSELECT=YES');
          } else {
            line += ',AUTOSELECT=YES';
          }
        }
      }
    } else if (trimmed.indexOf('#EXT-X-STREAM-INF:') === 0 && hasNonDolbyStream && DOLBY_LINE_RE.test(trimmed)) {
      skipNextUri = true;
      continue;
    }
    cleaned.push(line);
  }

  // LG webOS MSE codec & resolution safety (preserving 4K on modern UHD webOS TVs!)
  const uhdCapable = isUhdWebOsDevice();
  const variants = [];
  for (let i = 0; i < cleaned.length; i++) {
    const ln = cleaned[i].trim();
    if (ln.indexOf('#EXT-X-STREAM-INF:') === 0) {
      let uriIdx = i + 1;
      while (uriIdx < cleaned.length && (!cleaned[uriIdx].trim() || cleaned[uriIdx].trim()[0] === '#')) uriIdx++;
      const codecs = extractM3uAttr(ln, 'CODECS');
      const resAttr = extractM3uAttr(ln, 'RESOLUTION');
      const bw = Number(extractM3uAttr(ln, 'BANDWIDTH') || 0) || 0;
      const vRange = extractM3uAttr(ln, 'VIDEO-RANGE').toUpperCase();
      let height = 0;
      if (resAttr && resAttr.indexOf('x') > 0) height = Number(resAttr.split('x')[1]) || 0;
      let videoCodec = '';
      if (codecs) {
        const parts = codecs.split(',');
        for (let p = 0; p < parts.length; p++) {
          const c = parts[p].trim();
          if (/^(avc1|avc3|hvc1|hev1|av01|vp09|vp9)/i.test(c)) { videoCodec = c; break; }
        }
      }
      const supportedByMs = !videoCodec || msSupports('video/mp4; codecs="' + videoCodec + '"');
      const isHevcOrHdr = /^(hvc1|hev1|av01)/i.test(videoCodec) || vRange === 'PQ' || vRange === 'HLG';
      const isSafeAvc = !isHevcOrHdr && supportedByMs;
      const isLightRes = (!height || height <= 1200) && (!bw || bw <= 16000000);
      variants.push({ tagIdx: i, uriIdx: uriIdx < cleaned.length ? uriIdx : -1, bw: bw, height: height, supportedByMs: supportedByMs, isSafeAvc: isSafeAvc, isLightRes: isLightRes });
    }
  }

  if (variants.length > 1) {
    let keepList = null;
    if (uhdCapable) {
      const supported = variants.filter(function (v) { return v.supportedByMs; });
      if (supported.length && supported.length < variants.length) keepList = supported;
    } else {
      const safeLight = variants.filter(function (v) { return v.isSafeAvc && v.isLightRes; });
      const safeAvc = variants.filter(function (v) { return v.isSafeAvc; });
      keepList = safeLight.length ? safeLight : (safeAvc.length ? safeAvc : null);
    }
    if (keepList && keepList.length < variants.length) {
      const keepTagSet = {};
      for (let i = 0; i < keepList.length; i++) keepTagSet[keepList[i].tagIdx] = true;
      const dropMap = {};
      for (let i = 0; i < variants.length; i++) {
        if (!keepTagSet[variants[i].tagIdx]) {
          dropMap[variants[i].tagIdx] = true;
          if (variants[i].uriIdx >= 0) dropMap[variants[i].uriIdx] = true;
        }
      }
      const out = [];
      for (let i = 0; i < cleaned.length; i++) {
        if (!dropMap[i]) out.push(cleaned[i]);
      }
      return out.join(eol);
    }
  }
  return cleaned.join(eol);
}

export function createUnifiedLoaderClass(BaseLoader, hooks) {
  hooks = typeof hooks === 'function' ? { onEmptyStubUrl: hooks } : (hooks || {});
  const onEmptyStubUrl = hooks.onEmptyStubUrl;
  const onSegmentLoaded = hooks.onSegmentLoaded;
  const enableSeg0Probe = !!hooks.enableSeg0Probe;

  return class UnifiedWebOSLoader {
    constructor(config) {
      this.config = config;
      this.delegate = new BaseLoader(config);
      this.context = null;
      this._aborted = false;
      this._virtualStats = null;
    }

    get stats() {
      return this._virtualStats || this.delegate.stats;
    }

    getCacheAge() {
      return (this.delegate && typeof this.delegate.getCacheAge === 'function') ? this.delegate.getCacheAge() : null;
    }

    getResponseHeader(name) {
      return (this.delegate && typeof this.delegate.getResponseHeader === 'function') ? this.delegate.getResponseHeader(name) : null;
    }

    load(context, config, callbacks) {
      this.context = context;
      this._aborted = false;
      this._virtualStats = null;
      const url = String((context && context.url) || '');
      const virt = parseDashVirtualUrl(url);
      const self = this;

      if (virt) {
        const t0 = (typeof performance !== 'undefined' && performance.now) ? performance.now() : Date.now();
        this._virtualStats = makeStats(0, t0);
        (async function () {
          try {
            if (virt.kind === 'master.m3u8') {
              const mpd = await fetchAndParseMpd(virt.u, false);
              if (self._aborted) return;
              const masterText = buildDashMasterHls(mpd, function (repId) {
                return makeDashVirtualUrl('media.m3u8', { u: virt.u, rep: repId, k: virt.k || '' });
              });
              const st = makeStats(masterText.length, t0);
              self._virtualStats = st;
              callbacks.onSuccess({ url: url, data: masterText }, st, context, null);
              return;
            }
            if (virt.kind === 'media.m3u8') {
              const mpd = await fetchAndParseMpd(virt.u, true);
              if (self._aborted) return;
              const rep = mpd.videoReps.find(function (x) { return x.id === virt.rep; })
                || mpd.audioReps.find(function (x) { return x.id === virt.rep; })
                || mpd.videoReps[0]
                || mpd.audioReps[0];
              if (!rep) throw new Error('Không tìm thấy track DASH');
              const tk = virt.u + '|' + rep.id;
              const mediaText = buildDashMediaHls(
                mpd,
                virt.u,
                rep,
                function (initAbs) { return makeDashVirtualUrl('init.mp4', { u: initAbs, tk: tk, k: virt.k || '' }); },
                function (segAbs) { return makeDashVirtualUrl('seg.m4s', { u: segAbs, tk: tk, k: virt.k || '' }); }
              );
              const st = makeStats(mediaText.length, t0);
              self._virtualStats = st;
              callbacks.onSuccess({ url: url, data: mediaText }, st, context, null);
              return;
            }
            if (virt.kind === 'init.mp4') {
              const res = await fetchBinaryBuffer(virt.u, { timeout: 14000 });
              if (self._aborted) return;
              if (res.status < 200 || res.status >= 300 || !res.buffer) throw new Error('Init HTTP ' + res.status);
              const dec = decryptInitArrayBuffer(res.buffer);
              if (virt.tk) setTrackCrypto(virt.tk, dec.ivSize, dec.defaultKidHex);
              const st = makeStats(dec.buffer.byteLength, t0);
              self._virtualStats = st;
              callbacks.onSuccess({ url: url, data: dec.buffer }, st, context, null);
              return;
            }
            if (virt.kind === 'seg.m4s') {
              const res = await fetchBinaryBuffer(virt.u, { timeout: 16000 });
              const tNetEnd = (typeof performance !== 'undefined' && performance.now) ? performance.now() : Date.now();
              if (self._aborted) return;
              if (res.status < 200 || res.status >= 300 || !res.buffer) throw new Error('Seg HTTP ' + res.status);
              let outBuf = res.buffer;
              if (virt.k) {
                const km = parseClearKeyMap(virt.k);
                const tc = virt.tk ? getTrackCrypto(virt.tk) : null;
                const keyBytes = (tc && tc.kidHex && km.byKid[tc.kidHex]) || km.fallback;
                if (keyBytes) {
                  outBuf = decryptMediaArrayBuffer(res.buffer, keyBytes, tc ? tc.ivSize : 8);
                }
              }
              // Pass tNetEnd (captured BEFORE CPU AES decrypt) so hls.js ABR measures true network bandwidth & stays HD/FHD!
              const st = makeStats(outBuf.byteLength, t0, tNetEnd);
              self._virtualStats = st;
              callbacks.onSuccess({ url: url, data: outBuf }, st, context, null);
              return;
            }
            throw new Error('Unknown virtual DASH route: ' + virt.kind);
          } catch (err) {
            if (!self._aborted && callbacks && typeof callbacks.onError === 'function') {
              const st = makeStats(0, t0);
              self._virtualStats = st;
              callbacks.onError({ code: 502, text: (err && err.message) || 'DASH loader error' }, context, null, st);
            }
          }
        })();
        return;
      }

      const origSuccess = callbacks.onSuccess;
      const wrappedCallbacks = Object.assign({}, callbacks, {
        onSuccess: function (response, stats, ctx, networkDetails) {
          if (response && typeof response.data === 'string' && (response.data.indexOf('#EXT-X-STREAM-INF') >= 0 || response.data.indexOf('#EXT-X-MEDIA') >= 0)) {
            const baseMasterUrl = response.url || url;
            const cleaned = cleanMasterPlaylistForWebOS(response.data);
            const shouldProbe = enableSeg0Probe || /film4k|tiktokcdn|\/apng\//i.test(baseMasterUrl + ' ' + cleaned);
            if (shouldProbe) {
              (async function () {
                let finalText = cleaned;
                try {
                  finalText = await sanitizeMasterAudioByMapHealth(finalText, baseMasterUrl);
                  if (self._aborted) return;
                  finalText = await reorderMasterBySeg0Health(finalText, baseMasterUrl);
                } catch (e) {}
                if (self._aborted) return;
                const nextResp = finalText !== response.data ? Object.assign({}, response, { data: finalText }) : response;
                origSuccess(nextResp, stats, ctx, networkDetails);
              })();
              return;
            }
            if (cleaned !== response.data) {
              response = Object.assign({}, response, { data: cleaned });
            }
          } else if (response && (response.data instanceof ArrayBuffer || ArrayBuffer.isView(response.data))) {
            const rawBuf = response.data instanceof ArrayBuffer
              ? response.data
              : response.data.buffer.slice(response.data.byteOffset, response.data.byteOffset + response.data.byteLength);
            let contentRange = '';
            try {
              if (networkDetails && typeof networkDetails.getResponseHeader === 'function') {
                contentRange = networkDetails.getResponseHeader('Content-Range') || '';
              } else if (typeof self.getResponseHeader === 'function') {
                contentRange = self.getResponseHeader('Content-Range') || '';
              }
            } catch (e) {}
            const segUrl = (response && response.url) || url;
            const isMidRange = !!(ctx && Number(ctx.rangeStart) > 0);
            const res = unwrapPngArrayBuffer(rawBuf, {
              url: segUrl,
              isApng: isApngUrl(segUrl),
              isMidRange: isMidRange,
              contentRange: contentRange,
            });
            if (res.emptyStub) {
              if (typeof onEmptyStubUrl === 'function') {
                try { onEmptyStubUrl(segUrl, ctx); } catch (e) {}
              }
              if (typeof callbacks.onError === 'function') {
                callbacks.onError({ code: 502, text: 'Empty PNG stub segment' }, ctx, networkDetails, stats);
                return;
              }
            }
            if (typeof onSegmentLoaded === 'function') {
              try { onSegmentLoaded(segUrl, ctx); } catch (e) {}
            }
            if (res.unwrapped) {
              response = Object.assign({}, response, { data: res.buffer });
            }
          }
          origSuccess(response, stats, ctx, networkDetails);
        },
      });
      this.delegate.load(context, config, wrappedCallbacks);
    }

    abort() {
      this._aborted = true;
      if (this.delegate && typeof this.delegate.abort === 'function') this.delegate.abort();
    }

    destroy() {
      this._aborted = true;
      this.context = null;
      if (this.delegate && typeof this.delegate.destroy === 'function') this.delegate.destroy();
    }
  };
}

function isDashChannel(channel, url) {
  const mt = String((channel && channel.manifestType) || '').toLowerCase();
  if (mt === 'mpd' || mt === 'dash') return true;
  if (channel && channel.clearKeyHex) return true;
  const u = String(url || '').toLowerCase();
  return u.indexOf('.mpd') >= 0 || u.indexOf('/mpd.php') >= 0 || u.indexOf('dash_drm') >= 0;
}

function extractOkruId(rawUrl) {
  try {
    const u = new URL(rawUrl);
    const host = (u.host || '').toLowerCase();
    const path = (u.pathname || '').toLowerCase();
    if (path === '/hl') {
      const mid = (u.searchParams.get('id') || '').trim();
      if (/^\d{5,20}$/.test(mid)) return mid;
    }
    if (host === 'ok.ru' || host.slice(-6) === '.ok.ru') {
      const m = /^\/(?:video|videoembed)\/(\d{5,20})(?:\/|$)/i.exec(path);
      if (m && m[1]) return m[1];
    }
  } catch (e) {}
  return '';
}

function pickOkruBestMp4(videos) {
  if (!Array.isArray(videos) || !videos.length) return '';
  const rank = { full: 6, hd: 5, sd: 4, low: 3, lowest: 2, mobile: 1 };
  let bestUrl = '';
  let bestScore = -1;
  for (let i = 0; i < videos.length; i++) {
    const v = videos[i];
    if (!v || !v.url || !/^https?:\/\//.test(v.url)) continue;
    const sc = rank[String(v.name || '').toLowerCase()] || 0;
    if (sc > bestScore) {
      bestScore = sc;
      bestUrl = v.url;
    }
  }
  return bestUrl;
}

export async function resolveOkruHighlight(rawUrl, httpFn) {
  const reqFn = httpFn || httpRequest;
  const mid = extractOkruId(rawUrl);
  if (!mid) return null;
  const cacheKey = 'okru:' + mid;
  const cached = getCachedResolvedStream(cacheKey);
  if (cached && cached.url) return cached;
  const isWorkerHl = /\/hl\?id=/i.test(String(rawUrl || ''));
  try {
    const r = await reqFn('POST', 'https://ok.ru/dk?cmd=videoPlayerMetadata&mid=' + mid, { timeout: 4000 });
    if (r.status === 200) {
      const obj = JSON.parse(r.text);
      const hls = obj.hlsManifestUrl || obj.hlsMasterPlaylistUrl || obj.ondemandHls || '';
      if (/^https?:\/\//.test(hls)) {
        const res = { url: hls, isHls: true };
        setCachedResolvedStream(cacheKey, res);
        return res;
      }
      const mp4 = pickOkruBestMp4(obj.videos);
      if (mp4) {
        const res = { url: mp4, isHls: false, skipProbe: true };
        setCachedResolvedStream(cacheKey, res);
        return res;
      }
    }
  } catch (e) {}
  if (isWorkerHl) {
    // Fast failover straight to Worker /hl?id= proxy without blocking 8s on ok.ru/videoembed
    return { url: rawUrl, isHls: false, skipProbe: true };
  }
  try {
    const r2 = await httpRequest('GET', 'https://ok.ru/videoembed/' + mid, { timeout: 4000 });
    if (r2.status === 200 && r2.text) {
      const m = /data-options="([^"]+)"/i.exec(r2.text);
      if (m && m[1]) {
        const unesc = m[1].replace(/&quot;/g, '"').replace(/&amp;/g, '&');
        const opts = JSON.parse(unesc);
        const meta = opts && opts.flashvars && opts.flashvars.metadata ? JSON.parse(opts.flashvars.metadata) : null;
        if (meta) {
          const hls = meta.hlsManifestUrl || meta.hlsMasterPlaylistUrl || meta.ondemandHls || '';
          if (/^https?:\/\//.test(hls)) {
            const res = { url: hls, isHls: true };
            setCachedResolvedStream(cacheKey, res);
            return res;
          }
          const mp4 = pickOkruBestMp4(meta.videos);
          if (mp4) {
            const res = { url: mp4, isHls: false, skipProbe: true };
            setCachedResolvedStream(cacheKey, res);
            return res;
          }
        }
      }
    }
  } catch (e) {}
  return null;
}

function probeAmbiguousStream(rawUrl) {
  return new Promise(function (resolve) {
    let settled = false;
    const done = function (res) {
      if (settled) return;
      settled = true;
      try { xhr.abort(); } catch (e) {}
      resolve(res);
    };
    const xhr = new XMLHttpRequest();
    xhr.open('GET', rawUrl, true);
    xhr.timeout = 7000;
    xhr.onreadystatechange = function () {
      if (xhr.readyState >= 2) {
        const finalUrl = xhr.responseURL || rawUrl;
        let ct = '';
        try { ct = (xhr.getResponseHeader('Content-Type') || '').toLowerCase(); } catch (e) {}
        if (ct.indexOf('dash+xml') >= 0 || /\.mpd($|\?)/i.test(finalUrl)) {
          done({ kind: 'dash', finalUrl: finalUrl });
          return;
        }
        if (ct.indexOf('mpegurl') >= 0 || /\.m3u8($|\?)/i.test(finalUrl)) {
          done({ kind: 'hls', finalUrl: finalUrl });
          return;
        }
        if (ct.indexOf('video/mp4') >= 0 || ct.indexOf('audio/mpeg') >= 0 || ct.indexOf('audio/aac') >= 0 || ct.indexOf('audio/mp4') >= 0) {
          done({ kind: 'direct', finalUrl: finalUrl });
          return;
        }
      }
      if (xhr.readyState === 3 || xhr.readyState === 4) {
        const head = String(xhr.responseText || '').slice(0, 256).trim();
        const finalUrl = xhr.responseURL || rawUrl;
        if (head.indexOf('#EXTM3U') === 0) done({ kind: 'hls', finalUrl: finalUrl });
        else if (head.indexOf('<MPD') >= 0 || (head.indexOf('<?xml') === 0 && head.indexOf('MPD') >= 0)) done({ kind: 'dash', finalUrl: finalUrl });
        else if (xhr.readyState === 4) done({ kind: 'other', finalUrl: finalUrl });
      }
    };
    xhr.onerror = function () { done(null); };
    xhr.ontimeout = function () { done(null); };
    try { xhr.send(null); } catch (e) { done(null); }
  });
}

export class WebOSDualPlayer {
  constructor(videoEl, ytIframeEl, callbacks) {
    this.videoEl = videoEl;
    this.ytIframeEl = ytIframeEl;
    this.embedStageEl = document.getElementById('embed-stage');
    this.embedIframeEl = document.getElementById('embed-iframe');
    this.embedCurtainEl = document.getElementById('embed-curtain');
    this.cb = callbacks || {};
    this.hls = null;
    this.engine = 'hls'; // 'hls' | 'native' | 'youtube' | 'embed3d'
    this.isPlaying = false;
    this.speedIndex = 2;
    this.speeds = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0];
    this.scaleIndex = 0;
    this.scaleModes = [
      { id: 'fit', shortLabel: 'Vừa', toastLabel: 'Tỷ lệ: Vừa màn hình', cssClass: 'scale-fit' },
      { id: 'fill', shortLabel: 'Full', toastLabel: 'Tỷ lệ: Toàn màn hình (Lấp đầy)', cssClass: 'scale-fill' },
      { id: 'stretch', shortLabel: 'Đầy', toastLabel: 'Tỷ lệ: Kéo giãn đầy khung', cssClass: 'scale-stretch' },
    ];
    this.currentRawUrl = '';
    this.currentStreamUrl = '';
    this.currentMeta = null;
    this.currentIsDash = false;
    this.currentIsFilm4k = false;
    this.currentNeedsPngUnwrap = false;
    this.fallbackEmbedUrl = '';
    this.embedServers = [];
    this.embedSelectedType = '';
    this.preferredServerType = '';
    this.embedCurtainTimer = null;
    this.ytVideoId = '';
    this.ytLevels = [];
    this.ytSelectedQuality = 'auto';
    this.ytCurrentQuality = '';
    this.ytCaptionsEnabled = false;
    this.resumeRestored = false;
    this.saveTimer = null;
    this.waitingTimer = null;
    this.freezeTimer = null;
    this._freezeLastTime = -1;
    this._freezeLastFrames = -1;
    this._freezeStallTicks = 0;
    this._freezeStage = 0;
    this._bufferingActive = false;
    this.state = PLAYER_STATES.IDLE;
    this.playerState = PLAYER_STATES.IDLE;
    this.loadWatchdogTimer = null;
    this.embedBlockedTimer = null;
    this.userSubtitleChoiceMade = false;
    this._lastVideoTime = -1;
    this._emptyStubUrls = {};
    this._stubSkipCount = 0;
    this._stubTimestamps = [];
    this._segTimestamps = [];
    this._film4kDegradedEmitted = false;
    this.netRetries = 0;
    this.mediaRetries = 0;
    this.playSeq = 0;
    this.bindVideoEvents();
    this.bindExternalMessages();
  }

  setState(nextState, statusMsg) {
    if (statusMsg) this.emit('statusText', statusMsg);
    if (this.state === nextState) return;
    this.state = nextState;
    this.playerState = nextState;
    this.emit('state', nextState);
    if (nextState === PLAYER_STATES.PLAYING || nextState === PLAYER_STATES.IDLE || nextState === PLAYER_STATES.ERROR) {
      this.clearLoadWatchdog();
      this.setBuffering(false);
    } else if (nextState === PLAYER_STATES.RESOLVING || nextState === PLAYER_STATES.LOADING || nextState === PLAYER_STATES.BUFFERING) {
      this.setBuffering(true);
    }
  }

  clearLoadWatchdog() {
    if (this.loadWatchdogTimer) {
      clearTimeout(this.loadWatchdogTimer);
      this.loadWatchdogTimer = null;
    }
  }

  startLoadWatchdog(timeoutMs) {
    this.clearLoadWatchdog();
    const mySeq = this.playSeq;
    const self = this;
    this.loadWatchdogTimer = setTimeout(function () {
      self.loadWatchdogTimer = null;
      if (mySeq !== self.playSeq) return;
      if (self.state === PLAYER_STATES.PLAYING || self.state === PLAYER_STATES.IDLE || self.state === PLAYER_STATES.ERROR) return;
      if (!self.fallbackTried && !self.currentIsDash && !self.currentNeedsPngUnwrap && self.engine === 'hls') {
        self.play(self.currentMeta, self.currentRawUrl, 'native', true);
      } else if (!self.fallbackTried && self.engine === 'native' && window.Hls && window.Hls.isSupported()) {
        self.play(self.currentMeta, self.currentRawUrl, 'hls', true);
      }
    }, timeoutMs || LOAD_WATCHDOG_MS);
  }

  setBuffering(flag) {
    const next = !!flag;
    if (!next && this.waitingTimer) {
      clearTimeout(this.waitingTimer);
      this.waitingTimer = null;
    }
    if (this._bufferingActive === next) return;
    this._bufferingActive = next;
    this.emit('buffering', next);
  }

  bindExternalMessages() {
    const self = this;
    window.addEventListener('message', function (ev) {
      const d = ev && ev.data;
      if (!d) return;
      if (self.engine === 'youtube' && d.lxbYt) {
        if (d.type === 'ready') {
          self.setBuffering(false);
          if (!self.isPlaying) { self.isPlaying = true; self.emit('playstate', true); }
        } else if (d.type === 'playing') {
          self.setBuffering(false);
          self.emit('error', '');
          if (!self.isPlaying) { self.isPlaying = true; self.emit('playstate', true); }
        } else if (d.type === 'paused') {
          if (self.isPlaying) { self.isPlaying = false; self.emit('playstate', false); }
        } else if (d.type === 'ended') {
          if (self.isPlaying) { self.isPlaying = false; self.emit('playstate', false); }
          self.emit('ended');
        } else if (d.type === 'captionsState') {
          self.ytCaptionsEnabled = !!d.enabled;
          self.emit('tracksChanged');
        } else if (d.type === 'qualities') {
          if (Array.isArray(d.levels) && d.levels.length) self.ytLevels = d.levels;
          if (d.current) self.ytCurrentQuality = String(d.current);
          self.emit('qualityLabel', self.getActiveQualityShortLabel());
        } else if (d.type === 'qualityChanged') {
          if (d.current) self.ytCurrentQuality = String(d.current);
          self.emit('qualityLabel', self.getActiveQualityShortLabel());
        } else if (d.type === 'time') {
          const nextPlaying = !!d.playing;
          if (nextPlaying !== self.isPlaying) { self.isPlaying = nextPlaying; self.emit('playstate', nextPlaying); }
          self.emit('time', { current: Number(d.current) || 0, duration: Number(d.duration) || 0 });
        } else if (d.type === 'error') {
          self.setBuffering(false);
          self.emit('error', 'Không phát được video YouTube (mã lỗi ' + (d.code || '?') + ').');
        }
        return;
      }
      if (self.engine === 'embed3d' && d.luxubu3d === 'state') {
        if (self.embedCurtainEl && (Number(d.rs) >= 2 || Number(d.t) > 0.1 || d.verifyVisible)) {
          self.embedCurtainEl.classList.add('hidden');
        }
        self.setBuffering(!!d.buffering);
        const playing = !d.paused && !d.ended;
        if (playing !== self.isPlaying) { self.isPlaying = playing; self.emit('playstate', playing); }
        if (Number(d.d) > 0) {
          self.emit('time', { current: Number(d.t) || 0, duration: Number(d.d) || 0 });
        }
        if (Number(d.vh) > 0) {
          self.emit('qualityLabel', formatQualityBadge(Number(d.vh)));
        }
        if (d.ended) self.emit('ended');
      }
    });
  }

  postYtCmd(msg) {
    try {
      if (this.ytIframeEl && this.ytIframeEl.contentWindow) {
        this.ytIframeEl.contentWindow.postMessage(msg, '*');
      }
    } catch (e) {}
  }

  postEmbedCmd(cmd, val) {
    try {
      if (this.embedIframeEl && this.embedIframeEl.contentWindow) {
        this.embedIframeEl.contentWindow.postMessage({ luxubu3d: 'cmd', cmd: cmd, val: val }, '*');
      }
    } catch (e) {}
  }

  bindVideoEvents() {
    const v = this.videoEl;
    const self = this;
    const isVideoEngine = function () { return self.engine === 'hls' || self.engine === 'native'; };

    v.addEventListener('playing', function () {
      if (!isVideoEngine()) return;
      self.setState(PLAYER_STATES.PLAYING);
      self.emit('error', '');
      if (!self.isPlaying) {
        self.isPlaying = true;
        self.emit('playstate', true);
      }
      self.emit('qualityLabel', self.getActiveQualityShortLabel());
    });
    v.addEventListener('canplay', function () {
      if (!isVideoEngine()) return;
      if (!v.paused && v.readyState >= 2) self.setState(PLAYER_STATES.PLAYING);
    });
    v.addEventListener('canplaythrough', function () {
      if (!isVideoEngine()) return;
      if (!v.paused) self.setState(PLAYER_STATES.PLAYING);
    });
    v.addEventListener('pause', function () {
      if (!isVideoEngine()) return;
      if (self.isPlaying) {
        self.isPlaying = false;
        self.emit('playstate', false);
      }
    });
    v.addEventListener('waiting', function () {
      if (!isVideoEngine()) return;
      if (self.waitingTimer) clearTimeout(self.waitingTimer);
      self.waitingTimer = setTimeout(function () {
        self.waitingTimer = null;
        if (isVideoEngine() && !v.paused && v.readyState < 3 && self.state !== PLAYER_STATES.ERROR) {
          self.setState(PLAYER_STATES.BUFFERING);
        }
      }, 450);
    });
    v.addEventListener('loadedmetadata', function () {
      if (!isVideoEngine()) return;
      self.tryRestoreResume();
      if (self.engine === 'native') {
        self.autoSelectNativeVietnameseSubtitle();
      }
      self.emit('tracksChanged');
      self.emit('qualityLabel', self.getActiveQualityShortLabel());
    });
    try {
      if (v.textTracks && typeof v.textTracks.addEventListener === 'function') {
        v.textTracks.addEventListener('addtrack', function () {
          if (self.engine === 'native') self.autoSelectNativeVietnameseSubtitle();
          self.emit('tracksChanged');
        });
        v.textTracks.addEventListener('change', function () { self.emit('tracksChanged'); });
      }
      if (v.audioTracks && typeof v.audioTracks.addEventListener === 'function') {
        v.audioTracks.addEventListener('addtrack', function () { self.emit('tracksChanged'); });
        v.audioTracks.addEventListener('change', function () { self.emit('tracksChanged'); });
      }
    } catch (e) {}
    v.addEventListener('resize', function () {
      if (isVideoEngine()) self.emit('qualityLabel', self.getActiveQualityShortLabel());
    });
    v.addEventListener('timeupdate', function () {
      if (isVideoEngine()) {
        const cur = v.currentTime || 0;
        if (Math.abs(cur - self._lastVideoTime) >= 0.05) {
          self._lastVideoTime = cur;
          if (!v.paused) self.setState(PLAYER_STATES.PLAYING);
        }
        self.emit('time', { current: cur, duration: Number.isFinite(v.duration) ? v.duration : 0 });
      }
    });
    v.addEventListener('ended', function () {
      if (!isVideoEngine()) return;
      self.saveCurrentProgress();
      self.emit('ended');
    });
    v.addEventListener('error', function () {
      if (!isVideoEngine()) return;
      if (self.engine === 'hls' && self.hls) return;
      if (!self.currentStreamUrl) return;
      self.setBuffering(false);
      if (self.fallbackEmbedUrl) {
        const fb = self.fallbackEmbedUrl;
        self.fallbackEmbedUrl = '';
        self.engine = 'embed3d';
        self.emit('engine', 'embed3d');
        self.startEmbed3d(fb);
        return;
      }
      if (self.engine === 'native' && window.Hls && window.Hls.isSupported() && !self.fallbackTried) {
        self.play(self.currentMeta, self.currentRawUrl, 'hls', true);
        return;
      }
      self.emit('error', 'Không phát được video trên trình phát ' + (self.engine === 'native' ? 'LG Native TV' : 'HTML5/HLS') + '.');
    });
  }

  emit(event, payload) {
    if (this.cb && typeof this.cb[event] === 'function') this.cb[event](payload);
  }

  recordSegmentHealth(isStub) {
    const nowMs = Date.now();
    const cutoff = nowMs - STUB_WINDOW_MS;
    this._segTimestamps.push(nowMs);
    if (isStub) this._stubTimestamps.push(nowMs);
    while (this._segTimestamps.length && this._segTimestamps[0] < cutoff) this._segTimestamps.shift();
    while (this._stubTimestamps.length && this._stubTimestamps[0] < cutoff) this._stubTimestamps.shift();
    const stubCount = this._stubTimestamps.length;
    const totalCount = this._segTimestamps.length;
    const ratio = totalCount > 0 ? (stubCount / totalCount) : 0;
    if (!this._film4kDegradedEmitted && this.currentIsFilm4k && (stubCount > 2 || (totalCount >= 5 && ratio > 0.15))) {
      this._film4kDegradedEmitted = true;
      this.emit('film4kDegraded', { stubs: stubCount, total: totalCount, ratio: ratio });
    }
  }

  // Silent 2-stage video frame-freeze watchdog (ZERO technical toasts!)
  startFreezeWatchdog() {
    if (this.freezeTimer) { clearInterval(this.freezeTimer); this.freezeTimer = null; }
    this._freezeLastTime = -1;
    this._freezeLastFrames = -1;
    this._freezeStallTicks = 0;
    this._freezeStage = 0;
    const self = this;
    this.freezeTimer = setInterval(function () {
      if (self.engine !== 'hls' && self.engine !== 'native') return;
      const v = self.videoEl;
      if (!v || v.paused || v.ended || v.readyState < 2 || v.videoWidth <= 0) {
        self._freezeStallTicks = 0;
        return;
      }
      let frames = -1;
      try {
        if (typeof v.getVideoPlaybackQuality === 'function') {
          const q = v.getVideoPlaybackQuality();
          if (q && typeof q.totalVideoFrames === 'number') frames = q.totalVideoFrames;
        } else if (typeof v.webkitDecodedFrameCount === 'number') {
          frames = v.webkitDecodedFrameCount;
        }
      } catch (e) {}
      if (frames < 0) return;
      const cur = Number(v.currentTime) || 0;
      const dur = Number(v.duration) || 0;
      if (self._freezeLastTime < 0) {
        self._freezeLastTime = cur;
        self._freezeLastFrames = frames;
        return;
      }
      const timeAdvanced = (cur - self._freezeLastTime) >= 0.35;
      const framesFrozen = frames === self._freezeLastFrames;
      if (timeAdvanced && framesFrozen) {
        self._freezeStallTicks++;
        if (self._freezeStallTicks >= 3) {
          self._freezeStallTicks = 0;
          if (self._freezeStage === 0) {
            self._freezeStage = 1;
            const target1 = dur > 2 ? Math.min(dur - 0.8, cur + 1.2) : (cur + 1.2);
            try {
              v.currentTime = target1;
              if (self.hls) self.hls.startLoad(target1);
            } catch (e) {}
          } else {
            self._freezeStage = 0;
            let nextBoundary = cur + 4.5;
            try {
              if (self.hls && Array.isArray(self.hls.levels)) {
                const lvl = self.hls.levels[self.hls.currentLevel >= 0 ? self.hls.currentLevel : 0];
                const frags = lvl && lvl.details && Array.isArray(lvl.details.fragments) ? lvl.details.fragments : [];
                for (let fi = 0; fi < frags.length; fi++) {
                  const fStart = Number(frags[fi].start) || 0;
                  if (fStart > cur + 0.5) {
                    nextBoundary = fStart + 0.12;
                    break;
                  }
                }
              }
              if (dur > 2) nextBoundary = Math.min(dur - 0.8, nextBoundary);
              v.currentTime = nextBoundary;
              if (self.hls) {
                self.hls.startLoad(nextBoundary);
                self.hls.recoverMediaError();
              }
            } catch (e) {}
          }
        }
      } else {
        if (frames > self._freezeLastFrames) {
          self._freezeStallTicks = 0;
          self._freezeStage = 0;
        }
      }
      self._freezeLastTime = cur;
      self._freezeLastFrames = frames;
    }, 1000);
  }

  async resolvePlayableUrl(rawUrl, requestedServerType, meta) {
    const info = meta || this.currentMeta || {};
    if (isHh3dEpUrl(rawUrl) || isHh3dWatchUrl(rawUrl)) {
      const res = await resolveHh3dEmbed(rawUrl, requestedServerType || this.preferredServerType || '');
      this.embedServers = Array.isArray(res.servers) ? res.servers : [];
      this.embedSelectedType = res.selectedType || '';
      if (res.m3u8Url) {
        return { url: res.m3u8Url, isHls: true, fallbackEmbedUrl: res.embedUrl || '' };
      }
      if (res.embedUrl && !isTizenBlockedEmbedHost(res.embedUrl)) {
        const extracted = await tryExtractDirectM3u8FromEmbed(res.embedUrl);
        if (extracted) return { url: extracted, isHls: true, fallbackEmbedUrl: res.embedUrl };
      }
      // Tier 3 (Task 1): Cross-source Direct-HLS resolution for webOS file:// blocked embeds (streamfree.vip)
      const crossHls = await resolveDirectHlsFallbackForEmbed({
        title: info.title || info.name || info.movieTitle || '',
        epName: info.epName || '',
        rawUrl: rawUrl,
        serverType: this.embedSelectedType || requestedServerType || '',
        kind: 'hh3d',
      });
      if (crossHls && crossHls.url) {
        return { url: crossHls.url, isHls: true, fallbackEmbedUrl: res.embedUrl || '' };
      }
      if (res.embedUrl) {
        return { url: res.embedUrl, isEmbed3d: true };
      }
      throw new Error(res.error || 'Không lấy được luồng phát 3D.');
    }
    if (isNguoncEpUrl(rawUrl) || isNguoncWatchUrl(rawUrl)) {
      const res = await resolveNguoncEmbed(rawUrl, requestedServerType || this.preferredServerType || '');
      this.embedServers = Array.isArray(res.servers) ? res.servers : [];
      this.embedSelectedType = res.selectedType || '';
      if (res.m3u8Url) {
        return { url: res.m3u8Url, isHls: true, fallbackEmbedUrl: res.embedUrl || '' };
      }
      if (res.embedUrl && !isTizenBlockedEmbedHost(res.embedUrl)) {
        const extracted = await tryExtractDirectM3u8FromEmbed(res.embedUrl);
        if (extracted) return { url: extracted, isHls: true, fallbackEmbedUrl: res.embedUrl };
      }
      // Tier 3 (Task 1): Cross-source Direct-HLS resolution for Cinema 8 blocked embeds (streamc.xyz)
      const crossHls = await resolveDirectHlsFallbackForEmbed({
        title: info.title || info.name || info.movieTitle || '',
        epName: info.epName || '',
        rawUrl: rawUrl,
        serverType: this.embedSelectedType || requestedServerType || '',
        kind: 'nguonc',
      });
      if (crossHls && crossHls.url) {
        return { url: crossHls.url, isHls: true, fallbackEmbedUrl: res.embedUrl || '' };
      }
      if (res.embedUrl) {
        return { url: res.embedUrl, isEmbed3d: true };
      }
      throw new Error(res.error || 'Không lấy được luồng phát Rạp 8.');
    }

    const okRes = await resolveOkruHighlight(rawUrl);
    if (okRes && okRes.url) return okRes;

    try {
      const u = new URL(rawUrl);
      if (isBackendHost(u.host)) {
        if (u.pathname === '/getlink/extra-play.m3u8' && u.searchParams.get('provider') === 'film4k' && u.searchParams.get('slug')) {
          const slug = u.searchParams.get('slug');
          const ep = u.searchParams.get('ep') || 'first';
          const watch = await fetchFilm4kWatch(slug, false);
          return { url: (ep === 'first' ? watch.firstUrl : (watch.links[ep] || watch.firstUrl)) || rawUrl, isHls: true };
        }
        return { url: 'https://' + getActiveHost() + u.pathname + (u.search || ''), isHls: false };
      }
    } catch (e) {}
    return { url: rawUrl, isHls: false };
  }

  chooseEngine(channel, streamUrl, isDash, forceEngine) {
    if (isDash) return 'hls';
    if (forceEngine === 'native') return 'native';
    if (forceEngine === 'hls') return 'hls';
    const pref = getEnginePref();
    if (pref === 'native') return 'native';
    if (pref === 'hls') return 'hls';
    const low = String(streamUrl || '').toLowerCase();
    const needsPngUnwrap = low.indexOf('film4k') >= 0 || low.indexOf('vsmov') >= 0 || low.indexOf('tiktokcdn') >= 0 || low.indexOf('/apng/') >= 0;
    if (needsPngUnwrap) return 'hls';
    const isCinemaStream = low.indexOf('kvp') >= 0 || low.indexOf('phim1280') >= 0 || low.indexOf('nguonphim') >= 0 || low.indexOf('streamvsmov') >= 0 || low.indexOf('extra-play.m3u8') >= 0 || low.indexOf('vsmov-play.m3u8') >= 0;
    if (isCinemaStream) return 'hls';
    if (channel && (channel.episodesUrl || channel.searchProvider || channel.isHh3d || channel.isNguonc)) return 'hls';
    if (/\.(mp4|m4v|mov|mp3|aac|m4a)($|\?)/i.test(streamUrl)) return 'native';
    return 'hls';
  }

  async play(channel, rawUrl, forceEngine, isFallback, requestedServerType) {
    const mySeq = ++this.playSeq;
    const keepPrefServer = requestedServerType !== undefined ? requestedServerType : this.preferredServerType;
    this.stop();
    this.preferredServerType = keepPrefServer || '';
    this.fallbackTried = !!isFallback;
    this.currentRawUrl = rawUrl;
    this.currentMeta = channel;
    this.currentIsDash = false;
    this.currentIsFilm4k = isFilm4kRelated(channel, rawUrl, '');
    this.currentNeedsPngUnwrap = false;
    this.fallbackEmbedUrl = '';
    this.embedServers = [];
    this.embedSelectedType = '';
    this.clearExternalSubtitles();
    this.resumeRestored = false;
    this.speedIndex = 2;
    this.netRetries = 0;
    this.mediaRetries = 0;
    this._emptyStubUrls = {};
    this._stubSkipCount = 0;
    this._stubTimestamps = [];
    this._segTimestamps = [];
    this._film4kDegradedEmitted = false;
    this._lastVideoTime = -1;
    this.ytVideoId = '';
    this.ytLevels = [];
    this.ytSelectedQuality = 'auto';
    this.ytCurrentQuality = '';
    this.ytCaptionsEnabled = false;
    this.userSubtitleChoiceMade = false;
    this.setState(PLAYER_STATES.RESOLVING);
    this.emit('error', '');
    this.emit('qualityLabel', 'Auto');

    const ytId = extractYoutubeId(rawUrl);
    if (ytId) {
      this.engine = 'youtube';
      this.ytVideoId = ytId;
      this.setState(PLAYER_STATES.LOADING);
      this.emit('engine', 'youtube');
      this.startYoutube(ytId);
      return;
    }

    let streamUrl = rawUrl;
    let resolvedHlsHint = false;
    let resolvedIsEmbed = false;
    let resolvedSkipProbe = false;
    try {
      const resolved = await this.resolvePlayableUrl(rawUrl, requestedServerType, channel);
      streamUrl = (resolved && resolved.url) || rawUrl;
      resolvedHlsHint = !!(resolved && resolved.isHls);
      resolvedIsEmbed = !!(resolved && resolved.isEmbed3d);
      resolvedSkipProbe = !!(resolved && resolved.skipProbe);
      this.fallbackEmbedUrl = (resolved && resolved.fallbackEmbedUrl) || '';
    } catch (e) {
      if (mySeq !== this.playSeq) return;
      this.setState(PLAYER_STATES.ERROR);
      this.emit('error', 'Không lấy được link phát: ' + (e.message || e));
      return;
    }
    if (mySeq !== this.playSeq) return;

    if (resolvedIsEmbed) {
      this.engine = 'embed3d';
      this.currentStreamUrl = streamUrl;
      this.setState(PLAYER_STATES.LOADING);
      this.emit('engine', 'embed3d');
      this.emit('tracksChanged');
      this.startEmbed3d(streamUrl);
      return;
    }

    let dashMode = isDashChannel(channel, streamUrl);
    let forcedHls = resolvedHlsHint || /\.m3u8($|\?)/i.test(streamUrl) || streamUrl.indexOf('/getlink/') >= 0 || streamUrl.indexOf('m3u8') >= 0;
    const isDirectExt = /\.(mp4|m4v|mov|mp3|aac|m4a)($|\?)/i.test(streamUrl);
    let probeBlockedCors = false;

    if (!dashMode && !forcedHls && !isDirectExt && !resolvedSkipProbe && forceEngine !== 'native') {
      const probed = await probeAmbiguousStream(streamUrl);
      if (mySeq !== this.playSeq) return;
      if (probed) {
        if (probed.kind === 'dash') {
          dashMode = true;
          streamUrl = probed.finalUrl;
        } else if (probed.kind === 'hls') {
          forcedHls = true;
          streamUrl = probed.finalUrl;
        } else if (probed.kind === 'direct') {
          streamUrl = probed.finalUrl;
        }
      } else {
        probeBlockedCors = true;
      }
    }

    this.currentStreamUrl = streamUrl;
    this.currentIsDash = dashMode;
    this.currentIsFilm4k = isFilm4kRelated(channel, rawUrl, streamUrl);
    const lowStream = String(streamUrl || '').toLowerCase() + ' ' + String(rawUrl || '').toLowerCase();
    this.currentNeedsPngUnwrap = this.currentIsFilm4k || lowStream.indexOf('vsmov') >= 0 || lowStream.indexOf('tiktokcdn') >= 0 || lowStream.indexOf('/apng/') >= 0 || lowStream.indexOf('provider=cobe') >= 0;
    this.engine = probeBlockedCors && !forceEngine && !this.currentNeedsPngUnwrap
      ? 'native'
      : this.chooseEngine(channel, streamUrl, dashMode, forceEngine);
    this.setState(PLAYER_STATES.LOADING);
    this.emit('engine', dashMode ? 'dash' : this.engine);

    if (this.engine === 'native') {
      this.startNativeVideo(streamUrl);
    } else if (dashMode) {
      const virtMaster = makeDashVirtualUrl('master.m3u8', {
        u: streamUrl,
        k: (channel && channel.clearKeyHex) || '',
      });
      this.startHlsJs(virtMaster, true);
    } else {
      this.startHlsJs(streamUrl, forcedHls);
    }
    this.startLoadWatchdog(LOAD_WATCHDOG_MS);

    const extSubUrl = (channel && (channel.subtitleUrl || channel.subUrl)) || '';
    if (extSubUrl && (this.engine === 'hls' || this.engine === 'native')) {
      this.attachExternalSubtitle(extSubUrl, (channel && channel.subtitleLabel) || 'Phụ đề VN', true);
    }

    const self = this;
    this.saveTimer = setInterval(function () { self.saveCurrentProgress(); }, 10000);
  }

  hideEmbedStage() {
    if (this.embedCurtainTimer) { clearTimeout(this.embedCurtainTimer); this.embedCurtainTimer = null; }
    if (this.embedBlockedTimer) { clearTimeout(this.embedBlockedTimer); this.embedBlockedTimer = null; }
    if (this.embedIframeEl) {
      try { this.embedIframeEl.onload = null; this.embedIframeEl.src = 'about:blank'; } catch (e) {}
    }
    if (this.embedStageEl) this.embedStageEl.classList.add('hidden');
    if (this.embedCurtainEl) this.embedCurtainEl.classList.remove('hidden');
  }

  startEmbed3d(embedUrl) {
    this.videoEl.classList.add('hidden');
    if (this.ytIframeEl) {
      this.ytIframeEl.classList.add('hidden');
      this.ytIframeEl.src = 'about:blank';
    }
    if (!this.embedStageEl || !this.embedIframeEl) {
      this.setState(PLAYER_STATES.ERROR);
      this.emit('error', 'Khung phát Embed 3D chưa sẵn sàng.');
      return;
    }
    const self = this;
    const mySeq = this.playSeq;
    const blockedHost = isTizenBlockedEmbedHost(embedUrl);
    this.embedStageEl.classList.remove('hidden');
    if (this.embedCurtainEl) this.embedCurtainEl.classList.remove('hidden');
    this.applyScaleMode();
    this.isPlaying = true;
    this.emit('playstate', true);

    const revealCurtain = function () {
      if (self.engine !== 'embed3d' || mySeq !== self.playSeq) return;
      self.setState(PLAYER_STATES.PLAYING);
      if (self.embedCurtainEl) self.embedCurtainEl.classList.add('hidden');
    };
    this.embedIframeEl.onload = function () {
      if (self.embedCurtainTimer) clearTimeout(self.embedCurtainTimer);
      self.embedCurtainTimer = setTimeout(revealCurtain, 750);
    };
    this.embedCurtainTimer = setTimeout(revealCurtain, 4500);
    if (blockedHost) {
      this.embedBlockedTimer = setTimeout(function () {
        if (self.engine !== 'embed3d' || mySeq !== self.playSeq) return;
        self.setState(PLAYER_STATES.ERROR);
        self.emit('error', 'Máy chủ nguồn chặn phát trực tiếp trên TV LG. Hãy bấm "Chuyển sang bản ở Rạp 1–6" hoặc thử lại.');
      }, EMBED_BLOCKED_TIMEOUT_MS);
    }
    this.embedIframeEl.src = embedUrl;
    this.emit('qualityLabel', this.getActiveQualityShortLabel());
  }

  startYoutube(videoId) {
    this.hideEmbedStage();
    this.videoEl.classList.add('hidden');
    if (this.ytIframeEl) {
      this.ytIframeEl.classList.remove('hidden');
      this.applyScaleMode();
      this.ytIframeEl.src = YT_PLAYER_ORIGIN + '/yt-player.html?v=' + encodeURIComponent(videoId) + '&controls=0';
    }
  }

  startNativeVideo(streamUrl) {
    this.hideEmbedStage();
    if (this.ytIframeEl) {
      this.ytIframeEl.classList.add('hidden');
      this.ytIframeEl.src = 'about:blank';
    }
    this.videoEl.classList.remove('hidden');
    this.applyScaleMode();
    const v = this.videoEl;
    v.src = streamUrl;
    v.playbackRate = this.speeds[this.speedIndex];
    v.load();
    v.play().catch(function () {});
    this.startFreezeWatchdog();
  }

  startHlsJs(streamUrl, forceHlsMode) {
    this.hideEmbedStage();
    if (this.ytIframeEl) {
      this.ytIframeEl.classList.add('hidden');
      this.ytIframeEl.src = 'about:blank';
    }
    this.videoEl.classList.remove('hidden');
    this.applyScaleMode();
    const v = this.videoEl;
    const self = this;

    const HlsCtor = window.Hls;
    const isHls = !!forceHlsMode || /\.m3u8($|\?)/i.test(streamUrl) || streamUrl.indexOf('/getlink/') >= 0 || streamUrl.indexOf('m3u8') >= 0;
    const isFilm4kStream = this.currentIsFilm4k || isFilm4kRelated(this.currentMeta, this.currentRawUrl, streamUrl);

    if (HlsCtor && HlsCtor.isSupported() && isHls) {
      const CustomLoader = createUnifiedLoaderClass(HlsCtor.DefaultConfig.loader, {
        enableSeg0Probe: isFilm4kStream,
        onEmptyStubUrl: function (stubUrl) {
          if (stubUrl) self._emptyStubUrls[stubUrl] = true;
          self.recordSegmentHealth(true);
        },
        onSegmentLoaded: function () {
          self.recordSegmentHealth(false);
        },
      });
      const uhdCapable = isUhdWebOsDevice();
      const dashStream = this.currentIsDash;
      const hls = new HlsCtor({
        enableWorker: false,
        progressive: false,
        lowLatencyMode: false,
        testBandwidth: false,
        startFragPrefetch: true,
        abrEwmaDefaultEstimate: dashStream ? 3000000 : 2500000,
        liveSyncDurationCount: 3,
        liveMaxLatencyDurationCount: 6,
        maxBufferLength: isFilm4kStream ? (uhdCapable ? 12 : 10) : 16,
        maxMaxBufferLength: isFilm4kStream ? (uhdCapable ? 24 : 20) : 30,
        backBufferLength: isFilm4kStream ? 0 : 8,
        maxBufferSize: isFilm4kStream ? (uhdCapable ? 30 * 1000 * 1000 : 20 * 1000 * 1000) : (26 * 1000 * 1000),
        frontBufferFlushThreshold: isFilm4kStream ? 18 : 28,
        fragLoadingTimeOut: 24000,
        fragLoadingMaxRetry: 3,
        manifestLoadingTimeOut: 14000,
        levelLoadingTimeOut: 14000,
        ignorePlaylistParsingErrors: true,
        loader: CustomLoader,
      });
      this.hls = hls;

      hls.on(HlsCtor.Events.MANIFEST_PARSED, function () {
        if (dashStream && Array.isArray(hls.levels) && hls.levels.length > 1) {
          // Prefer starting at HD 720p/1080p instead of getting stuck at SD 360p
          let hdIdx = hls.levels.length - 1;
          for (let li = hls.levels.length - 1; li >= 0; li--) {
            const h = Number(hls.levels[li] && hls.levels[li].height) || 0;
            if (h >= 720 && h <= 1080) { hdIdx = li; break; }
          }
          hls.startLevel = hdIdx;
        }
        self.applyInitialSubtitlePreference();
        v.playbackRate = self.speeds[self.speedIndex];
        v.play().catch(function () {});
        self.emit('tracksChanged');
        self.emit('qualityLabel', self.getActiveQualityShortLabel());
      });

      hls.on(HlsCtor.Events.LEVEL_SWITCHED, function () {
        self.emit('qualityLabel', self.getActiveQualityShortLabel());
      });

      hls.on(HlsCtor.Events.SUBTITLE_TRACKS_UPDATED, function () {
        self.applyInitialSubtitlePreference();
        self.emit('tracksChanged');
      });

      if (HlsCtor.Events.SUBTITLE_TRACK_SWITCH) {
        hls.on(HlsCtor.Events.SUBTITLE_TRACK_SWITCH, function () {
          self.emit('tracksChanged');
        });
      }

      hls.on(HlsCtor.Events.AUDIO_TRACKS_UPDATED, function () {
        self.emit('tracksChanged');
      });

      if (HlsCtor.Events.AUDIO_TRACK_SWITCHED) {
        hls.on(HlsCtor.Events.AUDIO_TRACK_SWITCHED, function () {
          self.emit('tracksChanged');
        });
      }

      hls.on(HlsCtor.Events.ERROR, function (_ev, data) {
        if (!data) return;
        const fragUrl = data.frag && data.frag.url;
        if (fragUrl && self._emptyStubUrls[fragUrl] && self._stubSkipCount < 4) {
          const skipTo = (Number(data.frag.start) || 0) + (Number(data.frag.duration) || 20) + 0.35;
          self._stubSkipCount++;
          try {
            v.currentTime = skipTo;
            hls.startLoad(skipTo);
          } catch (e) {}
          return;
        }
        if ((data.details === 'bufferAppendError' || data.details === 'bufferFullError') && hls.levels && hls.levels.length > 1 && hls.currentLevel > 0) {
          hls.autoLevelCapping = 0;
          hls.currentLevel = 0;
        }
        if (!data.fatal) return;
        const statusCode = data.response && data.response.code;
        if ((statusCode === 401 || statusCode === 403) && self.netRetries === 0) {
          self.netRetries++;
          forceRefreshToken().then(function () {
            if (self.hls === hls) hls.startLoad();
          });
          return;
        }
        if (data.type === HlsCtor.ErrorTypes.NETWORK_ERROR && statusCode === 0 && !self.currentIsDash && !self.currentNeedsPngUnwrap && !self.fallbackTried) {
          self.play(self.currentMeta, self.currentRawUrl, 'native', true);
          return;
        }
        if (data.type === HlsCtor.ErrorTypes.NETWORK_ERROR && self.netRetries < 2) {
          self.netRetries++;
          hls.startLoad();
          return;
        }
        if (data.type === HlsCtor.ErrorTypes.MEDIA_ERROR && self.mediaRetries < 2) {
          self.mediaRetries++;
          hls.recoverMediaError();
          return;
        }
        self.setBuffering(false);
        if (self.fallbackEmbedUrl) {
          const fb = self.fallbackEmbedUrl;
          self.fallbackEmbedUrl = '';
          try { hls.destroy(); } catch (e) {}
          self.hls = null;
          self.engine = 'embed3d';
          self.emit('engine', 'embed3d');
          self.startEmbed3d(fb);
          return;
        }
        if (!self.currentIsDash && !self.currentNeedsPngUnwrap && !self.fallbackTried) {
          self.play(self.currentMeta, self.currentRawUrl, 'native', true);
        } else if (isFilm4kStream && (data.details === 'bufferAppendError' || data.details === 'bufferFullError')) {
          self.emit('film4kDegraded', { stubs: self._stubTimestamps.length, total: self._segTimestamps.length, ratio: 1 });
          self.emit('error', 'Phim 4K HDR dung lượng đoạn quá lớn cho bộ nhớ TV LG này — hãy chọn bản 1080p hoặc chuyển sang Rạp 1–6.');
        } else {
          if (isFilm4kStream) self.emit('film4kDegraded', { stubs: self._stubTimestamps.length, total: self._segTimestamps.length, ratio: 1 });
          self.emit('error', 'Lỗi phát luồng (' + (data.details || 'fatal') + ').');
        }
      });

      hls.loadSource(streamUrl);
      hls.attachMedia(v);
      this.startFreezeWatchdog();
    } else {
      this.engine = 'native';
      this.emit('engine', 'native');
      this.startNativeVideo(streamUrl);
    }
  }

  applyInitialSubtitlePreference() {
    if (!this.hls || !Array.isArray(this.hls.subtitleTracks)) return;
    const tracks = this.hls.subtitleTracks;
    for (let i = 0; i < tracks.length; i++) {
      tracks[i].name = cleanSubtitleName(tracks[i].name || tracks[i].lang);
    }
    // Never override an explicit user choice during the current playback session (Task 8)
    if (this.userSubtitleChoiceMade) return;
    const pref = getSavedSubtitlePref();
    if (pref === 'off') {
      this.hls.subtitleTrack = -1;
      try { this.hls.subtitleDisplay = false; } catch (e) {}
      return;
    }
    const pickIdx = pickPreferredSubtitleIndex(tracks, pref);
    if (pickIdx >= 0) {
      this.hls.subtitleTrack = pickIdx;
      try { this.hls.subtitleDisplay = true; } catch (e) {}
    }
  }

  autoSelectVietnameseSubtitle() {
    this.applyInitialSubtitlePreference();
  }

  clearExternalSubtitles() {
    try {
      const tracks = this.videoEl ? this.videoEl.querySelectorAll('track[data-lxb-ext="1"]') : [];
      for (let i = 0; i < tracks.length; i++) {
        if (tracks[i].parentNode) tracks[i].parentNode.removeChild(tracks[i]);
      }
    } catch (e) {}
    if (Array.isArray(this._extSubBlobUrls)) {
      for (let i = 0; i < this._extSubBlobUrls.length; i++) {
        try { URL.revokeObjectURL(this._extSubBlobUrls[i]); } catch (e) {}
      }
    }
    this._extSubBlobUrls = [];
  }

  async attachExternalSubtitle(subUrl, label, autoShow) {
    if (!subUrl || !this.videoEl) return;
    const mySeq = this.playSeq;
    try {
      const res = await fetch(subUrl);
      if (!res.ok || mySeq !== this.playSeq) return;
      const text = await res.text();
      if (mySeq !== this.playSeq) return;
      const vtt = srtToVtt(text);
      if (!vtt) return;
      const blobUrl = URL.createObjectURL(new Blob([vtt], { type: 'text/vtt;charset=utf-8' }));
      if (!Array.isArray(this._extSubBlobUrls)) this._extSubBlobUrls = [];
      this._extSubBlobUrls.push(blobUrl);
      const trackEl = document.createElement('track');
      trackEl.setAttribute('data-lxb-ext', '1');
      trackEl.kind = 'subtitles';
      trackEl.label = cleanSubtitleName(label || 'Phụ đề VN');
      trackEl.srclang = 'vi';
      trackEl.src = blobUrl;
      if (autoShow) trackEl.default = true;
      this.videoEl.appendChild(trackEl);
      if (autoShow && trackEl.track) {
        try { trackEl.track.mode = 'showing'; } catch (e) {}
      }
      this.emit('tracksChanged');
    } catch (e) {}
  }

  autoSelectNativeVietnameseSubtitle() {
    const tt = this.videoEl && this.videoEl.textTracks;
    if (!tt || !tt.length) return;
    let picked = -1;
    for (let i = 0; i < tt.length; i++) {
      const t = tt[i];
      if (!t || (t.kind && t.kind !== 'subtitles' && t.kind !== 'captions')) continue;
      if (/^vi/i.test(t.language || '') || /vietnamese|tiếng việt|phụ đề vn/i.test(t.label || '')) {
        picked = i;
        break;
      }
    }
    if (picked >= 0) {
      for (let i = 0; i < tt.length; i++) {
        try { tt[i].mode = (i === picked) ? 'showing' : 'disabled'; } catch (e) {}
      }
    }
  }

  tryRestoreResume() {
    if (this.resumeRestored || (this.engine !== 'hls' && this.engine !== 'native')) return;
    this.resumeRestored = true;
    const saved = loadResume(this.currentRawUrl);
    const dur = this.videoEl.duration;
    if (saved >= 10 && Number.isFinite(dur) && dur > 60 && saved < dur - 20) {
      this.videoEl.currentTime = saved;
    }
  }

  getCurrentProgress() {
    if (this.engine === 'hls' || this.engine === 'native') {
      return { pos: this.videoEl.currentTime || 0, dur: Number.isFinite(this.videoEl.duration) ? this.videoEl.duration : 0 };
    }
    return { pos: 0, dur: 0 };
  }

  saveCurrentProgress() {
    if (!this.currentRawUrl || this.engine === 'youtube' || this.engine === 'embed3d') return;
    const prog = this.getCurrentProgress();
    saveResume(this.currentRawUrl, prog.pos, prog.dur);
    this.emit('progressSaved', prog);
  }

  togglePlayPause() {
    if (this.engine === 'youtube') {
      this.postYtCmd({ lxbYtCmd: 'togglePlay' });
      return;
    }
    if (this.engine === 'embed3d') {
      this.isPlaying = !this.isPlaying;
      this.postEmbedCmd('toggle', null);
      this.emit('playstate', this.isPlaying);
      return;
    }
    if (this.videoEl.paused) this.videoEl.play().catch(function () {});
    else this.videoEl.pause();
  }

  seekRelative(deltaSec) {
    if (this.engine === 'youtube') {
      this.postYtCmd({ lxbYtCmd: 'seek', delta: deltaSec });
      return;
    }
    if (this.engine === 'embed3d') {
      this.postEmbedCmd('seekRel', deltaSec);
      return;
    }
    const dur = this.videoEl.duration;
    if (!Number.isFinite(dur) || dur <= 0) return;
    this.videoEl.currentTime = Math.max(0, Math.min(dur - 1, (this.videoEl.currentTime || 0) + deltaSec));
  }

  seekTo(targetSec, fallbackDeltaSec) {
    const t = Math.max(0, Number(targetSec) || 0);
    if (this.engine === 'youtube') {
      if (fallbackDeltaSec !== undefined && Number.isFinite(Number(fallbackDeltaSec)) && (!Number.isFinite(this.videoEl.duration) || this.videoEl.duration <= 0)) {
        this.postYtCmd({ lxbYtCmd: 'seek', delta: Number(fallbackDeltaSec) });
      } else {
        this.postYtCmd({ lxbYtCmd: 'seekTo', seconds: t });
      }
      return;
    }
    if (this.engine === 'embed3d') {
      if (fallbackDeltaSec !== undefined && Number.isFinite(Number(fallbackDeltaSec))) {
        this.postEmbedCmd('seekRel', Number(fallbackDeltaSec));
      } else {
        this.postEmbedCmd('seek', t);
      }
      return;
    }
    const dur = this.videoEl.duration;
    if (!Number.isFinite(dur) || dur <= 0) return;
    this.videoEl.currentTime = Math.max(0, Math.min(dur - 1, t));
  }

  seekToRatio(ratio, lastDuration, currentFillPct) {
    const r = Math.max(0, Math.min(1, Number(ratio) || 0));
    if (this.engine === 'youtube') {
      if (lastDuration > 0) {
        this.seekRelative((r - (Number(currentFillPct) || 0) / 100) * lastDuration);
      }
      return;
    }
    if (this.engine === 'embed3d') {
      if (lastDuration > 0) this.postEmbedCmd('seek', r * lastDuration);
      return;
    }
    const dur = Number.isFinite(this.videoEl.duration) && this.videoEl.duration > 0 ? this.videoEl.duration : lastDuration;
    if (dur > 0) {
      this.videoEl.currentTime = Math.max(0, Math.min(dur - 1, r * dur));
    }
  }

  getScaleMode() {
    return this.scaleModes[this.scaleIndex] || this.scaleModes[0];
  }

  applyScaleMode() {
    const m = this.getScaleMode();
    if (this.videoEl) {
      this.videoEl.classList.remove('scale-fit', 'scale-fill', 'scale-stretch');
      this.videoEl.classList.add(m.cssClass);
    }
    if (this.ytIframeEl) {
      this.ytIframeEl.classList.remove('scale-fit', 'scale-fill', 'scale-stretch');
      this.ytIframeEl.classList.add(m.cssClass);
    }
    if (this.embedIframeEl) {
      this.embedIframeEl.classList.remove('scale-fit', 'scale-fill', 'scale-stretch');
      this.embedIframeEl.classList.add(m.cssClass);
    }
  }

  cycleScaleMode() {
    this.scaleIndex = (this.scaleIndex + 1) % this.scaleModes.length;
    this.applyScaleMode();
    return this.getScaleMode();
  }

  cycleSpeed() {
    this.speedIndex = (this.speedIndex + 1) % this.speeds.length;
    const spd = this.speeds[this.speedIndex];
    if (this.engine === 'youtube') {
      this.postYtCmd({ lxbYtCmd: 'setRate', rate: spd });
    } else if (this.engine === 'embed3d') {
      this.postEmbedCmd('rate', spd);
    } else {
      this.videoEl.playbackRate = spd;
    }
    return spd;
  }

  getAudioTracks() {
    if (this.engine === 'hls' && this.hls && Array.isArray(this.hls.audioTracks) && this.hls.audioTracks.length) {
      const activeIdx = this.hls.audioTrack >= 0 ? this.hls.audioTrack : 0;
      return this.hls.audioTracks.map(function (t, i) {
        return { index: i, label: cleanAudioName(t.name || t.lang || ('Âm thanh #' + (i + 1))), active: i === activeIdx };
      });
    }
    if ((this.engine === 'native' || this.engine === 'hls') && this.videoEl && this.videoEl.audioTracks && this.videoEl.audioTracks.length) {
      const out = [];
      for (let i = 0; i < this.videoEl.audioTracks.length; i++) {
        const t = this.videoEl.audioTracks[i];
        out.push({ index: 'nat:' + i, label: cleanAudioName(t.label || t.language || ('Âm thanh #' + (i + 1))), active: !!t.enabled });
      }
      return out;
    }
    if (this.engine === 'embed3d' && Array.isArray(this.embedServers) && this.embedServers.length >= 2) {
      return this.embedServers.map(function (s) {
        return {
          index: 'srv:' + s.type,
          label: sanitizeSubtitle(s.label) || s.type,
          active: s.type === this.embedSelectedType,
        };
      }, this);
    }
    return [];
  }

  selectAudioTrack(idx) {
    if (typeof idx === 'string' && idx.indexOf('srv:') === 0) {
      this.selectQualityLevel(idx);
      return;
    }
    if (typeof idx === 'string' && idx.indexOf('nat:') === 0) {
      const nIdx = parseInt(idx.slice(4), 10);
      if (this.videoEl && this.videoEl.audioTracks) {
        const curPos = this.videoEl.currentTime || 0;
        for (let i = 0; i < this.videoEl.audioTracks.length; i++) {
          if (i === nIdx) {
            try { this.videoEl.audioTracks[i].enabled = true; } catch (e) {}
          }
        }
        for (let i = 0; i < this.videoEl.audioTracks.length; i++) {
          if (i !== nIdx) {
            try { this.videoEl.audioTracks[i].enabled = false; } catch (e) {}
          }
        }
        // Guard against webOS native pipeline resetting position to 0 on audio switch
        if (curPos > 2 && this.videoEl.currentTime < 1) {
          try { this.videoEl.currentTime = curPos; } catch (e) {}
        }
      }
      this.emit('tracksChanged');
      return;
    }
    if (this.engine === 'hls' && this.hls) {
      this.hls.audioTrack = idx;
      this.emit('tracksChanged');
    } else if (this.engine === 'native' && this.videoEl && this.videoEl.audioTracks) {
      for (let i = 0; i < this.videoEl.audioTracks.length; i++) {
        try { this.videoEl.audioTracks[i].enabled = (i === idx); } catch (e) {}
      }
      this.emit('tracksChanged');
    }
  }

  getSubtitleTracks() {
    if (this.engine === 'youtube') {
      return [
        { index: -1, label: 'Tắt phụ đề', langKey: 'off', active: !this.ytCaptionsEnabled },
        { index: 0, label: 'Bật phụ đề YouTube (VN)', langKey: 'vi', active: !!this.ytCaptionsEnabled },
      ];
    }
    if (this.engine === 'hls') {
      const hlsSubs = (this.hls && Array.isArray(this.hls.subtitleTracks)) ? this.hls.subtitleTracks : [];
      const hlsActiveIdx = (this.hls && typeof this.hls.subtitleTrack === 'number') ? this.hls.subtitleTrack : -1;
      const extTrackEls = this.videoEl ? this.videoEl.querySelectorAll('track[data-lxb-ext="1"]') : [];
      const extList = [];
      for (let i = 0; i < extTrackEls.length; i++) {
        const te = extTrackEls[i];
        extList.push({
          label: te.label || 'Phụ đề VN',
          language: te.srclang || 'vi',
          showing: !!(te.track && te.track.mode === 'showing'),
        });
      }
      const items = buildDeduplicatedSubtitleList(hlsSubs, hlsActiveIdx, extList);
      const anyActive = items.some(function (x) { return x.active; });
      return [{ index: -1, label: 'Tắt phụ đề', langKey: 'off', active: !anyActive }].concat(items);
    }
    if (this.engine === 'native' && this.videoEl && this.videoEl.textTracks && this.videoEl.textTracks.length) {
      let anyShowing = false;
      const items = [];
      const seenLabels = {};
      for (let i = 0; i < this.videoEl.textTracks.length; i++) {
        const t = this.videoEl.textTracks[i];
        if (!t || (t.kind && t.kind !== 'subtitles' && t.kind !== 'captions')) continue;
        const active = t.mode === 'showing';
        if (active) anyShowing = true;
        const baseLbl = cleanSubtitleName(t.label || t.language || ('Phụ đề #' + (i + 1)));
        seenLabels[baseLbl] = (seenLabels[baseLbl] || 0) + 1;
        const lbl = seenLabels[baseLbl] > 1 ? (baseLbl + ' #' + seenLabels[baseLbl]) : baseLbl;
        items.push({ index: i, label: lbl, langKey: normalizeSubtitleLangKey(t.language, baseLbl), active: active });
      }
      if (items.length) {
        return [{ index: -1, label: 'Tắt phụ đề', langKey: 'off', active: !anyShowing }].concat(items);
      }
    }
    return [{ index: -1, label: 'Tắt phụ đề', langKey: 'off', active: true }];
  }

  selectSubtitleTrack(idx, trackMeta) {
    this.userSubtitleChoiceMade = true;
    const prefToSave = (idx === -1 || idx === '-1')
      ? 'off'
      : ((trackMeta && trackMeta.langKey) ? trackMeta.langKey : 'vi');
    saveSubtitlePref(prefToSave);

    if (this.engine === 'youtube') {
      this.ytCaptionsEnabled = idx >= 0;
      this.postYtCmd({ lxbYtCmd: 'setCaptions', enabled: this.ytCaptionsEnabled });
      this.emit('tracksChanged');
      return;
    }
    const tt = this.videoEl && this.videoEl.textTracks;
    const extTrackEls = this.videoEl ? this.videoEl.querySelectorAll('track[data-lxb-ext="1"]') : [];
    if (this.engine === 'hls') {
      if (typeof idx === 'string' && idx.indexOf('ext:') === 0) {
        const eIdx = parseInt(idx.slice(4), 10);
        if (this.hls) {
          this.hls.subtitleTrack = -1;
          try { this.hls.subtitleDisplay = false; } catch (e) {}
        }
        if (tt) {
          for (let i = 0; i < tt.length; i++) { try { tt[i].mode = 'disabled'; } catch (e) {} }
        }
        for (let i = 0; i < extTrackEls.length; i++) {
          if (extTrackEls[i] && extTrackEls[i].track) {
            try { extTrackEls[i].track.mode = (i === eIdx) ? 'showing' : 'disabled'; } catch (e) {}
          }
        }
        this.emit('tracksChanged');
        return;
      }
      // Disable external <track> elements first
      for (let i = 0; i < extTrackEls.length; i++) {
        if (extTrackEls[i] && extTrackEls[i].track) {
          try { extTrackEls[i].track.mode = 'disabled'; } catch (e) {}
        }
      }
      if (idx < 0) {
        if (this.hls) {
          this.hls.subtitleTrack = -1;
          try { this.hls.subtitleDisplay = false; } catch (e) {}
        }
        if (tt) {
          for (let i = 0; i < tt.length; i++) { try { tt[i].mode = 'disabled'; } catch (e) {} }
        }
      } else if (this.hls) {
        // NEVER touch videoEl.textTracks[idx] directly — hls.js manages its own textTrack index mapping!
        this.hls.subtitleTrack = idx;
        try { this.hls.subtitleDisplay = true; } catch (e) {}
      }
      this.emit('tracksChanged');
    } else if (this.engine === 'native' && tt) {
      for (let i = 0; i < tt.length; i++) {
        try { tt[i].mode = (idx >= 0 && i === idx) ? 'showing' : 'disabled'; } catch (e) {}
      }
      this.emit('tracksChanged');
    }
  }

  getActiveQualityShortLabel() {
    if (this.engine === 'youtube') {
      const q = this.ytSelectedQuality !== 'auto' ? this.ytSelectedQuality : this.ytCurrentQuality;
      if (q && YT_QUALITY_MAP[q]) return YT_QUALITY_MAP[q];
      return 'Auto';
    }
    if (this.engine === 'embed3d') {
      const activeSrv = this.embedServers.find(function (s) { return s.type === this.embedSelectedType; }, this);
      if (activeSrv && activeSrv.label) return sanitizeSubtitle(activeSrv.label).slice(0, 18) || 'Auto';
      return 'Auto';
    }
    if (this.engine === 'hls' && this.hls && Array.isArray(this.hls.levels)) {
      const idx = this.hls.currentLevel >= 0 ? this.hls.currentLevel : this.hls.loadLevel;
      const lvl = this.hls.levels[idx];
      if (lvl && lvl.height) return formatQualityBadge(lvl.height);
      if (this.hls.levels.length === 1 && this.hls.levels[0] && this.hls.levels[0].height) {
        return formatQualityBadge(this.hls.levels[0].height);
      }
    }
    if (this.videoEl && this.videoEl.videoHeight > 0) {
      return formatQualityBadge(this.videoEl.videoHeight);
    }
    return 'Auto';
  }

  getQualityLevels() {
    if (this.engine === 'youtube') {
      const lvls = this.ytLevels.length ? this.ytLevels : ['hd1080', 'hd720', 'large', 'medium'];
      const out = [{ index: 'auto', label: 'Tự động', active: this.ytSelectedQuality === 'auto' }];
      const seen = {};
      lvls.forEach(function (code) {
        const k = String(code || '').toLowerCase();
        if (k === 'auto' || k === 'default' || seen[k] || !YT_QUALITY_MAP[k]) return;
        seen[k] = true;
        out.push({ index: k, label: YT_QUALITY_MAP[k], active: this.ytSelectedQuality === k });
      }, this);
      return out;
    }

    const out = [];
    if (this.engine === 'hls' && this.hls && Array.isArray(this.hls.levels) && this.hls.levels.length > 1) {
      out.push({ index: -1, label: 'Tự động (ABR)', active: this.hls.currentLevel === -1 || this.hls.autoLevelEnabled });
      this.hls.levels.forEach(function (lvl, i) {
        const lbl = lvl.height ? formatQualityBadge(lvl.height) : (Math.round((lvl.bitrate || 0) / 1000) + ' kbps');
        out.push({ index: i, label: lbl, active: !this.hls.autoLevelEnabled && this.hls.currentLevel === i });
      }, this);
    }

    if (Array.isArray(this.embedServers) && this.embedServers.length >= 2) {
      this.embedServers.forEach(function (s) {
        out.push({
          index: 'srv:' + s.type,
          serverType: s.type,
          label: 'Server: ' + (sanitizeSubtitle(s.label) || s.type),
          active: s.type === this.embedSelectedType,
        });
      }, this);
    }

    if (out.length) return out;
    const cur = this.getActiveQualityShortLabel();
    if (cur && cur !== 'Auto') {
      return [{ index: -1, label: 'Tự động (' + cur + ')', active: true }];
    }
    return [{ index: -1, label: 'Tự động', active: true }];
  }

  selectQualityLevel(idx) {
    if (typeof idx === 'string' && idx.indexOf('srv:') === 0) {
      const svType = idx.slice(4);
      this.preferredServerType = svType;
      if (this.currentMeta && this.currentRawUrl) {
        this.play(this.currentMeta, this.currentRawUrl, null, false, svType);
      }
      return;
    }
    if (this.engine === 'youtube') {
      this.ytSelectedQuality = String(idx || 'auto');
      this.postYtCmd({ lxbYtCmd: 'setQuality', quality: this.ytSelectedQuality === 'auto' ? 'default' : this.ytSelectedQuality });
      this.emit('qualityLabel', this.getActiveQualityShortLabel());
      return;
    }
    if (this.engine === 'hls' && this.hls) {
      // Critical ABR fix: always clear autoLevelCapping before switching quality level!
      this.hls.autoLevelCapping = -1;
      this.hls.currentLevel = idx;
      if (typeof idx === 'number' && idx >= 0) {
        this.hls.nextLevel = idx;
      }
      this.emit('qualityLabel', this.getActiveQualityShortLabel());
    }
  }

  stop() {
    if (this.saveTimer) { clearInterval(this.saveTimer); this.saveTimer = null; }
    if (this.waitingTimer) { clearTimeout(this.waitingTimer); this.waitingTimer = null; }
    if (this.freezeTimer) { clearInterval(this.freezeTimer); this.freezeTimer = null; }
    this.clearLoadWatchdog();
    this._bufferingActive = false;
    this.state = PLAYER_STATES.IDLE;
    this.playerState = PLAYER_STATES.IDLE;
    this.saveCurrentProgress();
    this.clearExternalSubtitles();
    this.currentStreamUrl = '';
    this.hideEmbedStage();
    if (this.hls) {
      try { this.hls.destroy(); } catch (e) {}
      this.hls = null;
    }
    if (this.ytIframeEl) {
      try { this.ytIframeEl.src = 'about:blank'; this.ytIframeEl.classList.add('hidden'); } catch (e) {}
    }
    try { this.videoEl.pause(); this.videoEl.removeAttribute('src'); this.videoEl.load(); } catch (e) {}
    this.isPlaying = false;
  }
}
