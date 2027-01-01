import { apiPost, mediaUrl } from './api.js';
import { t } from './i18n.js';
import { toast, failed } from './ui.js';

/// "This device": the browser plays the files itself, so there is music without Roon. roon.js shows it as a zone.
export const DEVICE = 'device';
const VOLUME = 'roonsage_volume';
const audio = new Audio();
audio.preload = 'auto';
audio.playsInline = true;
let queue = [], at = 0, loaded = null, small = false, misses = 0, heard = 0, lastTime = 0, lastWall = 0, startedAt = 0, counted = false;
let baseVolume = 1, duckFactor = 1, duckTimer = null;
let onChange = () => {};

/// iOS leaves the volume to the buttons on the phone: setting it there does nothing.
const probe = new Audio();
probe.volume = 0.5;
const hasVolume = probe.volume === 0.5;
try {
  const kept = Number(localStorage.getItem(VOLUME) ?? 1);
  if (hasVolume && kept >= 0 && kept <= 1) { baseVolume = kept; audio.volume = kept; }
} catch (_) { /* session only */ }

const applyVolume = () => {
  if (!hasVolume) return;
  audio.volume = Math.max(0, Math.min(1, baseVolume * duckFactor));
};

export function onDevice(fn) { onChange = fn; }

export const deviceZone = () => ({
  id: DEVICE, name: t('device.name'), state: loaded && !audio.paused ? 'playing' : 'paused',
  volume: hasVolume ? { min: 0, max: 100, step: 1, value: Math.round(baseVolume * 100) } : null,
});

const lengthOf = (tr) => (Number.isFinite(audio.duration) && audio.duration > 0 ? audio.duration : (tr.duration_ms || 0) / 1000);

export function deviceTrack() {
  if (!loaded) return undefined;
  return { ...loaded, zone_id: DEVICE, art_key: loaded.album_key || loaded.rating_key, length: lengthOf(loaded), position: audio.currentTime };
}

export function deviceNextTrack(ahead = 1) {
  const next = queue[at + ahead];
  if (!next) return null;
  return {
    title: next.title || '',
    artist: next.artist || '',
    album: next.album || '',
    rating_key: next.rating_key || null,
    art_key: next.album_key || next.rating_key || null,
  };
}

/// Smoothly dips browser playback volume while the DJ host speaks, without overwriting the saved volume.
export function setDeviceDuck(active) {
  if (!hasVolume) return;
  const target = active ? 0.25 : 1;
  clearInterval(duckTimer);
  duckTimer = null;
  if (Math.abs(duckFactor - target) < 0.01) {
    duckFactor = target;
    applyVolume();
    return;
  }
  const start = duckFactor;
  const steps = 10;
  let stepIdx = 0;
  duckTimer = setInterval(() => {
    stepIdx += 1;
    const p = stepIdx / steps;
    duckFactor = start + (target - start) * p;
    applyVolume();
    if (stepIdx >= steps) {
      duckFactor = target;
      applyVolume();
      clearInterval(duckTimer);
      duckTimer = null;
    }
  }, 25);
}

/// Safari only lets a player start inside a tap. The tracks still have to be fetched then, so a short silence goes first.
function unlock() {
  if (audio.src) return;
  const wav = new Uint8Array(46);
  const view = new DataView(wav.buffer);
  const text = (pos, s) => [...s].forEach((c, i) => { wav[pos + i] = c.charCodeAt(0); });
  text(0, 'RIFF'); view.setUint32(4, 38, true); text(8, 'WAVEfmt '); view.setUint32(16, 16, true);
  view.setUint16(20, 1, true); view.setUint16(22, 1, true); view.setUint32(24, 8000, true); view.setUint32(28, 16000, true);
  view.setUint16(32, 2, true); view.setUint16(34, 16, true); text(36, 'data'); view.setUint32(40, 2, true);
  const blobUrl = URL.createObjectURL(new Blob([wav], { type: 'audio/wav' }));
  audio.src = blobUrl;
  audio.play().catch(() => {}).finally(() => setTimeout(() => URL.revokeObjectURL(blobUrl), 2000));
}

/// Call it straight from the tap. Gives the number of tracks that have no file here.
export async function devicePlay(what) {
  unlock();
  const answer = await apiPost('/api/player/queue', what);
  if (!answer.tracks?.length) throw new Error(t('device.noFiles'));
  queue = answer.tracks;
  misses = 0;
  load(0);
  return answer.missing || 0;
}

function load(index, asSmall = false) {
  at = index;
  loaded = queue[index];
  small = asSmall;
  heard = 0; lastTime = 0; lastWall = performance.now(); counted = false; startedAt = Math.floor(Date.now() / 1000);
  audio.src = mediaUrl(`/api/audio/${encodeURIComponent(loaded.rating_key)}${small ? '?format=aac' : ''}`);
  start();
  describe();
}

function start() {
  document.dispatchEvent(new Event('device-play'));
  audio.play().catch((e) => {
    if (e.name === 'NotAllowedError') { toast(t('device.tapPlay')); onChange(); }
  });
}

function step(by) {
  const next = at + by;
  if (next >= 0 && next < queue.length) { load(next); return; }
  if (by > 0) { audio.pause(); loaded = null; describe(); onChange(); }
}

export function deviceSeek(seconds) {
  if (!loaded || !Number.isFinite(seconds)) return;
  const dur = lengthOf(loaded);
  const clamped = Math.max(0, dur > 0 ? Math.min(dur, seconds) : seconds);
  try { audio.currentTime = clamped; } catch (_) { return; }
  lastTime = clamped;
  lastWall = performance.now();
  showPosition();
  onChange();
}

export function deviceControl(action) {
  if (!loaded) {
    if (action === 'playpause' && queue.length) load(0);
    return;
  }
  if (action === 'playpause') { if (audio.paused) start(); else audio.pause(); }
  else if (action === 'next') step(1);
  else if (action === 'previous') { if (audio.currentTime > 3 || at === 0) deviceSeek(0); else step(-1); }
}

export function deviceVolume(how, value) {
  const now = baseVolume * 100;
  baseVolume = Math.max(0, Math.min(100, how === 'relative' ? now + value * 5 : value)) / 100;
  applyVolume();
  try { localStorage.setItem(VOLUME, String(baseVolume)); } catch (_) { /* session only */ }
}

export const pauseDevice = () => { if (loaded) audio.pause(); };

function syncMediaState() {
  if (!('mediaSession' in navigator)) return;
  navigator.mediaSession.playbackState = !loaded ? 'none' : (audio.paused ? 'paused' : 'playing');
}

/// The lock screen and the media keys.
function describe() {
  if (!('mediaSession' in navigator)) return;
  if (!loaded) { navigator.mediaSession.metadata = null; syncMediaState(); return; }
  navigator.mediaSession.metadata = new MediaMetadata({
    title: loaded.title, artist: loaded.artist || '', album: loaded.album || '',
    artwork: [{ src: mediaUrl(`/api/art/${encodeURIComponent(loaded.album_key || loaded.rating_key)}?size=512`), sizes: '512x512', type: 'image/jpeg' }],
  });
  syncMediaState();
}

if ('mediaSession' in navigator) {
  const on = (name, fn) => { try { navigator.mediaSession.setActionHandler(name, fn); } catch (_) { /* unknown to this browser */ } };
  on('play', () => { if (loaded) start(); });
  on('pause', pauseDevice);
  on('previoustrack', () => deviceControl('previous'));
  on('nexttrack', () => deviceControl('next'));
  on('seekto', (d) => { if (loaded && typeof d?.seekTime === 'number') deviceSeek(d.seekTime); });
  on('seekbackward', (d) => { if (loaded) deviceSeek(audio.currentTime - (d?.seekOffset || 10)); });
  on('seekforward', (d) => { if (loaded) deviceSeek(audio.currentTime + (d?.seekOffset || 10)); });
}

function showPosition() {
  if (!navigator.mediaSession?.setPositionState || !loaded || !Number.isFinite(audio.duration)) return;
  try {
    navigator.mediaSession.setPositionState({
      duration: audio.duration,
      position: Math.min(audio.currentTime, audio.duration),
      playbackRate: audio.paused ? 0 : (audio.playbackRate || 1),
    });
  } catch (_) { /* a duration that is still changing */ }
}

/// Counts what was really heard (a jump doesn't count) by the rule the server uses: half the track or four minutes.
function countListen() {
  const now = audio.currentTime, passed = now - lastTime, wall = performance.now(), real = (wall - lastWall) / 1000;
  lastTime = now; lastWall = wall;
  if (!loaded || counted) return;
  if (passed > 0 && passed < real + 1) heard += passed;
  if (heard < Math.min(Math.max((lengthOf(loaded) || 240) / 2, 30), 240)) return;
  counted = true;
  apiPost('/api/player/listen', { rating_key: loaded.rating_key, started_at: startedAt }).catch(() => {});
}

audio.addEventListener('timeupdate', countListen);
audio.addEventListener('loadedmetadata', () => { showPosition(); if (loaded) onChange(); });
audio.addEventListener('seeked', () => { showPosition(); if (loaded) onChange(); });
audio.addEventListener('playing', () => { if (loaded) { misses = 0; syncMediaState(); showPosition(); onChange(); } });
audio.addEventListener('pause', () => { if (loaded) { syncMediaState(); onChange(); } });
audio.addEventListener('ended', () => { if (loaded) { syncMediaState(); step(1); } });
audio.addEventListener('error', () => {
  if (!loaded) return;
  // Not every browser knows every format; AAC works everywhere.
  if (!small) { load(at, true); return; }
  misses += 1;
  if (misses >= 3 || at + 1 >= queue.length) {
    loaded = null;
    describe();
    failed(new Error(t('device.failed')));
    onChange();
    return;
  }
  toast(t('device.skipping', { title: loaded.title }), { bad: true });
  step(1);
});
