// Shared Episode Normalizer, Natural Sorter & Picker Model (v1.0.8 — ALL Cinemas + HH 3D).
// Pure functions — zero DOM dependencies, Chrome 53+/56+ safe, directly unit-testable.

const TRAILING_DOMAIN_RE = /(?:\s*[-–—|·/:•]\s*|\s*[\[(]\s*)(?:https?:\/\/)?(?:www\.)?(?:nguonphim\d*\.[a-z0-9.-]+|film4k\.[a-z0-9.-]+|phim\.nguonc\.com|nguonc\.[a-z0-9.-]+|kkphim\.[a-z0-9.-]+|ophim\.[a-z0-9.-]+|vsmov\.[a-z0-9.-]+|mamphim\.[a-z0-9.-]+|hihi[a-z0-9.-]*\.[a-z]{2,}|cobephim\.[a-z0-9.-]+)(?:\s*[\])])?\s*$/i;
const TRAILING_TAG_RE = /\s*(?:[\[(]\s*(?:vietsub|thuy[eế]t\s*minh|l[oồ]ng\s*ti[eế]ng|full\s*hd|hd|4k|fhd|cam|raw|engsub|ph[uụ]\s*[dđ][eề])\s*[\])]|[-–—|·]\s*ch[oọ]n\s*t[aậ]p)\s*$/i;
const FORBIDDEN_SUBTITLE_RE = /(?:r[aạ]p\s*phim\s*9\s*(?:[·\-–—|:]\s*|\(\s*)?nguonc\s*\)?|r[aạ]p\s*9\s*(?:[·\-–—|:]\s*|\(\s*)?nguonc\s*\)?|ngu[oồ]n\s*phim|nguonc)/gi;

// Unicode-safe Season pattern: NEVER uses ASCII `\b` (which wrongly matched `p` at the end of Vietnamese `Tập`!)
const SEASON_EXPLICIT_RE = /(?:^|[\s\-–—·|(\[/])(?:ph[aầ]n|season|ss|m[uù]a)\s*0*(\d+)(?=$|[\s\-–—·|)\]/:.,])/i;
const SEASON_SHORT_P_RE = /(?:^|[\s\-–—·|(\[/])p\s*0*(\d+)(?=\s*(?:[·\-–—|:/]|t[aậ]p|ep(?:isode)?\b|$))/i;
const SXXEXX_RE = /(?:^|[\s\-–—·|(\[/])s0*(\d{1,2})\s*e0*(\d+(?:\.\d+)?)(?:\s*[-–—]\s*e?0*(\d+(?:\.\d+)?))?/i;

// Strip resolution/codec/tag brackets like [4K], [1080p], (HD), [Vietsub] before episode number extraction
const EP_NOISE_BRACKET_RE = /[\[(]\s*(?:4k|2k|8k|2160p|1440p|1080p|720p|480p|360p|uhd|fhd|hd|sd|cam|raw|hdr|sdr|10bit|60fps|vietsub|thuy[eế]t\s*minh|l[oồ]ng\s*ti[eế]ng|sub|tm|lt|sv\s*\d+|server\s*\d+|end|full|m[oớ]i)\s*[\])]/gi;
const EP_NOISE_TOKEN_RE = /(?:^|[\s\-–—·|])(?:4k|2k|2160p|1440p|1080p|720p|480p|360p|uhd|fhd)(?=$|[\s\-–—·|])/gi;

// Explicit episode keyword (Tập / Tap / Ep / Episode / #) supporting optional range e.g. "Tập 5-6" or decimal "Tập 10.5"
const EP_KEYWORD_RE = /(?:^|[\s\-–—·|(\[/])(?:t[aậ]p|tap|ep(?:isode)?\.?|#)\s*0*(\d+(?:\.\d+)?)(?:\s*[-–—]\s*0*(\d+(?:\.\d+)?))?/i;
// Standalone range or number e.g. "5-6", "05", "10.5", "172"
const EP_RANGE_NUM_RE = /(?:^|[\s\-–—·|(\[/])0*(\d+(?:\.\d+)?)\s*[-–—]\s*0*(\d+(?:\.\d+)?)(?=$|[\s·|)\]/])/i;
const EP_BARE_NUM_RE = /(?:^|[\s\-–—·|(\[/])0*(\d+(?:\.\d+)?)(?=$|[\s\-–—·|)\]/])/i;

// Specials & extras (sorted consistently after all numbered episodes)
const TRAILER_RE = /(?:^|[\s\-–—·|(\[/])(?:trailer|teaser|preview|nh[aá]\s*h[aà]ng|gi[oớ]i\s*thi[eệ]u)(?=$|[\s\-–—·|)\]/])/i;
const SPECIAL_EP_RE = /(?:^|[\s\-–—·|(\[/])(?:t[aậ]p\s*[dđ][aặ]c\s*bi[eệ]t|[dđ][aặ]c\s*bi[eệ]t|special|ova|oad|sp\d*|ngo[aạ]i\s*truy[eệ]n|extra|bonus|h[aậ]u\s*tr[uư][oờ]ng)(?=$|[\s\-–—·|)\]/])/i;
const FULL_EP_RE = /(?:^|[\s\-–—·|(\[/])(?:full|tr[oọ]n\s*b[oộ]|b[aả]n\s*[dđ][aầ]y\s*[dđ][uủ])(?=$|[\s\-–—·|)\]/])/i;

const VOICEOVER_PHRASE_RE = /(?:thuyet\s*minh|long\s*tieng|dubbed)/i;
const VOICEOVER_TOKEN_RE = /(?:^|[^a-z0-9])(?:tm|lt|dub)(?:[^a-z0-9]|$)/i;
const VOICEOVER_SUFFIX_RE = /(?:^|[^a-z])(?:tik|pro|vip(?:4k|2k|1080p?|720p?|hd|fhd|uhd)?|sv\d*|hd|fhd|uhd|4k|2k|1080p?|720p?)tm(?:$|[_-]|v\d|\d)/i;
const VIETSUB_RE = /(?:vietsub|phu\s*de|\bsub\b)/i;
const LONG_TIENG_RE = /(?:long\s*tieng|\blt\b|dubbed|\bdub\b)/i;
const THUYET_MINH_RE = /(?:thuyet\s*minh|\btm\b)/i;

export function normalizeAsciiLower(raw) {
  let s = String(raw || '').toLowerCase();
  try {
    if (typeof s.normalize === 'function') {
      s = s.normalize('NFD').replace(/[\u0300-\u036f]/g, '');
    }
  } catch (e) {}
  return s.replace(/đ/g, 'd').replace(/\s+/g, ' ').trim();
}

export function isVietnameseVoiceoverOrDubbed(raw) {
  const ascii = normalizeAsciiLower(raw);
  if (!ascii) return false;
  return VOICEOVER_PHRASE_RE.test(ascii) || VOICEOVER_TOKEN_RE.test(ascii) || VOICEOVER_SUFFIX_RE.test(ascii);
}

export function sanitizeSubtitle(raw) {
  let s = String(raw || '');
  if (!s) return '';
  s = s.replace(FORBIDDEN_SUBTITLE_RE, ' ');
  s = s.replace(/(?:https?:\/\/)?(?:www\.)?(?:nguonphim\d*\.[a-z0-9.-]+|film4k\.[a-z0-9.-]+|phim\.nguonc\.com|nguonc\.[a-z0-9.-]+)/gi, ' ');
  s = s.replace(/\(\s*\)|\[\s*\]/g, ' ');
  s = s.replace(/\s*([·\-–—|•])\s*(?:[·\-–—|•]\s*)+/g, ' · ');
  s = s.replace(/\s+/g, ' ').trim();
  s = s.replace(/^[\s·\-–—|•/:]+|[\s·\-–—|•/:]+$/g, '').trim();
  return s;
}

export function cleanMovieTitle(raw) {
  let s = String(raw || '').trim();
  if (!s) return '';
  let prev = '';
  let guard = 0;
  while (s !== prev && guard < 6) {
    prev = s;
    guard++;
    s = s.replace(TRAILING_DOMAIN_RE, '').trim();
    s = s.replace(TRAILING_TAG_RE, '').trim();
    s = s.replace(/\s*·\s*ch[oọ]n\s*t[aậ]p\s*$/i, '').trim();
    s = s.replace(/\s*[-–—|·]\s*ngu[oồ]n\s*phim\s*$/i, '').trim();
    s = s.replace(/\s*[-–—|·]\s*nguonc\s*$/i, '').trim();
  }
  s = s.replace(/\s+/g, ' ').replace(/^[\s·\-–—|•]+|[\s·\-–—|•]+$/g, '').trim();
  return s || String(raw || '').trim();
}

export function normalizeServerGroupLabel(rawServer) {
  let s = sanitizeSubtitle(rawServer || '');
  s = s.replace(/\s*#\d+\s*$/, '').trim();
  const ascii = normalizeAsciiLower(s);
  if (!s || /^server\s*1$/i.test(ascii) || /^default$/i.test(ascii) || /^vsmov$/i.test(ascii)) {
    return s || 'Server 1';
  }
  if (THUYET_MINH_RE.test(ascii) || VOICEOVER_SUFFIX_RE.test(ascii)) {
    return s.length <= 24 ? s : 'Thuyết minh';
  }
  if (LONG_TIENG_RE.test(ascii)) {
    return s.length <= 24 ? s : 'Lồng tiếng';
  }
  if (VIETSUB_RE.test(ascii)) {
    return s.length <= 24 ? s : 'Vietsub';
  }
  return s;
}

export function serverPriorityRank(serverLabel) {
  const ascii = normalizeAsciiLower(serverLabel);
  if (THUYET_MINH_RE.test(ascii) || VOICEOVER_SUFFIX_RE.test(ascii)) return 0; // Thuyết minh
  if (LONG_TIENG_RE.test(ascii)) return 1; // Lồng tiếng
  if (VIETSUB_RE.test(ascii)) return 2; // Vietsub
  return 3; // Khác
}

export function extractSeasonAndEpisode(name, fallbackIdx) {
  const raw = String(name || '').trim();
  const isTrailer = TRAILER_RE.test(raw);
  const isSpecialWord = SPECIAL_EP_RE.test(raw);

  // Clean noise brackets/resolution tags first so "[4K]" or "(1080p)" is never parsed as an episode number
  let work = raw.replace(EP_NOISE_BRACKET_RE, ' ');
  work = work.replace(EP_NOISE_TOKEN_RE, ' ');
  work = work.replace(/\s+/g, ' ').trim();

  let season = 1;
  let epNum = -1;
  let epRangeEnd = -1;

  // 1. S02E05 pattern
  const seM = SXXEXX_RE.exec(work);
  if (seM) {
    const sn = Number(seM[1]);
    const en = Number(seM[2]);
    if (Number.isFinite(sn) && sn >= 1 && sn <= 99) season = sn;
    if (Number.isFinite(en)) epNum = en;
    if (seM[3] !== undefined) {
      const ee = Number(seM[3]);
      if (Number.isFinite(ee) && ee >= en) epRangeEnd = ee;
    }
  } else {
    // 2. Explicit season token ("Phần 2", "Season 2", "P2 · Tập 1") — NEVER matches inside "Tập"!
    const sm = SEASON_EXPLICIT_RE.exec(work) || SEASON_SHORT_P_RE.exec(work);
    let stripped = work;
    if (sm && sm[1]) {
      const sn = Number(sm[1]);
      if (Number.isFinite(sn) && sn >= 1 && sn <= 99) season = sn;
      stripped = (work.slice(0, sm.index) + ' ' + work.slice(sm.index + sm[0].length)).replace(/\s+/g, ' ').trim();
    }

    // 3. Episode number extraction
    const kwM = EP_KEYWORD_RE.exec(stripped);
    if (kwM) {
      const n1 = Number(kwM[1]);
      if (Number.isFinite(n1)) epNum = n1;
      if (kwM[2] !== undefined) {
        const n2 = Number(kwM[2]);
        if (Number.isFinite(n2) && n2 >= n1) epRangeEnd = n2;
      }
    } else if (!isTrailer && !isSpecialWord) {
      const rgM = EP_RANGE_NUM_RE.exec(stripped);
      if (rgM) {
        const n1 = Number(rgM[1]);
        const n2 = Number(rgM[2]);
        if (Number.isFinite(n1)) epNum = n1;
        if (Number.isFinite(n2) && n2 >= n1) epRangeEnd = n2;
      } else {
        const bm = EP_BARE_NUM_RE.exec(stripped);
        if (bm) {
          const n1 = Number(bm[1]);
          if (Number.isFinite(n1)) epNum = n1;
        }
      }
    } else if (isSpecialWord) {
      // Allow optional special numbering like "OVA 2" or "Special 1"
      const bm = EP_BARE_NUM_RE.exec(stripped);
      if (bm) {
        const n1 = Number(bm[1]);
        if (Number.isFinite(n1)) epNum = n1;
      }
    }
  }

  const isFull = FULL_EP_RE.test(work) && epNum < 0 && !isTrailer && !isSpecialWord;
  // specialRank: 0 = regular numbered episode, 1 = Full, 2 = Special/OVA/Extra, 3 = Trailer/Preview, 4 = other unnumbered
  let specialRank = 0;
  if (isTrailer) specialRank = 3;
  else if (isSpecialWord) specialRank = 2;
  else if (isFull) specialRank = 1;
  else if (epNum < 0) specialRank = 4;

  return {
    season: season,
    epNum: epNum,
    epRangeEnd: epRangeEnd,
    isFull: isFull,
    isSpecial: specialRank > 0,
    specialRank: specialRank,
    fallbackIdx: fallbackIdx || 0,
  };
}

export function cleanEpisodeCardLabel(rawName, season, epNum, hasMultiSeason) {
  let s = sanitizeSubtitle(rawName || '');
  s = s.replace(/\s*[\[(]\s*(?:vietsub|thuy[eế]t\s*minh|l[oồ]ng\s*ti[eế]ng|sub|tm|lt|server\s*\d+|sv\s*\d+|ngu[oồ]n\s*phim|nguonc|hd|fhd|full\s*hd)\s*[\])]/gi, '');
  s = s.replace(/\s*[·\-–—|]\s*(?:vietsub|thuy[eế]t\s*minh|l[oồ]ng\s*ti[eế]ng|server\s*\d+|sv\s*\d+|ngu[oồ]n\s*phim|nguonc)\s*$/gi, '');
  s = s.replace(/\s+/g, ' ').replace(/^[\s·\-–—|•]+|[\s·\-–—|•]+$/g, '').trim();

  if (!s) {
    if (epNum >= 0) s = 'Tập ' + epNum;
    else return 'Tập 1';
  }
  if (/^\d+(?:\.\d+)?(?:\s*[-–—]\s*\d+(?:\.\d+)?)?$/.test(s)) {
    s = 'Tập ' + s.replace(/\s*[-–—]\s*/, '-');
  } else if (/^full$/i.test(s)) {
    s = 'Full';
  }
  if (hasMultiSeason && season > 1 && !SEASON_EXPLICIT_RE.test(s) && !SEASON_SHORT_P_RE.test(s)) {
    s = 'P' + season + ' · ' + s;
  }
  return s;
}

export function formatMmSs(sec) {
  const s = Math.max(0, Math.floor(Number(sec) || 0));
  const h = Math.floor(s / 3600);
  const m = Math.floor((s % 3600) / 60);
  const r = s % 60;
  const pad = function (n) { return (n < 10 ? '0' : '') + n; };
  return h > 0 ? (h + ':' + pad(m) + ':' + pad(r)) : (pad(m) + ':' + pad(r));
}

export function compareEpisodesAsc(a, b) {
  const aRank = typeof a.specialRank === 'number' ? a.specialRank : (a.epNum >= 0 ? 0 : 4);
  const bRank = typeof b.specialRank === 'number' ? b.specialRank : (b.epNum >= 0 ? 0 : 4);
  if (aRank !== bRank) return aRank - bRank;

  const aSeason = Number(a.season) || 1;
  const bSeason = Number(b.season) || 1;
  if (aSeason !== bSeason) return aSeason - bSeason;

  const aNum = typeof a.epNum === 'number' ? a.epNum : -1;
  const bNum = typeof b.epNum === 'number' ? b.epNum : -1;
  const aHas = aNum >= 0;
  const bHas = bNum >= 0;
  if (aHas && bHas && aNum !== bNum) return aNum - bNum;
  if (aHas !== bHas) return aHas ? -1 : 1;

  const aEnd = typeof a.epRangeEnd === 'number' ? a.epRangeEnd : -1;
  const bEnd = typeof b.epRangeEnd === 'number' ? b.epRangeEnd : -1;
  if (aEnd !== bEnd) return aEnd - bEnd;

  const aIdx = typeof a.origIndex === 'number' ? a.origIndex : 0;
  const bIdx = typeof b.origIndex === 'number' ? b.origIndex : 0;
  return aIdx - bIdx;
}

function buildEpDedupeKey(meta, rawName) {
  if (meta.specialRank === 0 && meta.epNum >= 0) {
    const nKey = Math.abs(meta.epNum - Math.round(meta.epNum)) < 0.0001 ? String(Math.round(meta.epNum)) : String(meta.epNum);
    const rKey = meta.epRangeEnd >= 0 ? ('-' + meta.epRangeEnd) : '';
    return 's' + meta.season + ':n:' + nKey + rKey;
  }
  return 's' + meta.season + ':sp' + meta.specialRank + ':' + normalizeAsciiLower(rawName);
}

// Single shared normalizer + deduplicator + natural ascending sorter used by ALL cinemas & HH 3D
export function normalizeAndSortEpisodes(rawEpisodes, opts) {
  opts = opts || {};
  const list = Array.isArray(rawEpisodes) ? rawEpisodes : [];
  if (!list.length) return [];
  const dedupePerServer = opts.dedupe !== false;

  const seenByServer = {};
  const enriched = [];

  for (let i = 0; i < list.length; i++) {
    const ep = list[i];
    if (!ep || !ep.url) continue;
    const rawName = String(ep.name || '').trim();
    const meta = extractSeasonAndEpisode(rawName, i);
    const srvRaw = ep.server || opts.defaultServer || 'Server 1';
    const srvKey = normalizeAsciiLower(normalizeServerGroupLabel(srvRaw)) || 'server-1';

    if (dedupePerServer) {
      const dKey = srvKey + '|' + buildEpDedupeKey(meta, rawName);
      if (seenByServer[dKey] !== undefined) {
        // Keep the better candidate if the existing one has no m3u8/embed or is non-dubbed while new one has m3u8
        const prevIdx = seenByServer[dKey];
        const prevItem = enriched[prevIdx];
        const newHasM3u8 = !!ep.m3u8;
        const prevHasM3u8 = !!(prevItem && prevItem.ep && prevItem.ep.m3u8);
        if (newHasM3u8 && !prevHasM3u8) {
          enriched[prevIdx] = {
            ep: ep,
            season: meta.season,
            epNum: meta.epNum,
            epRangeEnd: meta.epRangeEnd,
            specialRank: meta.specialRank,
            isSpecial: meta.isSpecial,
            isFull: meta.isFull,
            origIndex: i,
          };
        }
        continue;
      }
      seenByServer[dKey] = enriched.length;
    }

    enriched.push({
      ep: ep,
      season: meta.season,
      epNum: meta.epNum,
      epRangeEnd: meta.epRangeEnd,
      specialRank: meta.specialRank,
      isSpecial: meta.isSpecial,
      isFull: meta.isFull,
      origIndex: i,
    });
  }

  enriched.sort(compareEpisodesAsc);
  return enriched.map(function (x) { return x.ep; });
}

// Find true highest numbered episode index inside a sorted tab (ignores trailing OVA/Trailer!)
export function findLatestEpisodeIndex(episodes) {
  if (!Array.isArray(episodes) || !episodes.length) return -1;
  let bestIdx = -1;
  for (let i = 0; i < episodes.length; i++) {
    const ep = episodes[i];
    const rank = typeof ep.specialRank === 'number' ? ep.specialRank : (ep.epNum >= 0 ? 0 : 4);
    if (rank === 0 && ep.epNum >= 0) bestIdx = i;
  }
  return bestIdx >= 0 ? bestIdx : (episodes.length - 1);
}

export function buildEpisodePickerModel(ch, detail, seriesResume, opts) {
  opts = opts || {};
  const isHh3d = !!(opts.isHh3d || (ch && ch.isHh3d) || (detail && detail.isHh3d));
  const isNguonc = !!(opts.isNguonc || (ch && ch.isNguonc) || (detail && detail.isNguonc));
  const siteName = isHh3d ? sanitizeSubtitle((detail && detail.siteName) || (ch && ch.siteName) || '') : '';
  const rawTitle = (detail && detail.title) || (ch && ch.name) || 'Danh sách tập';
  const title = cleanMovieTitle(rawTitle);
  const rawEps = Array.isArray(detail && detail.episodes) ? detail.episodes : [];

  const parsed = [];
  const seasonsSeen = {};
  for (let i = 0; i < rawEps.length; i++) {
    const ep = rawEps[i];
    if (!ep || !ep.url) continue;
    const meta = extractSeasonAndEpisode(ep.name || '', i);
    const srvRaw = ep.server || (detail && detail.defaultServer) || 'Server 1';
    const srvNorm = normalizeServerGroupLabel(srvRaw);
    seasonsSeen[meta.season] = true;
    parsed.push({
      raw: ep,
      id: ep.id || ('ep-' + i),
      url: ep.url,
      serverRaw: srvRaw,
      server: srvNorm,
      season: meta.season,
      epNum: meta.epNum,
      epRangeEnd: meta.epRangeEnd,
      specialRank: meta.specialRank,
      isSpecial: meta.isSpecial,
      isFull: meta.isFull,
      origIndex: i,
    });
  }
  const seasonList = Object.keys(seasonsSeen).map(Number).sort(function (a, b) { return a - b; });
  const hasMultiSeason = seasonList.length > 1;

  // Group episodes by normalized server key, deduplicating per server tab
  const serverBuckets = {};
  const serverOrder = [];
  const seenInTab = {};
  for (let i = 0; i < parsed.length; i++) {
    const item = parsed[i];
    const key = normalizeAsciiLower(item.server) || 'server-1';
    if (!serverBuckets[key]) {
      serverBuckets[key] = {
        key: key,
        label: item.server,
        rank: serverPriorityRank(item.server),
        firstIdx: i,
        episodes: [],
      };
      serverOrder.push(key);
      seenInTab[key] = {};
    }
    const dedupeKey = buildEpDedupeKey(item, item.raw.name || '');
    if (seenInTab[key][dedupeKey] !== undefined) {
      // Keep direct m3u8 if the new duplicate has one and the earlier one did not
      const prevPos = seenInTab[key][dedupeKey];
      const prevEp = serverBuckets[key].episodes[prevPos];
      if (item.raw.m3u8 && prevEp && !prevEp.m3u8) {
        prevEp.m3u8 = item.raw.m3u8;
        prevEp.embed = item.raw.embed || prevEp.embed;
        prevEp.url = item.url;
      }
      continue;
    }

    const cardLabel = cleanEpisodeCardLabel(item.raw.name, item.season, item.epNum, hasMultiSeason);
    seenInTab[key][dedupeKey] = serverBuckets[key].episodes.length;
    serverBuckets[key].episodes.push({
      id: item.id,
      name: cardLabel,
      rawName: item.raw.name || cardLabel,
      url: item.url,
      server: item.server,
      serverRaw: item.serverRaw,
      season: item.season,
      epNum: item.epNum,
      epRangeEnd: item.epRangeEnd,
      specialRank: item.specialRank,
      isSpecial: item.isSpecial,
      origIndex: item.origIndex,
      epKey: item.raw.epKey || '',
      embed: item.raw.embed || '',
      m3u8: item.raw.m3u8 || '',
      siteId: item.raw.siteId || '',
      isEmbed3d: !!item.raw.isEmbed3d,
    });
  }

  // Sort episodes strictly ascending inside every server tab & sort server tabs by priority
  const serverTabs = serverOrder.map(function (k) {
    const b = serverBuckets[k];
    b.episodes.sort(compareEpisodesAsc);
    b.latestIndex = findLatestEpisodeIndex(b.episodes);
    return b;
  });
  serverTabs.sort(function (a, b) {
    if (a.rank !== b.rank) return a.rank - b.rank;
    return a.firstIdx - b.firstIdx;
  });

  const showServerTabs = serverTabs.length >= 2;
  const totalUniqueEpCount = serverTabs.length ? serverTabs[0].episodes.length : 0;
  const isDirectPlay = parsed.length <= 1 || (serverTabs.length === 1 && serverTabs[0].episodes.length <= 1);

  // Auto-select server tab matching last-watched episode if available
  let activeServerKey = serverTabs.length ? serverTabs[0].key : '';
  let resumeMatch = null;
  if (seriesResume && (seriesResume.epUrl || seriesResume.epId || seriesResume.server)) {
    for (let t = 0; t < serverTabs.length; t++) {
      const tab = serverTabs[t];
      for (let e = 0; e < tab.episodes.length; e++) {
        const ep = tab.episodes[e];
        if ((seriesResume.epUrl && ep.url === seriesResume.epUrl) || (seriesResume.epId && ep.id === seriesResume.epId)) {
          activeServerKey = tab.key;
          resumeMatch = {
            serverKey: tab.key,
            epIndex: e,
            ep: ep,
            pos: Number(seriesResume.pos) || 0,
            dur: Number(seriesResume.dur) || 0,
            label: '▶ Tiếp tục xem: ' + ep.name + (Number(seriesResume.pos) >= 5 ? (' (' + formatMmSs(seriesResume.pos) + ')') : ''),
          };
          break;
        }
      }
      if (resumeMatch) break;
    }
    if (!resumeMatch && seriesResume.server) {
      const wantSrv = normalizeAsciiLower(normalizeServerGroupLabel(seriesResume.server));
      const hitTab = serverTabs.find(function (t) { return t.key === wantSrv; });
      if (hitTab) activeServerKey = hitTab.key;
    }
  }

  const buildSubtitle = function (tabKey) {
    const tab = serverTabs.find(function (t) { return t.key === tabKey; }) || serverTabs[0];
    const count = tab ? tab.episodes.length : totalUniqueEpCount;
    const parts = [];
    if (showServerTabs && tab && tab.label) {
      parts.push(sanitizeSubtitle(tab.label));
    }
    if (isHh3d && siteName && !isNguonc) {
      parts.push(siteName);
    }
    parts.push(count + ' tập');
    parts.push('Chọn tập để xem');
    return sanitizeSubtitle(parts.join(' · '));
  };

  return {
    title: title,
    poster: (detail && detail.poster) || (ch && ch.logo) || '',
    isHh3d: isHh3d,
    isNguonc: isNguonc,
    siteName: siteName,
    hasMultiSeason: hasMultiSeason,
    seasons: seasonList,
    serverTabs: serverTabs,
    showServerTabs: showServerTabs,
    activeServerKey: activeServerKey,
    isDirectPlay: isDirectPlay,
    resumeMatch: resumeMatch,
    buildSubtitle: buildSubtitle,
    subtitle: buildSubtitle(activeServerKey),
    getLatestIndex: function (tabKey) {
      const tab = serverTabs.find(function (t) { return t.key === tabKey; }) || serverTabs[0];
      return tab ? tab.latestIndex : -1;
    },
    showJumpLatest: function (tabKey) {
      const tab = serverTabs.find(function (t) { return t.key === tabKey; }) || serverTabs[0];
      return !!(tab && tab.episodes.length > 24);
    },
  };
}
