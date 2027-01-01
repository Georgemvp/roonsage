import { apiGet, apiPost, mediaUrl } from './api.js';
import { t, lang } from './i18n.js';
import { $, esc, cover, toast, failed, isPhone, openSheet, closeSheet } from './ui.js';
import { startLive, isLive } from './live.js';
import { haptic, syncNativeNowPlaying } from './native-bridge.js';
import { DEVICE, deviceZone, deviceTrack, deviceNextTrack, devicePlay, deviceControl, deviceSeek, deviceVolume, onDevice } from './device.js';

const KEY = 'roonsage_zone';
let zones = [], playing = new Map(), connected = false, zoneID = '', drawn = '', likeThis = () => {}, polledAt = 0;
let favKey = '', favOn = false;
let whisper = { trackKey: '', text: '', openKey: '' };
/// Someone is dragging the volume or has the list of zones open: leave the bar alone.
let busyHands = false;
let asking = null, misses = 0, roonState = '', nativeLive = false;
let whisperTimer = null;
const listeners = new Set();
try { zoneID = localStorage.getItem(KEY) || ''; } catch (_) { /* session only */ }

const ICONS = {
  previous: 'M6 5h2v14H6zM20 5v14L9 12z', next: 'M16 5h2v14h-2zM4 5v14l11-7z',
  play: 'M7 4v16l13-8z', pause: 'M6 5h4v14H6zM14 5h4v14h-4z',
  heart: 'M12 20S4 15 4 9.3A4.3 4.3 0 0 1 12 7a4.3 4.3 0 0 1 8 2.3C20 15 12 20 12 20z',
  note: 'M4 5h16v11H9.5L5 20v-4H4z',
  spark: 'M12 3l1.9 5.1L19 10l-5.1 1.9L12 17l-1.9-5.1L5 10l5.1-1.9z',
  zone: 'M4 9v6h4l5 4V5L8 9zM16.5 8.5a5 5 0 0 1 0 7',
};
const icon = (name) => `<svg class="ico-fill" viewBox="0 0 24 24" aria-hidden="true"><path d="${ICONS[name]}"/></svg>`;

/// This device is always there; Roon's zones only while Roon is.
const here = () => zoneID === DEVICE;
const ready = () => here() || connected;
const zone = () => (here() ? deviceZone() : zones.find(z => z.id === zoneID));
const track = () => (here() ? deviceTrack() : playing.get(zoneID));
const askedAt = () => (here() ? performance.now() : polledAt);
export const zoneName = () => zone()?.name || '';
export const canPlay = () => ready() && Boolean(zone());
export const zoneList = () => [...zones, deviceZone()];
/// For what the server starts by itself: it can't make a browser play.
export const roonZones = () => zones;
export const upNext = () => (here() ? deviceNextTrack() : (track()?.up_next || null));

/// The next track and the one after it, for /api/dj/host: with both the server prepares the next story ahead of time.
export function addUpcoming(q) {
  const put = (name, tr) => {
    if (!tr?.title) return;
    if (tr.rating_key) q.set(name, tr.rating_key);
    for (const field of ['title', 'artist', 'album']) if (tr[field]) q.set(`${name}_${field}`, tr[field]);
  };
  const next = upNext();
  if (!next?.title) return;
  put('next', next);
  put('after_next', here() ? deviceNextTrack(2) : track()?.after_next);
}

const trackKeyOf = (np) => (np ? `${np.zone_id || zoneID}|${np.artist || ''}|${np.title || ''}` : '');

export function setRoonWhisper(text, trackObj = null) {
  const key = trackObj ? trackKeyOf(trackObj) : trackKeyOf(track());
  whisper.trackKey = key;
  whisper.text = String(text || '').trim();
  drawn = '';
  draw();
}

function whisperEnabled() {
  try {
    if (localStorage.getItem('roonsage_stage_whisper') === 'no') return false;
    const v = localStorage.getItem('roonsage_stage_voice') || 'auto';
    return v !== 'off';
  } catch (_) { return true; }
}

function scheduleWhisperFetch(np) {
  clearTimeout(whisperTimer);
  const stageOpen = Boolean($('#stage')?.open);
  if (stageOpen || !np?.title || !whisperEnabled()) return;
  const key = trackKeyOf(np);
  if (whisper.trackKey === key && whisper.text) return;
  whisperTimer = setTimeout(async () => {
    if ($('#stage')?.open || !whisperEnabled()) return;
    const cur = track();
    if (!cur?.title || trackKeyOf(cur) !== key) return;
    try {
      const style = localStorage.getItem('roonsage_stage_voice') || 'auto';
      if (style === 'off') return;
      const q = new URLSearchParams({ style, lang: lang(), zone: cur.zone_id || zoneID || 'default' });
      if (cur.rating_key) q.set('key', cur.rating_key);
      if (cur.title) q.set('title', cur.title);
      if (cur.artist) q.set('artist', cur.artist);
      if (cur.album) q.set('album', cur.album);
      addUpcoming(q);
      const d = await apiGet(`/api/dj/host?${q}`);
      if (trackKeyOf(track()) !== key) return;
      const lineText = d?.cards?.[0]?.text || d?.text || '';
      if (lineText) {
        whisper.trackKey = key;
        whisper.text = lineText;
        drawn = '';
        draw();
      }
    } catch (_) { /* optional whisper only */ }
  }, 1500);
}

/// What the chosen zone does. `polledAt` belongs to `track.position`: the server is only asked now and then.
export const nowPlaying = () => ({ connected: ready(), zone: zone(), track: track(), on: zone()?.state === 'playing', polledAt: askedAt() });
export function onRoon(fn) { listeners.add(fn); return () => listeners.delete(fn); }
export function chooseZone(id) { choose(id); drawn = ''; draw(); }
export const control = (action) => { haptic('light'); return here() ? deviceControl(action) : command('/api/roon/control', { action }); };
export const seek = (seconds) => (here() ? deviceSeek(seconds) : command('/api/roon/seek', { how: 'absolute', seconds }));
export const setVolume = (how, value) => (here() ? deviceVolume(how, value) : command('/api/roon/volume', { how, value }));

function choose(id) {
  zoneID = id;
  try { localStorage.setItem(KEY, id); } catch (_) { /* ignore */ }
}

/// Calls that arrive while the answer is on its way wait for that one.
export function refreshRoon() {
  asking ??= ask().finally(() => { asking = null; });
  return asking;
}

/// Something changed just now: an answer that was already on its way may be older than that, so ask once more after it.
function news() {
  if (asking) asking.then(refreshRoon); else refreshRoon();
}

async function ask() {
  try {
    const [all, now] = await Promise.all([apiGet('/api/roon'), apiGet('/api/roon/now')]);
    zones = all.zones || [];
    connected = all.status === 'connected';
    roonState = all.connection_state || (connected ? 'connected' : 'disconnected');
    playing = new Map((now.zones || []).map(z => [z.zone_id, z]));
    polledAt = performance.now();
    misses = 0;
    if (!zone() && zones.length) choose((zones.find(z => z.state === 'playing') || zones[0]).id);
  } catch (_) {
    // One lost answer on a phone's wifi is not a lost Roon.
    misses += 1;
    if (misses > 2) connected = false;
  }
  draw();
}

const artKeyOf = (np) => np?.art_key || np?.album_key || (np?.image_key ? `roon-img::${np.image_key}` : '');

function syncProgress() {
  const bar = $('#roon-bar'), fill = bar?.querySelector('.roon-bar-prog i');
  if (!fill) return;
  const z = zone(), np = track(), on = z?.state === 'playing';
  if (!np?.length) { fill.style.transform = 'scaleX(0)'; return; }
  const pos = (np.position || 0) + (on ? (performance.now() - askedAt()) / 1000 : 0);
  const ratio = Math.max(0, Math.min(1, pos / np.length));
  fill.style.transform = `scaleX(${ratio.toFixed(4)})`;
}

function draw() {
  listeners.forEach(fn => fn());
  const bar = $('#roon-bar'), z = zone(), np = track(), on = z?.state === 'playing';
  const artKey = artKeyOf(np);
  const v = z?.volume;
  const isFav = Boolean(np?.rating_key && np.rating_key === favKey ? favOn : np?.favourite);
  if (np?.rating_key && np.rating_key !== favKey) { favKey = np.rating_key; favOn = Boolean(np?.favourite); }
  const state = JSON.stringify([ready(), zoneID, np?.title, np?.artist, np?.rating_key, artKey, on, v?.value, isFav, whisper.trackKey, whisper.text, whisper.openKey, whisperEnabled(), zoneList().map(x => x.name), roonState, misses > 2]);
  if (state === drawn || busyHands) {
    syncProgress();
    return;
  }
  drawn = state;
  if (np?.title && !here() && ready() && z) {
    nativeLive = true;
    syncNativeNowPlaying({ title: np.title, artist: np.artist, zoneId: z?.id || np.zone_id || zoneID, zoneName: z?.name || '', isPlaying: on, ratingKey: np.rating_key || '' });
  } else if (nativeLive) {
    // Nothing plays in this zone any more: the lock screen and the widget must not keep the last song.
    nativeLive = false;
    window.RoonSageNative?.updateNowPlaying?.(null);
  }
  bar.classList.toggle('playing', Boolean(on));
  bar.classList.toggle('disconnected', !ready() || !z);
  document.body.classList.add('has-roon-bar');
  if (!ready() || !z) {
    // Three different things: the server does not answer, Roon waits for the owner, Roon is simply not there.
    const word = misses > 2 ? t('roon.unreachableShort') : roonState === 'awaiting_authorization' ? t('roon.awaitingShort') : t('roon.disconnectedShort');
    bar.innerHTML = `<div class="np"><span class="cover"></span><div><b>${esc(word)}</b><small>${esc(t('roon.stillWorks'))}</small></div></div>
      <button type="button" class="btn sm" data-use-device>${esc(t('device.use'))}</button>`;
    document.documentElement.style.setProperty('--player-h', `${Math.max(bar.offsetHeight || 36, 36)}px`);
    return;
  }
  const tKey = trackKeyOf(np);
  const hasWhisper = Boolean(whisperEnabled() && whisper.text && whisper.trackKey === tKey);
  const showWhisper = hasWhisper && whisper.openKey === tKey;
  const held = handleOf(bar);
  bar.classList.toggle('has-whisper', showWhisper);
  if (np?.title) scheduleWhisperFetch(np);
  const safeArt = artKey ? encodeURIComponent(artKey).replace(/'/g, '%27') : '';
  const glowStyle = artKey ? `style="background-image:url('${esc(mediaUrl(`/api/art/${safeArt}`))}')"` : '';
  bar.innerHTML = `
    <div class="roon-bar-prog" aria-hidden="true"><i></i></div>
    <div class="roon-bar-glow" ${glowStyle} aria-hidden="true"></div>
    <button class="np" data-np-main aria-label="${esc(t('roon.openStage'))}">
      ${cover(artKey, '', np?.artist)}
      <div><b>${esc(np?.title || t('roon.nothingPlaying'))}</b>
      <small>${esc([np?.artist, z.name].filter(Boolean).join(' · '))}</small></div>
      <span class="np-eq" aria-hidden="true"><i></i><i></i><i></i></span>
    </button>
    <div class="np-buttons">
      ${np?.rating_key ? `<button class="icon-btn wide np-fav${favOn ? ' on' : ''}" data-fav aria-pressed="${favOn}" aria-label="${esc(t('common.favFor', { title: np.title }))}"><svg class="ico" viewBox="0 0 24 24" aria-hidden="true"><path d="${ICONS.heart}"/></svg></button>` : ''}
      <button class="icon-btn wide" data-do="previous" aria-label="${esc(t('roon.prev'))}">${icon('previous')}</button>
      <button class="icon-btn main" data-do="playpause" aria-label="${esc(on ? t('roon.pause') : t('roon.play'))}">${icon(on ? 'pause' : 'play')}</button>
      <button class="icon-btn" data-do="next" aria-label="${esc(t('roon.next'))}">${icon('next')}</button>
      ${np?.rating_key ? `<button class="icon-btn wide" data-like-bar aria-label="${esc(t('roon.mixLike'))}" title="${esc(t('roon.mixLike'))}"><svg class="ico" viewBox="0 0 24 24" aria-hidden="true"><path d="${ICONS.spark}"/></svg></button>` : ''}
      <button class="icon-btn np-mob-zone" data-open aria-label="${esc(t('roon.zoneSheet'))}"><svg class="ico" viewBox="0 0 24 24" aria-hidden="true"><path d="${ICONS.zone}"/></svg></button>
    </div>
    <div class="np-extra">${hasWhisper ? `<button class="icon-btn np-note" data-whisper-toggle aria-expanded="${showWhisper}" aria-controls="roon-whisper" aria-label="${esc(t('roon.djNote'))}" title="${esc(t('roon.djNote'))}"><svg class="ico" viewBox="0 0 24 24" aria-hidden="true"><path d="${ICONS.note}"/></svg></button>` : ''}<a class="icon-btn" href="#speelt" aria-label="${esc(t('stage.open'))}" title="${esc(t('stage.open'))}"><svg class="ico" viewBox="0 0 24 24" aria-hidden="true"><path d="M4 9V4h5M20 9V4h-5M4 15v5h5M20 15v5h-5"/></svg></a>${volume(v)}
      <select aria-label="${esc(t('roon.zone'))}">${zoneList().map(x => `<option value="${esc(x.id)}" ${x.id === zoneID ? 'selected' : ''}>${esc(x.name)}</option>`).join('')}</select>
    </div>
    ${showWhisper ? `<div class="roon-whisper" id="roon-whisper"><button type="button" class="roon-whisper-txt" data-whisper-open><span class="rw-spark" aria-hidden="true">✦</span><span>${esc(whisper.text)}</span></button></div>` : ''}`;
  document.documentElement.style.setProperty('--player-h', `${Math.max(bar.offsetHeight || 72, 64)}px`);
  if (held) bar.querySelector(held)?.focus({ preventScroll: true });
  syncProgress();
}

/// The bar is written anew when something changes; this finds the control again that the keyboard was on.
function handleOf(bar) {
  const el = document.activeElement;
  if (!el || el === bar || !bar.contains(el)) return '';
  const data = [...el.attributes].find(a => a.name.startsWith('data-'));
  return data ? `[${data.name}="${CSS.escape(data.value)}"]` : el.localName;
}

function volume(v) {
  if (!v) return '';
  if (typeof v.value !== 'number') {
    return `<span class="steps"><button class="icon-btn" data-step="-1" aria-label="${esc(t('roon.quieter'))}">−</button><button class="icon-btn" data-step="1" aria-label="${esc(t('roon.louder'))}">+</button></span>`;
  }
  return `<label class="volume"><span>${esc(t('roon.volume'))}</span><input type="range" aria-label="${esc(t('roon.volume'))}" min="${v.min}" max="${v.max}" step="${v.step || 1}" value="${v.value}"></label>`;
}

async function command(path, body) {
  try {
    await apiPost(path, { zone_id: zoneID, ...body });
    setTimeout(refreshRoon, 500);
  } catch (e) { failed(e); }
}

function wire(root) {
  root.onclick = (e) => {
    const b = e.target.closest('button');
    if (!b) return;
    if (b.dataset.do) control(b.dataset.do);
    else if (b.dataset.step) setVolume('relative', Number(b.dataset.step));
    else if ('useDevice' in b.dataset) chooseZone(DEVICE);
    else if ('npMain' in b.dataset) {
      if (isPhone()) location.hash = '#speelt';
      else sheet();
    } else if ('fav' in b.dataset) {
      const np = track();
      if (!np?.rating_key) return;
      haptic('light');
      const prev = favOn;
      const next = !favOn;
      favOn = next; np.favourite = next; drawn = ''; draw();
      apiPost('/api/feedback', { rating_key: np.rating_key, vote: next ? 'up' : 'clear' })
        .then(() => { toast(t(next ? 'roon.favAdded' : 'roon.favRemoved')); })
        .catch((err) => { favOn = prev; np.favourite = prev; drawn = ''; draw(); failed(err); });
    } else if ('likeBar' in b.dataset) {
      const np = track();
      if (np?.rating_key) likeThis(np);
    } else if ('whisperOpen' in b.dataset) {
      location.hash = '#speelt';
    } else if ('whisperToggle' in b.dataset) {
      const key = trackKeyOf(track());
      whisper.openKey = whisper.openKey === key ? '' : key;
      drawn = '';
      draw();
    } else if ('open' in b.dataset) sheet();
    else if ('like' in b.dataset) { closeSheet(); likeThis(track()); }
  };
  root.onchange = (e) => {
    busyHands = false;
    if (e.target.matches('select')) { choose(e.target.value); drawn = ''; draw(); if (root.matches('.sheet-body')) sheet(); }
    if (e.target.matches('input[type=range]')) { setVolume('absolute', Number(e.target.value)); }
  };
}

/// On a phone the song itself is a handle: sideways skips, up opens the listening room.
function wireSwipes(bar) {
  let song = null, x = 0, y = 0, dx = 0, dy = 0, swiped = false;
  const end = (commit) => {
    if (!song) return;
    song.style.transform = '';
    song.style.opacity = '';
    song = null;
    busyHands = false;
    const sideways = Math.abs(dx) > Math.abs(dy);
    if (commit && sideways && Math.abs(dx) > 55 && track()?.title) control(dx < 0 ? 'next' : 'previous');
    else if (commit && !sideways && dy < -35) location.hash = '#speelt';
    // After the click that follows, or a tap would lose the button it was on.
    setTimeout(draw, 350);
  };
  bar.addEventListener('pointerdown', (e) => {
    swiped = false;
    song = e.pointerType !== 'mouse' && e.isPrimary && isPhone() ? e.target.closest('[data-np-main]') : null;
    if (!song) return;
    // The bar must not be written anew under the finger.
    busyHands = true;
    x = e.clientX; y = e.clientY; dx = 0; dy = 0;
  });
  bar.addEventListener('pointermove', (e) => {
    if (!song || !e.isPrimary) return;
    dx = e.clientX - x; dy = e.clientY - y;
    if (Math.hypot(dx, dy) > 10) swiped = true;
    if (Math.abs(dx) <= Math.abs(dy)) return;
    song.style.transform = `translateX(${(dx * 0.5).toFixed(0)}px)`;
    song.style.opacity = String(Math.max(0.35, 1 - Math.abs(dx) / 260));
  });
  // Or the browser takes the swipe for scrolling that rolls on, and swallows the next tap to stop it.
  bar.addEventListener('touchmove', (e) => { if (song && e.cancelable) e.preventDefault(); }, { passive: false });
  bar.addEventListener('pointerup', () => end(true));
  bar.addEventListener('pointercancel', () => end(false));
  // The tap that ends a swipe is not a tap on the song.
  bar.addEventListener('click', (e) => { if (swiped) { swiped = false; e.stopPropagation(); } }, true);
}

function sheet() {
  const z = zone(), np = track();
  if (!z) return;
  const d = openSheet(`<div class="sheet-head">${cover(artKeyOf(np), 'big', np?.artist)}<div><h3>${esc(np?.title || t('roon.nothingPlaying'))}</h3>
    <p class="muted">${esc(np?.artist || '')}${np?.album ? `<br>${esc(np.album)}` : ''}</p></div></div>
    <label class="field">${esc(t('roon.zone'))}<select>${zoneList().map(x => `<option value="${esc(x.id)}" ${x.id === zoneID ? 'selected' : ''}>${esc(x.name)}</option>`).join('')}</select></label>
    ${volume(z.volume)}
    <div class="row"><button class="btn" data-do="previous">${esc(t('roon.prev'))}</button><button class="btn" data-do="playpause">${esc(t('roon.playPause'))}</button><button class="btn" data-do="next">${esc(t('roon.next'))}</button></div>
    <a class="btn" href="#speelt">${esc(t('stage.open'))}</a>
    ${np?.rating_key ? `<button class="btn primary" data-like>✦ ${esc(t('track.mixLike'))}</button>` : ''}<button class="btn" data-close>${esc(t('common.close'))}</button>`);
  wire($('.sheet-body', d));
}

const notReady = () => new Error(connected ? t('roon.pickZone') : t('device.roonOff'));

/// Must reach the player before anything is awaited: Safari only starts it inside the tap.
async function playHere(what, title) {
  const missing = await devicePlay(what);
  toast(missing ? t('device.playingSome', { title, n: missing }) : t('roon.playingIn', { zone: zoneName(), title }));
}

export async function play(what) {
  if (here()) { await playHere(what, what.title); return; }
  if (!canPlay()) throw notReady();
  await apiPost('/api/roon/play', { zone_id: zoneID, ...what });
  toast(t('roon.playingIn', { zone: zoneName(), title: what.title }));
  setTimeout(refreshRoon, 1200);
}

export async function playAlbum(artist, album) {
  if (here()) { await playHere({ artist, album }, album); return; }
  if (!canPlay()) throw notReady();
  await apiPost('/api/roon/play-album', { zone_id: zoneID, artist, album });
  toast(t('roon.playingIn', { zone: zoneName(), title: album }));
  setTimeout(refreshRoon, 1200);
}

let second = null;
/// How old the answer may be: the stream covers changes, but not where somebody jumped to within a song.
const maxAge = () => {
  const stage = Boolean($('#stage')?.open);
  if (isLive()) return stage ? 9000 : 29_000;
  return stage ? 1900 : 4900;
};

export function initRoon(onLike) {
  likeThis = onLike;
  onDevice(() => { if (here()) draw(); });
  const bar = $('#roon-bar');
  wire(bar);
  bar.addEventListener('pointerdown', (e) => { busyHands = e.target.matches('input, select'); });
  bar.addEventListener('focusout', () => { busyHands = false; });
  bar.addEventListener('pointerup', (e) => { if (e.target.matches('input')) busyHands = false; });
  wireSwipes(bar);
  refreshRoon();
  // The stream says when something changed. The queue follows a moment later, hence the second look.
  startLive(() => { news(); clearTimeout(second); second = setTimeout(refreshRoon, 2500); });
  setInterval(() => { if (!document.hidden && performance.now() - polledAt > maxAge()) refreshRoon(); }, 2000);
  setInterval(() => { if (!document.hidden && zone()?.state === 'playing') syncProgress(); }, 1000);
  document.addEventListener('visibilitychange', () => { if (!document.hidden) refreshRoon(); });
}
