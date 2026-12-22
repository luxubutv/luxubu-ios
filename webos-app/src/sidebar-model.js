// Single Shared Left Sidebar Builder for Samsung Tizen (v1.0.8 — Task 2).
// Enforces consistent top-to-bottom order across ALL cinemas (1-8 + HH 3D), Highlights, Karaoke, AI Movies, TV & Sports:
//   1. 🔍 TÌM KIẾM
//   2. ℹ INFO
//   3. ★ YÊU THÍCH
//   4. 🕘 ĐÃ XEM
//   5. Regular category / channel lists
// Pure module — zero DOM dependencies, Chrome 56 safe, directly unit-testable.

import { normalizeAsciiLower } from './episode-model.js';

export const SIDEBAR_ITEM_SEARCH = '🔍 TÌM KIẾM';
export const SIDEBAR_ITEM_INFO = 'ℹ INFO';
export const SIDEBAR_ITEM_FAVORITES = '★ YÊU THÍCH';
export const SIDEBAR_ITEM_HISTORY = '🕘 ĐÃ XEM';

export const STANDARD_TOP_ITEMS = [
  SIDEBAR_ITEM_SEARCH,
  SIDEBAR_ITEM_INFO,
  SIDEBAR_ITEM_FAVORITES,
  SIDEBAR_ITEM_HISTORY,
];

export function isSidebarSearchGroup(groupName) {
  const g = String(groupName || '').trim();
  if (!g) return false;
  if (g === SIDEBAR_ITEM_SEARCH) return true;
  const ascii = normalizeAsciiLower(g);
  return ascii.indexOf('tim kiem') >= 0
    || ascii.indexOf('tim phim') >= 0
    || ascii.indexOf('tim video') >= 0;
}

export function isSidebarInfoGroup(groupName) {
  const g = String(groupName || '').trim();
  if (!g) return false;
  if (g === SIDEBAR_ITEM_INFO) return true;
  const ascii = normalizeAsciiLower(g);
  return ascii === 'info' || ascii.indexOf('luxubu tv') >= 0;
}

export function isSidebarFavoritesGroup(groupName) {
  const g = String(groupName || '').trim();
  if (!g) return false;
  if (g === SIDEBAR_ITEM_FAVORITES) return true;
  const ascii = normalizeAsciiLower(g);
  return ascii === 'yeu thich' || ascii === 'phim yeu thich' || ascii === 'kenh yeu thich';
}

export function isSidebarHistoryGroup(groupName) {
  const g = String(groupName || '').trim();
  if (!g) return false;
  if (g === SIDEBAR_ITEM_HISTORY) return true;
  const ascii = normalizeAsciiLower(g);
  return ascii === 'da xem' || ascii === 'phim da xem' || ascii === 'kenh da xem' || ascii === 'lich su xem';
}

export function isSidebarSystemGroup(groupName) {
  return isSidebarSearchGroup(groupName)
    || isSidebarInfoGroup(groupName)
    || isSidebarFavoritesGroup(groupName)
    || isSidebarHistoryGroup(groupName);
}

// Build standardized left sidebar groups for ANY source (Cinema 1-8, HH 3D, Highlight, Karaoke, PHIM AI, TV, Sports)
export function buildStandardSidebarGroups(source, parsed) {
  const rawGroups = (parsed && Array.isArray(parsed.groups)) ? parsed.groups : [];
  const contentGroups = [];
  const seen = {};

  for (let i = 0; i < rawGroups.length; i++) {
    const g = String(rawGroups[i] || '').trim();
    if (!g) continue;
    if (isSidebarSystemGroup(g)) continue;
    const key = normalizeAsciiLower(g);
    if (seen[key]) continue;
    seen[key] = true;
    contentGroups.push(g);
  }

  return STANDARD_TOP_ITEMS.concat(contentGroups);
}

// Default focus on entry = first regular content group (preserving 1.0.7 UX), falling back to INFO if empty
export function pickInitialActiveGroup(groups) {
  if (!Array.isArray(groups) || !groups.length) return '';
  for (let i = 0; i < groups.length; i++) {
    if (!isSidebarSystemGroup(groups[i])) return groups[i];
  }
  return groups.indexOf(SIDEBAR_ITEM_INFO) >= 0 ? SIDEBAR_ITEM_INFO : groups[0];
}

// Resolve INFO cards for the standardized `ℹ INFO` sidebar tab:
// Prefers real `🌈 LUXUBU TV` / `isInfoCard` items from the loaded M3U playlist;
// synthesizes clean local-QR-backed cards if a source playlist omits them.
export function resolveInfoCards(parsed, activeHost) {
  const host = String(activeHost || 'luxubu-free-test.tvluxubu.workers.dev');
  const found = [];
  const seen = {};
  const channels = (parsed && Array.isArray(parsed.channels)) ? parsed.channels : [];
  for (let i = 0; i < channels.length; i++) {
    const ch = channels[i];
    if (!ch) continue;
    if (ch.isInfoCard || isSidebarInfoGroup(ch.group)) {
      const k = String(ch.name || '') + '|' + String(ch.logo || '');
      if (seen[k]) continue;
      seen[k] = true;
      found.push(Object.assign({}, ch, { isInfoCard: true }));
    }
  }
  if (found.length > 0) return found;

  return [
    {
      id: 'info-telegram-default',
      name: 'Telegram @chiaseungdung',
      logo: 'https://' + host + '/info/card.png?kind=telegram',
      url: 'https://' + host + '/info/logo.jpg',
      group: SIDEBAR_ITEM_INFO,
      isInfoCard: true,
      qrUrl: 'https://t.me/chiaseungdung',
      infoTitle: 'TELEGRAM',
      infoSubtitle: '@chiaseungdung',
      infoHint: 'Quét mã để kết nối',
    },
    {
      id: 'info-download-default',
      name: 'TẢI APP MỚI NHẤT',
      logo: '',
      url: 'https://' + host + '/info/logo.jpg',
      group: SIDEBAR_ITEM_INFO,
      isInfoCard: true,
      qrUrl: 'https://tvluxubu.pages.dev/',
      infoTitle: 'TẢI APP MỚI NHẤT',
      infoSubtitle: 'tvluxubu.pages.dev',
      infoHint: 'Quét mã bằng điện thoại',
    },
  ];
}
