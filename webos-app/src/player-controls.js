// Shared Samsung TV Player Remote Key Handler & Unified Seek Controller (v1.0.8 — Tasks 5 & 6).
// Single source of truth:
//   - SEEK_QUICK_STEP_SEC = 15s (LEFT/RIGHT when OSD hidden, MediaRewind/MediaFastForward, center quick buttons)
//   - SEEK_TIMELINE_STEP_SEC = 60s (LEFT/RIGHT when horizontal timeline #p-seek-track is focused)
// Includes key-repeat seek accumulation + debounce, non-focusable mini seek OSD, and remote key dispatch across ALL players.
// Pure module — zero DOM dependencies, Chrome 56 safe, directly unit-testable.

export const SEEK_QUICK_STEP_SEC = 15;
export const SEEK_TIMELINE_STEP_SEC = 60;
export const SEEK_STEP_SEC = SEEK_TIMELINE_STEP_SEC;
export const SEEK_DEBOUNCE_MS = 280;
export const MINI_SEEK_HIDE_MS = 1500;

export const REMOTE_KEYS = {
  OK: 13,
  SPACE: 32,
  LEFT: 37,
  UP: 38,
  RIGHT: 39,
  DOWN: 40,
  PAUSE: 19,
  RED: 403,
  GREEN: 404,
  YELLOW: 405,
  BLUE: 406,
  REWIND: 412,
  STOP: 413,
  PLAY: 415,
  FAST_FORWARD: 417,
  CHANNEL_UP: 427,
  CHANNEL_DOWN: 428,
  CHANNEL_UP_ALT: 33,
  CHANNEL_DOWN_ALT: 34,
  INFO: 457,
  PLAY_PAUSE: 10252,
};

export function clampSeekTarget(targetSec, durationSec) {
  const dur = Number(durationSec) || 0;
  if (!Number.isFinite(dur) || dur <= 0) return 0;
  const maxPos = Math.max(0, dur - 1);
  const t = Number(targetSec) || 0;
  if (t < 0) return 0;
  if (t > maxPos) return maxPos;
  return t;
}

export function formatSeekDeltaLabel(deltaSec) {
  const n = Math.round(Number(deltaSec) || 0);
  if (n > 0) return '+' + n + 's ↻';
  if (n < 0) return '↺ ' + n + 's';
  return '0s';
}

export function createSeekController(deps) {
  const setTimer = (deps && deps.setTimeoutFn) || setTimeout;
  const clearTimer = (deps && deps.clearTimeoutFn) || clearTimeout;
  const debounceMs = (deps && typeof deps.debounceMs === 'number') ? deps.debounceMs : SEEK_DEBOUNCE_MS;
  const hideMs = (deps && typeof deps.hideMs === 'number') ? deps.hideMs : MINI_SEEK_HIDE_MS;

  let active = false;
  let basePos = 0;
  let duration = 0;
  let pendingDelta = 0;
  let targetPos = 0;
  let commitTimer = null;
  let hideTimer = null;

  function clearTimers() {
    if (commitTimer) { clearTimer(commitTimer); commitTimer = null; }
    if (hideTimer) { clearTimer(hideTimer); hideTimer = null; }
  }

  function scheduleHide() {
    if (hideTimer) clearTimer(hideTimer);
    hideTimer = setTimer(function () {
      hideTimer = null;
      if (!commitTimer) {
        active = false;
        pendingDelta = 0;
        if (deps && typeof deps.onHide === 'function') deps.onHide();
      }
    }, hideMs);
  }

  function commitNow() {
    if (commitTimer) { clearTimer(commitTimer); commitTimer = null; }
    if (!active) return;
    const commitTarget = targetPos;
    const appliedDelta = commitTarget - basePos;
    basePos = commitTarget;
    pendingDelta = 0;
    if (deps && typeof deps.onCommit === 'function') {
      deps.onCommit(commitTarget, appliedDelta, duration);
    }
    scheduleHide();
  }

  function nudge(direction, customStepSec) {
    const dir = direction >= 0 ? 1 : -1;
    const step = (typeof customStepSec === 'number' && customStepSec > 0) ? customStepSec : SEEK_QUICK_STEP_SEC;
    if (!deps || typeof deps.isSeekable !== 'function' || !deps.isSeekable()) {
      return { applied: false, reason: 'not_seekable' };
    }
    const prog = typeof deps.getProgress === 'function' ? (deps.getProgress() || {}) : {};
    const curPos = Number(prog.pos) || 0;
    const dur = Number(prog.dur) || 0;
    const allowRelativeFallback = !!(deps.allowRelativeWithoutDuration && deps.allowRelativeWithoutDuration());

    if (!Number.isFinite(dur) || dur <= 0) {
      if (!allowRelativeFallback) {
        return { applied: false, reason: 'live_or_unknown_duration' };
      }
      // YouTube / Embed3D before duration arrives: accumulate relative delta and commit once
      if (!active) {
        active = true;
        basePos = curPos;
        duration = 0;
        pendingDelta = 0;
      }
      pendingDelta += dir * step;
      targetPos = Math.max(0, basePos + pendingDelta);
      if (deps.onPreview) {
        deps.onPreview({
          current: basePos,
          target: targetPos,
          duration: 0,
          delta: pendingDelta,
          label: formatSeekDeltaLabel(pendingDelta),
        });
      }
      if (commitTimer) clearTimer(commitTimer);
      commitTimer = setTimer(commitNow, debounceMs);
      scheduleHide();
      return { applied: true, target: targetPos, delta: pendingDelta, duration: 0 };
    }

    if (!active || Math.abs(dur - duration) > 2) {
      active = true;
      basePos = curPos;
      duration = dur;
      pendingDelta = 0;
    }
    pendingDelta += dir * step;
    targetPos = clampSeekTarget(basePos + pendingDelta, duration);
    const effectiveDelta = targetPos - basePos;
    pendingDelta = effectiveDelta;

    if (deps.onPreview) {
      deps.onPreview({
        current: basePos,
        target: targetPos,
        duration: duration,
        delta: effectiveDelta,
        label: formatSeekDeltaLabel(effectiveDelta),
      });
    }

    if (commitTimer) clearTimer(commitTimer);
    commitTimer = setTimer(commitNow, debounceMs);
    scheduleHide();
    return { applied: true, target: targetPos, delta: effectiveDelta, duration: duration };
  }

  function cancel() {
    clearTimers();
    active = false;
    pendingDelta = 0;
    if (deps && typeof deps.onHide === 'function') deps.onHide();
  }

  function isActive() {
    return active || !!commitTimer || !!hideTimer;
  }

  return {
    nudge: nudge,
    commitNow: commitNow,
    cancel: cancel,
    isActive: isActive,
  };
}

// Unified player remote key handler used across ALL engines (HLS.js, DASH, AVPlay, YouTube, Embed3D).
// Returns true if key was handled (caller should stop further spatial handling), false to delegate to OSD button nav.
export function handlePlayerRemoteKey(code, ctx) {
  if (!ctx) return false;
  const osdVisible = !!ctx.isOsdVisible();

  // Play / Pause / Space
  if (code === REMOTE_KEYS.PLAY_PAUSE || code === REMOTE_KEYS.PLAY || code === REMOTE_KEYS.PAUSE || code === REMOTE_KEYS.SPACE) {
    if (ctx.togglePlayPause) ctx.togglePlayPause();
    if (ctx.showOsd) ctx.showOsd();
    return true;
  }

  // Stop
  if (code === REMOTE_KEYS.STOP) {
    if (ctx.closePlayer) ctx.closePlayer();
    return true;
  }

  // Channel Up / Down (next / prev track — supports both 427/428 and LG webOS 33/34)
  if (code === REMOTE_KEYS.CHANNEL_UP || code === REMOTE_KEYS.CHANNEL_UP_ALT) {
    if (ctx.navigateTrack) ctx.navigateTrack(1);
    return true;
  }
  if (code === REMOTE_KEYS.CHANNEL_DOWN || code === REMOTE_KEYS.CHANNEL_DOWN_ALT) {
    if (ctx.navigateTrack) ctx.navigateTrack(-1);
    return true;
  }

  // Color shortcuts (Quality, Subtitles, Audio, Aspect)
  if (code === REMOTE_KEYS.RED) { if (ctx.openQuality) ctx.openQuality(); return true; }
  if (code === REMOTE_KEYS.GREEN) { if (ctx.openSubtitles) ctx.openSubtitles(); return true; }
  if (code === REMOTE_KEYS.YELLOW) { if (ctx.openAudio) ctx.openAudio(); return true; }
  if (code === REMOTE_KEYS.BLUE) { if (ctx.cycleAspect) ctx.cycleAspect(); return true; }

  // INFO key toggles full player controls
  if (code === REMOTE_KEYS.INFO) {
    if (osdVisible) {
      if (ctx.hideOsd) ctx.hideOsd();
    } else {
      if (ctx.cancelMiniSeek) ctx.cancelMiniSeek();
      if (ctx.showOsd) ctx.showOsd();
      if (ctx.focusPlay) ctx.focusPlay();
    }
    return true;
  }

  // Dedicated MediaRewind / MediaFastForward keys: ±15s seek ONLY (do NOT pop up controls when OSD is hidden!)
  if (code === REMOTE_KEYS.REWIND) {
    if (ctx.seekNudge) ctx.seekNudge(-1, SEEK_QUICK_STEP_SEC);
    if (osdVisible && ctx.refreshOsdTimer) ctx.refreshOsdTimer();
    return true;
  }
  if (code === REMOTE_KEYS.FAST_FORWARD) {
    if (ctx.seekNudge) ctx.seekNudge(1, SEEK_QUICK_STEP_SEC);
    if (osdVisible && ctx.refreshOsdTimer) ctx.refreshOsdTimer();
    return true;
  }

  // When OSD controls are HIDDEN:
  //   - LEFT / RIGHT => ±15s SEEK ONLY (minimal non-focusable mini seek bar, NO full controls, NO focus change!)
  //   - OK / UP / DOWN => Open full controls & focus Play button
  if (!osdVisible) {
    if (code === REMOTE_KEYS.LEFT) {
      if (ctx.seekNudge) ctx.seekNudge(-1, SEEK_QUICK_STEP_SEC);
      return true;
    }
    if (code === REMOTE_KEYS.RIGHT) {
      if (ctx.seekNudge) ctx.seekNudge(1, SEEK_QUICK_STEP_SEC);
      return true;
    }
    if (code === REMOTE_KEYS.OK || code === REMOTE_KEYS.UP || code === REMOTE_KEYS.DOWN) {
      if (ctx.cancelMiniSeek) ctx.cancelMiniSeek();
      if (ctx.showOsd) ctx.showOsd();
      if (ctx.focusPlay) ctx.focusPlay();
      return true;
    }
    return false;
  }

  // When OSD controls are VISIBLE and focus is on horizontal timeline (#p-seek-track):
  //   - LEFT / RIGHT => ±60s debounced accumulated seek (+60s -> +120s -> +180s) while keeping OSD open
  if (ctx.isSeekTrackFocused && ctx.isSeekTrackFocused() && (code === REMOTE_KEYS.LEFT || code === REMOTE_KEYS.RIGHT)) {
    if (ctx.seekNudge) ctx.seekNudge(code === REMOTE_KEYS.RIGHT ? 1 : -1, SEEK_TIMELINE_STEP_SEC);
    if (ctx.refreshOsdTimer) ctx.refreshOsdTimer();
    return true;
  }

  // Otherwise let standard OSD spatial navigation handle LEFT/RIGHT/UP/DOWN/OK between buttons
  return false;
}
