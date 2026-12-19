import fs from 'node:fs';
import path from 'node:path';
import { createHash } from 'node:crypto';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const WEBOS_DIR = __dirname;
const ROOT = path.resolve(WEBOS_DIR, '..');
const STAGE_DIR = path.join(WEBOS_DIR, 'stage');
const DIST_DIR = path.join(WEBOS_DIR, 'dist');
const VERSION_NAME = (process.env.WEBOS_VER || '1.0.1').trim();
const BUILD_NUM = Math.max(1, Number(process.env.WEBOS_BUILD || 2) || 2);
const STAGE_ONLY = process.argv.includes('--stage-only');
const FORBIDDEN_RE = /volam|tinhlagi/i;

fs.rmSync(STAGE_DIR, { recursive: true, force: true });
fs.mkdirSync(path.join(STAGE_DIR, 'vendor'), { recursive: true });
fs.mkdirSync(DIST_DIR, { recursive: true });

// 1. Update appinfo.json version cleanly in staging (strict LG webOS schema)
const appinfo = JSON.parse(fs.readFileSync(path.join(WEBOS_DIR, 'appinfo.json'), 'utf8'));
appinfo.version = VERSION_NAME;
fs.writeFileSync(path.join(STAGE_DIR, 'appinfo.json'), JSON.stringify(appinfo, null, 2) + '\n', 'utf8');

// 2. Patch APP_VERSION_NAME & APP_VERSION_CODE in temp entry if custom env overrides are provided
const backendPath = path.join(WEBOS_DIR, 'src/backend.js');
const origBackend = fs.readFileSync(backendPath, 'utf8');
const patchedBackend = origBackend
  .replace(/export const APP_VERSION_NAME = '[^']+';/, `export const APP_VERSION_NAME = 'webOS-${VERSION_NAME}';`)
  .replace(/export const APP_VERSION_CODE = \d+;/, `export const APP_VERSION_CODE = ${BUILD_NUM};`);
if (patchedBackend !== origBackend) {
  fs.writeFileSync(backendPath, patchedBackend, 'utf8');
}

// 3. Bundle src/app.js via esbuild targeting Chrome 53 (webOS 3.x/4.x - webOS 25 safe: zero ?./?? syntax)
let esbuild;
const localEsbuild = path.join(ROOT, 'node_modules/esbuild/lib/main.js');
if (fs.existsSync(localEsbuild)) {
  esbuild = await import('file:///' + localEsbuild.replace(/\\/g, '/'));
} else {
  esbuild = await import('esbuild');
}

try {
  await esbuild.build({
    entryPoints: [path.join(WEBOS_DIR, 'src/app.js')],
    bundle: true,
    minify: true,
    format: 'iife',
    target: ['chrome53'],
    outfile: path.join(STAGE_DIR, 'app.js'),
  });
} finally {
  if (patchedBackend !== origBackend) {
    fs.writeFileSync(backendPath, origBackend, 'utf8');
  }
}

// 4. Copy static assets into stage/
for (const file of ['index.html', 'app.css', 'icon.png', 'largeIcon.png']) {
  fs.copyFileSync(path.join(WEBOS_DIR, file), path.join(STAGE_DIR, file));
}
const vendorHls = fs.existsSync(path.join(WEBOS_DIR, 'vendor/hls.min.js'))
  ? path.join(WEBOS_DIR, 'vendor/hls.min.js')
  : path.join(ROOT, 'windows-app/vendor/hls.min.js');
fs.copyFileSync(vendorHls, path.join(STAGE_DIR, 'vendor/hls.min.js'));

// 5. Strict zero-leak check across all staged files
for (const rel of ['app.js', 'index.html', 'app.css', 'appinfo.json']) {
  const txt = fs.readFileSync(path.join(STAGE_DIR, rel), 'utf8');
  const hit = FORBIDDEN_RE.exec(txt);
  if (hit) {
    throw new Error(`ZERO-LEAK CHECK FAILED in webos-app/stage/${rel}: matched "${hit[0]}"`);
  }
}

const bundleText = fs.readFileSync(path.join(STAGE_DIR, 'app.js'), 'utf8');
console.log(`[ZERO-LEAK OK] webOS stage verified clean (0 forbidden strings)`);
console.log(`[STAGE OK] app.js=${bundleText.length}B, version=${VERSION_NAME} (build ${BUILD_NUM})`);

if (STAGE_ONLY) {
  process.exit(0);
}

// 6. Package official .ipk using @webos-tools/cli ares-package
const aresCmd = process.platform === 'win32' ? 'ares-package.cmd' : 'ares-package';
const res = spawnSync(aresCmd, ['-o', DIST_DIR, STAGE_DIR], { stdio: 'inherit', shell: process.platform === 'win32' });
if (res.status !== 0) {
  throw new Error(`ares-package exited with status ${res.status}. Install with: npm install -g @webos-tools/cli`);
}

const canonicalName = `${appinfo.id}_${VERSION_NAME}_all.ipk`;
const canonicalPath = path.join(DIST_DIR, canonicalName);
if (!fs.existsSync(canonicalPath)) {
  throw new Error(`Expected IPK not found: ${canonicalPath}`);
}

const ipkBuf = fs.readFileSync(canonicalPath);
if (ipkBuf.subarray(0, 8).toString('ascii') !== '!<arch>\n') {
  throw new Error('Invalid IPK header (expected ar archive magic !<arch>\\n)');
}
const sha = createHash('sha256').update(ipkBuf).digest('hex');
const fixedPath = path.join(DIST_DIR, 'LuXuBuTV.ipk');
fs.copyFileSync(canonicalPath, fixedPath);
fs.writeFileSync(canonicalPath + '.sha256', `${sha}  ${canonicalName}\n`, 'ascii');
fs.writeFileSync(fixedPath + '.sha256', `${sha}  LuXuBuTV.ipk\n`, 'ascii');

console.log(`OUTPUT: ${canonicalPath}`);
console.log(`FIXED:  ${fixedPath}`);
console.log(`SIZE:   ${ipkBuf.byteLength}`);
console.log(`SHA256: ${sha}`);
