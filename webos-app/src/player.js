// Triple-Engine Player for LG webOS Smart TVs (webOS 3.0 - webOS 25):
//  - Engine 1: YouTube HTTPS Embed Wrapper (https://tvluxubu.pages.dev/yt-player.html?v=<id>) with postMessage Remote Control
//  - Engine 2: hls.js + UnifiedWebOSLoader (strips fake-PNG 67B, live MPEG-DASH .mpd -> HLS v7 fMP4 + pure-JS AES-128-CTR ClearKey decryptor,
//              cleans "Phụ đề VN", direct Ok.ru highlight adaptive HLS, auto token refresh, audio/quality/speed)
//  - Engine 3: LG webOS Native HTML5 <video> Hardware Pipeline (Starfish/uMediaServer — bypasses XHR CORS for Live TV/Sports + hardware 4K decode)

import { unwrapPngArrayBuffer } from './png-unwrap.js';
import {
  buildDashMasterHls,
  buildDashMediaHls,
  clearPinnedMpdUrl,
  decryptInitArrayBuffer,
  decryptMediaArrayBuffer,
  getCachedMpd,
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
  getEnginePref,
  httpRequest,
  isBackendHost,
  loadResume,
  saveResume,
} from './backend.js';
import { getLgDeviceInfo } from './webos-bridge.js';

const YT_PLAYER_ORIGIN = 'https://tvluxubu.pages.dev';
const DASH_VIRTUAL_HOST = 'https://lxb-dash.invalid';

const YT_QUALITY_MAP = {
  highres: '4K+ (Gốc)',
  hd2160: '4K (2160p)',
  hd1440: '2K (1440p)',
  hd1080: '1080p Full HD',
  hd720: '720p HD',
  large: '480p SD',
  medium: '360p',
  small: '240p',
  tiny: '144p',
};

export function cleanSubtitleName(name) {
  let s = String(name || '');
  const hasBrand = /film4k/i.test(s);
  s = s.replace(/(?:\s*[-–—|·/:•]\s*|\s*[\[\(]\s*)?(?:https?:\/\/)?(?:www\.)?film4k\.[a-z0-9.-]+(?:\s*[\]\)])?/gi, '').trim();
  s = s.replace(/^[-–—|·/:•\s]+|[-–—|·/:•\s]+$/g, '');
  if (hasBrand || !s || /vietnamese|tiếng việt|^vi$|^vie$/i.test(s)) return 'Phụ đề VN';
  return s;
}

export function cleanAudioName(name) {
  let s = String(name || '');
  s = s.replace(/(?:\s*[-–—|·/:•]\s*|\s*[\[\(]\s*)?(?:https?:\/\/)?(?:www\.)?film4k\.[a-z0-9.-]+(?:\s*[\]\)])?/gi, '').trim();
  s = s.replace(/^[-–—|·/:•\s]+|[-–—|·/:•\s]+$/g, '');
  return s || 'Âm thanh';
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
  const out = { kind };
  query.split('&').forEach(function (pair) {
    const eq = pair.indexOf('=');
    if (eq <= 0) return;
    try { out[pair.slice(0, eq)] = b64uDecode(pair.slice(eq + 1)); } catch (e) {}
  });
  return out;
}

async function fetchAndParseMpd(originalUrl, allowCache) {
  if (allowCache) {
    const cached = getCachedMpd(originalUrl, 1100);
    if (cached) return cached;
  }
  const target = allowCache ? getPinnedMpdUrl(originalUrl) : originalUrl;
  try {
    const r = await httpRequest('GET', target, { timeout: 14000 });
    if (r.status >= 200 && r.status < 300) {
      const parsed = parseMpdXml(r.text, r.url || target);
      if (parsed) {
        setCachedMpd(originalUrl, parsed);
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
        setCachedMpd(originalUrl, parsed2);
        return parsed2;
      }
    }
  }
  throw new Error('Không phân tích được luồng DASH (.mpd)');
}

function makeStats(len, t0) {
  const now = (typeof performance !== 'undefined' && performance.now) ? performance.now() : Date.now();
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

function extractM3uAttr(line, attr) {
  const reQ = new RegExp('(?:^|,)' + attr + '="([^"]*)"');
  const mq = reQ.exec(line);
  if (mq) return mq[1];
  const reU = new RegExp('(?:^|,)' + attr + '=([^,"]*)');
  const mu = reU.exec(line);
  return mu ? mu[1].trim() : '';
}

function formatHeightShort(h) {
  const n = Number(h) || 0;
  if (n >= 2100) return '4K';
  if (n >= 1400) return '1440p';
  if (n >= 1000) return '1080p';
  if (n >= 700) return '720p';
  if (n >= 460) return '480p';
  if (n >= 340) return '360p';
  if (n >= 220) return '240p';
  if (n > 0) return n + 'p';
  return '';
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

  const isDolbyLine = function (l) {
    return /\b(?:e?ac-?3|ec-?3|eac3)\b|(?:GROUP-ID|AUDIO)="aud-(?:e?ac3|ec3|ac3)"/i.test(l);
  };
  const hasNonDolbyStream = lines.some(function (l) {
    return l.indexOf('#EXT-X-STREAM-INF:') === 0 && !isDolbyLine(l);
  });
  const hasStereoAudio = lines.some(function (l) {
    return l.indexOf('#EXT-X-MEDIA:') === 0 && /TYPE=AUDIO/i.test(l) && /GROUP-ID="aud"/i.test(l);
  });

  // 1. Clean Dolby audio & Dolby stream variants + strip FILM4K.PL branding + set Vietnamese default subtitle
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
        if ((hasNonDolbyStream || hasStereoAudio) && (isDolbyLine(trimmed) || gid.indexOf('ec3') >= 0 || gid.indexOf('ac3') >= 0 || /eac3|ec-3|ac-3/i.test(nameAttr))) {
          continue;
        }
        if (nameAttr && /film4k/i.test(nameAttr)) {
          line = line.replace(/NAME="[^"]*"/, 'NAME="' + cleanAudioName(nameAttr) + '"');
        }
      } else if (/TYPE=SUBTITLES/i.test(trimmed)) {
        const nameAttr = extractM3uAttr(trimmed, 'NAME');
        const langAttr = extractM3uAttr(trimmed, 'LANGUAGE');
        if (nameAttr && /film4k/i.test(nameAttr)) {
          line = line.replace(/NAME="[^"]*"/, 'NAME="' + cleanSubtitleName(nameAttr) + '"');
        }
        const isVi = /^(?:vie|vi)$/i.test(langAttr) || /vietnamese|tiếng việt|phụ đề vn|^vi$/i.test(nameAttr);
        const makeDef = isVi && !selectedViSub;
        if (makeDef) selectedViSub = true;
        if (/\bDEFAULT=(?:YES|NO)\b/i.test(line)) {
          line = line.replace(/\bDEFAULT=(?:YES|NO)\b/gi, 'DEFAULT=' + (makeDef ? 'YES' : 'NO'));
        } else {
          line += ',DEFAULT=' + (makeDef ? 'YES' : 'NO');
        }
        if (makeDef) {
          if (/\bAUTOSELECT=(?:YES|NO)\b/i.test(line)) {
            line = line.replace(/\bAUTOSELECT=(?:YES|NO)\b/gi, 'AUTOSELECT=YES');
          } else {
            line += ',AUTOSELECT=YES';
          }
        }
      }
    } else if (trimmed.indexOf('#EXT-X-STREAM-INF:') === 0 && hasNonDolbyStream && isDolbyLine(trimmed)) {
      skipNextUri = true;
      continue;
    }
    cleaned.push(line);
  }

  // 2. LG webOS MSE codec & resolution safety:
  //    - Always drop codecs not supported by this TV's MediaSource (e.g. AV1/HEVC on older webOS 3.x/4.x)
  //    - On modern 4K LG webOS TVs, preserve 4K streams whose codec passes MediaSource.isTypeSupported!
  //    - On non-UHD / legacy webOS 3.x TVs, prefer H.264 <= 1080p SDR to avoid MSE buffer crashes.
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
      variants.push({ tagIdx: i, uriIdx: uriIdx < cleaned.length ? uriIdx : -1, bw, height, supportedByMs, isSafeAvc, isLightRes });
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

export function createUnifiedLoaderClass(BaseLoader, onEmptyStubUrl) {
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

      if (virt) {
        const self = this;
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
              const st = makeStats(outBuf.byteLength, t0);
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
            const cleaned = cleanMasterPlaylistForWebOS(response.data);
            if (cleaned !== response.data) {
              response = Object.assign({}, response, { data: cleaned });
            }
          } else if (response && (response.data instanceof ArrayBuffer || ArrayBuffer.isView(response.data))) {
            const rawBuf = response.data instanceof ArrayBuffer
              ? response.data
              : response.data.buffer.slice(response.data.byteOffset, response.data.byteOffset + response.data.byteLength);
            const res = unwrapPngArrayBuffer(rawBuf);
            if (res.emptyStub) {
              if (typeof onEmptyStubUrl === 'function') {
                try { onEmptyStubUrl(url, ctx); } catch (e) {}
              }
              if (typeof callbacks.onError === 'function') {
                callbacks.onError({ code: 502, text: 'Empty PNG stub segment' }, ctx, networkDetails, stats);
                return;
              }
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

async function resolveOkruHighlight(rawUrl) {
  const mid = extractOkruId(rawUrl);
  if (!mid) return null;
  try {
    const r = await httpRequest('POST', 'https://ok.ru/dk?cmd=videoPlayerMetadata&mid=' + mid, { timeout: 8000 });
    if (r.status === 200) {
      const obj = JSON.parse(r.text);
      const hls = obj.hlsManifestUrl || obj.hlsMasterPlaylistUrl || obj.ondemandHls || '';
      if (/^https?:\/\//.test(hls)) return { url: hls, isHls: true };
      const mp4 = pickOkruBestMp4(obj.videos);
      if (mp4) return { url: mp4, isHls: false };
    }
  } catch (e) {}
  try {
    const r2 = await httpRequest('GET', 'https://ok.ru/videoembed/' + mid, { timeout: 8000 });
    if (r2.status === 200 && r2.text) {
      const m = /data-options="([^"]+)"/i.exec(r2.text);
      if (m && m[1]) {
        const unesc = m[1].replace(/&quot;/g, '"').replace(/&amp;/g, '&');
        const opts = JSON.parse(unesc);
        const meta = opts && opts.flashvars && opts.flashvars.metadata ? JSON.parse(opts.flashvars.metadata) : null;
        if (meta) {
          const hls = meta.hlsManifestUrl || meta.hlsMasterPlaylistUrl || meta.ondemandHls || '';
          if (/^https?:\/\//.test(hls)) return { url: hls, isHls: true };
          const mp4 = pickOkruBestMp4(meta.videos);
          if (mp4) return { url: mp4, isHls: false };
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
          done({ kind: 'dash', finalUrl });
          return;
        }
        if (ct.indexOf('mpegurl') >= 0 || /\.m3u8($|\?)/i.test(finalUrl)) {
          done({ kind: 'hls', finalUrl });
          return;
        }
        if (ct.indexOf('video/mp4') >= 0 || ct.indexOf('audio/mpeg') >= 0 || ct.indexOf('audio/aac') >= 0 || ct.indexOf('audio/mp4') >= 0) {
          done({ kind: 'direct', finalUrl });
          return;
        }
      }
      if (xhr.readyState === 3 || xhr.readyState === 4) {
        const head = String(xhr.responseText || '').slice(0, 256).trim();
        const finalUrl = xhr.responseURL || rawUrl;
        if (head.indexOf('#EXTM3U') === 0) done({ kind: 'hls', finalUrl });
        else if (head.indexOf('<MPD') >= 0 || (head.indexOf('<?xml') === 0 && head.indexOf('MPD') >= 0)) done({ kind: 'dash', finalUrl });
        else if (xhr.readyState === 4) done({ kind: 'other', finalUrl });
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
    this.cb = callbacks || {};
    this.hls = null;
    this.engine = 'hls'; // 'hls' | 'native' | 'youtube'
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
    this.currentNeedsPngUnwrap = false;
    this.ytVideoId = '';
    this.ytLevels = [];
    this.ytSelectedQuality = 'auto';
    this.ytCurrentQuality = '';
    this.ytCaptionsEnabled = false;
    this.resumeRestored = false;
    this.saveTimer = null;
    this.waitingTimer = null;
    this._bufferingActive = false;
    this._lastVideoTime = -1;
    this._emptyStubUrls = {};
    this._stubSkipCount = 0;
    this.netRetries = 0;
    this.mediaRetries = 0;
    this.playSeq = 0;
    this.bindVideoEvents();
    this.bindYoutubeMessages();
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

  bindYoutubeMessages() {
    const self = this;
    window.addEventListener('message', function (ev) {
      if (self.engine !== 'youtube') return;
      const d = ev && ev.data;
      if (!d || !d.lxbYt) return;
      if (d.type === 'ready') {
        self.setBuffering(false);
        if (!self.isPlaying) {
          self.isPlaying = true;
          self.emit('playstate', true);
        }
      } else if (d.type === 'playing') {
        self.setBuffering(false);
        self.emit('error', '');
        if (!self.isPlaying) {
          self.isPlaying = true;
          self.emit('playstate', true);
        }
      } else if (d.type === 'paused') {
        if (self.isPlaying) {
          self.isPlaying = false;
          self.emit('playstate', false);
        }
      } else if (d.type === 'ended') {
        if (self.isPlaying) {
          self.isPlaying = false;
          self.emit('playstate', false);
        }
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
        if (nextPlaying !== self.isPlaying) {
          self.isPlaying = nextPlaying;
          self.emit('playstate', nextPlaying);
        }
        self.emit('time', { current: Number(d.current) || 0, duration: Number(d.duration) || 0 });
      } else if (d.type === 'error') {
        self.setBuffering(false);
        self.emit('error', 'Không phát được video YouTube (mã lỗi ' + (d.code || '?') + ').');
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

  bindVideoEvents() {
    const v = this.videoEl;
    const self = this;
    const isVideoEngine = function () { return self.engine === 'hls' || self.engine === 'native'; };

    v.addEventListener('playing', function () {
      if (!isVideoEngine()) return;
      self.setBuffering(false);
      self.emit('error', '');
      if (!self.isPlaying) {
        self.isPlaying = true;
        self.emit('playstate', true);
      }
      self.emit('qualityLabel', self.getActiveQualityShortLabel());
    });
    v.addEventListener('canplay', function () {
      if (!isVideoEngine()) return;
      if (!v.paused && v.readyState >= 3) self.setBuffering(false);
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
        if (isVideoEngine() && !v.paused && v.readyState < 3) {
          self.setBuffering(true);
        }
      }, 450);
    });
    v.addEventListener('loadedmetadata', function () {
      if (!isVideoEngine()) return;
      self.tryRestoreResume();
      if (self.engine === 'native') {
        self.autoSelectNativeVietnameseSubtitle();
        self.emit('tracksChanged');
      }
      self.emit('qualityLabel', self.getActiveQualityShortLabel());
    });
    v.addEventListener('resize', function () {
      if (isVideoEngine()) self.emit('qualityLabel', self.getActiveQualityShortLabel());
    });
    v.addEventListener('timeupdate', function () {
      if (isVideoEngine()) {
        const cur = v.currentTime || 0;
        if (cur !== self._lastVideoTime) {
          self._lastVideoTime = cur;
          if (!v.paused) self.setBuffering(false);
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
      // Ignore error events when hls.js is actively managing recovery
      if (self.engine === 'hls' && self.hls) return;
      // Ignore benign error fired when stop() clears src
      if (!self.currentStreamUrl) return;
      self.setBuffering(false);
      // Automatic fallback from LG Native <video> -> hls.js once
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

  async resolvePlayableUrl(rawUrl) {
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
    if (isDash) return 'hls'; // DASH + ClearKey uses our pure-JS DashCenc loader in hls.js!
    if (forceEngine === 'native') return 'native';
    if (forceEngine === 'hls') return 'hls';
    const pref = getEnginePref();
    if (pref === 'native') return 'native';
    if (pref === 'hls') return 'hls';
    // Cinema streams & fake-PNG wrapped streams ALWAYS use hls.js (UnifiedWebOSLoader strips PNG + cleans subtitles)
    const low = String(streamUrl || '').toLowerCase();
    const needsPngUnwrap = low.indexOf('film4k') >= 0 || low.indexOf('vsmov') >= 0 || low.indexOf('tiktokcdn') >= 0;
    if (needsPngUnwrap) return 'hls';
    const isCinemaStream = low.indexOf('kvp') >= 0 || low.indexOf('phim1280') >= 0 || low.indexOf('nguonphim') >= 0 || low.indexOf('streamvsmov') >= 0 || low.indexOf('extra-play.m3u8') >= 0 || low.indexOf('vsmov-play.m3u8') >= 0;
    if (isCinemaStream) return 'hls';
    if (channel && (channel.episodesUrl || channel.searchProvider)) return 'hls';
    // Direct MP4 / AAC / MP3 streams play best directly on LG Native <video>
    if (/\.(mp4|m4v|mov|mp3|aac|m4a)($|\?)/i.test(streamUrl)) return 'native';
    // Default to hls.js (automatic fallback to LG Native <video> kicks in immediately on any CORS/network failure!)
    return 'hls';
  }

  async play(channel, rawUrl, forceEngine, isFallback) {
    const mySeq = ++this.playSeq;
    this.stop();
    this.fallbackTried = !!isFallback;
    this.currentRawUrl = rawUrl;
    this.currentMeta = channel;
    this.currentIsDash = false;
    this.currentNeedsPngUnwrap = false;
    this.resumeRestored = false;
    this.speedIndex = 2;
    this.netRetries = 0;
    this.mediaRetries = 0;
    this._emptyStubUrls = {};
    this._stubSkipCount = 0;
    this._lastVideoTime = -1;
    this.ytVideoId = '';
    this.ytLevels = [];
    this.ytSelectedQuality = 'auto';
    this.ytCurrentQuality = '';
    this.ytCaptionsEnabled = false;
    this._bufferingActive = true;
    this.emit('buffering', true);
    this.emit('error', '');
    this.emit('qualityLabel', 'Auto');

    // 1. YouTube playback (Phim AI / Karaoke / YouTube Highlights) -> https://tvluxubu.pages.dev/yt-player.html
    const ytId = extractYoutubeId(rawUrl);
    if (ytId) {
      this.engine = 'youtube';
      this.ytVideoId = ytId;
      this.emit('engine', 'youtube');
      this.startYoutube(ytId);
      return;
    }

    let streamUrl = rawUrl;
    let resolvedHlsHint = false;
    try {
      const resolved = await this.resolvePlayableUrl(rawUrl);
      streamUrl = (resolved && resolved.url) || rawUrl;
      resolvedHlsHint = !!(resolved && resolved.isHls);
    } catch (e) {
      if (mySeq !== this.playSeq) return;
      this.setBuffering(false);
      this.emit('error', 'Không lấy được link phát: ' + (e.message || e));
      return;
    }
    if (mySeq !== this.playSeq) return;

    let dashMode = isDashChannel(channel, streamUrl);
    let forcedHls = resolvedHlsHint || /\.m3u8($|\?)/i.test(streamUrl) || streamUrl.indexOf('/getlink/') >= 0 || streamUrl.indexOf('m3u8') >= 0;
    const isDirectExt = /\.(mp4|m4v|mov|mp3|aac|m4a)($|\?)/i.test(streamUrl);
    let probeBlockedCors = false;

    if (!dashMode && !forcedHls && !isDirectExt && forceEngine !== 'native') {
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
        // XHR probe failed (often CORS on external Live TV/Sport CDN on webOS file://) -> let LG Native <video> handle it directly!
        probeBlockedCors = true;
      }
    }

    this.currentStreamUrl = streamUrl;
    this.currentIsDash = dashMode;
    const lowStream = String(streamUrl || '').toLowerCase() + ' ' + String(rawUrl || '').toLowerCase();
    this.currentNeedsPngUnwrap = lowStream.indexOf('film4k') >= 0 || lowStream.indexOf('vsmov') >= 0 || lowStream.indexOf('tiktokcdn') >= 0 || lowStream.indexOf('provider=cobe') >= 0;
    this.engine = probeBlockedCors && !forceEngine && !this.currentNeedsPngUnwrap
      ? 'native'
      : this.chooseEngine(channel, streamUrl, dashMode, forceEngine);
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

    const self = this;
    this.saveTimer = setInterval(function () { self.saveCurrentProgress(); }, 10000);
  }

  startYoutube(videoId) {
    this.videoEl.classList.add('hidden');
    if (this.ytIframeEl) {
      this.ytIframeEl.classList.remove('hidden');
      this.applyScaleMode();
      this.ytIframeEl.src = YT_PLAYER_ORIGIN + '/yt-player.html?v=' + encodeURIComponent(videoId) + '&controls=0';
    }
  }

  startNativeVideo(streamUrl) {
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
  }

  startHlsJs(streamUrl, forceHlsMode) {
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

    if (HlsCtor && HlsCtor.isSupported() && isHls) {
      const CustomLoader = createUnifiedLoaderClass(HlsCtor.DefaultConfig.loader, function (stubUrl) {
        if (stubUrl) self._emptyStubUrls[stubUrl] = true;
      });
      const isFilm4kStream = String(streamUrl || '').toLowerCase().indexOf('film4k') >= 0;
      const uhdCapable = isUhdWebOsDevice();
      const hls = new HlsCtor({
        enableWorker: false, // Required so UnifiedWebOSLoader runs cleanly across webOS 3.0 - webOS 25
        progressive: false,
        lowLatencyMode: false,
        testBandwidth: false,
        startFragPrefetch: false,
        maxBufferLength: isFilm4kStream ? (uhdCapable ? 14 : 10) : 15,
        maxMaxBufferLength: isFilm4kStream ? (uhdCapable ? 28 : 20) : 30,
        backBufferLength: isFilm4kStream ? 0 : 10,
        maxBufferSize: isFilm4kStream ? (uhdCapable ? 40 * 1000 * 1000 : 20 * 1000 * 1000) : (25 * 1000 * 1000),
        frontBufferFlushThreshold: isFilm4kStream ? 20 : 30,
        fragLoadingTimeOut: 30000,
        fragLoadingMaxRetry: 2,
        manifestLoadingTimeOut: 15000,
        levelLoadingTimeOut: 15000,
        ignorePlaylistParsingErrors: true,
        loader: CustomLoader,
      });
      this.hls = hls;

      hls.on(HlsCtor.Events.MANIFEST_PARSED, function () {
        self.autoSelectVietnameseSubtitle();
        v.playbackRate = self.speeds[self.speedIndex];
        v.play().catch(function () {});
        self.emit('tracksChanged');
        self.emit('qualityLabel', self.getActiveQualityShortLabel());
      });

      hls.on(HlsCtor.Events.LEVEL_SWITCHED, function () {
        self.emit('qualityLabel', self.getActiveQualityShortLabel());
      });

      hls.on(HlsCtor.Events.SUBTITLE_TRACKS_UPDATED, function () {
        self.autoSelectVietnameseSubtitle();
        self.emit('tracksChanged');
      });

      hls.on(HlsCtor.Events.AUDIO_TRACKS_UPDATED, function () {
        self.emit('tracksChanged');
      });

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
        // On webOS file://, CORS-blocked manifest returns statusCode 0 -> jump straight to LG Native <video>!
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
        if (!self.currentIsDash && !self.currentNeedsPngUnwrap && !self.fallbackTried) {
          self.play(self.currentMeta, self.currentRawUrl, 'native', true);
        } else if (isFilm4kStream && (data.details === 'bufferAppendError' || data.details === 'bufferFullError')) {
          self.emit('error', 'Phim 4K HDR dung lượng đoạn quá lớn cho bộ nhớ TV LG này — hãy chọn bản 1080p hoặc xem ở Rạp khác.');
        } else {
          self.emit('error', 'Lỗi phát luồng (' + (data.details || 'fatal') + ').');
        }
      });

      hls.loadSource(streamUrl);
      hls.attachMedia(v);
    } else {
      this.engine = 'native';
      this.emit('engine', 'native');
      this.startNativeVideo(streamUrl);
    }
  }

  autoSelectVietnameseSubtitle() {
    if (!this.hls || !Array.isArray(this.hls.subtitleTracks)) return;
    const tracks = this.hls.subtitleTracks;
    for (let i = 0; i < tracks.length; i++) {
      tracks[i].name = cleanSubtitleName(tracks[i].name || tracks[i].lang);
    }
    if (this.hls.subtitleTrack < 0 && tracks.length > 0) {
      const viIdx = tracks.findIndex(function (t) {
        return /^vi/i.test(t.lang || '') || /phụ đề vn|việt/i.test(t.name || '');
      });
      if (viIdx >= 0) this.hls.subtitleTrack = viIdx;
    }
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

  saveCurrentProgress() {
    if (!this.currentRawUrl || this.engine === 'youtube') return;
    saveResume(this.currentRawUrl, this.videoEl.currentTime || 0, this.videoEl.duration || 0);
  }

  togglePlayPause() {
    if (this.engine === 'youtube') {
      this.postYtCmd({ lxbYtCmd: 'togglePlay' });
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
    const dur = this.videoEl.duration;
    if (!Number.isFinite(dur) || dur <= 0) return;
    this.videoEl.currentTime = Math.max(0, Math.min(dur - 1, (this.videoEl.currentTime || 0) + deltaSec));
  }

  seekToRatio(ratio, lastDuration, currentFillPct) {
    const r = Math.max(0, Math.min(1, Number(ratio) || 0));
    if (this.engine === 'youtube') {
      if (lastDuration > 0) {
        this.seekRelative((r - (Number(currentFillPct) || 0) / 100) * lastDuration);
      }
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
    } else {
      this.videoEl.playbackRate = spd;
    }
    return spd;
  }

  getAudioTracks() {
    if (this.engine === 'hls' && this.hls && Array.isArray(this.hls.audioTracks)) {
      return this.hls.audioTracks.map(function (t, i) {
        return { index: i, label: cleanAudioName(t.name || t.lang || ('Âm thanh #' + (i + 1))), active: i === this.hls.audioTrack };
      }, this);
    }
    if (this.engine === 'native' && this.videoEl && this.videoEl.audioTracks && this.videoEl.audioTracks.length) {
      const out = [];
      for (let i = 0; i < this.videoEl.audioTracks.length; i++) {
        const t = this.videoEl.audioTracks[i];
        out.push({ index: i, label: cleanAudioName(t.label || t.language || ('Âm thanh #' + (i + 1))), active: !!t.enabled });
      }
      return out;
    }
    return [];
  }

  selectAudioTrack(idx) {
    if (this.engine === 'hls' && this.hls) {
      this.hls.audioTrack = idx;
    } else if (this.engine === 'native' && this.videoEl && this.videoEl.audioTracks) {
      for (let i = 0; i < this.videoEl.audioTracks.length; i++) {
        try { this.videoEl.audioTracks[i].enabled = (i === idx); } catch (e) {}
      }
    }
  }

  getSubtitleTracks() {
    if (this.engine === 'youtube') {
      return [
        { index: -1, label: 'Tắt phụ đề', active: !this.ytCaptionsEnabled },
        { index: 0, label: 'Bật phụ đề YouTube (VN)', active: !!this.ytCaptionsEnabled },
      ];
    }
    if (this.engine === 'hls' && this.hls && Array.isArray(this.hls.subtitleTracks)) {
      const out = [{ index: -1, label: 'Tắt phụ đề', active: this.hls.subtitleTrack === -1 }];
      this.hls.subtitleTracks.forEach(function (t, i) {
        out.push({ index: i, label: cleanSubtitleName(t.name || t.lang), active: i === this.hls.subtitleTrack });
      }, this);
      return out;
    }
    if (this.engine === 'native' && this.videoEl && this.videoEl.textTracks && this.videoEl.textTracks.length) {
      let anyShowing = false;
      const items = [];
      for (let i = 0; i < this.videoEl.textTracks.length; i++) {
        const t = this.videoEl.textTracks[i];
        if (!t || (t.kind && t.kind !== 'subtitles' && t.kind !== 'captions')) continue;
        const active = t.mode === 'showing';
        if (active) anyShowing = true;
        items.push({ index: i, label: cleanSubtitleName(t.label || t.language), active: active });
      }
      if (items.length) {
        return [{ index: -1, label: 'Tắt phụ đề', active: !anyShowing }].concat(items);
      }
    }
    return [{ index: -1, label: 'Tắt phụ đề', active: true }];
  }

  selectSubtitleTrack(idx) {
    if (this.engine === 'youtube') {
      this.ytCaptionsEnabled = idx >= 0;
      this.postYtCmd({ lxbYtCmd: 'setCaptions', enabled: this.ytCaptionsEnabled });
      return;
    }
    if (this.engine === 'hls' && this.hls) {
      this.hls.subtitleTrack = idx;
    } else if (this.engine === 'native' && this.videoEl && this.videoEl.textTracks) {
      for (let i = 0; i < this.videoEl.textTracks.length; i++) {
        try { this.videoEl.textTracks[i].mode = (i === idx) ? 'showing' : 'disabled'; } catch (e) {}
      }
    }
  }

  getActiveQualityShortLabel() {
    if (this.engine === 'youtube') {
      const q = this.ytSelectedQuality !== 'auto' ? this.ytSelectedQuality : this.ytCurrentQuality;
      if (q && YT_QUALITY_MAP[q]) return YT_QUALITY_MAP[q].split(' ')[0];
      return 'Auto';
    }
    if (this.engine === 'hls' && this.hls && Array.isArray(this.hls.levels)) {
      const idx = this.hls.currentLevel >= 0 ? this.hls.currentLevel : this.hls.loadLevel;
      const lvl = this.hls.levels[idx];
      if (lvl && lvl.height) return formatHeightShort(lvl.height);
      if (this.hls.levels.length === 1 && this.hls.levels[0] && this.hls.levels[0].height) {
        return formatHeightShort(this.hls.levels[0].height);
      }
    }
    if (this.videoEl && this.videoEl.videoHeight > 0) {
      return formatHeightShort(this.videoEl.videoHeight);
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
    if (this.engine === 'hls' && this.hls && Array.isArray(this.hls.levels)) {
      if (this.hls.levels.length > 1) {
        const out = [{ index: -1, label: 'Tự động (ABR)', active: this.hls.currentLevel === -1 || this.hls.autoLevelEnabled }];
        this.hls.levels.forEach(function (lvl, i) {
          const h = lvl.height ? (lvl.height >= 2100 ? '4K (2160p)' : lvl.height + 'p') : (Math.round((lvl.bitrate || 0) / 1000) + ' kbps');
          out.push({ index: i, label: h, active: !this.hls.autoLevelEnabled && this.hls.currentLevel === i });
        }, this);
        return out;
      }
      if (this.hls.levels.length === 1 && this.hls.levels[0] && this.hls.levels[0].height) {
        const h0 = this.hls.levels[0].height >= 2100 ? '4K (2160p)' : (this.hls.levels[0].height + 'p');
        return [{ index: -1, label: 'Tự động (' + h0 + ')', active: true }];
      }
    }
    const cur = this.getActiveQualityShortLabel();
    if (cur && cur !== 'Auto') {
      return [{ index: -1, label: 'Tự động (' + cur + ')', active: true }];
    }
    return [{ index: -1, label: 'Tự động', active: true }];
  }

  selectQualityLevel(idx) {
    if (this.engine === 'youtube') {
      this.ytSelectedQuality = String(idx || 'auto');
      this.postYtCmd({ lxbYtCmd: 'setQuality', quality: this.ytSelectedQuality === 'auto' ? 'default' : this.ytSelectedQuality });
      this.emit('qualityLabel', this.getActiveQualityShortLabel());
      return;
    }
    if (this.engine === 'hls' && this.hls) {
      this.hls.currentLevel = idx;
      this.emit('qualityLabel', this.getActiveQualityShortLabel());
    }
  }

  stop() {
    if (this.saveTimer) { clearInterval(this.saveTimer); this.saveTimer = null; }
    if (this.waitingTimer) { clearTimeout(this.waitingTimer); this.waitingTimer = null; }
    this._bufferingActive = false;
    this.saveCurrentProgress();
    this.currentStreamUrl = '';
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
