// Shared Episode Picker Model & Label Sanitizer (Android APK v1.0.15 Cinema 8 100% Parity).
// Pure functions — zero DOM dependencies, Chrome 53+/56+ safe, directly unit-testable.

const TRAILING_DOMAIN_RE = /(?:\s*[-–—|·/:•]\s*|\s*[\[(]\s*)(?:https?:\/\/)?(?:www\.)?(?:nguonphim\d*\.[a-z0-9.-]+|film4k\.[a-z0-9.-]+|phim\.nguonc\.com|nguonc\.[a-z0-9.-]+|kkphim\.[a-z0-9.-]+|ophim\.[a-z0-9.-]+|vsmov\.[a-z0-9.-]+|mamphim\.[a-z0-9.-]+|hihi[a-z0-9.-]*\.[a-z]{2,}|cobephim\.[a-z0-9.-]+)(?:\s*[\])])?\s*$/i;
const TRAILING_TAG_RE = /\s*(?:[\[(]\s*(?:vietsub|thuy[eế]t\s*minh|l[oồ]ng\s*ti[eế]ng|full\s*hd|hd|4k|fhd|cam|raw|engsub|ph[uụ]\s*[dđ][eề])\s*[\])]|[-–—|·]\s*ch[oọ]n\s*t[aậ]p)\s*$/i;
const FORBIDDEN_SUBTITLE_RE = /(?:r[aạ]p\s*phim\s*9\s*(?:[·\-–—|:]\s*|\(\s*)?nguonc\s*\)?|r[aạ]p\s*9\s*(?:[·\-–—|:]\s*|\(\s*)?nguonc\s*\)?|ngu[oồ]n\s*phim|nguonc)/gi;
const SEASON_RE = /(?:ph[aầ]n|season|ss|m[uù]a|\bp)\s*(\d+)/i;
const EP_NUM_RE = /(?:t[aậ]p|ep(?:isode)?\.?|#)\s*0*(\d+(?:\.\d+)?)|\b0*(\d+(?:\.\d+)?)\b/i;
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
  // Collapse empty brackets left behind after stripping provider names
  s = s.replace(/\(\s*\)|\[\s*\]/g, ' ');
  // Collapse duplicate/stray separators (·, -, –, —, |, •)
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
  let season = 1;
  const sm = SEASON_RE.exec(raw);
  if (sm && sm[1]) {
    const sn = Number(sm[1]);
    if (Number.isFinite(sn) && sn >= 1 && sn <= 99) season = sn;
  }
  const strippedSeason = sm ? raw.replace(sm[0], ' ') : raw;
  let epNum = -1;
  const em = EP_NUM_RE.exec(strippedSeason);
  if (em) {
    const val = Number(em[1] !== undefined ? em[1] : em[2]);
    if (Number.isFinite(val)) epNum = val;
  }
  return {
    season: season,
    epNum: epNum,
    isFull: /\bfull\b|\btr[oọ]n\s*b[oộ]\b/i.test(raw) && epNum < 0,
    fallbackIdx: fallbackIdx || 0,
  };
}

export function cleanEpisodeCardLabel(rawName, season, epNum, hasMultiSeason) {
  let s = sanitizeSubtitle(rawName || '');
  // Strip repeated server/audio tags from card label (server pill already shows audio/server)
  s = s.replace(/\s*[\[(]\s*(?:vietsub|thuy[eế]t\s*minh|l[oồ]ng\s*ti[eế]ng|sub|tm|lt|server\s*\d+|sv\s*\d+|ngu[oồ]n\s*phim|nguonc|hd|fhd|full\s*hd)\s*[\])]/gi, '');
  s = s.replace(/\s*[·\-–—|]\s*(?:vietsub|thuy[eế]t\s*minh|l[oồ]ng\s*ti[eế]ng|server\s*\d+|sv\s*\d+|ngu[oồ]n\s*phim|nguonc)\s*$/gi, '');
  s = s.replace(/\s+/g, ' ').replace(/^[\s·\-–—|•]+|[\s·\-–—|•]+$/g, '').trim();

  if (!s) {
    if (epNum >= 0) s = 'Tập ' + epNum;
    else return 'Tập 1';
  }
  if (/^\d+(?:\.\d+)?$/.test(s)) {
    s = 'Tập ' + s;
  } else if (/^full$/i.test(s)) {
    s = 'Full';
  }
  if (hasMultiSeason && season > 1 && !SEASON_RE.test(s)) {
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

function compareEpisodesAsc(a, b) {
  if (a.season !== b.season) return a.season - b.season;
  const aHas = a.epNum >= 0;
  const bHas = b.epNum >= 0;
  if (aHas && bHas && a.epNum !== b.epNum) return a.epNum - b.epNum;
  if (aHas !== bHas) return aHas ? -1 : 1;
  return a.origIndex - b.origIndex;
}

export function buildEpisodePickerModel(ch, detail, seriesResume, opts) {
  opts = opts || {};
  const isHh3d = !!(opts.isHh3d || (ch && ch.isHh3d) || (detail && detail.isHh3d));
  const isNguonc = !!(opts.isNguonc || (ch && ch.isNguonc) || (detail && detail.isNguonc));
  const siteName = isHh3d ? sanitizeSubtitle((detail && detail.siteName) || (ch && ch.siteName) || '') : '';
  const rawTitle = (detail && detail.title) || (ch && ch.name) || 'Danh sách tập';
  const title = cleanMovieTitle(rawTitle);
  const rawEps = Array.isArray(detail && detail.episodes) ? detail.episodes : [];

  // Detect multi-season across all episodes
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
      isFull: meta.isFull,
      origIndex: i,
    });
  }
  const seasonList = Object.keys(seasonsSeen).map(Number).sort(function (a, b) { return a - b; });
  const hasMultiSeason = seasonList.length > 1;

  // Group episodes by normalized server key
  const serverBuckets = {};
  const serverOrder = [];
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
    }
    const cardLabel = cleanEpisodeCardLabel(item.raw.name, item.season, item.epNum, hasMultiSeason);
    serverBuckets[key].episodes.push({
      id: item.id,
      name: cardLabel,
      rawName: item.raw.name || cardLabel,
      url: item.url,
      server: item.server,
      serverRaw: item.serverRaw,
      season: item.season,
      epNum: item.epNum,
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
    showJumpLatest: function (tabKey) {
      const tab = serverTabs.find(function (t) { return t.key === tabKey; }) || serverTabs[0];
      return !!(tab && tab.episodes.length > 24);
    },
  };
}
