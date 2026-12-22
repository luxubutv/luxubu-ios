// LuXuBu TV LG webOS 10-Foot Application Controller (v1.0.3 / Build 4)
// Full Android APK & Tizen v1.0.8 Parity:
//  - Unified Player State Machine + Direct-HLS Cross-Resolver for HH 3D & Cinema 8
//  - Standardized Left Sidebar Order (TÌM KIẾM -> INFO -> YÊU THÍCH -> ĐÃ XEM -> Categories)
//  - Aspect-Safe Square INFO QR Cards with Local Crisp SVG QR Fallback
//  - Seek-Only LEFT/RIGHT (15s quick / 60s timeline debounced mini seek OSD, controls stay hidden) + INFO Key
//  - Natural Episode Sorting + Fixed Episode Card Heights + Deduplicated Subtitles + Race-Safe TTL Auth Cache
//  - LG Remote (Back=461, Stop=413, Media keys) & Magic Remote pointer/wheel.

import {
  APP_VERSION_CODE,
  APP_VERSION_NAME,
  CINEMA_PROVIDERS,
  PRIMARY_HOST,
  checkWebosUpdate,
  cinemaShortLabel,
  classifyAccessError,
  cleanMovieTitle,
  clearAllowance,
  extractYoutubeId,
  fetchEpisodes,
  fetchPlaylistForSource,
  fetchSources,
  getActiveHost,
  getAuthorizedMovieProviders,
  getEnginePref,
  getHh3dSites,
  getOrCreateDeviceId,
  getSeriesKey,
  hydrateAuthorizedFromSnapshot,
  isChannelAuthorized,
  isFavorite,
  isHh3dWatchUrl,
  isNguoncWatchUrl,
  loadCachedAccessSnapshot,
  loadFavorites,
  loadRecents,
  loadSeriesResume,
  normalizeVi,
  postAccess,
  prepareSearchedMovie,
  recordRecent,
  sanitizeSubtitle,
  saveCachedAccessSnapshot,
  saveSeriesResume,
  searchAllCinemas,
  searchHh3dMovies,
  searchYoutubeCatalog,
  setEnginePref,
  toggleFavorite,
} from './backend.js';
import { buildEpisodePickerModel } from './episode-model.js';
import {
  exitWebOsApp,
  getLgDeviceInfo,
  initMagicRemoteCursor,
  initWebOsDeviceInfo,
  isMagicRemoteVisible,
} from './webos-bridge.js';
import { WebOSDualPlayer, isFilm4kRelated } from './player.js';
import { SEEK_QUICK_STEP_SEC, createSeekController, handlePlayerRemoteKey } from './player-controls.js';
import { buildQrSvgString, computeAspectFitBox, getInfoCardPresentation } from './qr-render.js';
import {
  buildStandardSidebarGroups,
  isSidebarFavoritesGroup,
  isSidebarHistoryGroup,
  isSidebarInfoGroup,
  isSidebarSearchGroup,
  pickInitialActiveGroup,
  resolveInfoCards,
} from './sidebar-model.js';

const $ = function (id) { return document.getElementById(id); };

const OSD_AUTO_HIDE_MS = 3000;
const EP_GRID_COLS = 6;
const DRAWER_WINDOW_MAX = 160;

const state = {
  screen: 'splash', // 'splash' | 'home' | 'catalog' | 'player'
  modalOpen: false,
  activationRequired: false,
  episodePickerOpen: false,
  drawerOpen: false,
  skippedUpdate: false,
  sources: [],
  activeSource: null,
  parsedM3u: null,
  activeGroup: '',
  visibleChannels: [],
  focusedEl: null,
  lastCatalogFocusedEl: null,
  playerCtx: null,
  epPicker: null,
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
  searchState: null,
  searchSeq: 0,
  catalogSeq: 0,
  accessSeq: 0,
  accessInFlight: false,
  lastPointerOsdAt: 0,
  autoNext: {
    active: false,
    timer: null,
    remaining: 0,
    target: null,
  },
};

let player = null;
let seekCtrl = null;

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
  let root = null;
  if (state.modalOpen) root = $('modal-box');
  else if (state.episodePickerOpen) root = $('screen-episodes');
  else if (state.drawerOpen) root = $('player-drawer');
  else root = $('screen-' + state.screen);
  if (!root) return [];
  return Array.prototype.slice.call(root.querySelectorAll('.focusable')).filter(function (el) {
    if (el.offsetParent === null || el.disabled) return false;
    if (!state.modalOpen && !state.episodePickerOpen && !state.drawerOpen && el.getAttribute('data-zone') === 'osd-center') {
      const centerWrap = $('p-center-controls');
      if (centerWrap && centerWrap.classList.contains('center-occluded')) return false;
    }
    return true;
  });
}

// Deterministic 2D D-pad focus graph for Full-Screen Episode Picker
function moveEpisodePickerFocus(dir) {
  const headerBtns = [$('btn-ep-back'), $('btn-ep-latest')].filter(function (el) {
    return el && !el.classList.contains('hidden') && el.offsetParent !== null;
  });
  const resumeBtn = (!$('ep-resume-wrap').classList.contains('hidden') && $('btn-ep-resume') && $('btn-ep-resume').offsetParent !== null)
    ? $('btn-ep-resume')
    : null;
  const serverBtns = !$('ep-servers').classList.contains('hidden')
    ? Array.prototype.slice.call($('ep-servers').querySelectorAll('.ep-srv-pill.focusable')).filter(function (el) { return el.offsetParent !== null; })
    : [];
  const gridCards = Array.prototype.slice.call($('ep-grid').querySelectorAll('.ep-card.focusable')).filter(function (el) { return el.offsetParent !== null; });

  const cur = state.focusedEl;
  const hIdx = headerBtns.indexOf(cur);
  const sIdx = serverBtns.indexOf(cur);
  const gIdx = gridCards.indexOf(cur);

  const focusTopSection = function (fromRow) {
    if (fromRow === 'grid') {
      if (serverBtns.length) {
        const activeSrv = serverBtns.find(function (b) { return b.classList.contains('is-active'); }) || serverBtns[0];
        setFocus(activeSrv);
        return;
      }
      if (resumeBtn) { setFocus(resumeBtn); return; }
      if (headerBtns.length) { setFocus(headerBtns[0]); return; }
    } else if (fromRow === 'servers') {
      if (resumeBtn) { setFocus(resumeBtn); return; }
      if (headerBtns.length) { setFocus(headerBtns[0]); return; }
    } else if (fromRow === 'resume') {
      if (headerBtns.length) { setFocus(headerBtns[0]); return; }
    }
  };

  const focusBelowSection = function (fromRow) {
    if (fromRow === 'header') {
      if (resumeBtn) { setFocus(resumeBtn); return; }
      if (serverBtns.length) {
        const activeSrv = serverBtns.find(function (b) { return b.classList.contains('is-active'); }) || serverBtns[0];
        setFocus(activeSrv);
        return;
      }
      if (gridCards.length) { setFocus(gridCards[0]); return; }
    } else if (fromRow === 'resume') {
      if (serverBtns.length) {
        const activeSrv = serverBtns.find(function (b) { return b.classList.contains('is-active'); }) || serverBtns[0];
        setFocus(activeSrv);
        return;
      }
      if (gridCards.length) { setFocus(gridCards[0]); return; }
    } else if (fromRow === 'servers') {
      if (gridCards.length) { setFocus(gridCards[0]); return; }
    }
  };

  if (hIdx >= 0) {
    if (dir === 'left' && hIdx > 0) setFocus(headerBtns[hIdx - 1]);
    else if (dir === 'right' && hIdx < headerBtns.length - 1) setFocus(headerBtns[hIdx + 1]);
    else if (dir === 'down') focusBelowSection('header');
    return true;
  }
  if (resumeBtn && cur === resumeBtn) {
    if (dir === 'up') focusTopSection('resume');
    else if (dir === 'down') focusBelowSection('resume');
    return true;
  }
  if (sIdx >= 0) {
    if (dir === 'left' && sIdx > 0) setFocus(serverBtns[sIdx - 1]);
    else if (dir === 'right' && sIdx < serverBtns.length - 1) setFocus(serverBtns[sIdx + 1]);
    else if (dir === 'up') focusTopSection('servers');
    else if (dir === 'down') focusBelowSection('servers');
    return true;
  }
  if (gIdx >= 0 && gridCards.length) {
    const col = gIdx % EP_GRID_COLS;
    const row = Math.floor(gIdx / EP_GRID_COLS);
    const lastRow = Math.floor((gridCards.length - 1) / EP_GRID_COLS);
    if (dir === 'left') {
      if (col > 0) setFocus(gridCards[gIdx - 1]);
    } else if (dir === 'right') {
      if (col < EP_GRID_COLS - 1 && gIdx + 1 < gridCards.length) setFocus(gridCards[gIdx + 1]);
    } else if (dir === 'up') {
      if (row === 0) focusTopSection('grid');
      else setFocus(gridCards[gIdx - EP_GRID_COLS]);
    } else if (dir === 'down') {
      if (row < lastRow) {
        const nextIdx = Math.min(gridCards.length - 1, gIdx + EP_GRID_COLS);
        setFocus(gridCards[nextIdx]);
      }
    }
    return true;
  }

  if (gridCards.length) setFocus(gridCards[0]);
  else if (headerBtns.length) setFocus(headerBtns[0]);
  return true;
}

function moveDrawerFocus(dir) {
  const closeBtn = $('btn-drawer-close');
  const srvBtns = !$('drawer-servers').classList.contains('hidden')
    ? Array.prototype.slice.call($('drawer-servers').querySelectorAll('.drawer-srv-btn.focusable'))
    : [];
  const items = Array.prototype.slice.call($('drawer-list').querySelectorAll('.drawer-item.focusable'));
  const cur = state.focusedEl;

  if (dir === 'left') {
    const sIdx = srvBtns.indexOf(cur);
    if (sIdx > 0) { setFocus(srvBtns[sIdx - 1]); return true; }
    closePlayerDrawer();
    return true;
  }
  if (cur === closeBtn) {
    if (dir === 'down') {
      if (srvBtns.length) setFocus(srvBtns.find(function (b) { return b.classList.contains('is-active'); }) || srvBtns[0]);
      else if (items.length) setFocus(items.find(function (b) { return b.classList.contains('is-active'); }) || items[0]);
    }
    return true;
  }
  const sIdx = srvBtns.indexOf(cur);
  if (sIdx >= 0) {
    if (dir === 'right' && sIdx < srvBtns.length - 1) setFocus(srvBtns[sIdx + 1]);
    else if (dir === 'up' && closeBtn) setFocus(closeBtn);
    else if (dir === 'down' && items.length) setFocus(items[0]);
    return true;
  }
  const iIdx = items.indexOf(cur);
  if (iIdx >= 0) {
    if (dir === 'up') {
      if (iIdx > 0) setFocus(items[iIdx - 1]);
      else if (srvBtns.length) setFocus(srvBtns.find(function (b) { return b.classList.contains('is-active'); }) || srvBtns[0]);
      else if (closeBtn) setFocus(closeBtn);
    } else if (dir === 'down') {
      if (iIdx < items.length - 1) setFocus(items[iIdx + 1]);
    }
    return true;
  }
  if (items.length) setFocus(items.find(function (b) { return b.classList.contains('is-active'); }) || items[0]);
  else if (closeBtn) setFocus(closeBtn);
  return true;
}

function movePlayerOsdFocus(dir) {
  if (state.drawerOpen) return moveDrawerFocus(dir);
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

  if (state.autoNext.active) {
    const anBtns = [$('btn-autonext-now'), $('btn-autonext-cancel')].filter(function (el) { return el && el.offsetParent !== null; });
    const anIdx = anBtns.indexOf(state.focusedEl);
    if (anIdx >= 0) {
      if (dir === 'left' && anIdx > 0) { setFocus(anBtns[anIdx - 1]); return true; }
      if (dir === 'right' && anIdx < anBtns.length - 1) { setFocus(anBtns[anIdx + 1]); return true; }
    }
  }

  const all = getActiveFocusables();
  const rowOrder = ['osd-top', 'osd-center', 'autonext', 'osd-seek', 'osd-ctrl'];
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
  if (!state.modalOpen && state.episodePickerOpen) {
    moveEpisodePickerFocus(dir);
    return;
  }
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
  $('clock-box').textContent = pad2(d.getHours()) + ':' + pad2(d.getMinutes()) + ' · ' + pad2(d.getDate()) + '/' + pad2(d.getMonth() + 1);
}

// MARK: - Bootstrap, Home & Hardened VIP Heartbeat Sync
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
    if (document.hidden) return;
    if (state.screen !== 'catalog' || state.modalOpen || state.episodePickerOpen || state.searchState) return;
    if (!state.activeSource || !state.activeSource.isSports) {
      stopSportsAutoRefresh();
      return;
    }
    refreshSportsCatalog(true);
  }, 2 * 60 * 1000);
}

async function performHeartbeatCheck() {
  if (state.accessInFlight) return;
  const myAccessSeq = ++state.accessSeq;
  state.accessInFlight = true;
  try {
    const access = await postAccess('check', '', true, true);
    if (myAccessSeq !== state.accessSeq) return;
    state.lastHeartbeatAt = Date.now();
    updateHomeMeta(access);
    const sig = computeAccessSignature(access);
    const changed = !!state.lastAccessSignature && sig !== state.lastAccessSignature;
    state.lastAccessSignature = sig;
    if (!access.ok) {
      clearAllowance(false);
      stopSportsAutoRefresh();
      if (state.modalOpen) closeModal();
      closePlayerDrawer();
      closeEpisodesOverlay(true);
      if (state.screen === 'player') closePlayer(true);
      state.sources = [];
      state.activeSource = null;
      state.searchState = null;
      renderHome();
      setScreen('home');
      openActivationModal(classifyAccessError(access), true);
      return;
    }
    if (changed || !state.sources.length) {
      try {
        const nextSources = await fetchSources(changed);
        if (myAccessSeq !== state.accessSeq) return;
        state.sources = nextSources;
        saveCachedAccessSnapshot(access, nextSources);
        renderHome();
        if (state.modalOpen && !state.activationRequired) closeModal();
        if (state.activeSource) {
          const stillExists = nextSources.some(function (s) { return s.id === state.activeSource.id; });
          if (!stillExists) {
            stopSportsAutoRefresh();
            closePlayerDrawer();
            closeEpisodesOverlay(true);
            if (state.screen === 'player') closePlayer(true);
            state.activeSource = null;
            state.searchState = null;
            setScreen('home');
            const first = $('home-grid').querySelector('.focusable');
            if (first) setFocus(first);
            showToast('Nguồn đang xem đã được cập nhật hoặc thu hồi quyền truy cập.');
          } else if (state.screen === 'catalog' && (isSidebarHistoryGroup(state.activeGroup) || isSidebarFavoritesGroup(state.activeGroup))) {
            renderCatalogGrid();
          }
        }
      } catch (e) {}
    } else {
      saveCachedAccessSnapshot(access, state.sources);
    }
  } catch (e) {
    // Brief offline during heartbeat: keep current session intact and retry on next cycle
  } finally {
    state.accessInFlight = false;
  }
}

function startHeartbeat() {
  if (state.heartbeatTimer) {
    clearInterval(state.heartbeatTimer);
    state.heartbeatTimer = null;
  }
  state.heartbeatTimer = setInterval(performHeartbeatCheck, 3 * 60 * 1000);
}

async function bootstrap(forceFresh) {
  const myAccessSeq = ++state.accessSeq;
  const cachedSnap = !forceFresh ? loadCachedAccessSnapshot() : null;
  let hydratedEarly = false;

  if (cachedSnap && cachedSnap.isFresh && hydrateAuthorizedFromSnapshot(cachedSnap)) {
    hydratedEarly = true;
    state.sources = cachedSnap.sources.slice();
    state.lastAccessSignature = computeAccessSignature(cachedSnap.access);
    updateHomeMeta(cachedSnap.access);
    renderHome();
    setScreen('home');
    const firstFast = $('home-grid').querySelector('.focusable');
    if (firstFast) setFocus(firstFast);
    startHeartbeat();
  } else {
    setScreen('splash');
    $('splash-msg').textContent = 'Đang kết nối máy chủ LuXuBu TV...';
  }

  state.accessInFlight = true;
  try {
    const access = await postAccess('check', '', state.skippedUpdate, !!forceFresh);
    if (myAccessSeq !== state.accessSeq) return;
    state.lastHeartbeatAt = Date.now();
    const prevSig = state.lastAccessSignature;
    const nextSig = computeAccessSignature(access);
    state.lastAccessSignature = nextSig;
    updateHomeMeta(access);
    startHeartbeat();

    if (access.webosUpdate && access.webosUpdate.enabled && access.webosUpdate.updateAvailable && !state.skippedUpdate) {
      openUpdateModal(access.webosUpdate);
    }

    if (!access.ok) {
      clearAllowance(false);
      stopSportsAutoRefresh();
      state.sources = [];
      state.activeSource = null;
      renderHome();
      setScreen('home');
      openActivationModal(classifyAccessError(access), true);
      return;
    }
    const needForceSources = !!forceFresh || !hydratedEarly || (prevSig && prevSig !== nextSig);
    const nextSources = await fetchSources(needForceSources);
    if (myAccessSeq !== state.accessSeq) return;
    state.sources = nextSources;
    saveCachedAccessSnapshot(access, nextSources);
    renderHome();
    if (!hydratedEarly || state.screen === 'splash') {
      setScreen('home');
      const first = $('home-grid').querySelector('.focusable');
      if (first) setFocus(first);
    }
  } catch (err) {
    if (myAccessSeq !== state.accessSeq) return;
    if (!hydratedEarly && cachedSnap && hydrateAuthorizedFromSnapshot(cachedSnap)) {
      state.sources = cachedSnap.sources.slice();
      state.lastAccessSignature = computeAccessSignature(cachedSnap.access);
      updateHomeMeta(cachedSnap.access);
      renderHome();
      setScreen('home');
      const firstGrace = $('home-grid').querySelector('.focusable');
      if (firstGrace) setFocus(firstGrace);
      startHeartbeat();
      showToast('Mất kết nối tạm thời — đang dùng danh sách đã lưu.');
      return;
    }
    if (!hydratedEarly) {
      $('splash-msg').textContent = classifyAccessError(err);
      setTimeout(function () { bootstrap(false); }, 5000);
    }
  } finally {
    state.accessInFlight = false;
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
  if (src.isHh3d) return '🐉';
  if (src.isFilm4k) return '🎬';
  if (src.isNguonc) return '🍿';
  if (src.isMovie) return '🎞️';
  return '▶️';
}

function renderHome() {
  const prevFocusedId = (state.focusedEl && state.focusedEl.getAttribute('data-source-id')) || '';
  const wasOnHome = state.screen === 'home' && !state.modalOpen && !state.episodePickerOpen;
  const grid = $('home-grid');
  grid.innerHTML = '';
  state.sources.forEach(function (src) {
    const btn = document.createElement('button');
    btn.className = 'source-card focusable';
    btn.setAttribute('data-source-id', src.id);
    btn.innerHTML = '<div class="source-card-icon">' + sourceEmoji(src) + '</div><div class="source-card-name"></div>';
    btn.querySelector('.source-card-name').textContent = src.name;
    btn.onclick = function () { openCatalog(src); };
    grid.appendChild(btn);
  });
  if (wasOnHome && (!state.focusedEl || !document.body.contains(state.focusedEl))) {
    const cards = Array.prototype.slice.call(grid.querySelectorAll('.focusable'));
    const match = prevFocusedId ? cards.find(function (c) { return c.getAttribute('data-source-id') === prevFocusedId; }) : null;
    if (match) setFocus(match);
    else if (cards.length) setFocus(cards[0]);
    else if ($('btn-home-refresh')) setFocus($('btn-home-refresh'));
  }
}

// Sports status dot rendering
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

// MARK: - Catalog & Scoped Libraries (Single Shared Standardized Sidebar Builder)
function buildCatalogGroups(src, parsed) {
  return buildStandardSidebarGroups(src, parsed);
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
    const parsed = await fetchPlaylistForSource(src, { forceFresh: true });
    if (!state.activeSource || state.activeSource.id !== src.id) return;
    const prevGroup = state.activeGroup;
    const prevFocus = state.focusedEl;
    const prevFocusZone = prevFocus ? prevFocus.getAttribute('data-zone') : '';
    const prevFocusText = prevFocus ? prevFocus.textContent : '';
    const prevFocusChId = (prevFocus && prevFocus._channelRef && prevFocus._channelRef.id) ? prevFocus._channelRef.id : '';
    const gridEl = $('cat-grid');
    const prevScrollTop = gridEl ? gridEl.scrollTop : 0;
    state.parsedM3u = parsed;
    const groups = buildCatalogGroups(src, parsed);
    if (prevGroup && groups.indexOf(prevGroup) >= 0) {
      state.activeGroup = prevGroup;
    } else {
      state.activeGroup = pickInitialActiveGroup(groups);
    }
    if (state.screen === 'catalog' && !state.searchState) {
      renderCatalogSidebar(groups);
      renderCatalogGrid();
      if (gridEl) gridEl.scrollTop = prevScrollTop;
      if (!silent) showToast('Đã làm mới danh sách ' + src.name + '!');
      if (prevFocus && document.body.contains(prevFocus)) {
        setFocus(prevFocus);
      } else if (prevFocusChId && gridEl) {
        const cards = Array.prototype.slice.call(gridEl.querySelectorAll('.focusable'));
        const matchCard = cards.find(function (c) { return c._channelRef && c._channelRef.id === prevFocusChId; });
        if (matchCard) setFocus(matchCard);
        else if (cards.length) setFocus(cards[0]);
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

async function openCatalog(src, forceFresh) {
  const mySeq = ++state.catalogSeq;
  stopSportsAutoRefresh();
  state.activeSource = src;
  state.parsedM3u = null;
  state.activeGroup = '';
  state.searchState = null;
  $('cat-grid').classList.remove('is-search-ui');
  updateCatalogHeaderButtons(src);
  $('cat-title').textContent = src.name;
  $('cat-sidebar').innerHTML = '';
  $('cat-grid').innerHTML = '';
  $('cat-loading').classList.remove('hidden');
  $('cat-loading-text').textContent = 'Đang tải ' + src.name + '...';
  setScreen('catalog');

  try {
    const parsed = await fetchPlaylistForSource(src, { forceFresh: !!forceFresh });
    if (mySeq !== state.catalogSeq) return;
    state.parsedM3u = parsed;
    $('cat-loading').classList.add('hidden');
    const groups = buildCatalogGroups(src, parsed);
    state.activeGroup = pickInitialActiveGroup(groups);
    renderCatalogSidebar(groups);
    renderCatalogGrid();
    const activePill = $('cat-sidebar').querySelector('.active-cat') || $('cat-sidebar').querySelector('.focusable');
    if (activePill) setFocus(activePill);
    if (src.isSports) startSportsAutoRefresh();
  } catch (err) {
    if (mySeq !== state.catalogSeq) return;
    $('cat-loading-text').textContent = 'Không tải được ' + src.name + ': ' + (err.message || err);
    setFocus($(src.isSports ? 'btn-cat-sports-refresh' : 'btn-cat-refresh'));
  }
}

function renderCatalogSidebar(groups) {
  const sb = $('cat-sidebar');
  sb.innerHTML = '';
  groups.forEach(function (g) {
    const isSearchTab = isSidebarSearchGroup(g);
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

function toggleCardFavorite(ch, badgeEl) {
  if (!ch || ch.isInfoCard) return;
  const on = toggleFavorite(ch, state.activeSource || '');
  if (badgeEl) {
    badgeEl.textContent = on ? '★' : '☆';
    badgeEl.classList.toggle('is-fav', on);
  }
  showToast(on ? ('Đã thêm "' + cleanMovieTitle(ch.name) + '" vào Yêu thích') : ('Đã bỏ Yêu thích "' + cleanMovieTitle(ch.name) + '"'));
  if (isSidebarFavoritesGroup(state.activeGroup) && !state.searchState) {
    renderCatalogGrid();
  }
}

function renderInfoCardVisual(wrap, ch) {
  const meta = getInfoCardPresentation(ch);

  const renderLocalQrLayout = function () {
    wrap.innerHTML = '';
    const inner = document.createElement('div');
    inner.className = 'info-card-inner';
    const frame = document.createElement('div');
    frame.className = 'info-qr-frame';
    frame.innerHTML = buildQrSvgString(meta.qrUrl, { sizePx: 192 });
    const col = document.createElement('div');
    col.className = 'info-text-col';
    const t = document.createElement('div');
    t.className = 'info-text-title';
    t.textContent = meta.title;
    const sub = document.createElement('div');
    sub.className = 'info-text-sub';
    sub.textContent = meta.subtitle;
    const hint = document.createElement('div');
    hint.className = 'info-text-hint';
    hint.textContent = meta.hint;
    col.appendChild(t);
    if (meta.subtitle) col.appendChild(sub);
    col.appendChild(hint);
    inner.appendChild(frame);
    inner.appendChild(col);
    wrap.appendChild(inner);
  };

  if ((ch.qrUrl && !ch.logo) || !ch.logo) {
    renderLocalQrLayout();
    return;
  }

  const img = document.createElement('img');
  img.alt = ch.name || 'QR Code';
  img.onload = function () {
    const fit = computeAspectFitBox(img.naturalWidth, img.naturalHeight, 620, 236);
    if (fit.kind === 'square') {
      wrap.innerHTML = '';
      const inner = document.createElement('div');
      inner.className = 'info-card-inner';
      const frame = document.createElement('div');
      frame.className = 'info-qr-frame';
      img.className = 'info-qr-img';
      img.style.width = '192px';
      img.style.height = '192px';
      frame.appendChild(img);
      const col = document.createElement('div');
      col.className = 'info-text-col';
      const t = document.createElement('div');
      t.className = 'info-text-title';
      t.textContent = meta.title;
      const sub = document.createElement('div');
      sub.className = 'info-text-sub';
      sub.textContent = meta.subtitle;
      const hint = document.createElement('div');
      hint.className = 'info-text-hint';
      hint.textContent = meta.hint;
      col.appendChild(t);
      if (meta.subtitle) col.appendChild(sub);
      col.appendChild(hint);
      inner.appendChild(frame);
      inner.appendChild(col);
      wrap.appendChild(inner);
    } else {
      img.className = 'info-wide-img';
      img.style.width = fit.width + 'px';
      img.style.height = fit.height + 'px';
    }
  };
  img.onerror = function () {
    renderLocalQrLayout();
  };
  img.className = 'info-wide-img';
  img.src = ch.logo;
  wrap.appendChild(img);
}

function renderCatalogGrid(customItems, searchMeta) {
  const grid = $('cat-grid');
  grid.innerHTML = '';
  grid.classList.toggle('is-search-ui', !!searchMeta);
  let items = customItems;
  if (!items) {
    const activeSid = state.activeSource ? state.activeSource.id : '';
    if (isSidebarInfoGroup(state.activeGroup)) {
      items = resolveInfoCards(state.parsedM3u, getActiveHost());
    } else if (isSidebarHistoryGroup(state.activeGroup)) {
      items = loadRecents(state.activeSource).filter(function (c) { return isChannelAuthorized(c, activeSid); });
    } else if (isSidebarFavoritesGroup(state.activeGroup)) {
      items = loadFavorites(state.activeSource).filter(function (c) { return isChannelAuthorized(c, activeSid); });
    } else {
      items = (state.parsedM3u && state.parsedM3u.byGroup[state.activeGroup]) || [];
    }
  }
  state.visibleChannels = items;

  if (searchMeta) {
    const bar = document.createElement('div');
    bar.className = 'search-bar-strip';
    const info = document.createElement('div');
    info.className = 'search-bar-info';
    let label = 'Tìm "' + searchMeta.query + '"';
    if (searchMeta.mode === 'cinema') {
      const scopeLabel = searchMeta.scope === 'all'
        ? 'Cả 8 rạp'
        : (searchMeta.scope === 'rap1_6' ? 'Rạp 1–6' : cinemaShortLabel(searchMeta.scope));
      label += ' · ' + scopeLabel + ' · Trang ' + searchMeta.page + ' (' + items.length + ' phim)';
    } else if (searchMeta.mode === 'hh3d') {
      const siteMatch = getHh3dSites().find(function (s) { return s.id === searchMeta.scope; });
      label += ' · ' + (siteMatch ? siteMatch.name : 'Tất cả 3D') + ' (' + items.length + ' phim)';
    } else if (searchMeta.mode === 'youtube') {
      label += ' · YouTube (' + items.length + ' video)';
    } else {
      label += ' (' + items.length + ' kết quả)';
    }
    info.textContent = label + (searchMeta.mode === 'cinema' || searchMeta.mode === 'hh3d' ? ' · Phím Vàng: Yêu thích' : '');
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
    card.className = 'movie-card focusable' + (ch.isInfoCard ? ' info-card' : '') + (searchMeta ? ' search-result-card' : '');
    card._channelRef = ch;
    const wrap = document.createElement('div');
    wrap.className = 'movie-poster-wrap';
    if (ch.isInfoCard) {
      renderInfoCardVisual(wrap, ch);
    } else {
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
        sb.textContent = sanitizeSubtitle(ch.searchBadge);
        wrap.appendChild(sb);
      }
      if (searchMeta) {
        const favBadge = document.createElement('span');
        const favNow = isFavorite(ch);
        favBadge.className = 'card-fav-badge' + (favNow ? ' is-fav' : '');
        favBadge.textContent = favNow ? '★' : '☆';
        favBadge.title = 'Yêu thích';
        favBadge.onclick = function (ev) {
          ev.stopPropagation();
          ev.preventDefault();
          toggleCardFavorite(ch, favBadge);
        };
        card._favBadge = favBadge;
        wrap.appendChild(favBadge);
      }
      if (ch.logo) {
        const img = document.createElement('img');
        img.className = 'movie-poster';
        img.src = ch.logo;
        img.alt = '';
        wrap.appendChild(img);
      }
    }
    const name = document.createElement('div');
    name.className = 'movie-name';
    renderRichTitle(name, ch.name);
    card.appendChild(wrap);
    card.appendChild(name);
    card.onclick = function () {
      state.lastCatalogFocusedEl = card;
      handleChannelSelect(ch);
    };
    grid.appendChild(card);
  });
}

async function handleChannelSelect(ch) {
  if (!ch || ch.isInfoCard) return;
  const activeSid = state.activeSource ? state.activeSource.id : '';
  if (!isChannelAuthorized(ch, activeSid)) {
    showToast('Nguồn phim này đang bị giới hạn hoặc yêu cầu mã kích hoạt cao hơn.');
    return;
  }

  if (ch.searchProvider && ch.searchSlug) {
    showToast('Đang tải nguồn phim từ ' + cinemaShortLabel(ch.searchProvider) + '...');
    try {
      const detail = await prepareSearchedMovie(ch);
      const resolvedCh = Object.assign({}, ch, {
        name: detail.title || ch.name,
        logo: detail.poster || ch.logo,
        url: detail.firstUrl || (detail.episodes && detail.episodes[0] ? detail.episodes[0].url : ch.url),
        isNguonc: ch.searchProvider === 'nguonc' || !!detail.isNguonc,
      });
      openSeriesOrDirectPlay(resolvedCh, detail);
      return;
    } catch (e) {
      showToast('Không lấy được link phát: ' + ((e && e.message) || 'thử phim khác'));
      return;
    }
  }

  if (isHh3dWatchUrl(ch.url) || isNguoncWatchUrl(ch.url)) {
    showToast('Đang tải danh sách tập...');
    try {
      const detail = await fetchEpisodes(ch.url);
      const resolvedCh = Object.assign({}, ch, {
        name: detail.title || ch.name,
        logo: detail.poster || ch.logo,
        isHh3d: !!detail.isHh3d || !!ch.isHh3d,
        isNguonc: !!detail.isNguonc || !!ch.isNguonc,
        siteName: detail.siteName || ch.siteName || '',
      });
      openSeriesOrDirectPlay(resolvedCh, detail);
      return;
    } catch (e) {
      showToast('Không tải được tập phim: ' + ((e && e.message) || 'thử lại sau'));
      return;
    }
  }

  const isYt = !!extractYoutubeId(ch.url);
  if (!isYt && ch.episodesUrl && ch.episodesUrl.indexOf('highlight-youtube.html') < 0) {
    showToast('Đang tải danh sách tập...');
    try {
      const detail = await fetchEpisodes(ch.episodesUrl);
      openSeriesOrDirectPlay(ch, detail);
      return;
    } catch (e) {}
  }

  startPlayback(ch, [], 0, null, null);
}

function openSeriesOrDirectPlay(ch, detail) {
  const seriesKey = getSeriesKey(ch);
  const seriesResume = loadSeriesResume(seriesKey);
  const model = buildEpisodePickerModel(ch, detail, seriesResume, {
    isHh3d: !!(ch.isHh3d || (state.activeSource && state.activeSource.isHh3d)),
    isNguonc: !!(ch.isNguonc || (state.activeSource && state.activeSource.isNguonc)),
  });
  if (model.isDirectPlay) {
    const tab = model.serverTabs[0];
    const eps = tab ? tab.episodes : (detail.episodes || []);
    startPlayback(ch, eps, 0, null, { episodeModel: model, activeServerKey: tab ? tab.key : '', seriesKey: seriesKey, openedFromPicker: false });
    return;
  }
  openEpisodesOverlay(ch, detail, model, seriesKey);
}

// MARK: - Full-Screen Android Cinema 8 Parity Episode Picker
function renderEpisodePickerView(preserveFocusUrl) {
  const pk = state.epPicker;
  if (!pk) return;
  const seriesResume = loadSeriesResume(pk.seriesKey);
  const watchedUrls = (seriesResume && Array.isArray(seriesResume.watchedUrls)) ? seriesResume.watchedUrls : [];
  const model = buildEpisodePickerModel(pk.channel, pk.detail, seriesResume, {
    isHh3d: pk.model.isHh3d,
    isNguonc: pk.model.isNguonc,
  });
  pk.model = model;
  if (!pk.activeServerKey || !model.serverTabs.some(function (t) { return t.key === pk.activeServerKey; })) {
    pk.activeServerKey = model.activeServerKey;
  }

  const activeTab = model.serverTabs.find(function (t) { return t.key === pk.activeServerKey; }) || model.serverTabs[0];
  const eps = activeTab ? activeTab.episodes : [];

  $('ep-title').textContent = model.title;
  $('ep-subtitle').textContent = model.buildSubtitle(pk.activeServerKey);

  const latestBtn = $('btn-ep-latest');
  latestBtn.classList.toggle('hidden', !model.showJumpLatest(pk.activeServerKey));
  latestBtn.onclick = function () {
    const cards = Array.prototype.slice.call($('ep-grid').querySelectorAll('.ep-card.focusable'));
    if (cards.length) {
      const latestIdx = model.getLatestIndex ? model.getLatestIndex(pk.activeServerKey) : (cards.length - 1);
      const targetCard = cards[Math.max(0, Math.min(cards.length - 1, latestIdx))] || cards[cards.length - 1];
      setFocus(targetCard);
      try { targetCard.scrollIntoView({ block: 'end', inline: 'nearest' }); } catch (e) {}
    }
  };

  const resumeWrap = $('ep-resume-wrap');
  const resumeBtn = $('btn-ep-resume');
  if (model.resumeMatch) {
    resumeWrap.classList.remove('hidden');
    resumeBtn.textContent = model.resumeMatch.label;
    resumeBtn.onclick = function () {
      const rm = model.resumeMatch;
      const targetTab = model.serverTabs.find(function (t) { return t.key === rm.serverKey; }) || activeTab;
      pk.activeServerKey = targetTab.key;
      pk.lastFocusedEpUrl = rm.ep.url;
      launchEpisodeFromPicker(targetTab, rm.epIndex);
    };
  } else {
    resumeWrap.classList.add('hidden');
  }

  const srvRow = $('ep-servers');
  srvRow.innerHTML = '';
  if (model.showServerTabs) {
    srvRow.classList.remove('hidden');
    model.serverTabs.forEach(function (tab) {
      const b = document.createElement('button');
      b.className = 'ep-srv-pill focusable' + (tab.key === pk.activeServerKey ? ' is-active' : '');
      b.textContent = tab.label;
      b.onclick = function () {
        if (pk.activeServerKey === tab.key) return;
        pk.activeServerKey = tab.key;
        renderEpisodePickerView('');
        const newActive = Array.prototype.slice.call($('ep-servers').querySelectorAll('.ep-srv-pill')).find(function (x) {
          return x.classList.contains('is-active');
        });
        if (newActive) setFocus(newActive);
      };
      srvRow.appendChild(b);
    });
  } else {
    srvRow.classList.add('hidden');
  }

  const grid = $('ep-grid');
  grid.innerHTML = '';
  let focusTarget = null;
  const wantUrl = preserveFocusUrl || pk.lastFocusedEpUrl || (model.resumeMatch && model.resumeMatch.ep.url) || '';

  eps.forEach(function (ep, idx) {
    const card = document.createElement('button');
    const isWatched = watchedUrls.indexOf(ep.url) >= 0;
    card.className = 'ep-card focusable' + (isWatched ? ' is-watched' : '');
    card.textContent = ep.name;
    card.onclick = function () {
      pk.lastFocusedEpUrl = ep.url;
      launchEpisodeFromPicker(activeTab, idx);
    };
    if (wantUrl && ep.url === wantUrl && !focusTarget) focusTarget = card;
    grid.appendChild(card);
  });

  if (focusTarget) {
    setFocus(focusTarget);
  } else if (model.resumeMatch && !resumeWrap.classList.contains('hidden')) {
    setFocus(resumeBtn);
  } else {
    const firstCard = grid.querySelector('.ep-card.focusable');
    setFocus(firstCard || $('btn-ep-back'));
  }
}

function launchEpisodeFromPicker(tab, epIdx) {
  const pk = state.epPicker;
  if (!pk || !tab || !tab.episodes || !tab.episodes[epIdx]) return;
  const ep = tab.episodes[epIdx];
  state.episodePickerOpen = false;
  $('screen-episodes').classList.add('hidden');
  saveSeriesResume(pk.seriesKey, {
    epId: ep.id,
    epName: ep.name,
    epUrl: ep.url,
    server: ep.server || tab.label,
    pos: 0,
    dur: 0,
  });
  startPlayback(pk.channel, tab.episodes, epIdx, null, {
    episodeModel: pk.model,
    activeServerKey: tab.key,
    seriesKey: pk.seriesKey,
    openedFromPicker: true,
    preferredServer: ep.server || tab.label,
  });
}

function openEpisodesOverlay(ch, detail, model, seriesKey) {
  state.epPicker = {
    channel: ch,
    detail: detail,
    model: model,
    activeServerKey: model.activeServerKey,
    seriesKey: seriesKey,
    lastFocusedEpUrl: (model.resumeMatch && model.resumeMatch.ep.url) || '',
  };
  state.episodePickerOpen = true;
  $('screen-episodes').classList.remove('hidden');
  renderEpisodePickerView('');
}

function closeEpisodesOverlay(silent) {
  state.episodePickerOpen = false;
  $('screen-episodes').classList.add('hidden');
  state.epPicker = null;
  if (!silent) {
    if (state.lastCatalogFocusedEl && document.body.contains(state.lastCatalogFocusedEl)) {
      setFocus(state.lastCatalogFocusedEl);
    } else {
      const first = getActiveFocusables()[0];
      if (first) setFocus(first);
    }
  }
}

// MARK: - Player, Auto-Next & Always-Active Right-Side Drawer (≡)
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
  if (player && (player.engine === 'youtube' || player.engine === 'embed3d')) return true;
  if (isSportsSeekable(ctx.channel)) return true;
  if (isLiveTvOrLiveSport()) return false;
  const src = state.activeSource;
  if (src && (src.isMovie || src.isFilm4k || src.isHh3d || src.isNguonc)) return true;
  if (ctx.episodes && ctx.episodes.length > 0) return true;
  if (state.lastDuration > 15) return true;
  return false;
}

function updateSeekableUi() {
  const seekable = isSeekableContext();
  $('p-seek-row').classList.toggle('hidden', !seekable);
  $('btn-p-rw').classList.toggle('hidden', !seekable);
  $('btn-p-ff').classList.toggle('hidden', !seekable);
  const isLive = isLiveTvOrLiveSport() && (!player || (player.engine !== 'youtube' && player.engine !== 'embed3d'));
  $('p-live-badge').classList.toggle('hidden', !isLive);
}

function syncCenterOcclusion() {
  const isBuff = !$('player-buffering').classList.contains('hidden');
  const isErr = !$('player-error').classList.contains('hidden');
  const occluded = isBuff || isErr || state.drawerOpen;
  const centerWrap = $('p-center-controls');
  if (centerWrap) centerWrap.classList.toggle('center-occluded', occluded);
  if (!occluded && state.screen === 'player' && !state.modalOpen && !state.drawerOpen && state.osdVisible) {
    if (!state.focusedEl || state.focusedEl.offsetParent === null) {
      setFocus($('btn-p-play'));
    }
  }
}

function showMiniSeekOsd(preview) {
  const el = $('player-mini-seek');
  if (!el || !preview) return;
  $('mini-seek-delta').textContent = preview.label || '';
  $('mini-seek-cur').textContent = formatTime(preview.target);
  $('mini-seek-dur').textContent = preview.duration > 0 ? formatTime(preview.duration) : 'LIVE';
  const pct = preview.duration > 0 ? Math.max(0, Math.min(100, (preview.target / preview.duration) * 100)) : 0;
  $('mini-seek-fill').style.width = pct + '%';
  if (state.osdVisible && preview.duration > 0) {
    $('p-time-cur').textContent = formatTime(preview.target);
    $('p-seek-fill').style.width = pct + '%';
  }
  if (!state.osdVisible) {
    el.classList.remove('hidden');
  } else {
    el.classList.add('hidden');
    flashSeekBadge(preview.label || '', (preview.delta || 0) >= 0);
  }
}

function hideMiniSeekOsd() {
  const el = $('player-mini-seek');
  if (el) el.classList.add('hidden');
}

function flashSeekBadge(text, isRight) {
  const el = $('player-seek-flash');
  if (!el) return;
  el.textContent = text;
  el.classList.remove('hidden', 'flash-left', 'flash-right');
  el.classList.add(isRight ? 'flash-right' : 'flash-left');
  clearTimeout(state.seekFlashTimer);
  state.seekFlashTimer = setTimeout(function () { el.classList.add('hidden'); }, 850);
}

function cancelAutoNext() {
  if (state.autoNext.timer) {
    clearInterval(state.autoNext.timer);
    state.autoNext.timer = null;
  }
  state.autoNext.active = false;
  state.autoNext.remaining = 0;
  state.autoNext.target = null;
  const card = $('auto-next-card');
  if (card) card.classList.add('hidden');
}

function resolveAutoNextTarget() {
  const ctx = state.playerCtx;
  if (!ctx) return null;
  if (ctx.episodes && ctx.episodes.length > 1) {
    const nextIdx = ctx.epIdx + 1;
    if (nextIdx >= 0 && nextIdx < ctx.episodes.length) {
      const nextEp = ctx.episodes[nextIdx];
      return {
        kind: 'episode',
        epIdx: nextIdx,
        label: 'Tập tiếp theo',
        title: sanitizeSubtitle(cleanMovieTitle(ctx.channel.name) + ' · ' + nextEp.name),
      };
    }
    return null;
  }
  if (isSportsSeekable(ctx.channel) || (player && player.engine === 'youtube')) {
    const idx = ctx.siblings.findIndex(function (c) { return c.id === ctx.channel.id; });
    if (idx >= 0 && idx + 1 < ctx.siblings.length) {
      const nextCh = ctx.siblings[idx + 1];
      return {
        kind: 'sibling',
        channel: nextCh,
        label: 'Tiếp theo',
        title: sanitizeSubtitle(nextCh.name),
      };
    }
  }
  return null;
}

function executeAutoNextTarget(target) {
  cancelAutoNext();
  if (!target) return;
  if (target.kind === 'episode') {
    navigateTrack(1, true);
  } else if (target.kind === 'sibling' && target.channel) {
    startPlayback(target.channel, [], 0, null, null);
  }
}

function startAutoNextCountdown(target) {
  if (!target) return;
  cancelAutoNext();
  state.autoNext.active = true;
  state.autoNext.remaining = 5;
  state.autoNext.target = target;
  const updateText = function () {
    $('auto-next-header').textContent = target.label + ' · tự phát sau ' + Math.max(0, state.autoNext.remaining) + 's';
    $('auto-next-title').textContent = target.title;
  };
  updateText();
  $('auto-next-card').classList.remove('hidden');
  showOsd();
  setFocus($('btn-autonext-now'));
  state.autoNext.timer = setInterval(function () {
    if (state.screen !== 'player' || !state.autoNext.active) {
      cancelAutoNext();
      return;
    }
    state.autoNext.remaining--;
    if (state.autoNext.remaining <= 0) {
      executeAutoNextTarget(target);
      return;
    }
    updateText();
  }, 1000);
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
  if (state.screen !== 'player' || state.modalOpen || state.drawerOpen || state.autoNext.active) return;
  if (player && !player.isPlaying) return;
  state.osdTimer = setTimeout(function () {
    state.osdTimer = null;
    if (state.screen === 'player' && !state.modalOpen && !state.drawerOpen && !state.autoNext.active && (!player || player.isPlaying)) {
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

function setFilm4kFallbackButtonsVisible(visible) {
  const show = !!visible;
  if ($('btn-p-rap16')) $('btn-p-rap16').classList.toggle('hidden', !show);
  if ($('btn-player-err-rap16')) $('btn-player-err-rap16').classList.toggle('hidden', !show);
}

function switchFilm4kToRap16() {
  const ctx = state.playerCtx;
  const rawName = (ctx && ctx.channel && ctx.channel.name) || '';
  const query = cleanMovieTitle(rawName);
  closePlayerDrawer();
  closeEpisodesOverlay(true);
  closePlayer(true);
  if (!query) {
    showToast('Không xác định được tên phim để tìm ở Rạp 1–6.');
    return;
  }
  setScreen('catalog');
  showToast('Đang tìm "' + query + '" ở Rạp 1–6...');
  runCinemaSearch(query, 'rap1_6', 1);
}

function buildPlayerSiblings(channel) {
  let pool = state.visibleChannels.filter(function (c) { return c && !c.isInfoCard; });
  if (!pool.length && state.parsedM3u && Array.isArray(state.parsedM3u.channels)) {
    pool = state.parsedM3u.channels.filter(function (c) { return c && !c.isInfoCard; });
  }
  if (!pool.some(function (c) { return c.id === channel.id; })) {
    pool = [channel].concat(pool);
  }
  return pool;
}

function startPlayback(channel, episodes, epIdx, forceEngine, extraOpts) {
  extraOpts = extraOpts || {};
  cancelAutoNext();
  closePlayerDrawer();
  recordRecent(channel, state.activeSource || '');
  const siblings = buildPlayerSiblings(channel);
  const seriesKey = extraOpts.seriesKey || getSeriesKey(channel);
  state.playerCtx = {
    channel: channel,
    episodes: episodes || [],
    epIdx: epIdx || 0,
    siblings: siblings,
    episodeModel: extraOpts.episodeModel || null,
    activeServerKey: extraOpts.activeServerKey || '',
    seriesKey: seriesKey,
    openedFromPicker: !!extraOpts.openedFromPicker,
  };
  state.lastDuration = 0;
  setFilm4kFallbackButtonsVisible(false);
  setScreen('player');
  updatePlayButtonIcon(true);
  updatePlayerHeader();
  updateSeekableUi();
  showOsd();
  setFocus($('btn-p-play'));

  const curEp = (episodes && episodes[epIdx]) ? episodes[epIdx] : null;
  if (curEp && seriesKey) {
    saveSeriesResume(seriesKey, { epId: curEp.id, epName: curEp.name, epUrl: curEp.url, server: curEp.server || '', pos: 0, dur: 0 });
    if (state.epPicker) state.epPicker.lastFocusedEpUrl = curEp.url;
  }
  const targetUrl = curEp ? curEp.url : channel.url;
  if (seekCtrl) seekCtrl.cancel();
  player.play(channel, targetUrl, forceEngine, false, extraOpts.preferredServer || undefined, {
    epName: curEp ? (curEp.rawName || curEp.name) : '',
    isLive: isLiveTvOrLiveSport(),
    bypassCache: !!extraOpts.bypassCache,
  });
}

function updatePlayerHeader() {
  const ctx = state.playerCtx;
  if (!ctx) return;
  const ep = ctx.episodes[ctx.epIdx];
  const cleanTitle = cleanMovieTitle(ctx.channel.name);
  renderRichTitle($('p-title'), (ep && ctx.episodes.length > 1) ? (cleanTitle + ' · ' + ep.name) : cleanTitle);
  const subParts = [];
  if (ctx.episodeModel && ctx.episodeModel.showServerTabs && ep && ep.server) {
    subParts.push(sanitizeSubtitle(ep.server));
  }
  if (ctx.channel.isHh3d && ctx.channel.siteName) {
    subParts.push(sanitizeSubtitle(ctx.channel.siteName));
  } else if (ctx.channel.group) {
    subParts.push(sanitizeSubtitle(ctx.channel.group));
  }
  $('p-sub').textContent = sanitizeSubtitle(subParts.filter(Boolean).join(' · '));
  $('btn-p-fav').textContent = isFavorite(ctx.channel) ? '★ Đã thích' : '☆ Yêu thích';
  $('btn-p-list').textContent = ctx.episodes.length > 1 ? '≡ Chọn tập' : '≡ Danh sách';
  $('btn-p-speed').textContent = '⏱ 1×';
  $('btn-p-speed').classList.remove('is-active');
  $('btn-p-quality').textContent = 'Auto';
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
  cancelAutoNext();
  if (ctx.episodes.length > 1) {
    const next = ctx.epIdx + delta;
    if (next >= 0 && next < ctx.episodes.length) {
      ctx.epIdx = next;
      state.lastDuration = 0;
      setFilm4kFallbackButtonsVisible(false);
      const nextEp = ctx.episodes[next];
      if (ctx.seriesKey) {
        saveSeriesResume(ctx.seriesKey, { epId: nextEp.id, epName: nextEp.name, epUrl: nextEp.url, server: nextEp.server || '', pos: 0, dur: 0 });
      }
      if (state.epPicker) state.epPicker.lastFocusedEpUrl = nextEp.url;
      updatePlayerHeader();
      updateSeekableUi();
      if (isAuto) showToast('Tự chuyển tập: ' + sanitizeSubtitle(nextEp.name));
      if (seekCtrl) seekCtrl.cancel();
      player.play(ctx.channel, nextEp.url, null, false, undefined, { epName: nextEp.rawName || nextEp.name, isLive: false });
      showOsd();
    }
    return;
  }
  const idx = ctx.siblings.findIndex(function (c) { return c.id === ctx.channel.id; });
  if (idx >= 0 && idx + delta >= 0 && idx + delta < ctx.siblings.length) {
    const nextCh = ctx.siblings[idx + delta];
    if (isAuto) showToast('Tự chuyển tiếp: ' + sanitizeSubtitle(nextCh.name));
    startPlayback(nextCh, [], 0, null, null);
  }
}

function openPlayerDrawer() {
  const ctx = state.playerCtx;
  if (!ctx) return;
  cancelAutoNext();
  state.drawerOpen = true;
  const drawer = $('player-drawer');
  const srvRow = $('drawer-servers');
  const listEl = $('drawer-list');
  srvRow.innerHTML = '';
  listEl.innerHTML = '';

  const hasSeries = ctx.episodes && ctx.episodes.length >= 2;
  if (hasSeries) {
    $('drawer-title').textContent = 'Chọn tập (' + ctx.episodes.length + ')';
    const model = ctx.episodeModel;
    if (model && model.showServerTabs) {
      srvRow.classList.remove('hidden');
      model.serverTabs.forEach(function (tab) {
        const b = document.createElement('button');
        b.className = 'drawer-srv-btn focusable' + (tab.key === ctx.activeServerKey ? ' is-active' : '');
        b.textContent = tab.label;
        b.onclick = function () {
          ctx.activeServerKey = tab.key;
          ctx.episodes = tab.episodes;
          if (state.epPicker) state.epPicker.activeServerKey = tab.key;
          if (ctx.epIdx >= tab.episodes.length) ctx.epIdx = 0;
          const targetEp = tab.episodes[ctx.epIdx];
          if (targetEp) {
            updatePlayerHeader();
            if (seekCtrl) seekCtrl.cancel();
            player.play(ctx.channel, targetEp.url, null, false, targetEp.server || tab.label, { epName: targetEp.rawName || targetEp.name, isLive: false });
          }
          openPlayerDrawer();
        };
        srvRow.appendChild(b);
      });
    } else {
      srvRow.classList.add('hidden');
    }

    let activeEl = null;
    ctx.episodes.forEach(function (ep, i) {
      const b = document.createElement('button');
      const isAct = i === ctx.epIdx;
      b.className = 'drawer-item focusable' + (isAct ? ' is-active' : '');
      b.textContent = (isAct ? '▶ ' : '') + ep.name;
      b.onclick = function () {
        closePlayerDrawer();
        ctx.epIdx = i;
        state.lastDuration = 0;
        setFilm4kFallbackButtonsVisible(false);
        if (ctx.seriesKey) {
          saveSeriesResume(ctx.seriesKey, { epId: ep.id, epName: ep.name, epUrl: ep.url, server: ep.server || '', pos: 0, dur: 0 });
        }
        if (state.epPicker) state.epPicker.lastFocusedEpUrl = ep.url;
        updatePlayerHeader();
        updateSeekableUi();
        if (seekCtrl) seekCtrl.cancel();
        player.play(ctx.channel, ep.url, null, false, undefined, { epName: ep.rawName || ep.name, isLive: false });
        showOsd();
      };
      if (isAct) activeEl = b;
      listEl.appendChild(b);
    });
    drawer.classList.remove('hidden');
    syncCenterOcclusion();
    setFocus(activeEl || listEl.querySelector('.drawer-item') || $('btn-drawer-close'));
    return;
  }

  srvRow.classList.add('hidden');
  const full = ctx.siblings && ctx.siblings.length ? ctx.siblings : [ctx.channel];
  const curIdx = Math.max(0, full.findIndex(function (c) { return c.id === ctx.channel.id; }));
  const half = Math.floor(DRAWER_WINDOW_MAX / 2);
  let start = Math.max(0, curIdx - half);
  let end = Math.min(full.length, start + DRAWER_WINDOW_MAX);
  if (end - start < DRAWER_WINDOW_MAX) start = Math.max(0, end - DRAWER_WINDOW_MAX);
  const windowed = full.slice(start, end);

  const isTivi = !!(state.activeSource && state.activeSource.isTivi);
  $('drawer-title').textContent = (isTivi ? 'Danh sách kênh' : 'Danh sách phim') + ' (' + windowed.length + ')';

  let activeEl = null;
  windowed.forEach(function (ch) {
    const b = document.createElement('button');
    const isAct = ch.id === ctx.channel.id;
    b.className = 'drawer-item focusable' + (isAct ? ' is-active' : '');
    const titleSpan = document.createElement('span');
    renderRichTitle(titleSpan, (isAct ? '▶ ' : '') + cleanMovieTitle(ch.name));
    b.appendChild(titleSpan);
    const subStr = sanitizeSubtitle(ch.searchBadge || ch.group || '');
    if (subStr) {
      const sm = document.createElement('small');
      sm.textContent = subStr;
      b.appendChild(sm);
    }
    b.onclick = function () {
      closePlayerDrawer();
      if (ch.id === ctx.channel.id) { showOsd(); return; }
      if (ch.searchProvider || ch.episodesUrl || isHh3dWatchUrl(ch.url) || isNguoncWatchUrl(ch.url)) {
        closePlayer(true);
        handleChannelSelect(ch);
      } else {
        startPlayback(ch, [], 0, null, null);
      }
    };
    if (isAct) activeEl = b;
    listEl.appendChild(b);
  });

  drawer.classList.remove('hidden');
  syncCenterOcclusion();
  setFocus(activeEl || listEl.querySelector('.drawer-item') || $('btn-drawer-close'));
}

function closePlayerDrawer() {
  if (!state.drawerOpen) return;
  state.drawerOpen = false;
  $('player-drawer').classList.add('hidden');
  syncCenterOcclusion();
  if (state.screen === 'player' && !state.modalOpen) {
    showOsd();
    setFocus($('btn-p-list') || $('btn-p-play'));
  }
}

function closePlayer(skipPickerRestore) {
  cancelAutoNext();
  closePlayerDrawer();
  if (seekCtrl) seekCtrl.cancel();
  const returnToPicker = !skipPickerRestore && state.playerCtx && state.playerCtx.openedFromPicker && state.epPicker;
  if (player) player.stop();
  clearTimeout(state.osdTimer);
  clearTimeout(state.seekFlashTimer);
  $('player-seek-flash').classList.add('hidden');
  hideMiniSeekOsd();
  setFilm4kFallbackButtonsVisible(false);
  setScreen(state.activeSource ? 'catalog' : 'home');

  if (returnToPicker) {
    state.episodePickerOpen = true;
    $('screen-episodes').classList.remove('hidden');
    renderEpisodePickerView(state.epPicker.lastFocusedEpUrl || '');
    return;
  }
  if (state.lastCatalogFocusedEl && document.body.contains(state.lastCatalogFocusedEl) && state.screen === 'catalog') {
    setFocus(state.lastCatalogFocusedEl);
  } else {
    const first = getActiveFocusables()[0];
    if (first) setFocus(first);
  }
}

// MARK: - Modals, Exit Confirmation & Search (8 Cinemas + Dedicated HH 3D Search + #6CABDD Focus)
function openModal(htmlBuilder, extraBoxClass) {
  state.modalReturnFocusEl = state.focusedEl || null;
  state.modalOpen = true;
  const box = $('modal-box');
  box.className = 'modal-box' + (extraBoxClass ? (' ' + extraBoxClass) : '');
  box.innerHTML = '';
  htmlBuilder(box);
  $('modal-backdrop').classList.remove('hidden');
  const first = box.querySelector('.modal-item.is-selected.focusable') || box.querySelector('.focusable');
  if (first) setFocus(first);
}

function closeModal() {
  state.modalOpen = false;
  state.activationRequired = false;
  $('modal-backdrop').classList.add('hidden');
  const box = $('modal-box');
  box.className = 'modal-box';
  box.innerHTML = '';
  const ret = state.modalReturnFocusEl;
  state.modalReturnFocusEl = null;
  const all = getActiveFocusables();
  if (ret && document.body.contains(ret) && all.indexOf(ret) >= 0) {
    setFocus(ret);
    if (state.screen === 'player' && !state.episodePickerOpen) showOsd();
  } else if (state.screen === 'player' && !state.episodePickerOpen) {
    const playBtn = $('btn-p-play');
    if (playBtn && all.indexOf(playBtn) >= 0) setFocus(playBtn);
    else if (all.length) setFocus(all[0]);
    showOsd();
  } else if (all.length) {
    setFocus(all[0]);
  }
}

function syncPlayerTrackButtons() {
  if (!player) return;
  const subs = player.getSubtitleTracks();
  const hasRealSubs = subs.length > 1;
  const activeSub = subs.find(function (s) { return s.active && (typeof s.index === 'string' || s.index >= 0); });
  const subBtn = $('btn-p-sub');
  if (subBtn) {
    if (activeSub) {
      const shortSub = sanitizeSubtitle(activeSub.label || 'Phụ đề VN').slice(0, 14);
      subBtn.textContent = 'CC ' + shortSub;
    } else {
      subBtn.textContent = 'CC Phụ đề';
    }
    subBtn.classList.toggle('is-active', !!activeSub);
    subBtn.classList.toggle('is-muted', !hasRealSubs);
  }
  const audios = player.getAudioTracks();
  const hasMultiAudio = audios.length > 1;
  const activeAudio = audios.find(function (a) { return a.active; });
  const audioBtn = $('btn-p-audio');
  if (audioBtn) {
    if (hasMultiAudio && activeAudio) {
      const shortAud = sanitizeSubtitle(activeAudio.label || 'Âm thanh').slice(0, 14);
      audioBtn.textContent = '🔊 ' + shortAud;
    } else {
      audioBtn.textContent = '🔊 Âm thanh';
    }
    audioBtn.classList.toggle('is-active', hasMultiAudio);
    audioBtn.classList.toggle('is-muted', !hasMultiAudio);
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

function openPickerModal(title, items, onPick) {
  openModal(function (box) {
    box.innerHTML = '<div class="modal-title"></div><div class="modal-list"></div><div class="dialog-actions"><button class="pill-btn focusable" id="m-close">Đóng</button></div>';
    box.querySelector('.modal-title').textContent = title;
    const list = box.querySelector('.modal-list');
    items.forEach(function (it) {
      const b = document.createElement('button');
      b.className = 'modal-item focusable' + (it.active ? ' is-selected' : '');
      renderRichTitle(b, (it.active ? '✓ ' : '') + sanitizeSubtitle(it.label));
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
  const scopeText = sc === 'all' ? 'cả 8 rạp' : (sc === 'rap1_6' ? 'Rạp 1–6' : cinemaShortLabel(sc));
  $('cat-loading-text').textContent = 'Đang tìm "' + query + '" (' + scopeText + ')...';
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

async function runHh3dSearch(query, siteScope) {
  const seq = ++state.searchSeq;
  const sc = siteScope || 'all';
  $('cat-grid').innerHTML = '';
  $('cat-loading').classList.remove('hidden');
  $('cat-loading-text').textContent = 'Đang tìm Hoạt Hình 3D "' + query + '"...';
  try {
    const localChannels = (state.parsedM3u && state.parsedM3u.channels) || [];
    const res = await searchHh3dMovies(query, sc, localChannels);
    if (seq !== state.searchSeq) return;
    $('cat-loading').classList.add('hidden');
    const meta = { mode: 'hh3d', query: query, scope: sc };
    state.searchState = meta;
    renderCatalogGrid(res.items || [], meta);
    const first = $('cat-grid').querySelector('.movie-card') || $('cat-grid').querySelector('.focusable');
    if (first) setFocus(first);
  } catch (e) {
    if (seq !== state.searchSeq) return;
    $('cat-loading').classList.add('hidden');
    showToast('Không tìm được phim 3D: ' + ((e && e.message) || 'thử lại sau'));
    renderCatalogGrid([], { mode: 'hh3d', query: query, scope: sc });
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
  const isHh3d = !!(src && src.isHh3d);
  const isCinema = !isHh3d && !!(src && (src.isMovie || src.isFilm4k || src.isNguonc));
  const isYt = !!(src && src.isYoutubeSource);
  let selectedScope = (state.searchState && (state.searchState.mode === 'cinema' || state.searchState.mode === 'hh3d') && state.searchState.scope)
    ? state.searchState.scope
    : 'all';
  const prevQuery = (state.searchState && state.searchState.query) || '';

  openModal(function (box) {
    const titleText = isHh3d
      ? 'Tìm Hoạt Hình 3D'
      : isCinema
        ? 'Tìm phim trực tuyến · 8 Rạp Phim'
        : (isYt ? ('Tìm video YouTube · ' + (src.name || 'YouTube')) : ('Tìm kiếm trong ' + ((src && src.name) || 'danh sách')));
    const phText = isHh3d
      ? 'Nhập tên phim hoạt hình 3D (VD: Đấu Phá, Phàm Nhân)...'
      : isCinema
        ? 'Nhập tên phim cần tìm (VD: Avatar, Người Nhện)...'
        : (isYt ? 'Nhập tên video, bài hát karaoke, trận đấu...' : 'Nhập tên kênh hoặc đội bóng...');
    box.innerHTML = '<div class="modal-title"></div><input id="m-search-in" class="modal-input focusable" placeholder=""><div id="m-scope-wrap"></div><div class="dialog-actions"><button id="m-search-go" class="pill-btn ctrl-primary focusable">🔍 Tìm ngay</button><button id="m-close" class="pill-btn focusable">Đóng</button></div>';
    box.querySelector('.modal-title').textContent = titleText;
    const inp = box.querySelector('#m-search-in');
    inp.placeholder = phText;
    if (prevQuery) inp.value = prevQuery;

    if (isHh3d) {
      const wrap = box.querySelector('#m-scope-wrap');
      const row = document.createElement('div');
      row.className = 'search-scope-row';
      const sites = getHh3dSites();
      const scopes = [{ key: 'all', label: 'TẤT CẢ' }].concat(sites.map(function (s) {
        return { key: s.id, label: s.name };
      }));
      if (!scopes.some(function (sc) { return sc.key === selectedScope; })) selectedScope = 'all';
      const chips = [];
      scopes.forEach(function (sc) {
        const b = document.createElement('button');
        b.className = 'scope-chip focusable' + (sc.key === selectedScope ? ' is-selected' : '');
        b.textContent = sc.label;
        b.onclick = function () {
          selectedScope = sc.key;
          chips.forEach(function (pair) { pair.el.classList.toggle('is-selected', pair.key === selectedScope); });
        };
        chips.push({ key: sc.key, el: b });
        row.appendChild(b);
      });
      wrap.appendChild(row);
    } else if (isCinema) {
      const wrap = box.querySelector('#m-scope-wrap');
      const row = document.createElement('div');
      row.className = 'search-scope-row';
      const allowedList = getAuthorizedMovieProviders();
      const allowedProviders = CINEMA_PROVIDERS.filter(function (c) { return allowedList.indexOf(c.key) >= 0; });
      if (!allowedProviders.length) {
        const note = document.createElement('div');
        note.className = 'modal-desc';
        note.textContent = 'Tất cả các Rạp phim hiện đang yêu cầu mã kích hoạt cao hơn.';
        wrap.appendChild(note);
        selectedScope = '';
      } else {
        const allLabel = allowedProviders.length === 8 ? 'Cả 8 rạp' : ('Tất cả (' + allowedProviders.length + ' rạp)');
        const scopes = (allowedProviders.length > 1 ? [{ key: 'all', label: allLabel }] : []).concat(
          allowedProviders.map(function (c) {
            return { key: c.key, label: cinemaShortLabel(c.key) };
          })
        );
        if (!scopes.some(function (sc) { return sc.key === selectedScope; })) {
          selectedScope = scopes[0].key;
        }
        const chips = [];
        scopes.forEach(function (sc) {
          const b = document.createElement('button');
          b.className = 'scope-chip focusable' + (sc.key === selectedScope ? ' is-selected' : '');
          b.textContent = sc.label;
          b.onclick = function () {
            selectedScope = sc.key;
            chips.forEach(function (pair) { pair.el.classList.toggle('is-selected', pair.key === selectedScope); });
          };
          chips.push({ key: sc.key, el: b });
          row.appendChild(b);
        });
        wrap.appendChild(row);
      }
    }

    const doSearch = function () {
      const q = inp.value.trim();
      if (!q) { showToast('Vui lòng nhập từ khóa tìm kiếm.'); return; }
      if (isCinema && !getAuthorizedMovieProviders().length) {
        showToast('Tất cả các Rạp phim hiện đang yêu cầu mã kích hoạt cao hơn.');
        return;
      }
      closeModal();
      if (isHh3d) { runHh3dSearch(q, selectedScope); return; }
      if (isCinema) { runCinemaSearch(q, selectedScope, 1); return; }
      if (isYt) { runYoutubeSearch(q); return; }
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
  }, 'modal-search-box');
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
        const res = await postAccess('activate', code, true, true);
        if (res.ok) {
          closeModal();
          showToast('Kích hoạt thành công!');
          bootstrap(true);
        } else {
          box.querySelector('#m-code-err').textContent = classifyAccessError(res);
        }
      } catch (e) {
        box.querySelector('#m-code-err').textContent = classifyAccessError(e);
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
      bootstrap(true);
    });
    box.querySelector('#m-close').onclick = closeModal;
  });
}

// MARK: - LG webOS Remote & Keyboard Handling (Back=461, Stop=413, Media & Color keys)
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
    if (state.episodePickerOpen) {
      closeEpisodesOverlay(false);
      return;
    }
    if (state.screen === 'player') {
      if (state.drawerOpen) { closePlayerDrawer(); return; }
      if (state.autoNext.active) { cancelAutoNext(); showToast('Đã hủy tự động chuyển tập'); return; }
      if (state.osdVisible) { hideOsd(); return; }
      closePlayer(false);
      return;
    }
    if (state.screen === 'catalog') {
      stopSportsAutoRefresh();
      setScreen('home');
      const first = $('home-grid').querySelector('.focusable');
      if (first) setFocus(first);
      return;
    }
    openExitConfirmModal();
    return;
  }

  // Quick-favorite shortcut on catalog/search cards: Yellow key (405) or F (70)
  if (state.screen === 'catalog' && !state.modalOpen && !state.episodePickerOpen && !isInput && (code === 405 || code === 70)) {
    if (state.focusedEl && state.focusedEl._channelRef) {
      e.preventDefault();
      toggleCardFavorite(state.focusedEl._channelRef, state.focusedEl._favBadge);
      return;
    }
  }

  if (state.screen === 'player' && !state.modalOpen && !state.episodePickerOpen && !state.drawerOpen) {
    const handled = handlePlayerRemoteKey(code, {
      isOsdVisible: function () { return state.osdVisible; },
      isSeekTrackFocused: function () { return state.focusedEl === $('p-seek-track'); },
      togglePlayPause: function () { if (player) player.togglePlayPause(); },
      showOsd: function () { hideMiniSeekOsd(); showOsd(); },
      hideOsd: function () { hideOsd(); },
      refreshOsdTimer: function () { scheduleOsdAutoHide(); },
      focusPlay: function () { setFocus($('btn-p-play')); },
      cancelMiniSeek: function () { if (seekCtrl) seekCtrl.cancel(); },
      closePlayer: function () { closePlayer(false); },
      navigateTrack: function (delta) { navigateTrack(delta, false); },
      openQuality: function () { $('btn-p-quality').click(); },
      openSubtitles: function () { $('btn-p-sub').click(); },
      openAudio: function () { $('btn-p-audio').click(); },
      cycleAspect: function () { $('btn-p-aspect').click(); },
      seekNudge: function (dir, stepSec) { if (seekCtrl) seekCtrl.nudge(dir, stepSec); },
    });
    if (handled) {
      e.preventDefault();
      return;
    }
  }

  if (isInput && (code === 13 || code === 65376)) {
    const go = $('m-search-go') || $('m-act-go');
    if (go) { e.preventDefault(); go.click(); return; }
  }
  if (isInput && (code === 37 || code === 39)) return;

  if (code === 37) { e.preventDefault(); moveSpatialFocus('left'); if (state.screen === 'player' && !state.drawerOpen && !state.episodePickerOpen) showOsd(); }
  else if (code === 38) { e.preventDefault(); moveSpatialFocus('up'); if (state.screen === 'player' && !state.drawerOpen && !state.episodePickerOpen) showOsd(); }
  else if (code === 39) { e.preventDefault(); moveSpatialFocus('right'); if (state.screen === 'player' && !state.drawerOpen && !state.episodePickerOpen) showOsd(); }
  else if (code === 40) { e.preventDefault(); moveSpatialFocus('down'); if (state.screen === 'player' && !state.drawerOpen && !state.episodePickerOpen) showOsd(); }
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
      || el.classList.contains('ep-grid')
      || el.classList.contains('drawer-list')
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
    if (!state.modalOpen && state.episodePickerOpen && !$('screen-episodes').contains(el)) return;
    if (!state.modalOpen && !state.episodePickerOpen && state.drawerOpen && !$('player-drawer').contains(el)) return;
    if (state.screen === 'player' && !state.modalOpen && !state.episodePickerOpen && !state.drawerOpen && !state.osdVisible && $('player-osd').contains(el)) return;
    setFocus(el, true);
  });

  document.addEventListener('mousemove', function () {
    if (!document.body.classList.contains('magic-pointer') && isMagicRemoteVisible()) {
      document.body.classList.add('magic-pointer');
    }
    if (state.screen === 'player' && !state.modalOpen && !state.episodePickerOpen && !state.drawerOpen) {
      // Do not pop full player controls while minimal seek OSD is active!
      if ($('player-mini-seek') && !$('player-mini-seek').classList.contains('hidden')) return;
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
    if (document.hidden) {
      stopSportsAutoRefresh();
    } else {
      if (state.screen === 'catalog' && state.activeSource && state.activeSource.isSports) {
        startSportsAutoRefresh();
      }
      if (state.lastHeartbeatAt > 0 && (Date.now() - state.lastHeartbeatAt) >= 30 * 1000) {
        performHeartbeatCheck();
      }
    }
  });

  player = new WebOSDualPlayer($('video-el'), $('yt-iframe'), {
    buffering: function (b) {
      $('player-buffering').classList.toggle('hidden', !b);
      syncCenterOcclusion();
    },
    statusText: function (txt) {
      if (txt && $('player-status-text')) $('player-status-text').textContent = txt;
    },
    error: function (msg) {
      $('player-error-text').textContent = msg || '';
      $('player-error').classList.toggle('hidden', !msg);
      if (msg && state.playerCtx) {
        const ch = state.playerCtx.channel;
        const showRap16 = isFilm4kRelated(ch, player.currentRawUrl, player.currentStreamUrl)
          || !!(ch && (ch.isHh3d || ch.isNguonc))
          || isHh3dWatchUrl(player.currentRawUrl)
          || isNguoncWatchUrl(player.currentRawUrl);
        if (showRap16) setFilm4kFallbackButtonsVisible(true);
      }
      syncCenterOcclusion();
      if (msg) setFocus($('btn-player-retry'));
    },
    film4kDegraded: function () {
      setFilm4kFallbackButtonsVisible(true);
    },
    engine: function (eng) {
      $('p-engine-badge').textContent = eng === 'youtube' ? 'YouTube' : eng === 'dash' ? 'DASH' : eng === 'embed3d' ? '3D Embed' : eng === 'native' ? 'LG Native' : 'HLS';
      updateSeekableUi();
    },
    qualityLabel: function (lbl) {
      $('btn-p-quality').textContent = lbl || 'Auto';
    },
    tracksChanged: function () {
      syncPlayerTrackButtons();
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
    progressSaved: function (prog) {
      const ctx = state.playerCtx;
      if (!ctx || !ctx.seriesKey || !ctx.episodes || !ctx.episodes[ctx.epIdx]) return;
      const ep = ctx.episodes[ctx.epIdx];
      saveSeriesResume(ctx.seriesKey, {
        epId: ep.id,
        epName: ep.name,
        epUrl: ep.url,
        server: ep.server || '',
        pos: prog.pos || 0,
        dur: prog.dur || 0,
      });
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
      const nextTarget = resolveAutoNextTarget();
      if (nextTarget) {
        startAutoNextCountdown(nextTarget);
      }
    },
  });

  seekCtrl = createSeekController({
    isSeekable: isSeekableContext,
    getProgress: function () { return player ? player.getCurrentProgress() : { pos: 0, dur: 0 }; },
    allowRelativeWithoutDuration: function () { return !!(player && (player.engine === 'youtube' || player.engine === 'embed3d')); },
    onPreview: showMiniSeekOsd,
    onCommit: function (targetSec, appliedDelta) {
      if (player) player.seekTo(targetSec, appliedDelta);
    },
    onHide: hideMiniSeekOsd,
  });

  $('btn-home-refresh').onclick = function () { bootstrap(true); };
  $('btn-home-settings').onclick = openSettingsModal;
  $('btn-cat-home').onclick = function () { stopSportsAutoRefresh(); setScreen('home'); const f = $('home-grid').querySelector('.focusable'); if (f) setFocus(f); };
  $('btn-cat-sports-refresh').onclick = function () { refreshSportsCatalog(false); };
  $('btn-cat-search').onclick = openSearchModal;
  $('btn-cat-refresh').onclick = function () { if (state.activeSource) openCatalog(state.activeSource, true); };

  $('btn-ep-back').onclick = function () { closeEpisodesOverlay(false); };
  $('btn-drawer-close').onclick = closePlayerDrawer;
  $('drawer-scrim').onclick = closePlayerDrawer;
  $('btn-autonext-now').onclick = function () { executeAutoNextTarget(state.autoNext.target); };
  $('btn-autonext-cancel').onclick = function () { cancelAutoNext(); showToast('Đã hủy tự động chuyển tập'); showOsd(); setFocus($('btn-p-play')); };
  $('btn-p-rap16').onclick = switchFilm4kToRap16;
  $('btn-player-err-rap16').onclick = switchFilm4kToRap16;

  $('btn-p-back').onclick = function () { closePlayer(false); };
  $('btn-player-err-back').onclick = function () { closePlayer(false); };
  $('btn-player-retry').onclick = function () {
    const ctx = state.playerCtx;
    if (ctx) startPlayback(ctx.channel, ctx.episodes, ctx.epIdx, null, { episodeModel: ctx.episodeModel, activeServerKey: ctx.activeServerKey, seriesKey: ctx.seriesKey, openedFromPicker: ctx.openedFromPicker, bypassCache: true });
  };
  $('btn-player-switch-eng').onclick = function () {
    const ctx = state.playerCtx;
    if (ctx) startPlayback(ctx.channel, ctx.episodes, ctx.epIdx, player.engine === 'native' ? 'hls' : 'native', { episodeModel: ctx.episodeModel, activeServerKey: ctx.activeServerKey, seriesKey: ctx.seriesKey, openedFromPicker: ctx.openedFromPicker });
  };
  const toggleOsdOnTap = function () {
    if (state.screen !== 'player' || state.modalOpen || state.drawerOpen || state.episodePickerOpen) return;
    if (state.osdVisible) hideOsd();
    else { hideMiniSeekOsd(); showOsd(); setFocus($('btn-p-play')); }
  };
  $('video-el').onclick = toggleOsdOnTap;
  $('player-tap-layer').onclick = toggleOsdOnTap;
  $('p-seek-track').onclick = function (ev) {
    if (!isSeekableContext() || !state.lastDuration || state.lastDuration <= 0 || !player) return;
    const rect = $('p-seek-track').getBoundingClientRect();
    if (!rect || rect.width <= 0) return;
    const ratio = Math.max(0, Math.min(1, (ev.clientX - rect.left) / rect.width));
    player.seekTo(ratio * state.lastDuration);
    showOsd();
  };
  $('btn-p-play').onclick = function () { player.togglePlayPause(); showOsd(); };
  $('btn-p-rw').onclick = function () { if (!isSeekableContext() || !seekCtrl) return; seekCtrl.nudge(-1, SEEK_QUICK_STEP_SEC); showOsd(); };
  $('btn-p-ff').onclick = function () { if (!isSeekableContext() || !seekCtrl) return; seekCtrl.nudge(1, SEEK_QUICK_STEP_SEC); showOsd(); };
  $('btn-p-prev').onclick = function () { navigateTrack(-1, false); };
  $('btn-p-next').onclick = function () { navigateTrack(1, false); };
  $('btn-p-fav').onclick = function () {
    if (!state.playerCtx) return;
    const on = toggleFavorite(state.playerCtx.channel, state.activeSource || '');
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
    if (!tracks.length) { showToast('Video chỉ có 1 luồng âm thanh mặc định.'); showOsd(); return; }
    if (tracks.length === 1) { showToast('Luồng phát chỉ có 1 kênh âm thanh: ' + tracks[0].label); showOsd(); return; }
    openPickerModal('Chọn nguồn âm thanh', tracks, function (t) {
      player.selectAudioTrack(t.index);
      syncPlayerTrackButtons();
      showToast('Âm thanh: ' + t.label);
    });
  };
  $('btn-p-sub').onclick = function () {
    const tracks = player.getSubtitleTracks();
    if (tracks.length <= 1) { showToast('Phim / kênh này không có phụ đề rời.'); showOsd(); return; }
    openPickerModal('Chọn phụ đề', tracks, function (t) {
      player.selectSubtitleTrack(t.index, t);
      syncPlayerTrackButtons();
      showToast('Phụ đề: ' + t.label);
    });
  };
  $('btn-p-quality').onclick = function () {
    const lvls = player.getQualityLevels();
    openPickerModal('Chọn độ phân giải / máy chủ', lvls, function (l) {
      player.selectQualityLevel(l.index);
      $('btn-p-quality').textContent = player.getActiveQualityShortLabel();
      $('btn-p-quality').classList.toggle('is-active', l.index !== -1 && l.index !== 'auto');
      showToast('Chất lượng: ' + sanitizeSubtitle(l.label));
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
      startPlayback(ctx.channel, ctx.episodes, ctx.epIdx, null, { episodeModel: ctx.episodeModel, activeServerKey: ctx.activeServerKey, seriesKey: ctx.seriesKey, openedFromPicker: ctx.openedFromPicker, bypassCache: true });
    }
  };
  $('btn-p-list').onclick = openPlayerDrawer;

  await initWebOsDeviceInfo();
  bootstrap(false);
}

window.addEventListener('DOMContentLoaded', initApp);
