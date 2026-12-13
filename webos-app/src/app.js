// LuXuBu TV LG webOS 10-Foot Application Controller
// 100% Parity with Samsung Tizen 3.0+ build + LG Remote (Back=461, Media keys) & Magic Remote pointer/wheel optimization.

import {
  APP_VERSION_CODE,
  APP_VERSION_NAME,
  CINEMA_PROVIDERS,
  PRIMARY_HOST,
  checkWebosUpdate,
  cinemaShortLabel,
  extractYoutubeId,
  fetchEpisodes,
  fetchPlaylistForSource,
  fetchSources,
  getActiveHost,
  getAuthorizedMovieProviders,
  getEnginePref,
  getOrCreateDeviceId,
  isFavorite,
  loadFavorites,
  loadRecents,
  normalizeVi,
  postAccess,
  prepareSearchedMovie,
  recordRecent,
  searchAllCinemas,
  searchYoutubeCatalog,
  setEnginePref,
  toggleFavorite,
} from './backend.js';
import {
  exitWebOsApp,
  getLgDeviceInfo,
  initMagicRemoteCursor,
  initWebOsDeviceInfo,
  isMagicRemoteVisible,
} from './webos-bridge.js';
import { WebOSDualPlayer } from './player.js';

const $ = function (id) { return document.getElementById(id); };

const state = {
  screen: 'splash', // 'splash' | 'home' | 'catalog' | 'player'
  modalOpen: false,
  activationRequired: false,
  skippedUpdate: false,
  sources: [],
  activeSource: null,
  parsedM3u: null,
  activeGroup: '',
  visibleChannels: [],
  focusedEl: null,
  playerCtx: null, // { channel, episodes, epIdx, siblings }
  osdVisible: true,
  osdTimer: null,
  seekFlashTimer: null,
  lastDuration: 0,
  tierLabel: 'Miễn phí',
  licenseExpiryText: 'Đang kiểm tra...',
  heartbeatTimer: null,
  lastHeartbeatAt: 0,
  lastAccessSignature: '',
  sportsRefreshTimer: null,
  sportsRefreshing: false,
  searchState: null, // { mode: 'cinema'|'youtube'|'local', query, scope, page, more, errors }
  searchSeq: 0,
  lastPointerOsdAt: 0,
};

let player = null;

function showToast(msg) {
  const t = $('toast');
  t.textContent = msg;
  t.classList.remove('hidden');
  clearTimeout(t._tm);
  t._tm = setTimeout(function () { t.classList.add('hidden'); }, 2600);
}

function setScreen(name) {
  state.screen = name;
  ['splash', 'home', 'catalog', 'player'].forEach(function (s) {
    $('screen-' + s).classList.toggle('active', s === name);
  });
}

function setFocus(el, fromPointer) {
  if (state.focusedEl) state.focusedEl.classList.remove('focused');
  state.focusedEl = el || null;
  if (el) {
    el.classList.add('focused');
    if (!fromPointer) {
      try { el.focus(); } catch (e) {}
      try { el.scrollIntoView({ block: 'nearest', inline: 'nearest' }); } catch (e) {}
    }
  }
}

function getActiveFocusables() {
  const root = state.modalOpen ? $('modal-box') : $('screen-' + state.screen);
  if (!root) return [];
  return Array.prototype.slice.call(root.querySelectorAll('.focusable')).filter(function (el) {
    if (el.offsetParent === null || el.disabled) return false;
    if (el.getAttribute('data-zone') === 'osd-center') {
      const centerWrap = $('p-center-controls');
      if (centerWrap && centerWrap.classList.contains('center-occluded')) return false;
    }
    return true;
  });
}

function movePlayerOsdFocus(dir) {
  const errEl = $('player-error');
  if (errEl && !errEl.classList.contains('hidden')) {
    const errBtns = Array.prototype.slice.call(errEl.querySelectorAll('.focusable')).filter(function (el) {
      return el.offsetParent !== null && !el.disabled;
    });
    if (!errBtns.length) return true;
    const curIdx = errBtns.indexOf(state.focusedEl);
    if (curIdx < 0) { setFocus(errBtns[0]); return true; }
    if (dir === 'left' && curIdx > 0) setFocus(errBtns[curIdx - 1]);
    else if (dir === 'right' && curIdx < errBtns.length - 1) setFocus(errBtns[curIdx + 1]);
    return true;
  }

  const all = getActiveFocusables();
  const rowOrder = ['osd-top', 'osd-center', 'osd-seek', 'osd-ctrl'];
  const rows = [];
  for (let i = 0; i < rowOrder.length; i++) {
    const z = rowOrder[i];
    const items = all.filter(function (el) { return el.getAttribute('data-zone') === z; });
    if (items.length) rows.push({ zone: z, items: items });
  }
  if (!rows.length) return true;

  let rowIdx = -1;
  let itemIdx = -1;
  for (let r = 0; r < rows.length; r++) {
    const idx = rows[r].items.indexOf(state.focusedEl);
    if (idx >= 0) { rowIdx = r; itemIdx = idx; break; }
  }
  if (rowIdx < 0) {
    const centerRow = rows.find(function (r) { return r.zone === 'osd-center'; });
    const playBtn = $('btn-p-play');
    if (centerRow && centerRow.items.indexOf(playBtn) >= 0) setFocus(playBtn);
    else setFocus(rows[0].items[0]);
    return true;
  }

  const curRow = rows[rowIdx];
  if (dir === 'left') {
    if (itemIdx > 0) setFocus(curRow.items[itemIdx - 1]);
    return true;
  }
  if (dir === 'right') {
    if (itemIdx < curRow.items.length - 1) setFocus(curRow.items[itemIdx + 1]);
    return true;
  }

  const targetRowIdx = dir === 'up' ? (rowIdx - 1) : (rowIdx + 1);
  if (targetRowIdx < 0 || targetRowIdx >= rows.length) return true;
  const targetRow = rows[targetRowIdx];
  if (targetRow.zone === 'osd-center') {
    const playBtn = $('btn-p-play');
    if (targetRow.items.indexOf(playBtn) >= 0) { setFocus(playBtn); return true; }
  }
  if (targetRow.zone === 'osd-ctrl' && curRow.zone === 'osd-center') {
    setFocus(targetRow.items[0]);
    return true;
  }
  const curRect = state.focusedEl.getBoundingClientRect();
  const cx = curRect.left + curRect.width / 2;
  let nearest = targetRow.items[0];
  let bestDist = Infinity;
  for (let j = 0; j < targetRow.items.length; j++) {
    const r = targetRow.items[j].getBoundingClientRect();
    const dist = Math.abs((r.left + r.width / 2) - cx);
    if (dist < bestDist) { bestDist = dist; nearest = targetRow.items[j]; }
  }
  setFocus(nearest);
  return true;
}

function moveSpatialFocus(dir) {
  if (state.screen === 'player' && !state.modalOpen) {
    movePlayerOsdFocus(dir);
    return;
  }
  const all = getActiveFocusables();
  if (!all.length) return;
  if (!state.focusedEl || all.indexOf(state.focusedEl) < 0) {
    setFocus(all[0]);
    return;
  }
  const cur = state.focusedEl.getBoundingClientRect();
  const cx = cur.left + cur.width / 2;
  const cy = cur.top + cur.height / 2;
  let best = null;
  let bestScore = Infinity;

  for (let i = 0; i < all.length; i++) {
    const el = all[i];
    if (el === state.focusedEl) continue;
    const r = el.getBoundingClientRect();
    const x = r.left + r.width / 2;
    const y = r.top + r.height / 2;
    const dx = x - cx;
    const dy = y - cy;
    let primary = 0, secondary = 0;
    if (dir === 'left') { if (dx >= -6) continue; primary = -dx; secondary = Math.abs(dy); }
    else if (dir === 'right') { if (dx <= 6) continue; primary = dx; secondary = Math.abs(dy); }
    else if (dir === 'up') { if (dy >= -6) continue; primary = -dy; secondary = Math.abs(dx); }
    else if (dir === 'down') { if (dy <= 6) continue; primary = dy; secondary = Math.abs(dx); }
    const score = primary + secondary * 2.2;
    if (score < bestScore) {
      bestScore = score;
      best = el;
    }
  }
  if (best) setFocus(best);
}

// MARK: - Clock
function pad2(n) { return (n < 10 ? '0' : '') + n; }
function updateClock() {
  const d = new Date();
  const hh = pad2(d.getHours());
  const mm = pad2(d.getMinutes());
  const dd = pad2(d.getDate());
  const mo = pad2(d.getMonth() + 1);
  $('clock-box').textContent = hh + ':' + mm + ' · ' + dd + '/' + mo;
}

// MARK: - Bootstrap & Home
function formatLicenseExpiry(access) {
  const sess = String((access && access.sessionType) || '').toLowerCase();
  const exp = Number((access && access.expires) || 0);
  if (sess === 'paid' && exp > 0) {
    const vn = new Date((exp + 7 * 3600) * 1000);
    const pad = function (n) { return (n < 10 ? '0' : '') + n; };
    const dateStr = pad(vn.getUTCDate()) + '/' + pad(vn.getUTCMonth() + 1) + '/' + vn.getUTCFullYear() + ' ' + pad(vn.getUTCHours()) + ':' + pad(vn.getUTCMinutes());
    const refNow = Number((access && access.serverTime) || 0) || Math.floor(Date.now() / 1000);
    const remSec = exp - refNow;
    if (remSec <= 0) return dateStr + ' (đã hết hạn)';
    const remDays = Math.floor(remSec / 86400);
    if (remDays >= 1) return dateStr + ' (còn ' + remDays + ' ngày)';
    const remHours = Math.max(1, Math.ceil(remSec / 3600));
    return dateStr + ' (còn ' + remHours + ' giờ)';
  }
  const mode = String((access && access.activationMode) || '').toLowerCase();
  if (access && access.ok && (sess === 'guest' || mode === 'free')) {
    return 'Miễn phí (chưa gắn key)';
  }
  return (access && access.ok) ? 'Đang hoạt động' : 'Chưa kích hoạt / Hết hạn';
}

function computeAccessSignature(access) {
  if (!access || typeof access !== 'object') return '';
  return [
    String(!!access.ok),
    String(access.activationMode || ''),
    String(access.policyMode || ''),
    String(access.policyRevision || ''),
    String(access.catalogRevision || ''),
  ].join('|');
}

function stopSportsAutoRefresh() {
  if (state.sportsRefreshTimer) {
    clearInterval(state.sportsRefreshTimer);
    state.sportsRefreshTimer = null;
  }
}

function startSportsAutoRefresh() {
  stopSportsAutoRefresh();
  if (!state.activeSource || !state.activeSource.isSports) return;
  state.sportsRefreshTimer = setInterval(function () {
    // Strictly NEVER interrupt active playback, modals, or search results
    if (state.screen !== 'catalog' || state.modalOpen || state.searchState) return;
    if (!state.activeSource || !state.activeSource.isSports) {
      stopSportsAutoRefresh();
      return;
    }
    refreshSportsCatalog(true);
  }, 2 * 60 * 1000);
}

async function performHeartbeatCheck() {
  try {
    const access = await postAccess('check', '', true);
    state.lastHeartbeatAt = Date.now();
    updateHomeMeta(access);
    const sig = computeAccessSignature(access);
    const changed = !!state.lastAccessSignature && sig !== state.lastAccessSignature;
    state.lastAccessSignature = sig;
    if (!access.ok) {
      stopSportsAutoRefresh();
      state.sources = [];
      state.activeSource = null;
      renderHome();
      if (state.screen === 'player') closePlayer();
      setScreen('home');
      openActivationModal(access.message || 'Mã kích hoạt đã hết hạn hoặc bị thu hồi.', true);
      return;
    }
    if (changed || !state.sources.length) {
      try {
        const nextSources = await fetchSources();
        state.sources = nextSources;
        renderHome();
        if (state.screen === 'catalog' && state.activeSource) {
          const stillExists = nextSources.some(function (s) { return s.id === state.activeSource.id; });
          if (!stillExists) {
            stopSportsAutoRefresh();
            state.activeSource = null;
            setScreen('home');
            const first = $('home-grid').querySelector('.focusable');
            if (first) setFocus(first);
            showToast('Danh sách nguồn vừa được cập nhật.');
          }
        }
      } catch (e) {}
    }
  } catch (e) {
    // Transient network error during background heartbeat: keep watching uninterrupted
  }
}

function startHeartbeat() {
  if (state.heartbeatTimer) {
    clearInterval(state.heartbeatTimer);
    state.heartbeatTimer = null;
  }
  state.heartbeatTimer = setInterval(performHeartbeatCheck, 15 * 60 * 1000);
}

async function bootstrap() {
  setScreen('splash');
  $('splash-msg').textContent = 'Đang kết nối máy chủ LuXuBu TV...';
  try {
    const access = await postAccess('check', '', state.skippedUpdate);
    state.lastHeartbeatAt = Date.now();
    state.lastAccessSignature = computeAccessSignature(access);
    updateHomeMeta(access);
    startHeartbeat();

    if (access.webosUpdate && access.webosUpdate.enabled && access.webosUpdate.updateAvailable && !state.skippedUpdate) {
      openUpdateModal(access.webosUpdate);
    }

    if (!access.ok) {
      stopSportsAutoRefresh();
      state.sources = [];
      renderHome();
      setScreen('home');
      openActivationModal(access.message || 'Vui lòng nhập mã kích hoạt.', true);
      return;
    }
    state.sources = await fetchSources();
    renderHome();
    setScreen('home');
    const first = $('home-grid').querySelector('.focusable');
    if (first) setFocus(first);
  } catch (err) {
    $('splash-msg').textContent = 'Lỗi kết nối: ' + (err.message || err);
    setTimeout(bootstrap, 5000);
  }
}

function updateHomeMeta(access) {
  const host = getActiveHost();
  $('server-dot').classList.toggle('standby', host !== PRIMARY_HOST);
  const mode = String(access.activationMode || access.tier || '').toLowerCase();
  const tierText = mode === 'vip' ? 'VIP' : mode === 'standard' ? 'Tiêu chuẩn' : (mode === 'free' ? 'Miễn phí' : (access.ok ? 'Đã kích hoạt' : 'Chưa kích hoạt'));
  state.tierLabel = tierText;
  state.licenseExpiryText = formatLicenseExpiry(access);
  $('tier-label').textContent = tierText;
  if (access.homeTitle) $('home-subtitle').textContent = access.homeTitle;
  if (access.announcement && access.announcement.enabled && access.announcement.message) {
    $('home-announcement').textContent = (access.announcement.title ? access.announcement.title + ': ' : '') + access.announcement.message;
    $('home-announcement').classList.remove('hidden');
  } else {
    $('home-announcement').classList.add('hidden');
  }
}

function sourceEmoji(src) {
  if (src.isSports) return '⚽';
  if (src.isTivi) return '📺';
  if (src.isFilm4k) return '🎬';
  if (src.isMovie) return '🎞️';
  return '▶️';
}

function renderHome() {
  const grid = $('home-grid');
  grid.innerHTML = '';
  state.sources.forEach(function (src) {
    const btn = document.createElement('button');
    btn.className = 'source-card focusable';
    btn.innerHTML = '<div class="source-card-icon">' + sourceEmoji(src) + '</div><div class="source-card-name"></div>';
    btn.querySelector('.source-card-name').textContent = src.name;
    btn.onclick = function () { openCatalog(src); };
    grid.appendChild(btn);
  });
}

// Render sports live/upcoming status circles as crisp CSS dots (consistent across all LG webOS versions)
const STATUS_DOT_RE = /(\uD83D\uDFE2|\uD83D\uDD34|\uD83D\uDFE1|\uD83D\uDFE0)/g;

function detectSportStatusKind(text) {
  const s = String(text || '');
  if (s.indexOf('\uD83D\uDFE2') >= 0) return 'live';
  if (s.indexOf('\uD83D\uDD34') >= 0) return 'wait';
  return '';
}

function renderRichTitle(el, rawText) {
  el.textContent = '';
  const str = String(rawText || '');
  const span = document.createElement('span');
  span.className = 'rich-title';
  let lastIdx = 0;
  STATUS_DOT_RE.lastIndex = 0;
  let m;
  while ((m = STATUS_DOT_RE.exec(str)) !== null) {
    if (m.index > lastIdx) {
      span.appendChild(document.createTextNode(str.slice(lastIdx, m.index)));
    }
    const dot = document.createElement('span');
    const tok = m[1];
    dot.className = 'sport-dot ' + (tok === '\uD83D\uDFE2' ? 'sport-dot-live' : tok === '\uD83D\uDD34' ? 'sport-dot-wait' : 'sport-dot-warn');
    span.appendChild(dot);
    lastIdx = m.index + tok.length;
    if (str[lastIdx] === ' ') lastIdx++;
  }
  if (lastIdx < str.length) {
    span.appendChild(document.createTextNode(str.slice(lastIdx)));
  }
  el.appendChild(span);
}

const SIDEBAR_SEARCH_MOVIE = '🔍 TÌM PHIM · 7 RẠP';
const SIDEBAR_SEARCH_YT = '🔍 TÌM VIDEO YOUTUBE';

// MARK: - Catalog
function buildCatalogGroups(src, parsed) {
  const groups = (parsed && parsed.groups) ? parsed.groups.slice() : [];
  if (src.isMovie || src.isFilm4k) {
    if (groups.indexOf(SIDEBAR_SEARCH_MOVIE) < 0) groups.unshift(SIDEBAR_SEARCH_MOVIE);
    if (groups.indexOf('PHIM ĐÃ XEM') < 0) groups.push('PHIM ĐÃ XEM');
    if (groups.indexOf('PHIM YÊU THÍCH') < 0) groups.push('PHIM YÊU THÍCH');
  } else if (src.isYoutubeSource) {
    if (groups.indexOf(SIDEBAR_SEARCH_YT) < 0) groups.unshift(SIDEBAR_SEARCH_YT);
  }
  return groups;
}

function updateCatalogHeaderButtons(src) {
  const isSports = !!(src && src.isSports);
  const leftBtn = $('btn-cat-sports-refresh');
  const rightBtn = $('btn-cat-refresh');
  if (leftBtn) leftBtn.classList.toggle('hidden', !isSports);
  if (rightBtn) rightBtn.classList.toggle('hidden', isSports);
}

async function refreshSportsCatalog(silent) {
  const src = state.activeSource;
  if (!src || !src.isSports || state.sportsRefreshing) return;
  state.sportsRefreshing = true;
  const btn = $('btn-cat-sports-refresh');
  if (!silent && btn) btn.textContent = '↻ Đang tải...';
  try {
    const parsed = await fetchPlaylistForSource(src);
    if (!state.activeSource || state.activeSource.id !== src.id) return;
    const prevGroup = state.activeGroup;
    const prevFocus = state.focusedEl;
    const prevFocusZone = prevFocus ? prevFocus.getAttribute('data-zone') : '';
    const prevFocusText = prevFocus ? prevFocus.textContent : '';
    state.parsedM3u = parsed;
    const groups = buildCatalogGroups(src, parsed);
    if (prevGroup && groups.indexOf(prevGroup) >= 0) {
      state.activeGroup = prevGroup;
    } else {
      state.activeGroup = groups.find(function (g) {
        return g !== SIDEBAR_SEARCH_MOVIE && g !== SIDEBAR_SEARCH_YT && g.toUpperCase().indexOf('LUXUBU TV') < 0;
      }) || groups[0] || '';
    }
    if (state.screen === 'catalog' && !state.searchState) {
      renderCatalogSidebar(groups);
      renderCatalogGrid();
      if (!silent) {
        showToast('Đã làm mới danh sách ' + src.name + '!');
      }
      if (prevFocus && document.body.contains(prevFocus)) {
        setFocus(prevFocus);
      } else if (prevFocusZone === 'cat-top' && btn) {
        setFocus(btn);
      } else {
        const pills = Array.prototype.slice.call($('cat-sidebar').querySelectorAll('.cat-pill'));
        const matchPill = pills.find(function (el) { return el.textContent === (prevFocusText || state.activeGroup); });
        if (matchPill) setFocus(matchPill);
      }
    }
  } catch (e) {
    if (!silent) showToast('Không thể làm mới ' + src.name + '. Vui lòng thử lại.');
  } finally {
    state.sportsRefreshing = false;
    if (btn) btn.textContent = '↻ Làm mới';
  }
}

async function openCatalog(src) {
  stopSportsAutoRefresh();
  state.activeSource = src;
  state.parsedM3u = null;
  state.activeGroup = '';
  state.searchState = null;
  updateCatalogHeaderButtons(src);
  $('cat-title').textContent = src.name;
  $('cat-sidebar').innerHTML = '';
  $('cat-grid').innerHTML = '';
  $('cat-loading').classList.remove('hidden');
  $('cat-loading-text').textContent = 'Đang tải ' + src.name + '...';
  setScreen('catalog');

  try {
    const parsed = await fetchPlaylistForSource(src);
    state.parsedM3u = parsed;
    $('cat-loading').classList.add('hidden');
    const groups = buildCatalogGroups(src, parsed);
    const firstContent = groups.find(function (g) {
      return g !== SIDEBAR_SEARCH_MOVIE && g !== SIDEBAR_SEARCH_YT && g.toUpperCase().indexOf('LUXUBU TV') < 0;
    }) || groups[0] || '';
    state.activeGroup = firstContent;
    renderCatalogSidebar(groups);
    renderCatalogGrid();
    const activePill = $('cat-sidebar').querySelector('.active-cat') || $('cat-sidebar').querySelector('.focusable');
    if (activePill) setFocus(activePill);
    if (src.isSports) startSportsAutoRefresh();
  } catch (err) {
    $('cat-loading-text').textContent = 'Không tải được ' + src.name + ': ' + (err.message || err);
    setFocus($(src.isSports ? 'btn-cat-sports-refresh' : 'btn-cat-refresh'));
  }
}

function renderCatalogSidebar(groups) {
  const sb = $('cat-sidebar');
  sb.innerHTML = '';
  groups.forEach(function (g) {
    const isSearchTab = g === SIDEBAR_SEARCH_MOVIE || g === SIDEBAR_SEARCH_YT;
    const btn = document.createElement('button');
    btn.className = 'cat-pill focusable' + (isSearchTab ? ' search-tab-pill' : '') + (g === state.activeGroup ? ' active-cat' : '');
    btn.textContent = g;
    btn.onclick = function () {
      if (isSearchTab) {
        openSearchModal();
        return;
      }
      state.searchState = null;
      state.activeGroup = g;
      Array.prototype.forEach.call(sb.querySelectorAll('.cat-pill'), function (el) {
        el.classList.toggle('active-cat', el.textContent === g);
      });
      renderCatalogGrid();
    };
    sb.appendChild(btn);
  });
}

function renderCatalogGrid(customItems, searchMeta) {
  const grid = $('cat-grid');
  grid.innerHTML = '';
  let items = customItems;
  if (!items) {
    if (state.activeGroup === 'PHIM ĐÃ XEM') items = loadRecents();
    else if (state.activeGroup === 'PHIM YÊU THÍCH') items = loadFavorites();
    else items = (state.parsedM3u && state.parsedM3u.byGroup[state.activeGroup]) || [];
  }
  state.visibleChannels = items;

  if (searchMeta) {
    const bar = document.createElement('div');
    bar.className = 'search-bar-strip';
    const info = document.createElement('div');
    info.className = 'search-bar-info';
    let label = 'Tìm "' + searchMeta.query + '"';
    if (searchMeta.mode === 'cinema') {
      label += ' · ' + (searchMeta.scope === 'all' ? 'Cả 7 rạp' : cinemaShortLabel(searchMeta.scope)) + ' · Trang ' + searchMeta.page + ' (' + items.length + ' phim)';
    } else if (searchMeta.mode === 'youtube') {
      label += ' · YouTube (' + items.length + ' video)';
    } else {
      label += ' (' + items.length + ' kết quả)';
    }
    info.textContent = label;
    bar.appendChild(info);

    const actions = document.createElement('div');
    actions.className = 'search-bar-actions';
    if (searchMeta.mode === 'cinema' && searchMeta.page > 1) {
      const prevBtn = document.createElement('button');
      prevBtn.className = 'ctrl-btn focusable';
      prevBtn.textContent = '◀ Trang trước';
      prevBtn.onclick = function () { runCinemaSearch(searchMeta.query, searchMeta.scope, searchMeta.page - 1); };
      actions.appendChild(prevBtn);
    }
    if (searchMeta.mode === 'cinema' && searchMeta.more) {
      const nextBtn = document.createElement('button');
      nextBtn.className = 'ctrl-btn focusable';
      nextBtn.textContent = 'Trang sau ▶';
      nextBtn.onclick = function () { runCinemaSearch(searchMeta.query, searchMeta.scope, searchMeta.page + 1); };
      actions.appendChild(nextBtn);
    }
    const againBtn = document.createElement('button');
    againBtn.className = 'ctrl-btn focusable';
    againBtn.textContent = '🔍 Tìm khác';
    againBtn.onclick = openSearchModal;
    actions.appendChild(againBtn);
    bar.appendChild(actions);
    grid.appendChild(bar);
  }

  if (!items.length) {
    const empty = document.createElement('div');
    empty.className = 'center-msg';
    const p = document.createElement('p');
    p.textContent = searchMeta ? ('Không tìm thấy kết quả phù hợp cho "' + searchMeta.query + '".') : 'Chưa có mục nào trong danh mục này.';
    empty.appendChild(p);
    grid.appendChild(empty);
    return;
  }

  items.forEach(function (ch) {
    const card = document.createElement('button');
    card.className = 'movie-card focusable';
    const wrap = document.createElement('div');
    wrap.className = 'movie-poster-wrap';
    const statusKind = detectSportStatusKind(ch.name);
    if (statusKind) {
      const badge = document.createElement('span');
      badge.className = 'card-status-badge ' + (statusKind === 'live' ? 'badge-live' : 'badge-wait');
      const bDot = document.createElement('span');
      bDot.className = 'sport-dot ' + (statusKind === 'live' ? 'sport-dot-live' : 'sport-dot-wait');
      badge.appendChild(bDot);
      badge.appendChild(document.createTextNode(statusKind === 'live' ? 'LIVE' : 'CHỜ'));
      wrap.appendChild(badge);
    } else if (ch.searchBadge) {
      const sb = document.createElement('span');
      sb.className = 'card-source-badge';
      sb.textContent = ch.searchBadge;
      wrap.appendChild(sb);
    }
    if (ch.logo) {
      const img = document.createElement('img');
      img.className = 'movie-poster';
      img.src = ch.logo;
      img.alt = '';
      wrap.appendChild(img);
    }
    const name = document.createElement('div');
    name.className = 'movie-name';
    renderRichTitle(name, ch.name);
    card.appendChild(wrap);
    card.appendChild(name);
    card.onclick = function () { handleChannelSelect(ch); };
    grid.appendChild(card);
  });
}

async function handleChannelSelect(ch) {
  if (ch.isInfoCard) return;
  if (ch.searchProvider && ch.searchSlug) {
    showToast('Đang tải nguồn phim từ ' + cinemaShortLabel(ch.searchProvider) + '...');
    try {
      const detail = await prepareSearchedMovie(ch);
      const resolvedCh = Object.assign({}, ch, {
        name: detail.title || ch.name,
        logo: detail.poster || ch.logo,
        url: detail.firstUrl || (detail.episodes && detail.episodes[0] ? detail.episodes[0].url : ''),
      });
      if (detail.episodes && detail.episodes.length > 1) {
        openEpisodesModal(resolvedCh, detail);
        return;
      }
      startPlayback(resolvedCh, detail.episodes || [], 0);
      return;
    } catch (e) {
      showToast('Không lấy được link phát: ' + ((e && e.message) || 'thử phim khác'));
      return;
    }
  }
  const isYt = !!extractYoutubeId(ch.url);
  if (!isYt && ch.episodesUrl && ch.episodesUrl.indexOf('highlight-youtube.html') < 0) {
    showToast('Đang tải danh sách tập...');
    try {
      const detail = await fetchEpisodes(ch.episodesUrl);
      if (detail.episodes && detail.episodes.length > 1) {
        openEpisodesModal(ch, detail);
        return;
      }
      startPlayback(ch, detail.episodes || [], 0);
      return;
    } catch (e) {}
  }
  startPlayback(ch, [], 0);
}

// MARK: - Player
function formatTime(sec) {
  if (!Number.isFinite(sec) || sec <= 0) return '00:00';
  const s = Math.floor(sec);
  const h = Math.floor(s / 3600);
  const m = Math.floor((s % 3600) / 60);
  const r = s % 60;
  const pad = function (n) { return (n < 10 ? '0' : '') + n; };
  return h > 0 ? (h + ':' + pad(m) + ':' + pad(r)) : (pad(m) + ':' + pad(r));
}

function isSportsSeekable(ch) {
  const g = String((ch && ch.group) || '').toLowerCase();
  const u = String((ch && ch.url) || '').toLowerCase();
  return g.indexOf('high light') >= 0 || g.indexOf('highlight') >= 0 || g.indexOf('full match') >= 0 || u.indexOf('/hl?id=') >= 0;
}

const OSD_AUTO_HIDE_MS = 3000;

function isLiveTvOrLiveSport() {
  const ctx = state.playerCtx;
  if (!ctx) return false;
  const src = state.activeSource;
  if (src && src.isTivi) return true;
  if (src && src.isSports && !isSportsSeekable(ctx.channel)) return true;
  const g = String((ctx.channel && ctx.channel.group) || '').toLowerCase();
  if ((g.indexOf('trực tiếp') >= 0 || g.indexOf('live') >= 0) && !isSportsSeekable(ctx.channel) && !(ctx.episodes && ctx.episodes.length > 0)) {
    return true;
  }
  return false;
}

function isSeekableContext() {
  const ctx = state.playerCtx;
  if (!ctx) return false;
  if (player && player.engine === 'youtube') return true;
  if (isSportsSeekable(ctx.channel)) return true;
  if (isLiveTvOrLiveSport()) return false;
  const src = state.activeSource;
  if (src && (src.isMovie || src.isFilm4k)) return true;
  if (ctx.episodes && ctx.episodes.length > 0) return true;
  if (state.lastDuration > 15) return true;
  return false;
}

function updateSeekableUi() {
  const seekable = isSeekableContext();
  $('p-seek-row').classList.toggle('hidden', !seekable);
  $('btn-p-rw').classList.toggle('hidden', !seekable);
  $('btn-p-ff').classList.toggle('hidden', !seekable);
  const isLive = isLiveTvOrLiveSport() && (!player || player.engine !== 'youtube');
  $('p-live-badge').classList.toggle('hidden', !isLive);
}

function syncCenterOcclusion() {
  const isBuff = !$('player-buffering').classList.contains('hidden');
  const isErr = !$('player-error').classList.contains('hidden');
  const occluded = isBuff || isErr;
  const centerWrap = $('p-center-controls');
  if (centerWrap) centerWrap.classList.toggle('center-occluded', occluded);
  if (!occluded && state.screen === 'player' && !state.modalOpen && state.osdVisible) {
    if (!state.focusedEl || state.focusedEl.offsetParent === null) {
      setFocus($('btn-p-play'));
    }
  }
}

function flashSeekBadge(text, isRight) {
  const el = $('player-seek-flash');
  if (!el) return;
  el.textContent = text;
  el.classList.remove('hidden', 'flash-left', 'flash-right');
  el.classList.add(isRight ? 'flash-right' : 'flash-left');
  clearTimeout(state.seekFlashTimer);
  state.seekFlashTimer = setTimeout(function () {
    el.classList.add('hidden');
  }, 850);
}

function hideOsd() {
  clearTimeout(state.osdTimer);
  state.osdTimer = null;
  state.osdVisible = false;
  $('player-osd').classList.add('osd-hidden');
}

function scheduleOsdAutoHide() {
  clearTimeout(state.osdTimer);
  state.osdTimer = null;
  if (state.screen !== 'player' || state.modalOpen) return;
  if (player && !player.isPlaying) return;
  state.osdTimer = setTimeout(function () {
    state.osdTimer = null;
    if (state.screen === 'player' && !state.modalOpen && (!player || player.isPlaying)) {
      state.osdVisible = false;
      $('player-osd').classList.add('osd-hidden');
    }
  }, OSD_AUTO_HIDE_MS);
}

function showOsd() {
  state.osdVisible = true;
  $('player-osd').classList.remove('osd-hidden');
  scheduleOsdAutoHide();
}

function updatePlayButtonIcon(playing) {
  const ico = $('btn-p-play') ? $('btn-p-play').querySelector('.cb-ico') : null;
  if (ico) ico.textContent = playing ? '⏸' : '▶';
  else if ($('btn-p-play')) $('btn-p-play').textContent = playing ? '⏸' : '▶';
}

function startPlayback(channel, episodes, epIdx, forceEngine) {
  recordRecent(channel, state.activeSource ? state.activeSource.id : '');
  const siblings = state.visibleChannels.filter(function (c) { return !c.isInfoCard; });
  state.playerCtx = { channel, episodes: episodes || [], epIdx: epIdx || 0, siblings };
  state.lastDuration = 0;
  setScreen('player');
  updatePlayButtonIcon(true);
  updatePlayerHeader();
  updateSeekableUi();
  showOsd();
  setFocus($('btn-p-play'));

  const targetUrl = (episodes && episodes[epIdx]) ? episodes[epIdx].url : channel.url;
  player.play(channel, targetUrl, forceEngine);
}

function updatePlayerHeader() {
  const ctx = state.playerCtx;
  if (!ctx) return;
  const ep = ctx.episodes[ctx.epIdx];
  renderRichTitle($('p-title'), (ep && ctx.episodes.length > 1) ? (ctx.channel.name + ' · ' + ep.name) : ctx.channel.name);
  $('p-sub').textContent = ctx.channel.group || '';
  $('btn-p-fav').textContent = isFavorite(ctx.channel) ? '★ Đã thích' : '☆ Yêu thích';
  $('btn-p-speed').textContent = '⏱ 1×';
  $('btn-p-speed').classList.remove('is-active');
  $('btn-p-quality').textContent = 'HD Auto';
  $('btn-p-quality').classList.remove('is-active');
  $('btn-p-sub').textContent = 'CC Phụ đề';
  $('btn-p-sub').classList.remove('is-active');
  const sc = player ? player.getScaleMode() : { id: 'fit', shortLabel: 'Vừa' };
  $('btn-p-aspect').textContent = '⛶ ' + sc.shortLabel;
  $('btn-p-aspect').classList.toggle('is-active', sc.id !== 'fit');
}

function navigateTrack(delta, isAuto) {
  const ctx = state.playerCtx;
  if (!ctx) return;
  if (ctx.episodes.length > 1) {
    const next = ctx.epIdx + delta;
    if (next >= 0 && next < ctx.episodes.length) {
      ctx.epIdx = next;
      state.lastDuration = 0;
      updatePlayerHeader();
      updateSeekableUi();
      if (isAuto) showToast('Tự chuyển tập: ' + ctx.episodes[next].name);
      player.play(ctx.channel, ctx.episodes[next].url);
      showOsd();
    }
    return;
  }
  const idx = ctx.siblings.findIndex(function (c) { return c.id === ctx.channel.id; });
  if (idx >= 0 && idx + delta >= 0 && idx + delta < ctx.siblings.length) {
    const nextCh = ctx.siblings[idx + delta];
    if (isAuto) showToast('Tự chuyển tiếp: ' + nextCh.name);
    startPlayback(nextCh, [], 0);
  }
}

function closePlayer() {
  if (player) player.stop();
  clearTimeout(state.osdTimer);
  clearTimeout(state.seekFlashTimer);
  $('player-seek-flash').classList.add('hidden');
  setScreen(state.activeSource ? 'catalog' : 'home');
  const first = getActiveFocusables()[0];
  if (first) setFocus(first);
}

// MARK: - Modals
function openModal(htmlBuilder) {
  state.modalOpen = true;
  const box = $('modal-box');
  box.innerHTML = '';
  htmlBuilder(box);
  $('modal-backdrop').classList.remove('hidden');
  const first = box.querySelector('.focusable');
  if (first) setFocus(first);
}

function closeModal() {
  state.modalOpen = false;
  state.activationRequired = false;
  $('modal-backdrop').classList.add('hidden');
  $('modal-box').innerHTML = '';
  const all = getActiveFocusables();
  if (state.screen === 'player') {
    const playBtn = $('btn-p-play');
    if (playBtn && all.indexOf(playBtn) >= 0) setFocus(playBtn);
    else if (all.length) setFocus(all[0]);
    showOsd();
  } else if (all.length) {
    setFocus(all[0]);
  }
}

function openExitConfirmModal() {
  openModal(function (box) {
    box.innerHTML = '<div class="modal-title">Thoát ứng dụng LuXuBu TV?</div><div class="modal-desc">Bạn có muốn thoát LuXuBu TV và quay về màn hình chính LG webOS không?</div><div class="dialog-actions"><button id="m-exit-cancel" class="pill-btn focusable">Ở lại</button><button id="m-exit-confirm" class="pill-btn ctrl-danger focusable">Thoát ứng dụng</button></div>';
    box.querySelector('#m-exit-cancel').onclick = closeModal;
    box.querySelector('#m-exit-confirm').onclick = function () {
      closeModal();
      exitWebOsApp();
    };
    const exitBtn = box.querySelector('#m-exit-confirm');
    if (exitBtn) setFocus(exitBtn);
  });
}

function openEpisodesModal(ch, detail) {
  openModal(function (box) {
    box.innerHTML = '<div class="modal-title"></div><div class="modal-desc">Chọn tập phim để phát:</div><div class="modal-grid"></div><div class="dialog-actions"><button class="pill-btn focusable" id="m-close">Đóng</button></div>';
    box.querySelector('.modal-title').textContent = detail.title || ch.name;
    const grid = box.querySelector('.modal-grid');
    detail.episodes.forEach(function (ep, idx) {
      const b = document.createElement('button');
      b.className = 'modal-item focusable';
      b.textContent = ep.name;
      b.onclick = function () {
        closeModal();
        startPlayback(ch, detail.episodes, idx);
      };
      grid.appendChild(b);
    });
    box.querySelector('#m-close').onclick = closeModal;
  });
}

function openPickerModal(title, items, onPick) {
  openModal(function (box) {
    box.innerHTML = '<div class="modal-title"></div><div class="modal-list"></div><div class="dialog-actions"><button class="pill-btn focusable" id="m-close">Đóng</button></div>';
    box.querySelector('.modal-title').textContent = title;
    const list = box.querySelector('.modal-list');
    items.forEach(function (it) {
      const b = document.createElement('button');
      b.className = 'modal-item focusable' + (it.active ? ' is-selected' : '');
      renderRichTitle(b, (it.active ? '✓ ' : '') + it.label);
      b.onclick = function () {
        onPick(it);
        closeModal();
        showOsd();
      };
      list.appendChild(b);
    });
    box.querySelector('#m-close').onclick = closeModal;
  });
}

async function runCinemaSearch(query, scope, page) {
  const seq = ++state.searchSeq;
  const sc = scope || 'all';
  const p = Math.max(1, Number(page) || 1);
  $('cat-grid').innerHTML = '';
  $('cat-loading').classList.remove('hidden');
  $('cat-loading-text').textContent = 'Đang tìm "' + query + '" (' + (sc === 'all' ? 'cả 7 rạp' : cinemaShortLabel(sc)) + ')...';
  try {
    const localMam = (state.activeSource && state.activeSource.movieProvider === 'mam' && state.parsedM3u && state.parsedM3u.channels)
      ? state.parsedM3u.channels
      : null;
    const res = await searchAllCinemas(query, sc, p, localMam);
    if (seq !== state.searchSeq) return;
    $('cat-loading').classList.add('hidden');
    const meta = { mode: 'cinema', query: query, scope: sc, page: p, more: !!res.more, errors: res.errors || [] };
    state.searchState = meta;
    renderCatalogGrid(res.items || [], meta);
    if (res.errors && res.errors.length && res.items.length) {
      showToast('Một số nguồn tạm bận: ' + res.errors.join(', '));
    }
    const first = $('cat-grid').querySelector('.movie-card') || $('cat-grid').querySelector('.focusable');
    if (first) setFocus(first);
  } catch (e) {
    if (seq !== state.searchSeq) return;
    $('cat-loading').classList.add('hidden');
    showToast('Không tìm được phim: ' + ((e && e.message) || 'thử lại sau'));
    renderCatalogGrid([], { mode: 'cinema', query: query, scope: sc, page: p, more: false });
  }
}

async function runYoutubeSearch(query) {
  const seq = ++state.searchSeq;
  const src = state.activeSource;
  $('cat-grid').innerHTML = '';
  $('cat-loading').classList.remove('hidden');
  $('cat-loading-text').textContent = 'Đang tìm video YouTube "' + query + '"...';
  try {
    const rows = await searchYoutubeCatalog(src, query);
    if (seq !== state.searchSeq) return;
    $('cat-loading').classList.add('hidden');
    if (rows.length > 0) {
      const meta = { mode: 'youtube', query: query };
      state.searchState = meta;
      renderCatalogGrid(rows, meta);
      const first = $('cat-grid').querySelector('.movie-card') || $('cat-grid').querySelector('.focusable');
      if (first) setFocus(first);
      return;
    }
  } catch (e) {
    if (seq !== state.searchSeq) return;
    $('cat-loading').classList.add('hidden');
    showToast((e && e.message) ? e.message : 'Tìm YouTube tạm bận, lọc trong danh sách...');
  }
  const nq = normalizeVi(query);
  const filtered = ((state.parsedM3u && state.parsedM3u.channels) || []).filter(function (c) {
    return !c.isInfoCard && normalizeVi(c.name).indexOf(nq) >= 0;
  });
  const meta = { mode: 'local', query: query };
  state.searchState = meta;
  renderCatalogGrid(filtered, meta);
  const first = $('cat-grid').querySelector('.movie-card') || $('cat-grid').querySelector('.focusable');
  if (first) setFocus(first);
}

function openSearchModal() {
  const src = state.activeSource;
  const isCinema = !!(src && (src.isMovie || src.isFilm4k));
  const isYt = !!(src && src.isYoutubeSource);
  let selectedScope = (state.searchState && state.searchState.mode === 'cinema' && state.searchState.scope) ? state.searchState.scope : 'all';
  const prevQuery = (state.searchState && state.searchState.query) || '';

  openModal(function (box) {
    const titleText = isCinema
      ? 'Tìm phim trực tuyến · 7 Rạp Phim'
      : (isYt ? ('Tìm video YouTube · ' + (src.name || 'YouTube')) : ('Tìm kiếm trong ' + ((src && src.name) || 'danh sách')));
    const phText = isCinema
      ? 'Nhập tên phim cần tìm (VD: Avatar, Người Nhện)...'
      : (isYt ? 'Nhập tên video, bài hát karaoke, trận đấu...' : 'Nhập tên kênh hoặc đội bóng...');
    box.innerHTML = '<div class="modal-title"></div><input id="m-search-in" class="modal-input focusable" placeholder=""><div id="m-scope-wrap"></div><div class="dialog-actions"><button id="m-search-go" class="pill-btn ctrl-primary focusable">🔍 Tìm ngay</button><button id="m-close" class="pill-btn focusable">Đóng</button></div>';
    box.querySelector('.modal-title').textContent = titleText;
    const inp = box.querySelector('#m-search-in');
    inp.placeholder = phText;
    if (prevQuery) inp.value = prevQuery;

    if (isCinema) {
      const wrap = box.querySelector('#m-scope-wrap');
      const row = document.createElement('div');
      row.className = 'search-scope-row';
      const allowedList = getAuthorizedMovieProviders();
      const allowedProviders = allowedList.length
        ? CINEMA_PROVIDERS.filter(function (c) { return allowedList.indexOf(c.key) >= 0; })
        : CINEMA_PROVIDERS;
      const allLabel = allowedProviders.length === 7 ? 'Cả 7 rạp' : ('Tất cả (' + allowedProviders.length + ' rạp)');
      const scopes = (allowedProviders.length > 1 ? [{ key: 'all', label: allLabel }] : []).concat(
        allowedProviders.map(function (c) {
          return { key: c.key, label: cinemaShortLabel(c.key) };
        })
      );
      if (!scopes.some(function (sc) { return sc.key === selectedScope; })) {
        selectedScope = scopes.length ? scopes[0].key : 'all';
      }
      const chips = [];
      scopes.forEach(function (sc) {
        const b = document.createElement('button');
        b.className = 'scope-chip focusable' + (sc.key === selectedScope ? ' is-selected' : '');
        b.textContent = sc.label;
        b.onclick = function () {
          selectedScope = sc.key;
          chips.forEach(function (pair) {
            pair.el.classList.toggle('is-selected', pair.key === selectedScope);
          });
        };
        chips.push({ key: sc.key, el: b });
        row.appendChild(b);
      });
      wrap.appendChild(row);
    }

    const doSearch = function () {
      const q = inp.value.trim();
      if (!q) { showToast('Vui lòng nhập từ khóa tìm kiếm.'); return; }
      closeModal();
      if (isCinema) {
        runCinemaSearch(q, selectedScope, 1);
        return;
      }
      if (isYt) {
        runYoutubeSearch(q);
        return;
      }
      const nq = normalizeVi(q);
      const filtered = ((state.parsedM3u && state.parsedM3u.channels) || []).filter(function (c) {
        return !c.isInfoCard && normalizeVi(c.name).indexOf(nq) >= 0;
      });
      const meta = { mode: 'local', query: q };
      state.searchState = meta;
      renderCatalogGrid(filtered, meta);
      const first = $('cat-grid').querySelector('.movie-card') || $('cat-grid').querySelector('.focusable');
      if (first) setFocus(first);
    };
    box.querySelector('#m-search-go').onclick = doSearch;
    box.querySelector('#m-close').onclick = closeModal;
  });
}

function openActivationModal(msg, required) {
  openModal(function (box) {
    state.activationRequired = !!required;
    box.innerHTML = '<div class="modal-title">Kích hoạt LuXuBu TV</div><div class="modal-desc"></div><input id="m-code-in" class="modal-input focusable" placeholder="Nhập mã kích hoạt..."><div id="m-code-err" class="modal-desc"></div><div class="dialog-actions"><button id="m-act-go" class="pill-btn ctrl-primary focusable">Kích hoạt</button>' + (required ? '' : '<button id="m-close" class="pill-btn focusable">Đóng</button>') + '</div>';
    box.querySelector('.modal-desc').textContent = msg || 'Nhập mã kích hoạt để mở toàn bộ nguồn phim & thể thao.';
    box.querySelector('#m-act-go').onclick = async function () {
      const code = box.querySelector('#m-code-in').value.trim();
      if (!code) return;
      box.querySelector('#m-code-err').textContent = 'Đang xác thực mã...';
      try {
        const res = await postAccess('activate', code, true);
        if (res.ok) {
          closeModal();
          showToast('Kích hoạt thành công!');
          bootstrap();
        } else {
          box.querySelector('#m-code-err').textContent = res.message || 'Mã không hợp lệ.';
        }
      } catch (e) {
        box.querySelector('#m-code-err').textContent = 'Lỗi kết nối máy chủ.';
      }
    };
    const closeBtn = box.querySelector('#m-close');
    if (closeBtn) closeBtn.onclick = closeModal;
  });
}

function openUpdateModal(upd) {
  openModal(function (box) {
    box.innerHTML = '<div class="modal-title">Có bản cập nhật mới ' + (upd.versionName || '') + '</div><div class="modal-desc"></div><div class="modal-desc">Truy cập https://tvluxubu.pages.dev/ tải file LuXuBuTV.ipk và cài cập nhật qua webOS Dev Manager.</div><div class="dialog-actions"><button id="m-skip" class="pill-btn ctrl-primary focusable">BỎ QUA</button></div>';
    box.querySelector('.modal-desc').textContent = upd.releaseNotes || 'Phiên bản mới đã sẵn sàng.';
    box.querySelector('#m-skip').onclick = function () {
      state.skippedUpdate = true;
      closeModal();
    };
  });
}

function openSettingsModal() {
  const info = getLgDeviceInfo();
  const eng = getEnginePref();
  const devId = getOrCreateDeviceId();
  openModal(function (box) {
    box.innerHTML = '<div class="modal-title">Cài đặt · LuXuBu TV LG webOS</div><div class="modal-desc" id="s-info"></div><div class="modal-list" id="s-list"></div><div class="dialog-actions"><button id="m-close" class="pill-btn focusable">Đóng</button></div>';
    const infoBox = box.querySelector('#s-info');
    const lines = [
      'Phiên bản: ' + APP_VERSION_NAME + ' (Build ' + APP_VERSION_CODE + ') · TV: ' + (info.model || 'LG Smart TV') + (info.uhd ? ' (4K UHD)' : ''),
      'Gói quyền: ' + state.tierLabel + ' · Hạn key: ' + state.licenseExpiryText,
      'ID thiết bị: ' + devId.slice(0, 24) + '...',
      'Máy chủ đang dùng: ' + (getActiveHost() === PRIMARY_HOST ? 'Chính (tvluxubu)' : 'Dự phòng (luxubutv)') + ' · Tự động chuyển Dự phòng khi bị chặn',
    ];
    lines.forEach(function (ln, idx) {
      if (idx > 0) infoBox.appendChild(document.createElement('br'));
      infoBox.appendChild(document.createTextNode(ln));
    });
    const list = box.querySelector('#s-list');
    const addBtn = function (label, fn) {
      const b = document.createElement('button');
      b.className = 'modal-item focusable';
      b.textContent = label;
      b.onclick = fn;
      list.appendChild(b);
    };
    addBtn('Trình phát ưu tiên: ' + (eng === 'native' ? 'LG Native TV' : eng === 'hls' ? 'HLS.js' : 'Tự động (Khuyên dùng)'), function () {
      const next = eng === 'auto' ? 'hls' : eng === 'hls' ? 'native' : 'auto';
      setEnginePref(next);
      closeModal();
      openSettingsModal();
    });
    addBtn('Kiểm tra cập nhật ứng dụng', async function () {
      const u = await checkWebosUpdate();
      closeModal();
      if (u && u.enabled && u.updateAvailable) openUpdateModal(u);
      else showToast('Bạn đang dùng bản mới nhất (' + APP_VERSION_NAME + ').');
    });
    addBtn('Nhập mã kích hoạt mới', function () {
      closeModal();
      openActivationModal('Nhập mã kích hoạt mới cho TV LG này.', false);
    });
    addBtn('Khởi động lại danh sách', function () {
      closeModal();
      bootstrap();
    });
    box.querySelector('#m-close').onclick = closeModal;
  });
}

// MARK: - LG webOS Remote & Keyboard Handling
function handleKeyDown(e) {
  const code = e.keyCode || e.which;
  const isInput = document.activeElement && document.activeElement.tagName === 'INPUT';

  // LG webOS Back button (461), Escape (27), Backspace (8 when not typing)
  if (code === 461 || code === 27 || (code === 8 && !isInput)) {
    e.preventDefault();
    if (state.modalOpen) {
      if (state.activationRequired) return;
      closeModal();
      return;
    }
    if (state.screen === 'player') {
      if (state.osdVisible) { hideOsd(); return; }
      closePlayer();
      return;
    }
    if (state.screen === 'catalog') {
      stopSportsAutoRefresh();
      setScreen('home');
      const first = $('home-grid').querySelector('.focusable');
      if (first) setFocus(first);
      return;
    }
    // On Home screen -> open Exit Confirmation dialog
    openExitConfirmModal();
    return;
  }

  if (state.screen === 'player' && !state.modalOpen) {
    // Media Play (415), Pause (19), Play/Pause (10252 / Space 32)
    if (code === 415 || code === 19 || code === 10252 || code === 32) {
      e.preventDefault();
      player.togglePlayPause();
      showOsd();
      return;
    }
    // Media Stop (413) -> stop playback and return cleanly to catalog
    if (code === 413) {
      e.preventDefault();
      closePlayer();
      return;
    }
    // Media Rewind (412) & Fast Forward (417)
    if (code === 412) {
      e.preventDefault();
      if (isSeekableContext()) { player.seekRelative(-10); flashSeekBadge('↺ -10 giây', false); }
      showOsd();
      return;
    }
    if (code === 417) {
      e.preventDefault();
      if (isSeekableContext()) { player.seekRelative(10); flashSeekBadge('+10 giây ↻', true); }
      showOsd();
      return;
    }
    // Channel Up / Down (427/428 or PageUp 33 / PageDown 34)
    if (code === 427 || code === 33) { e.preventDefault(); navigateTrack(1, false); return; }
    if (code === 428 || code === 34) { e.preventDefault(); navigateTrack(-1, false); return; }
    // Color key shortcuts on LG Remote: Red=HD, Green=Sub, Yellow=Audio, Blue=Aspect
    if (code === 403) { e.preventDefault(); $('btn-p-quality').click(); return; }
    if (code === 404) { e.preventDefault(); $('btn-p-sub').click(); return; }
    if (code === 405) { e.preventDefault(); $('btn-p-audio').click(); return; }
    if (code === 406) { e.preventDefault(); $('btn-p-aspect').click(); return; }

    if (!state.osdVisible) {
      if ((code === 37 || code === 39) && isSeekableContext()) {
        e.preventDefault();
        const delta = code === 39 ? 10 : -10;
        player.seekRelative(delta);
        flashSeekBadge(delta > 0 ? '+10 giây ↻' : '↺ -10 giây', delta > 0);
        showOsd();
        setFocus($('btn-p-play'));
        return;
      }
      if (code === 13 || (code >= 37 && code <= 40)) {
        e.preventDefault();
        showOsd();
        setFocus($('btn-p-play'));
        return;
      }
    }
    if (state.focusedEl === $('p-seek-track') && (code === 37 || code === 39)) {
      e.preventDefault();
      if (isSeekableContext()) {
        const delta = code === 39 ? 15 : -15;
        player.seekRelative(delta);
        flashSeekBadge(delta > 0 ? '+15 giây ↻' : '↺ -15 giây', delta > 0);
      }
      showOsd();
      return;
    }
  }

  if (isInput && (code === 13 || code === 65376)) {
    const go = $('m-search-go') || $('m-act-go');
    if (go) { e.preventDefault(); go.click(); return; }
  }
  if (isInput && (code === 37 || code === 39)) return;

  if (code === 37) { e.preventDefault(); moveSpatialFocus('left'); if (state.screen === 'player') showOsd(); }
  else if (code === 38) { e.preventDefault(); moveSpatialFocus('up'); if (state.screen === 'player') showOsd(); }
  else if (code === 39) { e.preventDefault(); moveSpatialFocus('right'); if (state.screen === 'player') showOsd(); }
  else if (code === 40) { e.preventDefault(); moveSpatialFocus('down'); if (state.screen === 'player') showOsd(); }
  else if (code === 13) {
    if (state.focusedEl && state.focusedEl.tagName !== 'INPUT') {
      e.preventDefault();
      state.focusedEl.click();
    }
  }
}

// MARK: - LG Magic Remote Pointer & Scroll Wheel Support
function findClosestFocusable(target) {
  let el = target;
  while (el && el !== document.body) {
    if (el.classList && el.classList.contains('focusable')) return el;
    el = el.parentElement;
  }
  return null;
}

function findScrollContainer(target) {
  let el = target;
  while (el && el !== document.body) {
    if (el.classList && (
      el.classList.contains('cat-grid')
      || el.classList.contains('cat-sidebar')
      || el.classList.contains('home-grid')
      || el.classList.contains('modal-list')
      || el.classList.contains('modal-grid')
    )) {
      return el;
    }
    el = el.parentElement;
  }
  return null;
}

function bindMagicRemote() {
  initMagicRemoteCursor(function (visible) {
    document.body.classList.toggle('magic-pointer', visible);
  });

  document.addEventListener('mouseover', function (ev) {
    const el = findClosestFocusable(ev.target);
    if (!el || el.offsetParent === null || el.disabled) return;
    if (state.modalOpen && !$('modal-box').contains(el)) return;
    if (state.screen === 'player' && !state.modalOpen && !state.osdVisible && $('player-osd').contains(el)) return;
    setFocus(el, true);
  });

  document.addEventListener('mousemove', function () {
    if (!document.body.classList.contains('magic-pointer') && isMagicRemoteVisible()) {
      document.body.classList.add('magic-pointer');
    }
    if (state.screen === 'player' && !state.modalOpen) {
      const now = Date.now();
      if (now - state.lastPointerOsdAt > 400) {
        state.lastPointerOsdAt = now;
        if (!state.osdVisible) showOsd();
        else scheduleOsdAutoHide();
      }
    }
  });

  document.addEventListener('wheel', function (ev) {
    const box = findScrollContainer(ev.target);
    if (!box) return;
    const dy = Number(ev.deltaY) || 0;
    if (dy !== 0) {
      box.scrollTop += dy > 0 ? 180 : -180;
    }
  }, { passive: true });
}

// MARK: - Wire UI & Start
async function initApp() {
  updateClock();
  setInterval(updateClock, 30000);
  document.addEventListener('keydown', handleKeyDown);
  bindMagicRemote();
  document.addEventListener('visibilitychange', function () {
    if (!document.hidden && state.lastHeartbeatAt > 0 && (Date.now() - state.lastHeartbeatAt) >= 4 * 60 * 1000) {
      performHeartbeatCheck();
    }
  });

  player = new WebOSDualPlayer($('video-el'), $('yt-iframe'), {
    buffering: function (b) {
      $('player-buffering').classList.toggle('hidden', !b);
      syncCenterOcclusion();
    },
    error: function (msg) {
      $('player-error-text').textContent = msg || '';
      $('player-error').classList.toggle('hidden', !msg);
      syncCenterOcclusion();
      if (msg) setFocus($('btn-player-retry'));
    },
    engine: function (eng) {
      $('p-engine-badge').textContent = eng === 'youtube' ? 'YouTube' : eng === 'dash' ? 'DASH' : eng === 'native' ? 'LG Native' : 'HLS';
      updateSeekableUi();
    },
    qualityLabel: function (lbl) {
      $('btn-p-quality').textContent = 'HD ' + (lbl || 'Auto');
    },
    tracksChanged: function () {
      const subs = player.getSubtitleTracks();
      const activeSub = subs.find(function (s) { return s.active && s.index >= 0; });
      $('btn-p-sub').textContent = activeSub ? 'CC Phụ đề VN' : 'CC Phụ đề';
      $('btn-p-sub').classList.toggle('is-active', !!activeSub);
    },
    playstate: function (playing) {
      updatePlayButtonIcon(playing);
      updateSeekableUi();
      if (playing) {
        if (state.osdVisible) scheduleOsdAutoHide();
      } else {
        clearTimeout(state.osdTimer);
        state.osdTimer = null;
        state.osdVisible = true;
        $('player-osd').classList.remove('osd-hidden');
      }
    },
    time: function (t) {
      if (t.duration > 0 && Math.abs(t.duration - state.lastDuration) > 1) {
        state.lastDuration = t.duration;
        updateSeekableUi();
      }
      $('p-time-cur').textContent = formatTime(t.current);
      $('p-time-dur').textContent = t.duration > 0 ? formatTime(t.duration) : 'LIVE';
      const pct = t.duration > 0 ? Math.max(0, Math.min(100, (t.current / t.duration) * 100)) : 100;
      $('p-seek-fill').style.width = pct + '%';
    },
    ended: function () {
      const ctx = state.playerCtx;
      if (ctx && (ctx.episodes.length > 1 || isSportsSeekable(ctx.channel) || player.engine === 'youtube')) {
        navigateTrack(1, true);
      }
    },
  });

  $('btn-home-refresh').onclick = bootstrap;
  $('btn-home-settings').onclick = openSettingsModal;
  $('btn-cat-home').onclick = function () { stopSportsAutoRefresh(); setScreen('home'); const f = $('home-grid').querySelector('.focusable'); if (f) setFocus(f); };
  $('btn-cat-sports-refresh').onclick = function () { refreshSportsCatalog(false); };
  $('btn-cat-search').onclick = openSearchModal;
  $('btn-cat-refresh').onclick = function () { if (state.activeSource) openCatalog(state.activeSource); };

  $('btn-p-back').onclick = closePlayer;
  $('btn-player-err-back').onclick = closePlayer;
  $('btn-player-retry').onclick = function () {
    const ctx = state.playerCtx;
    if (ctx) startPlayback(ctx.channel, ctx.episodes, ctx.epIdx);
  };
  $('btn-player-switch-eng').onclick = function () {
    const ctx = state.playerCtx;
    if (ctx) startPlayback(ctx.channel, ctx.episodes, ctx.epIdx, player.engine === 'native' ? 'hls' : 'native');
  };
  const toggleOsdOnTap = function () {
    if (state.screen !== 'player' || state.modalOpen) return;
    if (state.osdVisible) hideOsd();
    else { showOsd(); setFocus($('btn-p-play')); }
  };
  $('video-el').onclick = toggleOsdOnTap;
  $('player-tap-layer').onclick = toggleOsdOnTap;
  $('p-seek-track').onclick = function (ev) {
    if (!isSeekableContext() || !state.lastDuration || state.lastDuration <= 0 || !player) return;
    const rect = $('p-seek-track').getBoundingClientRect();
    if (!rect || rect.width <= 0) return;
    const ratio = Math.max(0, Math.min(1, (ev.clientX - rect.left) / rect.width));
    const curPct = Number($('p-seek-fill').style.width.replace('%', '')) || 0;
    player.seekToRatio(ratio, state.lastDuration, curPct);
    showOsd();
  };
  $('btn-p-play').onclick = function () { player.togglePlayPause(); showOsd(); };
  $('btn-p-rw').onclick = function () { if (!isSeekableContext()) return; player.seekRelative(-10); flashSeekBadge('↺ -10 giây', false); showOsd(); };
  $('btn-p-ff').onclick = function () { if (!isSeekableContext()) return; player.seekRelative(10); flashSeekBadge('+10 giây ↻', true); showOsd(); };
  $('btn-p-prev').onclick = function () { navigateTrack(-1, false); };
  $('btn-p-next').onclick = function () { navigateTrack(1, false); };
  $('btn-p-fav').onclick = function () {
    if (!state.playerCtx) return;
    const on = toggleFavorite(state.playerCtx.channel, state.activeSource ? state.activeSource.id : '');
    $('btn-p-fav').textContent = on ? '★ Đã thích' : '☆ Yêu thích';
    showToast(on ? 'Đã thêm vào Yêu thích' : 'Đã bỏ Yêu thích');
    showOsd();
  };
  $('btn-p-speed').onclick = function () {
    const spd = player.cycleSpeed();
    $('btn-p-speed').textContent = '⏱ ' + spd + '×';
    $('btn-p-speed').classList.toggle('is-active', Math.abs(spd - 1.0) > 0.01);
    showToast('Tốc độ phát: ' + spd + '×');
    showOsd();
  };
  $('btn-p-audio').onclick = function () {
    const tracks = player.getAudioTracks();
    if (!tracks.length) { showToast('Video chỉ có 1 luồng âm thanh.'); showOsd(); return; }
    openPickerModal('Chọn nguồn âm thanh', tracks, function (t) {
      player.selectAudioTrack(t.index);
      showToast('Âm thanh: ' + t.label);
    });
  };
  $('btn-p-sub').onclick = function () {
    const tracks = player.getSubtitleTracks();
    openPickerModal('Chọn phụ đề', tracks, function (t) {
      player.selectSubtitleTrack(t.index);
      $('btn-p-sub').textContent = t.index >= 0 ? 'CC Phụ đề VN' : 'CC Phụ đề';
      $('btn-p-sub').classList.toggle('is-active', t.index >= 0);
      showToast('Phụ đề: ' + t.label);
    });
  };
  $('btn-p-quality').onclick = function () {
    const lvls = player.getQualityLevels();
    openPickerModal('Chọn độ phân giải', lvls, function (l) {
      player.selectQualityLevel(l.index);
      $('btn-p-quality').textContent = 'HD ' + player.getActiveQualityShortLabel();
      $('btn-p-quality').classList.toggle('is-active', l.index !== -1 && l.index !== 'auto');
      showToast('Độ phân giải: ' + l.label);
    });
  };
  $('btn-p-aspect').onclick = function () {
    const m = player.cycleScaleMode();
    $('btn-p-aspect').textContent = '⛶ ' + m.shortLabel;
    $('btn-p-aspect').classList.toggle('is-active', m.id !== 'fit');
    showToast(m.toastLabel);
    showOsd();
  };
  $('btn-p-reload').onclick = function () {
    const ctx = state.playerCtx;
    if (ctx) {
      showToast('Đang tải lại luồng phát...');
      startPlayback(ctx.channel, ctx.episodes, ctx.epIdx);
    }
  };
  $('btn-p-list').onclick = function () {
    const ctx = state.playerCtx;
    if (!ctx) return;
    if (ctx.episodes.length > 1) {
      openPickerModal('Danh sách tập', ctx.episodes.map(function (e, i) { return { index: i, label: e.name, active: i === ctx.epIdx }; }), function (it) {
        ctx.epIdx = it.index;
        updatePlayerHeader();
        player.play(ctx.channel, ctx.episodes[it.index].url);
      });
    } else if (ctx.siblings.length > 1) {
      openPickerModal('Danh sách kênh / phim', ctx.siblings.map(function (c, i) { return { index: i, label: c.name, active: c.id === ctx.channel.id }; }), function (it) {
        startPlayback(ctx.siblings[it.index], [], 0);
      });
    }
  };

  await initWebOsDeviceInfo();
  bootstrap();
}

window.addEventListener('DOMContentLoaded', initApp);
