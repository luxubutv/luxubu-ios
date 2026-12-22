// Crisp Square QR Code Generator & Aspect-Safe INFO Card Helper for Samsung Tizen (v1.0.8 — Task 7).
// Eliminates Chromium 56 flexbox aspect-ratio stretching on square QR PNGs and generates crisp local SVG QR codes
// with ECC level M, >=4 module white quiet zone, integer module coordinates, and crispEdges / pixelated rendering.

import qrcode from '../../src/vendor/qrcode.mjs';
import { normalizeAsciiLower } from './episode-model.js';

export const QR_QUIET_ZONE_MODULES = 4;
export const QR_DEFAULT_ECC = 'M';

export function generateQrMatrix(text, eccLevel) {
  const payload = String(text || '').trim();
  if (!payload) return null;
  const ecc = (eccLevel === 'L' || eccLevel === 'M' || eccLevel === 'Q' || eccLevel === 'H') ? eccLevel : QR_DEFAULT_ECC;
  const qr = qrcode(0, ecc);
  qr.addData(payload, 'Byte');
  qr.make();
  const count = qr.getModuleCount();
  const modules = new Array(count);
  for (let r = 0; r < count; r++) {
    const row = new Array(count);
    for (let c = 0; c < count; c++) {
      row[c] = !!qr.isDark(r, c);
    }
    modules[r] = row;
  }
  return {
    size: count,
    quietZone: QR_QUIET_ZONE_MODULES,
    totalModules: count + QR_QUIET_ZONE_MODULES * 2,
    ecc: ecc,
    modules: modules,
  };
}

// Generate an integer-scaled, 1:1 square crisp SVG QR code string (zero blur, zero CSS stretch, TV-distance scannable)
export function buildQrSvgString(text, opts) {
  opts = opts || {};
  const mat = generateQrMatrix(text, opts.ecc || QR_DEFAULT_ECC);
  if (!mat) return '';
  const targetPx = Math.max(120, Math.floor(Number(opts.sizePx) || 200));
  const quiet = Math.max(QR_QUIET_ZONE_MODULES, Math.floor(Number(opts.quietZone) || QR_QUIET_ZONE_MODULES));
  const totalMods = mat.size + quiet * 2;
  // Integer module pixel scale guarantees sharp grid edges without subpixel anti-aliasing distortion
  const modPx = Math.max(2, Math.floor(targetPx / totalMods));
  const sidePx = totalMods * modPx;

  const rects = [];
  for (let r = 0; r < mat.size; r++) {
    const row = mat.modules[r];
    let c = 0;
    while (c < mat.size) {
      if (!row[c]) { c++; continue; }
      const runStart = c;
      while (c < mat.size && row[c]) c++;
      const x = (runStart + quiet) * modPx;
      const y = (r + quiet) * modPx;
      const w = (c - runStart) * modPx;
      rects.push('<rect x="' + x + '" y="' + y + '" width="' + w + '" height="' + modPx + '"/>');
    }
  }

  return '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ' + sidePx + ' ' + sidePx
    + '" width="' + sidePx + '" height="' + sidePx
    + '" shape-rendering="crispEdges" role="img" aria-label="QR Code">'
    + '<rect width="' + sidePx + '" height="' + sidePx + '" fill="#ffffff"/>'
    + '<g fill="#000000">' + rects.join('') + '</g>'
    + '</svg>';
}

// Classify image aspect ratio and compute exact integer fit dimensions (prevents Chromium 56 flex stretching!)
export function computeAspectFitBox(naturalWidth, naturalHeight, boxWidth, boxHeight) {
  const nw = Number(naturalWidth) || 0;
  const nh = Number(naturalHeight) || 0;
  const bw = Math.max(1, Math.floor(Number(boxWidth) || 400));
  const bh = Math.max(1, Math.floor(Number(boxHeight) || 224));
  if (nw <= 0 || nh <= 0) {
    const side = Math.min(bw, bh);
    return { kind: 'square', width: side, height: side, ratio: 1 };
  }
  const ratio = nw / nh;
  const kind = (ratio >= 0.85 && ratio <= 1.15) ? 'square' : (ratio > 1.15 ? 'wide' : 'tall');
  if (kind === 'square') {
    const side = Math.min(bw, bh);
    return { kind: 'square', width: side, height: side, ratio: ratio };
  }
  const scale = Math.min(bw / nw, bh / nh);
  return {
    kind: kind,
    width: Math.max(1, Math.floor(nw * scale)),
    height: Math.max(1, Math.floor(nh * scale)),
    ratio: ratio,
  };
}

// Derive consistent metadata + fallback QR URL for standard INFO cards
export function getInfoCardPresentation(ch) {
  const name = String((ch && ch.name) || 'Thông tin').trim();
  const id = String((ch && ch.id) || '').toLowerCase();
  const ascii = normalizeAsciiLower(name);

  if (ch && ch.qrUrl) {
    return {
      qrUrl: String(ch.qrUrl),
      title: String(ch.infoTitle || name).toUpperCase(),
      subtitle: String(ch.infoSubtitle || ''),
      hint: String(ch.infoHint || 'Quét mã bằng điện thoại'),
    };
  }
  if (id.indexOf('telegram') >= 0 || ascii.indexOf('telegram') >= 0) {
    const handleM = /@([a-z0-9_]{3,})/i.exec(name);
    const handle = handleM ? handleM[1] : 'chiaseungdung';
    return {
      qrUrl: 'https://t.me/' + handle,
      title: 'TELEGRAM',
      subtitle: '@' + handle,
      hint: 'Quét mã để kết nối',
    };
  }
  if (ascii.indexOf('tai app') >= 0 || ascii.indexOf('moi nhat') >= 0) {
    return {
      qrUrl: 'https://tvluxubu.pages.dev/',
      title: 'TẢI APP MỚI NHẤT',
      subtitle: 'tvluxubu.pages.dev',
      hint: 'Quét mã bằng điện thoại',
    };
  }
  return {
    qrUrl: 'https://tvluxubu.pages.dev/',
    title: name.toUpperCase(),
    subtitle: 'LuXuBu TV',
    hint: 'Quét mã bằng điện thoại',
  };
}
