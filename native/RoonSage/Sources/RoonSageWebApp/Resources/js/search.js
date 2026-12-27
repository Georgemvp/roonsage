import { apiGet, apiPost } from './api.js';
import { t } from './i18n.js';
import { playAlbum } from './roon.js';
import { show } from './mixes.js';
import { $, $$, esc, toast, busy, loading, empty, problem, plural, cover, trackList, trackPicker, segments } from './ui.js';

let root, setMode, plus, minus, start, timer, turn = 0, points = [], recentLoaded = false;

export function initSearch() {
  root = $('#tab-zoeken');
  root.innerHTML = `<h1>${esc(t('search.heading'))}</h1><div id="z-mode"></div>
    <div data-mode="name"><label class="sr" for="z-q">${esc(t('search.label'))}</label>
      <input id="z-q" class="searchbox" type="search" placeholder="${esc(t('search.placeholder'))}"><div id="z-recent"></div></div>
    <form data-mode="sound" class="card" hidden><p class="muted">${esc(t('search.soundDesc'))}</p>
      <label class="sr" for="z-sound">${esc(t('search.soundLabel'))}</label>
      <div class="change"><input id="z-sound" type="text" placeholder="${esc(t('search.soundPlaceholder'))}"><button class="btn primary">${esc(t('search.btn'))}</button></div></form>
    <form data-mode="mix" class="card" hidden><p class="muted">${esc(t('search.mixDesc'))}</p>
      <div class="fields"><div id="z-plus"></div><div id="z-minus"></div></div><button class="btn primary">${esc(t('search.btn'))}</button></form>
    <form data-mode="dj" class="card" hidden><p class="muted">${esc(t('search.djDesc'))}</p>
      <div class="fields"><div id="z-start"></div><label class="field">${esc(t('mix.trackCount'))}<input id="z-count" type="number" inputmode="numeric" min="5" max="50" value="18"></label></div>
      <div class="row"><button class="btn primary">${esc(t('search.djBuild'))}</button><button type="button" class="btn" id="z-next">${esc(t('search.djNext'))}</button></div></form>
    <div data-mode="map" class="card" hidden><p class="muted">${esc(t('search.mapDesc'))}</p>
      <canvas id="z-map" aria-label="${esc(t('search.mapAria'))}"></canvas><div id="z-point" class="muted">${esc(t('search.mapTap'))}</div></div>
    <div id="z-status"></div><ol id="z-list"></ol>`;
  setMode = segments($('#z-mode'), [['name', t('search.mode.name')], ['sound', t('search.mode.sound')], ['mix', t('search.mode.mix')], ['dj', t('search.mode.dj')], ['map', t('search.mode.map')]], 'name', (m) => {
    $$('[data-mode]', root).forEach((el) => { el.hidden = el.dataset.mode !== m; });
    clear();
    if (m === 'name') byName();
    if (m === 'map') loadMap();
  });
  plus = trackPicker($('#z-plus'), { label: t('search.plus'), max: 4 });
  minus = trackPicker($('#z-minus'), { label: t('search.minus'), max: 4 });
  start = trackPicker($('#z-start'), { label: t('search.djStart') });

  $('#z-q').oninput = () => { clearTimeout(timer); timer = setTimeout(byName, 250); };
  $('[data-mode=sound]').onsubmit = (e) => {
    e.preventDefault();
    const query = $('#z-sound').value.trim();
    if (query) find($('[data-mode=sound] button'), () => apiPost('/api/sonic/search', { query, limit: 30 }).then(d => d.tracks));
  };
  $('[data-mode=mix]').onsubmit = (e) => {
    e.preventDefault();
    if (!plus.keys().length) { toast(t('search.needPlus'), { bad: true }); return; }
    find($('[data-mode=mix] .primary'), () => apiPost('/api/sonic/alchemy', { plus: plus.keys(), minus: minus.keys(), limit: 30 }).then(d => d.tracks));
  };
  $('[data-mode=dj]').onsubmit = (e) => {
    e.preventDefault();
    busy($('[data-mode=dj] .primary'), async () => {
      const { tracks } = await apiPost('/api/dj/set', { seed_key: start.keys()[0] || null, track_count: Number($('#z-count').value) || 18 });
      if (!tracks?.length) throw new Error(t('search.noDJData'));
      location.hash = '#maken';
      show({ title: t('search.djTitle', { title: tracks[0].title }), story: t('search.djStory'), tracks });
    });
  };
  $('#z-next').onclick = () => {
    if (!start.keys().length) { toast(t('search.needSeed'), { bad: true }); return; }
    find($('#z-next'), () => apiGet(`/api/dj/live?key=${encodeURIComponent(start.keys()[0])}`).then(d => d.suggestions));
  };
  $('#z-map').onclick = tapMap;
  window.addEventListener('resize', () => { if (points.length) drawMap(); });
}

function clear() { turn += 1; $('#z-status').innerHTML = ''; $('#z-list').innerHTML = ''; }

function results(tracks) {
  const n = tracks?.length || 0;
  $('#z-status').innerHTML = n ? `<p class="muted">${plural(n, t('mix.trackOne'), t('mix.trackMany'))}</p>` : empty(t('common.nothingFound'));
  trackList($('#z-list'), tracks || []);
}

function find(button, work) {
  clear();
  const mine = turn;
  $('#z-status').innerHTML = loading(t('search.searching'));
  busy(button, async () => {
    try { const tracks = await work(); if (mine === turn) results(tracks); } catch (e) { if (mine === turn) $('#z-status').innerHTML = problem(e); }
  });
}

async function byName() {
  const q = $('#z-q').value.trim();
  $('#z-recent').hidden = q.length > 1;
  if (q.length < 2) { clear(); loadRecent(); return; }
  const mine = ++turn;
  try {
    const tracks = await apiGet(`/api/library/search?q=${encodeURIComponent(q)}&limit=60`);
    if (mine === turn) results(tracks);
  } catch (e) { if (mine === turn) $('#z-status').innerHTML = problem(e); }
}

export const loadSearch = () => { if (!recentLoaded) loadRecent(); };

async function loadRecent() {
  if (recentLoaded) return;
  recentLoaded = true;
  const el = $('#z-recent');
  el.innerHTML = loading();
  try {
    const d = await apiGet('/api/listening/recent?limit=24');
    el.innerHTML = `<h2>${esc(t('search.recentHeading'))}</h2><div class="covers small">${(d.artists || []).slice(0, 18).map(a => `<button class="open album" data-q="${esc(a.artist)}">${cover(a.album_key, 'big')}<b>${esc(a.artist)}</b><small>${plural(a.plays, t('search.playOne'), t('search.playMany'))}</small></button>`).join('')}</div>`;
    el.onclick = (e) => { const b = e.target.closest('[data-q]'); if (b) lookUp(b.dataset.q); };
  } catch (e) { recentLoaded = false; el.innerHTML = problem(e); }
}

export function lookUp(q) {
  location.hash = '#zoeken';
  setMode('name');
  $('#z-q').value = q;
  byName();
}

export function withTrack(mode, track) {
  location.hash = '#zoeken';
  setMode(mode);
  (mode === 'dj' ? start : plus).set([track]);
  $(mode === 'dj' ? '#z-next' : '[data-mode=mix] .primary').click();
}

export const albumOf = (tr) => playAlbum(tr.artist, tr.album);

async function loadMap() {
  if (points.length) { drawMap(); return; }
  $('#z-point').innerHTML = loading(t('search.drawingMap'));
  try {
    points = (await apiGet('/api/sonic/music-map?limit=1000')).points || [];
    $('#z-point').textContent = points.length ? t('search.mapTap') : t('search.noMapData');
    drawMap();
  } catch (e) { $('#z-point').innerHTML = problem(e); }
}

function drawMap(chosen) {
  const c = $('#z-map'), w = c.clientWidth, h = c.clientHeight, r = window.devicePixelRatio || 1;
  if (!w) return;
  c.width = w * r; c.height = h * r;
  const g = c.getContext('2d');
  g.scale(r, r);
  for (const p of points) {
    const e = typeof p.energy === 'number' ? p.energy : 0.4;
    g.fillStyle = `hsl(41 ${50 + e * 45}% ${26 + e * 42}%)`;
    g.beginPath(); g.arc(12 + p.x * (w - 24), 12 + (1 - p.y) * (h - 24), p === chosen ? 8 : 3.5, 0, 7); g.fill();
    if (p === chosen) { g.strokeStyle = '#fff'; g.lineWidth = 2; g.stroke(); }
  }
}

function tapMap(e) {
  const c = $('#z-map'), w = c.clientWidth, h = c.clientHeight;
  let best = null, near = 30 ** 2;
  for (const p of points) {
    const d = (12 + p.x * (w - 24) - e.offsetX) ** 2 + (12 + (1 - p.y) * (h - 24) - e.offsetY) ** 2;
    if (d < near) { near = d; best = p; }
  }
  if (!best) return;
  drawMap(best);
  $('#z-point').innerHTML = '<ol></ol>';
  trackList($('#z-point ol'), [best]);
}
