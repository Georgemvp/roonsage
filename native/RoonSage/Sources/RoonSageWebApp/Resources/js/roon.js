import { apiGet, apiPost } from './api.js';
import { t } from './i18n.js';
import { $, esc, cover, toast, failed, openSheet, closeSheet } from './ui.js';

const KEY = 'roonsage_zone';
let zones = [], playing = new Map(), connected = false, zoneID = '', drawn = '', likeThis = () => {}, polledAt = 0;
const listeners = new Set();
try { zoneID = localStorage.getItem(KEY) || ''; } catch (_) { /* session only */ }

const ICONS = {
  previous: 'M6 5h2v14H6zM20 5v14L9 12z', next: 'M16 5h2v14h-2zM4 5v14l11-7z',
  play: 'M7 4v16l13-8z', pause: 'M6 5h4v14H6zM14 5h4v14h-4z',
};
const icon = (name) => `<svg class="ico-fill" viewBox="0 0 24 24" aria-hidden="true"><path d="${ICONS[name]}"/></svg>`;

const zone = () => zones.find(z => z.id === zoneID);
export const zoneName = () => zone()?.name || '';
export const canPlay = () => connected && Boolean(zone());
export const zoneList = () => zones;

/// What the chosen zone does. `polledAt` belongs to `track.position`: the server is only asked now and then.
export const nowPlaying = () => ({ connected, zone: zone(), track: playing.get(zoneID), on: zone()?.state === 'playing', polledAt });
export function onRoon(fn) { listeners.add(fn); return () => listeners.delete(fn); }
export function chooseZone(id) { choose(id); drawn = ''; draw(); }
export const control = (action) => command('/api/roon/control', { action });

function choose(id) {
  zoneID = id;
  try { localStorage.setItem(KEY, id); } catch (_) { /* ignore */ }
}

export async function refreshRoon() {
  try {
    const [all, now] = await Promise.all([apiGet('/api/roon'), apiGet('/api/roon/now')]);
    zones = all.zones || [];
    connected = all.status === 'connected';
    playing = new Map((now.zones || []).map(z => [z.zone_id, z]));
    polledAt = performance.now();
    if (!zone() && zones.length) choose((zones.find(z => z.state === 'playing') || zones[0]).id);
  } catch (_) { connected = false; }
  draw();
}

const artKeyOf = (np) => np?.art_key || np?.album_key || (np?.image_key ? `roon-img::${np.image_key}` : '');

function draw() {
  listeners.forEach(fn => fn());
  const bar = $('#roon-bar'), z = zone(), np = playing.get(zoneID), on = z?.state === 'playing';
  const artKey = artKeyOf(np);
  const v = z?.volume;
  const state = JSON.stringify([connected, zoneID, np?.title, np?.artist, artKey, on, v?.value, zones.map(x => x.name)]);
  if (state === drawn || (bar.contains(document.activeElement) && document.activeElement.matches('input, select'))) return;
  drawn = state;
  bar.classList.toggle('playing', Boolean(on));
  document.body.classList.add('has-roon-bar');
  if (!connected || !z) {
    bar.innerHTML = `<div class="np"><span class="cover"></span><div><b>${esc(t('roon.notConnected'))}</b><small>${esc(t('roon.stillWorks'))}</small></div></div>`;
    document.documentElement.style.setProperty('--player-h', `${Math.max(bar.offsetHeight || 68, 68)}px`);
    return;
  }
  const glowStyle = artKey ? `style="background-image:url('/api/art/${encodeURIComponent(artKey)}')"` : '';
  bar.innerHTML = `
    <div class="roon-bar-glow" ${glowStyle} aria-hidden="true"></div>
    <button class="np" data-open aria-label="${esc(t('roon.zoneAndVolume'))}">
      ${cover(artKey, '', np?.artist)}
      <div><b>${esc(np?.title || t('roon.nothingPlaying'))}</b>
      <small>${esc([np?.artist, z.name].filter(Boolean).join(' · '))}</small></div>
      <span class="np-eq" aria-hidden="true"><i></i><i></i><i></i></span>
    </button>
    <div class="np-buttons">
      <button class="icon-btn wide" data-do="previous" aria-label="${esc(t('roon.prev'))}">${icon('previous')}</button>
      <button class="icon-btn main" data-do="playpause" aria-label="${esc(on ? t('roon.pause') : t('roon.play'))}">${icon(on ? 'pause' : 'play')}</button>
      <button class="icon-btn wide" data-do="next" aria-label="${esc(t('roon.next'))}">${icon('next')}</button>
    </div>
    <div class="np-extra"><a class="icon-btn" href="#speelt" aria-label="${esc(t('stage.open'))}" title="${esc(t('stage.open'))}"><svg class="ico" viewBox="0 0 24 24" aria-hidden="true"><path d="M4 9V4h5M20 9V4h-5M4 15v5h5M20 15v5h-5"/></svg></a>${volume(v)}
      <select aria-label="${esc(t('roon.zone'))}">${zones.map(x => `<option value="${esc(x.id)}" ${x.id === zoneID ? 'selected' : ''}>${esc(x.name)}</option>`).join('')}</select>
    </div>`;
}

function volume(v) {
  if (!v) return '';
  if (typeof v.value !== 'number') {
    return `<span class="steps"><button class="icon-btn" data-step="-1" aria-label="${esc(t('roon.quieter'))}">−</button><button class="icon-btn" data-step="1" aria-label="${esc(t('roon.louder'))}">+</button></span>`;
  }
  return `<label class="volume"><span>${esc(t('roon.volume'))}</span><input type="range" min="${v.min}" max="${v.max}" step="${v.step || 1}" value="${v.value}"></label>`;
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
    if (b.dataset.do) command('/api/roon/control', { action: b.dataset.do });
    else if (b.dataset.step) command('/api/roon/volume', { how: 'relative', value: Number(b.dataset.step) });
    else if ('open' in b.dataset) sheet();
    else if ('like' in b.dataset) { closeSheet(); likeThis(playing.get(zoneID)); }
  };
  root.onchange = (e) => {
    if (e.target.matches('select')) { choose(e.target.value); e.target.blur(); drawn = ''; draw(); if (root.matches('.sheet-body')) sheet(); }
    if (e.target.matches('input[type=range]')) { command('/api/roon/volume', { how: 'absolute', value: Number(e.target.value) }); e.target.blur(); }
  };
}

function sheet() {
  const z = zone(), np = playing.get(zoneID);
  if (!z) return;
  const d = openSheet(`<div class="sheet-head">${cover(artKeyOf(np), 'big', np?.artist)}<div><h3>${esc(np?.title || t('roon.nothingPlaying'))}</h3>
    <p class="muted">${esc(np?.artist || '')}${np?.album ? `<br>${esc(np.album)}` : ''}</p></div></div>
    <label class="field">${esc(t('roon.zone'))}<select>${zones.map(x => `<option value="${esc(x.id)}" ${x.id === zoneID ? 'selected' : ''}>${esc(x.name)}</option>`).join('')}</select></label>
    ${volume(z.volume)}
    <div class="row"><button class="btn" data-do="previous">${esc(t('roon.prev'))}</button><button class="btn" data-do="playpause">${esc(t('roon.playPause'))}</button><button class="btn" data-do="next">${esc(t('roon.next'))}</button></div>
    <a class="btn" href="#speelt">${esc(t('stage.open'))}</a>
    ${np?.rating_key ? `<button class="btn primary" data-like>✦ ${esc(t('track.mixLike'))}</button>` : ''}<button class="btn" data-close>${esc(t('common.close'))}</button>`);
  wire($('.sheet-body', d));
}

export async function play(what) {
  if (!canPlay()) throw new Error(connected ? t('roon.pickZone') : `${t('roon.notConnected')}.`);
  await apiPost('/api/roon/play', { zone_id: zoneID, ...what });
  toast(t('roon.playingIn', { zone: zoneName(), title: what.title }));
  setTimeout(refreshRoon, 1200);
}

export async function playAlbum(artist, album) {
  if (!canPlay()) throw new Error(connected ? t('roon.pickZone') : `${t('roon.notConnected')}.`);
  await apiPost('/api/roon/play-album', { zone_id: zoneID, artist, album });
  toast(t('roon.playingIn', { zone: zoneName(), title: album }));
  setTimeout(refreshRoon, 1200);
}

export function initRoon(onLike) {
  likeThis = onLike;
  wire($('#roon-bar'));
  refreshRoon();
  setInterval(() => { if (!document.hidden) refreshRoon(); }, 5000);
  document.addEventListener('visibilitychange', () => { if (!document.hidden) refreshRoon(); });
}
