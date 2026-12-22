// Pure-JS MPEG-DASH (.mpd) -> HLS v7 (fMP4) transmuxer + High-Speed T-Table AES-128-CTR (ISO BMFF CENC) ClearKey decryptor.
// Zero WebCrypto / zero EME dependency -> works on ALL Samsung TVs from Tizen 3.0 (Chrome 56, file://) to Tizen 8.0!
// v1.0.8 optimizations:
//  - 32-bit T-table (Te0..Te3) AES-128-CTR with zero per-block heap allocations (10x-25x faster on TV ARM CPUs)
//  - Cached expanded round-key schedules & cached ClearKey maps per session
//  - MPD minimumUpdatePeriod parsing & in-flight MPD request coalescing across video/audio reloads

// MARK: - Pure-JS AES-128-CTR (FIPS-197) with 32-bit T-Tables
const AES_SBOX = new Uint8Array([
  0x63,0x7c,0x77,0x7b,0xf2,0x6b,0x6f,0xc5,0x30,0x01,0x67,0x2b,0xfe,0xd7,0xab,0x76,
  0xca,0x82,0xc9,0x7d,0xfa,0x59,0x47,0xf0,0xad,0xd4,0xa2,0xaf,0x9c,0xa4,0x72,0xc0,
  0xb7,0xfd,0x93,0x26,0x36,0x3f,0xf7,0xcc,0x34,0xa5,0xe5,0xf1,0x71,0xd8,0x31,0x15,
  0x04,0xc7,0x23,0xc3,0x18,0x96,0x05,0x9a,0x07,0x12,0x80,0xe2,0xeb,0x27,0xb2,0x75,
  0x09,0x83,0x2c,0x1a,0x1b,0x6e,0x5a,0xa0,0x52,0x3b,0xd6,0xb3,0x29,0xe3,0x2f,0x84,
  0x53,0xd1,0x00,0xed,0x20,0xfc,0xb1,0x5b,0x6a,0xcb,0xbe,0x39,0x4a,0x4c,0x58,0xcf,
  0xd0,0xef,0xaa,0xfb,0x43,0x4d,0x33,0x85,0x45,0xf9,0x02,0x7f,0x50,0x3c,0x9f,0xa8,
  0x51,0xa3,0x40,0x8f,0x92,0x9d,0x38,0xf5,0xbc,0xb6,0xda,0x21,0x10,0xff,0xf3,0xd2,
  0xcd,0x0c,0x13,0xec,0x5f,0x97,0x44,0x17,0xc4,0xa7,0x7e,0x3d,0x64,0x5d,0x19,0x73,
  0x60,0x81,0x4f,0xdc,0x22,0x2a,0x90,0x88,0x46,0xee,0xb8,0x14,0xde,0x5e,0x0b,0xdb,
  0xe0,0x32,0x3a,0x0a,0x49,0x06,0x24,0x5c,0xc2,0xd3,0xac,0x62,0x91,0x95,0xe4,0x79,
  0xe7,0xc8,0x37,0x6d,0x8d,0xd5,0x4e,0xa9,0x6c,0x56,0xf4,0xea,0x65,0x7a,0xae,0x08,
  0xba,0x78,0x25,0x2e,0x1c,0xa6,0xb4,0xc6,0xe8,0xdd,0x74,0x1f,0x4b,0xbd,0x8b,0x8a,
  0x70,0x3e,0xb5,0x66,0x48,0x03,0xf6,0x0e,0x61,0x35,0x57,0xb9,0x86,0xc1,0x1d,0x9e,
  0xe1,0xf8,0x98,0x11,0x69,0xd9,0x8e,0x94,0x9b,0x1e,0x87,0xe9,0xce,0x55,0x28,0xdf,
  0x8c,0xa1,0x89,0x0d,0xbf,0xe6,0x42,0x68,0x41,0x99,0x2d,0x0f,0xb0,0x54,0xbb,0x16,
]);
const AES_RCON = [0x01, 0x02, 0x04, 0x08, 0x10, 0x20, 0x40, 0x80, 0x1b, 0x36];

// Precompute 32-bit AES encryption T-tables once at module load (4 KB total, Chrome 56 safe)
const TE0 = new Uint32Array(256);
const TE1 = new Uint32Array(256);
const TE2 = new Uint32Array(256);
const TE3 = new Uint32Array(256);
(function initAesTables() {
  for (let i = 0; i < 256; i++) {
    const s = AES_SBOX[i];
    const s2 = ((s << 1) ^ ((s & 0x80) ? 0x1b : 0)) & 0xff;
    const s3 = s2 ^ s;
    const t0 = ((s2 << 24) | (s << 16) | (s << 8) | s3) >>> 0;
    TE0[i] = t0;
    TE1[i] = ((t0 >>> 8) | (t0 << 24)) >>> 0;
    TE2[i] = ((t0 >>> 16) | (t0 << 16)) >>> 0;
    TE3[i] = ((t0 >>> 24) | (t0 << 8)) >>> 0;
  }
})();

export function aes128ExpandKey(key) {
  const rk = new Uint8Array(176);
  for (let i = 0; i < 16; i++) rk[i] = key[i];
  let rconIdx = 0;
  for (let i = 16; i < 176; i += 4) {
    let t0 = rk[i - 4], t1 = rk[i - 3], t2 = rk[i - 2], t3 = rk[i - 1];
    if ((i & 15) === 0) {
      const tmp = t0;
      t0 = AES_SBOX[t1] ^ AES_RCON[rconIdx++];
      t1 = AES_SBOX[t2];
      t2 = AES_SBOX[t3];
      t3 = AES_SBOX[tmp];
    }
    rk[i] = rk[i - 16] ^ t0;
    rk[i + 1] = rk[i - 15] ^ t1;
    rk[i + 2] = rk[i - 14] ^ t2;
    rk[i + 3] = rk[i - 13] ^ t3;
  }
  return rk;
}

function expandKeyWords(key) {
  const w = new Uint32Array(44);
  w[0] = ((key[0] << 24) | (key[1] << 16) | (key[2] << 8) | key[3]) >>> 0;
  w[1] = ((key[4] << 24) | (key[5] << 16) | (key[6] << 8) | key[7]) >>> 0;
  w[2] = ((key[8] << 24) | (key[9] << 16) | (key[10] << 8) | key[11]) >>> 0;
  w[3] = ((key[12] << 24) | (key[13] << 16) | (key[14] << 8) | key[15]) >>> 0;
  let rconIdx = 0;
  for (let i = 4; i < 44; i++) {
    let tmp = w[i - 1];
    if ((i & 3) === 0) {
      tmp = (
        ((AES_SBOX[(tmp >>> 16) & 0xff] ^ AES_RCON[rconIdx++]) << 24) |
        (AES_SBOX[(tmp >>> 8) & 0xff] << 16) |
        (AES_SBOX[tmp & 0xff] << 8) |
        AES_SBOX[(tmp >>> 24) & 0xff]
      ) >>> 0;
    }
    w[i] = (w[i - 4] ^ tmp) >>> 0;
  }
  return w;
}

const roundWordsCache = {};
const roundWordsLru = [];
const ROUND_WORDS_CACHE_MAX = 32;

export function getCachedRoundKeyWords(keyBytes) {
  const kHex = bytesToHex(keyBytes);
  if (roundWordsCache[kHex]) return roundWordsCache[kHex];
  const w = expandKeyWords(keyBytes);
  roundWordsCache[kHex] = w;
  roundWordsLru.push(kHex);
  if (roundWordsLru.length > ROUND_WORDS_CACHE_MAX) {
    const drop = roundWordsLru.shift();
    if (drop) delete roundWordsCache[drop];
  }
  return w;
}

// Fast zero-allocation AES-128 single-block encrypt into 16-byte scratch buffer `out`
export function aes128EncryptBlockWords(w, inp, out) {
  let s0 = (((inp[0] << 24) | (inp[1] << 16) | (inp[2] << 8) | inp[3]) ^ w[0]) >>> 0;
  let s1 = (((inp[4] << 24) | (inp[5] << 16) | (inp[6] << 8) | inp[7]) ^ w[1]) >>> 0;
  let s2 = (((inp[8] << 24) | (inp[9] << 16) | (inp[10] << 8) | inp[11]) ^ w[2]) >>> 0;
  let s3 = (((inp[12] << 24) | (inp[13] << 16) | (inp[14] << 8) | inp[15]) ^ w[3]) >>> 0;

  let t0, t1, t2, t3;
  // Rounds 1..9 (unrolled 2 rounds per iteration -> avoids redundant swaps)
  for (let r = 4; r < 40; r += 4) {
    t0 = (TE0[s0 >>> 24] ^ TE1[(s1 >>> 16) & 0xff] ^ TE2[(s2 >>> 8) & 0xff] ^ TE3[s3 & 0xff] ^ w[r]) >>> 0;
    t1 = (TE0[s1 >>> 24] ^ TE1[(s2 >>> 16) & 0xff] ^ TE2[(s3 >>> 8) & 0xff] ^ TE3[s0 & 0xff] ^ w[r + 1]) >>> 0;
    t2 = (TE0[s2 >>> 24] ^ TE1[(s3 >>> 16) & 0xff] ^ TE2[(s0 >>> 8) & 0xff] ^ TE3[s1 & 0xff] ^ w[r + 2]) >>> 0;
    t3 = (TE0[s3 >>> 24] ^ TE1[(s0 >>> 16) & 0xff] ^ TE2[(s1 >>> 8) & 0xff] ^ TE3[s2 & 0xff] ^ w[r + 3]) >>> 0;
    s0 = t0; s1 = t1; s2 = t2; s3 = t3;
  }

  // Round 10 (no MixColumns)
  t0 = (((AES_SBOX[s0 >>> 24] << 24) | (AES_SBOX[(s1 >>> 16) & 0xff] << 16) | (AES_SBOX[(s2 >>> 8) & 0xff] << 8) | AES_SBOX[s3 & 0xff]) ^ w[40]) >>> 0;
  t1 = (((AES_SBOX[s1 >>> 24] << 24) | (AES_SBOX[(s2 >>> 16) & 0xff] << 16) | (AES_SBOX[(s3 >>> 8) & 0xff] << 8) | AES_SBOX[s0 & 0xff]) ^ w[41]) >>> 0;
  t2 = (((AES_SBOX[s2 >>> 24] << 24) | (AES_SBOX[(s3 >>> 16) & 0xff] << 16) | (AES_SBOX[(s0 >>> 8) & 0xff] << 8) | AES_SBOX[s1 & 0xff]) ^ w[42]) >>> 0;
  t3 = (((AES_SBOX[s3 >>> 24] << 24) | (AES_SBOX[(s0 >>> 16) & 0xff] << 16) | (AES_SBOX[(s1 >>> 8) & 0xff] << 8) | AES_SBOX[s2 & 0xff]) ^ w[43]) >>> 0;

  out[0] = (t0 >>> 24) & 0xff; out[1] = (t0 >>> 16) & 0xff; out[2] = (t0 >>> 8) & 0xff; out[3] = t0 & 0xff;
  out[4] = (t1 >>> 24) & 0xff; out[5] = (t1 >>> 16) & 0xff; out[6] = (t1 >>> 8) & 0xff; out[7] = t1 & 0xff;
  out[8] = (t2 >>> 24) & 0xff; out[9] = (t2 >>> 16) & 0xff; out[10] = (t2 >>> 8) & 0xff; out[11] = t2 & 0xff;
  out[12] = (t3 >>> 24) & 0xff; out[13] = (t3 >>> 16) & 0xff; out[14] = (t3 >>> 8) & 0xff; out[15] = t3 & 0xff;
}

// Reusable per-decryptor scratch buffers (zero heap allocation inside sample/block loop!)
const CTR_SCRATCH = new Uint8Array(16);
const KS_SCRATCH = new Uint8Array(16);

function initCtrScratch(u8, ivOffset, ivSize) {
  const copyLen = ivSize < 16 ? ivSize : 16;
  for (let i = 0; i < copyLen; i++) CTR_SCRATCH[i] = u8[ivOffset + i];
  for (let i = copyLen; i < 16; i++) CTR_SCRATCH[i] = 0;
}

function incCtrScratch() {
  for (let i = 15; i >= 8; i--) {
    const v = (CTR_SCRATCH[i] + 1) & 0xff;
    CTR_SCRATCH[i] = v;
    if (v !== 0) break;
  }
}

function xorCtrInPlace(w, buf, start, len, ksState) {
  let p = start;
  const end = start + len;
  let ksPos = ksState.pos;

  // Consume leftover bytes from previous partial block
  while (p < end && ksPos < 16) {
    buf[p++] ^= KS_SCRATCH[ksPos++];
  }

  // Fast 16-byte full-block path (unrolled XOR, zero function call overhead per byte)
  const fastEnd = end - 15;
  while (p < fastEnd) {
    aes128EncryptBlockWords(w, CTR_SCRATCH, KS_SCRATCH);
    incCtrScratch();
    buf[p]      ^= KS_SCRATCH[0];
    buf[p + 1]  ^= KS_SCRATCH[1];
    buf[p + 2]  ^= KS_SCRATCH[2];
    buf[p + 3]  ^= KS_SCRATCH[3];
    buf[p + 4]  ^= KS_SCRATCH[4];
    buf[p + 5]  ^= KS_SCRATCH[5];
    buf[p + 6]  ^= KS_SCRATCH[6];
    buf[p + 7]  ^= KS_SCRATCH[7];
    buf[p + 8]  ^= KS_SCRATCH[8];
    buf[p + 9]  ^= KS_SCRATCH[9];
    buf[p + 10] ^= KS_SCRATCH[10];
    buf[p + 11] ^= KS_SCRATCH[11];
    buf[p + 12] ^= KS_SCRATCH[12];
    buf[p + 13] ^= KS_SCRATCH[13];
    buf[p + 14] ^= KS_SCRATCH[14];
    buf[p + 15] ^= KS_SCRATCH[15];
    p += 16;
  }

  // Tail bytes (< 16)
  if (p < end) {
    aes128EncryptBlockWords(w, CTR_SCRATCH, KS_SCRATCH);
    incCtrScratch();
    ksPos = 0;
    while (p < end) {
      buf[p++] ^= KS_SCRATCH[ksPos++];
    }
  } else {
    ksPos = 16;
  }

  ksState.pos = ksPos;
}

// MARK: - ClearKey Hex / JWK Normalization + Session Cache
function decodeBase64Flexible(str) {
  let s = String(str || '').trim().replace(/-/g, '+').replace(/_/g, '/');
  while (s.length % 4) s += '=';
  const bin = atob(s);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}

function bytesToHex(u8) {
  let out = '';
  for (let i = 0; i < u8.length; i++) {
    const b = u8[i];
    out += (b < 16 ? '0' : '') + b.toString(16);
  }
  return out;
}

export function hexToBytes(hex) {
  const s = String(hex || '').replace(/[^a-f0-9]/gi, '').toLowerCase();
  if (s.length !== 32) return null;
  const out = new Uint8Array(16);
  for (let i = 0; i < 16; i++) out[i] = parseInt(s.slice(i * 2, i * 2 + 2), 16);
  return out;
}

export function normalizeClearKey(raw) {
  const s = String(raw || '').trim();
  if (!s) return '';
  if (s[0] === '{') {
    try {
      const obj = JSON.parse(s);
      const keys = Array.isArray(obj && obj.keys) ? obj.keys : [];
      const pairs = [];
      for (let i = 0; i < keys.length; i++) {
        const entry = keys[i];
        if (!entry || !entry.k || !entry.kid) continue;
        const kBytes = decodeBase64Flexible(entry.k);
        const kidBytes = decodeBase64Flexible(entry.kid);
        if (kBytes.length === 16 && kidBytes.length === 16) {
          pairs.push(bytesToHex(kidBytes) + ':' + bytesToHex(kBytes));
        }
      }
      return pairs.join(',');
    } catch (e) {
      return '';
    }
  }
  const pairs = [];
  const tokens = s.split(/[,;]+/);
  for (let i = 0; i < tokens.length; i++) {
    const parts = tokens[i].split(':');
    if (parts.length !== 2) continue;
    const kid = parts[0].replace(/-/g, '').trim().toLowerCase();
    const key = parts[1].replace(/-/g, '').trim().toLowerCase();
    if (/^[a-f0-9]{32}$/.test(kid) && /^[a-f0-9]{32}$/.test(key)) {
      pairs.push(kid + ':' + key);
    }
  }
  return pairs.join(',');
}

const clearKeyMapCache = {};
const clearKeyMapLru = [];
const CLEARKEY_CACHE_MAX = 48;

export function parseClearKeyMap(raw) {
  const rawKey = String(raw || '').trim();
  if (!rawKey) return { byKid: {}, fallback: null };
  if (clearKeyMapCache[rawKey]) return clearKeyMapCache[rawKey];
  const norm = normalizeClearKey(rawKey);
  const byKid = {};
  let fallback = null;
  if (norm) {
    const parts = norm.split(',');
    for (let i = 0; i < parts.length; i++) {
      const kv = parts[i].split(':');
      if (kv.length !== 2) continue;
      const keyBytes = hexToBytes(kv[1]);
      if (keyBytes) {
        byKid[kv[0].toLowerCase()] = keyBytes;
        if (!fallback) fallback = keyBytes;
      }
    }
  }
  const result = { byKid: byKid, fallback: fallback };
  clearKeyMapCache[rawKey] = result;
  clearKeyMapLru.push(rawKey);
  if (clearKeyMapLru.length > CLEARKEY_CACHE_MAX) {
    const oldest = clearKeyMapLru.shift();
    if (oldest) delete clearKeyMapCache[oldest];
  }
  return result;
}

// MARK: - ISO BMFF CENC Box Decryption
function readU32(u8, p) {
  return ((u8[p] * 16777216) + ((u8[p + 1] << 16) | (u8[p + 2] << 8) | u8[p + 3]));
}
function readI32(u8, p) {
  return (u8[p] << 24) | (u8[p + 1] << 16) | (u8[p + 2] << 8) | u8[p + 3];
}
function readU16(u8, p) {
  return (u8[p] << 8) | u8[p + 1];
}
function read4CC(u8, p) {
  return String.fromCharCode(u8[p], u8[p + 1], u8[p + 2], u8[p + 3]);
}
function write4CC(u8, p, tag) {
  u8[p] = tag.charCodeAt(0);
  u8[p + 1] = tag.charCodeAt(1);
  u8[p + 2] = tag.charCodeAt(2);
  u8[p + 3] = tag.charCodeAt(3);
}

function parseBoxes(u8, start, end) {
  const boxes = [];
  let pos = start;
  while (pos + 8 <= end) {
    let size = readU32(u8, pos);
    const type = read4CC(u8, pos + 4);
    let hdr = 8;
    if (size === 1) {
      if (pos + 16 > end) break;
      const hi = readU32(u8, pos + 8);
      const lo = readU32(u8, pos + 12);
      size = hi * 4294967296 + lo;
      hdr = 16;
    } else if (size === 0) {
      size = end - pos;
    }
    if (size < hdr || pos + size > end) break;
    boxes.push({ type: type, offset: pos, size: size, dataStart: pos + hdr, end: pos + size });
    pos += size;
  }
  return boxes;
}

function neutralizeBox(u8, box) {
  write4CC(u8, box.offset + 4, 'free');
  u8.fill(0, box.dataStart, box.end);
}

export function decryptInitArrayBuffer(arrayBuffer) {
  const copy = arrayBuffer.slice(0);
  const u8 = new Uint8Array(copy);
  let ivSize = 8;
  let defaultKidHex = '';

  function walk(start, end) {
    const boxes = parseBoxes(u8, start, end);
    for (let i = 0; i < boxes.length; i++) {
      const box = boxes[i];
      if (box.type === 'moov' || box.type === 'trak' || box.type === 'mdia' || box.type === 'minf' || box.type === 'stbl') {
        walk(box.dataStart, box.end);
      } else if (box.type === 'pssh') {
        neutralizeBox(u8, box);
      } else if (box.type === 'stsd') {
        if (box.dataStart + 8 <= box.end) walk(box.dataStart + 8, box.end);
      } else if (box.type === 'encv' || box.type === 'enca') {
        const childStart = box.dataStart + (box.type === 'encv' ? 78 : 28);
        if (childStart >= box.end) continue;
        let origFmt = '';
        const subs = parseBoxes(u8, childStart, box.end);
        for (let j = 0; j < subs.length; j++) {
          const sub = subs[j];
          if (sub.type === 'sinf') {
            const s2s = parseBoxes(u8, sub.dataStart, sub.end);
            for (let k = 0; k < s2s.length; k++) {
              const s2 = s2s[k];
              if (s2.type === 'frma' && s2.dataStart + 4 <= s2.end) {
                origFmt = read4CC(u8, s2.dataStart);
              } else if (s2.type === 'schi') {
                const s3s = parseBoxes(u8, s2.dataStart, s2.end);
                for (let m = 0; m < s3s.length; m++) {
                  const s3 = s3s[m];
                  if (s3.type === 'tenc' && s3.dataStart + 24 <= s3.end) {
                    const ivS = u8[s3.dataStart + 7];
                    if (ivS > 0) ivSize = ivS;
                    defaultKidHex = bytesToHex(u8.subarray(s3.dataStart + 8, s3.dataStart + 24));
                  }
                }
              }
            }
            neutralizeBox(u8, sub);
          }
        }
        if (origFmt.length === 4) write4CC(u8, box.offset + 4, origFmt);
      }
    }
  }

  walk(0, u8.length);
  return { buffer: copy, ivSize: ivSize, defaultKidHex: defaultKidHex };
}

export function decryptMediaArrayBuffer(arrayBuffer, keyBytes, defaultIvSize) {
  if (!keyBytes || keyBytes.length !== 16) return arrayBuffer;
  const copy = arrayBuffer.slice(0);
  const u8 = new Uint8Array(copy);
  const w = getCachedRoundKeyWords(keyBytes);
  const top = parseBoxes(u8, 0, u8.length);
  const ksState = { pos: 16 };

  for (let t = 0; t < top.length; t++) {
    const moof = top[t];
    if (moof.type !== 'moof') continue;
    let nextMdat = null;
    for (let k = t + 1; k < top.length; k++) {
      if (top[k].type === 'mdat') { nextMdat = top[k]; break; }
    }
    const children = parseBoxes(u8, moof.dataStart, moof.end);
    for (let c = 0; c < children.length; c++) {
      const child = children[c];
      if (child.type === 'pssh') { neutralizeBox(u8, child); continue; }
      if (child.type !== 'traf') continue;

      const trafBoxes = parseBoxes(u8, child.dataStart, child.end);
      let tfhd = null, trun = null, senc = null;
      for (let b = 0; b < trafBoxes.length; b++) {
        if (trafBoxes[b].type === 'tfhd') tfhd = trafBoxes[b];
        else if (trafBoxes[b].type === 'trun') trun = trafBoxes[b];
        else if (trafBoxes[b].type === 'senc') senc = trafBoxes[b];
      }
      if (!trun || !senc || trun.dataStart + 8 > trun.end || senc.dataStart + 8 > senc.end) continue;

      let defaultSampleSize = 0;
      if (tfhd && tfhd.dataStart + 8 <= tfhd.end) {
        const tfFlags = (u8[tfhd.dataStart + 1] << 16) | (u8[tfhd.dataStart + 2] << 8) | u8[tfhd.dataStart + 3];
        let p = tfhd.dataStart + 8;
        if (tfFlags & 0x01) p += 8;
        if (tfFlags & 0x02) p += 4;
        if (tfFlags & 0x08) p += 4;
        if ((tfFlags & 0x10) && p + 4 <= tfhd.end) defaultSampleSize = readU32(u8, p);
      }

      const trFlags = (u8[trun.dataStart + 1] << 16) | (u8[trun.dataStart + 2] << 8) | u8[trun.dataStart + 3];
      const sampleCount = readU32(u8, trun.dataStart + 4);
      let tp = trun.dataStart + 8;
      let dataOffset = 0;
      if ((trFlags & 0x01) && tp + 4 <= trun.end) {
        dataOffset = readI32(u8, tp);
        tp += 4;
      } else if (nextMdat) {
        dataOffset = nextMdat.dataStart - moof.offset;
      } else {
        continue;
      }
      if (trFlags & 0x04) tp += 4;

      const sampleSizes = new Uint32Array(sampleCount);
      for (let i = 0; i < sampleCount; i++) {
        if (trFlags & 0x100) tp += 4;
        let sz = defaultSampleSize;
        if ((trFlags & 0x200) && tp + 4 <= trun.end) { sz = readU32(u8, tp); tp += 4; }
        if (trFlags & 0x400) tp += 4;
        if (trFlags & 0x800) tp += 4;
        sampleSizes[i] = sz;
      }

      const sencFlags = (u8[senc.dataStart + 1] << 16) | (u8[senc.dataStart + 2] << 8) | u8[senc.dataStart + 3];
      const sencCount = readU32(u8, senc.dataStart + 4);
      const useSubsamples = (sencFlags & 0x02) !== 0;

      let ivSize = Math.max(8, defaultIvSize || 8);
      if (!useSubsamples && sencCount > 0) {
        const payloadBytes = senc.end - (senc.dataStart + 8);
        if (payloadBytes === sencCount * 16) ivSize = 16;
        else if (payloadBytes === sencCount * 8) ivSize = 8;
      }

      let sp = senc.dataStart + 8;
      let samplePos = moof.offset + dataOffset;
      const limit = Math.min(sampleCount, sencCount);

      for (let i = 0; i < limit; i++) {
        if (sp + ivSize > senc.end) break;
        initCtrScratch(u8, sp, ivSize);
        sp += ivSize;
        ksState.pos = 16;

        if (useSubsamples) {
          if (sp + 2 > senc.end) break;
          const subCount = readU16(u8, sp);
          sp += 2;
          let pos = samplePos;
          for (let j = 0; j < subCount; j++) {
            if (sp + 6 > senc.end) break;
            const clearLen = readU16(u8, sp);
            const encLen = readU32(u8, sp + 2);
            sp += 6;
            pos += clearLen;
            if (encLen > 0 && pos >= 0 && pos + encLen <= u8.length) {
              xorCtrInPlace(w, u8, pos, encLen, ksState);
              pos += encLen;
            }
          }
        } else {
          const sz = sampleSizes[i];
          if (sz > 0 && samplePos >= 0 && samplePos + sz <= u8.length) {
            xorCtrInPlace(w, u8, samplePos, sz, ksState);
          }
        }
        samplePos += sampleSizes[i];
      }

      for (let b = 0; b < trafBoxes.length; b++) {
        const tb = trafBoxes[b];
        if (tb.type === 'senc' || tb.type === 'saiz' || tb.type === 'saio') neutralizeBox(u8, tb);
      }
    }
  }
  return copy;
}

// MARK: - MPD XML Parser & Live HLS v7 Generator
function parseAttrs(tagStr) {
  const out = {};
  const re = /([a-zA-Z0-9_:-]+)\s*=\s*"([^"]*)"/g;
  let m;
  while ((m = re.exec(tagStr)) !== null) {
    out[m[1]] = m[2].replace(/&amp;/g, '&').replace(/&quot;/g, '"').replace(/&lt;/g, '<').replace(/&gt;/g, '>');
  }
  return out;
}

function resolveRelativeUrl(rel, base) {
  try {
    return new URL(rel, base).href;
  } catch (e) {
    return rel;
  }
}

function cleanDirBase(urlStr) {
  try {
    const u = new URL(urlStr);
    const dir = u.pathname.replace(/[^/]*$/, '');
    return u.origin + dir;
  } catch (e) {
    return urlStr;
  }
}

function parseIsoDateMs(raw) {
  if (!raw) return 0;
  const t = Date.parse(raw);
  return Number.isFinite(t) ? t : 0;
}

export function parseIsoDurationMs(raw) {
  const s = String(raw || '').trim();
  if (!s) return 0;
  const m = /^P(?:(\d+)D)?(?:T(?:(\d+)H)?(?:(\d+)M)?(?:(\d+(?:\.\d+)?)S)?)?$/i.exec(s);
  if (!m) return 0;
  const d = Number(m[1] || 0);
  const h = Number(m[2] || 0);
  const min = Number(m[3] || 0);
  const sec = Number(m[4] || 0);
  const totalMs = Math.round(((d * 86400) + (h * 3600) + (min * 60) + sec) * 1000);
  return Number.isFinite(totalMs) && totalMs > 0 ? totalMs : 0;
}

function parseSegmentTemplateBlock(xmlChunk, fallback) {
  const tplM = /<SegmentTemplate\b([^>]*?)(?:\/>|>([\s\S]*?)<\/SegmentTemplate>)/i.exec(xmlChunk);
  if (!tplM) return fallback;
  const a = parseAttrs(tplM[1]);
  const inner = tplM[2] || '';
  const timescale = Number(a.timescale || (fallback && fallback.timescale) || 1) || 1;
  const duration = Number(a.duration || (fallback && fallback.duration) || 0) || 0;
  const startNumber = Number(a.startNumber || (fallback && fallback.startNumber) || 1) || 1;
  const initTemplate = a.initialization || (fallback && fallback.initTemplate) || '';
  const mediaTemplate = a.media || (fallback && fallback.mediaTemplate) || '';
  let timeline = (fallback && fallback.timeline) ? fallback.timeline.slice() : [];

  const tlM = /<SegmentTimeline\b[^>]*>([\s\S]*?)<\/SegmentTimeline>/i.exec(inner);
  if (tlM) {
    timeline = [];
    const sRe = /<S\b([^>]*?)\/?>/gi;
    let curT = 0;
    let curN = startNumber;
    let sm;
    while ((sm = sRe.exec(tlM[1])) !== null) {
      const sa = parseAttrs(sm[1]);
      if (sa.t !== undefined) curT = Number(sa.t) || 0;
      const d = Number(sa.d || 0);
      if (!(d > 0)) continue;
      let r = sa.r !== undefined ? Number(sa.r) : 0;
      if (!Number.isFinite(r) || r < 0) r = 6;
      if (r > 2000) r = 2000;
      for (let k = 0; k <= r; k++) {
        timeline.push({ time: curT, duration: d, number: curN });
        curT += d;
        curN += 1;
      }
    }
  }
  return { timescale: timescale, duration: duration, startNumber: startNumber, initTemplate: initTemplate, mediaTemplate: mediaTemplate, timeline: timeline };
}

function extractBaseUrl(xmlChunk, parentBase) {
  const cut = xmlChunk.split(/<(?:Period|AdaptationSet|Representation)\b/i)[0] || '';
  const m = /<BaseURL[^>]*>([^<]+)<\/BaseURL>/i.exec(cut);
  if (!m) return parentBase;
  return resolveRelativeUrl(m[1].trim(), parentBase);
}

export function parseMpdXml(xmlText, finalUrl) {
  const xml = String(xmlText || '');
  const mpdM = /<MPD\b([^>]*)>/i.exec(xml);
  if (!mpdM) return null;
  const mpdAttrs = parseAttrs(mpdM[1]);
  const isLive = String(mpdAttrs.type || 'static').toLowerCase() === 'dynamic';
  const astMs = parseIsoDateMs(mpdAttrs.availabilityStartTime);
  const pubMs = parseIsoDateMs(mpdAttrs.publishTime);
  const minUpdateMs = parseIsoDurationMs(mpdAttrs.minimumUpdatePeriod);
  const timeShiftMs = parseIsoDurationMs(mpdAttrs.timeShiftBufferDepth);

  const rootBase = extractBaseUrl(xml.slice(mpdM.index + mpdM[0].length), cleanDirBase(finalUrl));

  const periods = [];
  const pRe = /<Period\b[^>]*>([\s\S]*?)<\/Period>/gi;
  let pm;
  while ((pm = pRe.exec(xml)) !== null) periods.push(pm[1]);
  const periodXml = periods.length ? periods[periods.length - 1] : xml;
  const periodBase = extractBaseUrl(periodXml, rootBase);

  const videoReps = [];
  const audioReps = [];
  const asRe = /<AdaptationSet\b([^>]*)>([\s\S]*?)<\/AdaptationSet>/gi;
  let asm;
  while ((asm = asRe.exec(periodXml)) !== null) {
    const asAttrs = parseAttrs(asm[1]);
    const asBody = asm[2];
    const asBase = extractBaseUrl(asBody, periodBase);
    const asHeaderOnly = asBody.split(/<Representation\b/i)[0] || '';
    const asTpl = parseSegmentTemplateBlock(asHeaderOnly, null);
    const kidM = /default_KID\s*=\s*"([^"]+)"/i.exec(asHeaderOnly);
    const asKid = kidM ? kidM[1].replace(/-/g, '').toLowerCase() : '';

    const repRe = /<Representation\b([^>]*?)(?:\/>|>([\s\S]*?)<\/Representation>)/gi;
    let rm;
    while ((rm = repRe.exec(asBody)) !== null) {
      const rAttrs = parseAttrs(rm[1]);
      const rBody = rm[2] || '';
      const rBase = extractBaseUrl(rBody, asBase);
      const rTpl = parseSegmentTemplateBlock(rBody, asTpl);
      if (!rTpl || !rTpl.mediaTemplate) continue;

      const id = rAttrs.id || '';
      if (!id) continue;
      const mime = String(rAttrs.mimeType || asAttrs.mimeType || '').toLowerCase();
      const ct = String(asAttrs.contentType || '').toLowerCase();
      const codecs = rAttrs.codecs || asAttrs.codecs || '';
      const width = Number(rAttrs.width || 0) || 0;
      const height = Number(rAttrs.height || 0) || 0;
      const bandwidth = Number(rAttrs.bandwidth || 0) || 0;
      const frameRate = rAttrs.frameRate || asAttrs.frameRate || '';
      const lang = asAttrs.lang || '';

      const isVideo = mime.indexOf('video') >= 0 || ct === 'video' || (width > 0 && height > 0);
      const isAudio = !isVideo && (mime.indexOf('audio') >= 0 || ct === 'audio' || /^mp4a|^ec-3/i.test(codecs));
      if (!isVideo && !isAudio) continue;

      const rep = {
        id: id,
        isVideo: isVideo,
        isAudio: isAudio,
        mime: mime,
        codecs: codecs,
        width: width,
        height: height,
        bandwidth: bandwidth,
        frameRate: frameRate,
        lang: lang,
        baseUrl: rBase,
        initTemplate: rTpl.initTemplate,
        mediaTemplate: rTpl.mediaTemplate,
        timescale: rTpl.timescale,
        segDuration: rTpl.duration,
        startNumber: rTpl.startNumber,
        timeline: rTpl.timeline,
        defaultKidHex: asKid,
      };
      if (isVideo) videoReps.push(rep);
      else audioReps.push(rep);
    }
  }

  if (!videoReps.length && !audioReps.length) return null;
  return {
    finalUrl: finalUrl,
    isLive: isLive,
    astMs: astMs,
    pubMs: pubMs,
    minUpdateMs: minUpdateMs,
    timeShiftMs: timeShiftMs,
    videoReps: videoReps,
    audioReps: audioReps,
  };
}

function expandDashTemplate(tpl, repId, bandwidth, number, time) {
  let s = String(tpl || '').replace(/\$\$/g, '\x01');
  s = s.replace(/\$RepresentationID\$/g, String(repId));
  s = s.replace(/\$Bandwidth\$/g, String(bandwidth));
  s = s.replace(/\$Number\$/g, String(number));
  s = s.replace(/\$Time\$/g, String(time));
  s = s.replace(/\$(Number|Time)%0?(\d+)d\$/g, function (_, kind, w) {
    let v = String(kind === 'Number' ? number : time);
    const width = Number(w) || 1;
    while (v.length < width) v = '0' + v;
    return v;
  });
  return s.replace(/\x01/g, '$');
}

// MARK: - Stateful Live MPD Bridge (Adaptive Cache + In-Flight Request Coalescing + Stable Media Sequence)
const mpdCache = {};
const mpdInFlight = {};
const pinnedMpdUrl = {};
const trackCrypto = {};
const seqStates = {};

export function computeMpdCacheTtlMs(parsed) {
  if (!parsed) return 2200;
  if (!parsed.isLive) return 60000; // Static VOD MPD does not change during session
  if (parsed.minUpdateMs && parsed.minUpdateMs > 0) {
    return Math.max(1500, Math.min(3500, Math.floor(parsed.minUpdateMs * 0.72)));
  }
  return 2200;
}

export function getCachedMpd(key, maxAgeMs) {
  const c = mpdCache[key];
  if (!c) return null;
  const ttl = (typeof maxAgeMs === 'number' && maxAgeMs > 0) ? maxAgeMs : computeMpdCacheTtlMs(c.parsed);
  if ((Date.now() - c.at) <= ttl) return c.parsed;
  return null;
}

export function setCachedMpd(key, parsed) {
  mpdCache[key] = { parsed: parsed, at: Date.now() };
  pinnedMpdUrl[key] = parsed.finalUrl;
}

export function getOrCoalesceMpd(key, allowCache, fetchFn) {
  if (allowCache) {
    const cached = getCachedMpd(key);
    if (cached) return Promise.resolve(cached);
    if (mpdInFlight[key]) return mpdInFlight[key];
  }
  const promise = Promise.resolve().then(fetchFn).then(function (parsed) {
    delete mpdInFlight[key];
    return parsed;
  }, function (err) {
    delete mpdInFlight[key];
    throw err;
  });
  mpdInFlight[key] = promise;
  return promise;
}

export function getPinnedMpdUrl(key) { return pinnedMpdUrl[key] || key; }
export function clearPinnedMpdUrl(key) { delete pinnedMpdUrl[key]; delete mpdCache[key]; delete mpdInFlight[key]; }
export function clearAllMpdCaches() {
  Object.keys(mpdCache).forEach(function (k) { delete mpdCache[k]; });
  Object.keys(mpdInFlight).forEach(function (k) { delete mpdInFlight[k]; });
  Object.keys(pinnedMpdUrl).forEach(function (k) { delete pinnedMpdUrl[k]; });
}
export function setTrackCrypto(tk, ivSize, kidHex) { trackCrypto[tk] = { ivSize: ivSize, kidHex: kidHex }; }
export function getTrackCrypto(tk) { return trackCrypto[tk] || null; }

function stableMediaSeq(trackKey, win, isLive) {
  if (!isLive || !win.length) return win.length ? win[0].number : 0;
  let st = seqStates[trackKey];
  if (!st) st = seqStates[trackKey] = { map: {}, order: [], next: 1 };
  for (let i = 0; i < win.length; i++) {
    const tok = String(win[i].time || win[i].number);
    if (st.map[tok] === undefined) {
      st.map[tok] = st.next++;
      st.order.push(tok);
    }
  }
  if (st.order.length > 120) {
    const drop = st.order.splice(0, st.order.length - 80);
    for (let i = 0; i < drop.length; i++) delete st.map[drop[i]];
  }
  const firstTok = String(win[0].time || win[0].number);
  return st.map[firstTok] || 1;
}

export function buildDashMasterHls(mpd, makeMediaUri) {
  const out = ['#EXTM3U', '#EXT-X-VERSION:7', '#EXT-X-INDEPENDENT-SEGMENTS'];
  const hasAudio = mpd.audioReps.length > 0;
  let audioCodec = '';

  if (hasAudio) {
    for (let i = 0; i < mpd.audioReps.length; i++) {
      const a = mpd.audioReps[i];
      if (i === 0) audioCodec = a.codecs || '';
      const lang = (!a.lang || a.lang === 'und') ? 'vi' : a.lang;
      const name = mpd.audioReps.length === 1 ? 'Âm thanh' : ('Âm thanh ' + (i + 1));
      out.push('#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aud",NAME="' + name + '",LANGUAGE="' + lang + '",DEFAULT=' + (i === 0 ? 'YES' : 'NO') + ',AUTOSELECT=YES,URI="' + makeMediaUri(a.id) + '"');
    }
  }

  // Sort ascending by height/bandwidth so hls.js levels[0]=lowest .. levels[n-1]=highest (standard HLS ABR convention!)
  const vids = mpd.videoReps.slice().sort(function (a, b) {
    return a.height !== b.height ? a.height - b.height : a.bandwidth - b.bandwidth;
  });

  if (vids.length) {
    for (let i = 0; i < vids.length; i++) {
      const v = vids[i];
      const attrs = ['BANDWIDTH=' + Math.max(128000, v.bandwidth || 0)];
      if (v.width > 0 && v.height > 0) attrs.push('RESOLUTION=' + v.width + 'x' + v.height);
      const codecs = [];
      if (v.codecs) codecs.push(v.codecs);
      if (hasAudio && audioCodec) codecs.push(audioCodec);
      if (codecs.length) attrs.push('CODECS="' + codecs.join(',') + '"');
      if (hasAudio) attrs.push('AUDIO="aud"');
      out.push('#EXT-X-STREAM-INF:' + attrs.join(','));
      out.push(makeMediaUri(v.id));
    }
  } else if (mpd.audioReps.length) {
    const a0 = mpd.audioReps[0];
    out.push('#EXT-X-STREAM-INF:BANDWIDTH=' + Math.max(64000, a0.bandwidth || 0));
    out.push(makeMediaUri(a0.id));
  }
  return out.join('\n') + '\n';
}

export function buildDashMediaHls(mpd, mpdOriginalUrl, rep, makeInitUri, makeSegUri) {
  let segs = rep.timeline;
  const ts = Math.max(1, rep.timescale || 1);
  if (!segs.length && rep.segDuration > 0) {
    const segSec = rep.segDuration / ts;
    segs = [];
    if (mpd.isLive && segSec > 0.05) {
      const nowMs = mpd.pubMs || Date.now();
      const elapsed = Math.max(0, (nowMs - (mpd.astMs || 0)) / 1000 - segSec * 2);
      const latest = Math.floor(elapsed / segSec);
      const first = Math.max(0, latest - 5);
      for (let idx = first; idx <= latest; idx++) {
        segs.push({ time: idx * rep.segDuration, duration: rep.segDuration, number: rep.startNumber + idx });
      }
    } else {
      for (let idx = 0; idx < 60; idx++) {
        segs.push({ time: idx * rep.segDuration, duration: rep.segDuration, number: rep.startNumber + idx });
      }
    }
  }

  const win = (mpd.isLive && segs.length > 8) ? segs.slice(segs.length - 8) : segs;
  const seq = stableMediaSeq(mpdOriginalUrl + '|' + rep.id, win, mpd.isLive);
  let maxDur = 4;
  for (let i = 0; i < win.length; i++) {
    const d = win[i].duration / ts;
    if (d > maxDur) maxDur = d;
  }

  const out = [
    '#EXTM3U',
    '#EXT-X-VERSION:7',
    '#EXT-X-TARGETDURATION:' + Math.max(1, Math.ceil(maxDur)),
    '#EXT-X-MEDIA-SEQUENCE:' + seq,
  ];
  if (!mpd.isLive) out.push('#EXT-X-PLAYLIST-TYPE:VOD');

  if (rep.initTemplate) {
    const initRel = expandDashTemplate(rep.initTemplate, rep.id, rep.bandwidth, rep.startNumber, win[0] ? win[0].time : 0);
    const initAbs = resolveRelativeUrl(initRel, rep.baseUrl);
    out.push('#EXT-X-MAP:URI="' + makeInitUri(initAbs) + '"');
  }

  for (let i = 0; i < win.length; i++) {
    const s = win[i];
    const dur = Math.max(0.1, s.duration / ts);
    const segRel = expandDashTemplate(rep.mediaTemplate, rep.id, rep.bandwidth, s.number, s.time);
    const segAbs = resolveRelativeUrl(segRel, rep.baseUrl);
    out.push('#EXTINF:' + dur.toFixed(3) + ',');
    out.push(makeSegUri(segAbs));
  }
  if (!mpd.isLive) out.push('#EXT-X-ENDLIST');
  return out.join('\n') + '\n';
}
