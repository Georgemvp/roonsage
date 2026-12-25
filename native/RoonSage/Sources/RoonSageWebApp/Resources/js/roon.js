import { apiGet, apiPost } from './api.js';
import { $, esc, cover, toast, failed, openSheet, closeSheet } from './ui.js';

const KEY = 'roonsage_zone';
let zones = [], playing = new Map(), connected = false, zoneID = '', drawn = '', likeThis = () => {};
try { zoneID = localStorage.getItem(KEY) || ''; } catch (_) { /* the choice then lasts until the page closes */ }

const ICONS = {
  previous: 'M6 5h2v14H6zM20 5v14L9 12z', next: 'M16 5h2v14h-2zM4 5v14l11-7z',
  play: 'M7 4v16l13-8z', pause: 'M6 5h4v14H6zM14 5h4v14h-4z',
};
const icon = (name) => `<svg viewBox="0 0 24 24"><path d="${ICONS[name]}"/></svg>`;

const zone = () => zones.find(z => z.id === zoneID);
export const zoneName = () => zone()?.name || '';
export const canPlay = () => connected && Boolean(zone());

function choose(id) {
  zoneID = id;
  try { localStorage.setItem(KEY, id); } catch (_) { /* see above */ }
}

export async function refreshRoon() {
  try {
    const [all, now] = await Promise.all([apiGet('/api/roon'), apiGet('/api/roon/now')]);
    zones = all.zones || [];
    connected = all.status === 'connected';
    playing = new Map((now.zones || []).map(z => [z.zone_id, z]));
    if (!zone() && zones.length) choose((zones.find(z => z.state === 'playing') || zones[0]).id);
  } catch (_) { connected = false; }
  draw();
}

function draw() {
  const bar = $('#roon-bar'), z = zone(), np = playing.get(zoneID), on = z?.state === 'playing';
  const v = z?.volume;
  const state = JSON.stringify([connected, zoneID, np?.title, np?.artist, on, v?.value, zones.map(x => x.name)]);
  if (state === drawn || bar.contains(document.activeElement) && document.activeElement.matches('input, select')) return;
  drawn = state;
  if (!connected || !z) {
    bar.innerHTML = '<div class="np"><span class="cover"></span><div><b>Roon is niet verbonden</b><small>Mixen maken en bewaren werkt gewoon.</small></div></div>';
    return;
  }
  bar.innerHTML = `
    <button class="np" data-open aria-label="Zone en volume">${cover(np?.album_key)}<div><b>${esc(np?.title || 'Er speelt niets')}</b>
      <small>${esc([np?.artist, z.name].filter(Boolean).join(' · '))}</small></div></button>
    <div class="np-buttons">
      <button class="icon wide" data-do="previous" aria-label="Vorige">${icon('previous')}</button>
      <button class="icon main" data-do="playpause" aria-label="${on ? 'Pauze' : 'Afspelen'}">${icon(on ? 'pause' : 'play')}</button>
      <button class="icon wide" data-do="next" aria-label="Volgende">${icon('next')}</button>
    </div>
    <div class="np-extra">${volume(v)}
      <select aria-label="Zone">${zones.map(x => `<option value="${esc(x.id)}" ${x.id === zoneID ? 'selected' : ''}>${esc(x.name)}</option>`).join('')}</select>
    </div>`;
}

function volume(v) {
  if (!v) return '';
  if (typeof v.value !== 'number') {
    return '<span class="steps"><button class="icon" data-step="-1" aria-label="Zachter">−</button><button class="icon" data-step="1" aria-label="Harder">+</button></span>';
  }
  return `<label class="volume"><span>Volume</span><input type="range" min="${v.min}" max="${v.max}" step="${v.step || 1}" value="${v.value}"></label>`;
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
  const d = openSheet(`<div class="sheet-head">${cover(np?.album_key, 'big')}<div><h3>${esc(np?.title || 'Er speelt niets')}</h3>
    <p class="muted">${esc(np?.artist || '')}${np?.album ? `<br>${esc(np.album)}` : ''}</p></div></div>
    <label class="field">Zone<select>${zones.map(x => `<option value="${esc(x.id)}" ${x.id === zoneID ? 'selected' : ''}>${esc(x.name)}</option>`).join('')}</select></label>
    ${volume(z.volume)}
    <div class="row"><button class="btn" data-do="previous">Vorige</button><button class="btn" data-do="playpause">Afspelen of pauze</button><button class="btn" data-do="next">Volgende</button></div>
    ${np?.rating_key ? '<button class="btn primary" data-like>Maak een mix zoals dit nummer</button>' : ''}<button class="btn" data-close>Sluiten</button>`);
  wire($('.sheet-body', d));
}

/// Plays a saved playlist by its title, or loose tracks, in the zone that is chosen.
export async function play(what) {
  if (!canPlay()) throw new Error(connected ? 'Kies eerst een zone.' : 'Roon is niet verbonden.');
  await apiPost('/api/roon/play', { zone_id: zoneID, ...what });
  toast(`Speelt in ${zoneName()}: ${what.title}`);
  setTimeout(refreshRoon, 1200);
}

export async function playAlbum(artist, album) {
  if (!canPlay()) throw new Error(connected ? 'Kies eerst een zone.' : 'Roon is niet verbonden.');
  await apiPost('/api/roon/play-album', { zone_id: zoneID, artist, album });
  toast(`Speelt in ${zoneName()}: ${album}`);
  setTimeout(refreshRoon, 1200);
}

export function initRoon(onLike) {
  likeThis = onLike;
  wire($('#roon-bar'));
  refreshRoon();
  setInterval(() => { if (!document.hidden) refreshRoon(); }, 5000);
  document.addEventListener('visibilitychange', () => { if (!document.hidden) refreshRoon(); });
}
