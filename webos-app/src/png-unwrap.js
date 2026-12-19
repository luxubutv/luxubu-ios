// Pure JS port of LuXuBu TV PngUnwrapper (Android BackendFailover.unwrapPngMedia / Windows PngUnwrapper.cs).
// Strips disguised PNG headers (67-byte 1x1 PNG stubs), APNG `raWa` chunks (unbounded size),
// and clamps trailing 16-byte CRC+IEND trailers on mid-segment HTTP Range responses.

const PNG_SIG = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a];
const PNG_IEND_BYTES = [0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4e, 0x44, 0xae, 0x42, 0x60, 0x82];
const CONTENT_RANGE_RE = /^bytes\s+(\d+)-(\d+)\/(\d+)$/i;

export function isApngUrl(url) {
  const s = String(url || '').toLowerCase();
  return s.indexOf('/apng/') >= 0 || /\.apng(?:$|\?|#)/i.test(s);
}

function isFmp4BoxHeader(buf, pos, len) {
  if (pos + 8 > len) return false;
  const boxSize = ((buf[pos] * 16777216) + ((buf[pos + 1] << 16) | (buf[pos + 2] << 8) | buf[pos + 3]));
  if (boxSize < 8 || boxSize > 64 * 1024 * 1024) return false;
  const tag = String.fromCharCode(buf[pos + 4], buf[pos + 5], buf[pos + 6], buf[pos + 7]);
  return tag === 'ftyp' || tag === 'styp' || tag === 'moof' || tag === 'moov' || tag === 'sidx' || tag === 'mdat' || tag === 'free' || tag === 'emsg';
}

function hasTrailingPngIend(buf, len) {
  if (len < 16) return false;
  const start = len - 12;
  for (let i = 0; i < 12; i++) {
    if (buf[start + i] !== PNG_IEND_BYTES[i]) return false;
  }
  return true;
}

// Walks PNG chunks from byte 8.
// Returns:
//  - { kind: 'rawa', dataStart, chunkLen } for Film4k APNG custom `raWa` chunk (NO 131072B limit!)
//  - { kind: 'iend', end } when standard PNG IEND is found
//  - { kind: 'none' } otherwise
function scanPngChunks(buf, len) {
  let pos = 8;
  while (pos + 8 <= len) {
    const chunkLen = ((buf[pos] << 24) | (buf[pos + 1] << 16) | (buf[pos + 2] << 8) | buf[pos + 3]) >>> 0;
    for (let i = 4; i < 8; i++) {
      const c = buf[pos + i];
      if (!((c >= 65 && c <= 90) || (c >= 97 && c <= 122))) return { kind: 'none' };
    }
    // Film4k APNG `raWa` chunk carries raw fMP4/TS media payload directly inside PNG,
    // followed by a 16-byte CRC (4B) + IEND (12B) trailer.
    if (buf[pos + 4] === 0x72 && buf[pos + 5] === 0x61 && buf[pos + 6] === 0x57 && buf[pos + 7] === 0x61) {
      return { kind: 'rawa', dataStart: pos + 8, chunkLen: chunkLen };
    }
    if (chunkLen > 131072) return { kind: 'none' };
    const next = pos + 12 + chunkLen;
    if (next > len) return { kind: 'none' };
    const isIend = buf[pos + 4] === 0x49 && buf[pos + 5] === 0x45 && buf[pos + 6] === 0x4e && buf[pos + 7] === 0x44;
    pos = next;
    if (isIend) return { kind: 'iend', end: pos };
  }
  return { kind: 'none' };
}

function matchesMediaStart(buf, pos, len) {
  const b0 = buf[pos];
  if (b0 === 0x47) {
    if (pos + 188 < len) return buf[pos + 188] === 0x47;
    return (len - pos) >= 188;
  }
  if (isFmp4BoxHeader(buf, pos, len)) return true;
  if (b0 === 0x1a && pos + 3 < len && buf[pos + 1] === 0x45 && buf[pos + 2] === 0xdf && buf[pos + 3] === 0xa3) return true;
  if (b0 === 0x49 && pos + 9 < len && buf[pos + 1] === 0x44 && buf[pos + 2] === 0x33) return true;
  if (b0 === 0xff && pos + 6 < len && (buf[pos + 1] & 0xf6) === 0xf0) {
    const frameLen = ((buf[pos + 3] & 0x03) << 11) | (buf[pos + 4] << 3) | ((buf[pos + 5] & 0xe0) >> 5);
    if (frameLen >= 7 && pos + frameLen + 1 < len) {
      return buf[pos + frameLen] === 0xff && (buf[pos + frameLen + 1] & 0xf6) === 0xf0;
    }
    return frameLen >= 7 && pos + frameLen <= len;
  }
  if (b0 === 0x23 && pos + 6 < len && buf[pos + 1] === 0x45 && buf[pos + 2] === 0x58 && buf[pos + 3] === 0x54 && buf[pos + 4] === 0x4d && buf[pos + 5] === 0x33 && buf[pos + 6] === 0x55) return true;
  if (b0 === 0x57 && pos + 5 < len && buf[pos + 1] === 0x45 && buf[pos + 2] === 0x42 && buf[pos + 3] === 0x56 && buf[pos + 4] === 0x54 && buf[pos + 5] === 0x54) return true;
  return false;
}

function matchesStrongMediaSync(buf, pos, len) {
  if (buf[pos] === 0x47) {
    if (pos + 376 < len) return buf[pos + 188] === 0x47 && buf[pos + 376] === 0x47;
    if (pos + 188 < len) return buf[pos + 188] === 0x47;
    return (len - pos) === 188;
  }
  return isFmp4BoxHeader(buf, pos, len);
}

function findMediaPayloadOffset(buf, offset, len) {
  if (offset < 0 || offset >= len) return -1;
  let pos = offset;
  while (pos < len) {
    const b = buf[pos];
    if (b === 0xff) {
      if (pos + 1 < len && (buf[pos + 1] & 0xf6) === 0xf0) break;
      pos++;
      continue;
    }
    if (b === 0x00) {
      if (isFmp4BoxHeader(buf, pos, len)) break;
      pos++;
      continue;
    }
    break;
  }
  if (pos < len && matchesMediaStart(buf, pos, len)) return pos;
  const limit = Math.min(len, offset + 512);
  for (let i = offset; i < limit; i++) {
    if (matchesStrongMediaSync(buf, i, len)) return i;
  }
  return -1;
}

export function clampApngMidRange(arrayBuffer, opts) {
  if (!arrayBuffer || arrayBuffer.byteLength <= 0) {
    return { buffer: arrayBuffer, unwrapped: false, emptyStub: false, rangeClamped: false };
  }
  opts = opts || {};
  const buf = new Uint8Array(arrayBuffer);
  const len = buf.length;
  const apngHint = !!(opts.isApng || isApngUrl(opts.url));
  const trailingIend = hasTrailingPngIend(buf, len);
  const crMatch = opts.contentRange ? CONTENT_RANGE_RE.exec(String(opts.contentRange).trim()) : null;

  if (crMatch) {
    const rangeStart = Number(crMatch[1]);
    const rangeEnd = Number(crMatch[2]);
    const totalSize = Number(crMatch[3]);
    if (rangeStart > 0 && totalSize > 16 && (apngHint || trailingIend)) {
      const mediaEndExclusive = totalSize - 16;
      if (rangeStart >= mediaEndExclusive) {
        return { buffer: new ArrayBuffer(0), unwrapped: true, emptyStub: false, rangeClamped: true };
      }
      if (rangeEnd + 1 > mediaEndExclusive) {
        const keep = Math.max(0, Math.min(len, mediaEndExclusive - rangeStart));
        return { buffer: arrayBuffer.slice(0, keep), unwrapped: true, emptyStub: false, rangeClamped: true };
      }
    }
  }

  if (trailingIend && (apngHint || opts.isMidRange) && len >= 16) {
    return { buffer: arrayBuffer.slice(0, len - 16), unwrapped: true, emptyStub: false, rangeClamped: true };
  }

  return { buffer: arrayBuffer, unwrapped: false, emptyStub: false, rangeClamped: false };
}

export function unwrapPngArrayBuffer(arrayBuffer, opts) {
  if (!arrayBuffer || arrayBuffer.byteLength < 8) {
    return { buffer: arrayBuffer, unwrapped: false, emptyStub: false };
  }
  const buf = new Uint8Array(arrayBuffer);
  let hasPngSig = true;
  for (let i = 0; i < 8; i++) {
    if (buf[i] !== PNG_SIG[i]) {
      hasPngSig = false;
      break;
    }
  }
  if (!hasPngSig) {
    if (opts && (opts.isApng || opts.isMidRange || opts.contentRange || isApngUrl(opts.url))) {
      return clampApngMidRange(arrayBuffer, opts);
    }
    return { buffer: arrayBuffer, unwrapped: false, emptyStub: false };
  }

  const scan = scanPngChunks(buf, buf.length);
  if (scan.kind === 'rawa') {
    if (scan.chunkLen <= 0 || scan.dataStart >= buf.length) {
      return { buffer: new ArrayBuffer(0), unwrapped: true, emptyStub: true, isRaWa: true };
    }
    const endPos = Math.min(buf.length, scan.dataStart + scan.chunkLen);
    return {
      buffer: arrayBuffer.slice(scan.dataStart, endPos),
      unwrapped: true,
      emptyStub: false,
      isRaWa: true,
    };
  }
  if (scan.kind !== 'iend') {
    return { buffer: arrayBuffer, unwrapped: false, emptyStub: false };
  }
  const iendEnd = scan.end;
  if (iendEnd < buf.length) {
    const mediaOffset = findMediaPayloadOffset(buf, iendEnd, buf.length);
    if (mediaOffset > 0) {
      return { buffer: arrayBuffer.slice(mediaOffset), unwrapped: true, emptyStub: false };
    }
    return { buffer: arrayBuffer, unwrapped: false, emptyStub: false };
  }
  if (buf.length === iendEnd && buf.length <= 256) {
    return { buffer: new ArrayBuffer(0), unwrapped: true, emptyStub: true };
  }
  return { buffer: arrayBuffer, unwrapped: false, emptyStub: false };
}
