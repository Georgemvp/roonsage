import { apiGet, apiPost } from './api.js';
import { playAlbum } from './roon.js';
import { show } from './mixes.js';
import { $, $$, esc, toast, busy, loading, empty, problem, plural, cover, trackList, trackPicker, segments } from './ui.js';

let root, setMode, plus, minus, start, timer, turn = 0, points = [], recentLoaded = false;

export function initSearch() {
  root = $('#tab-zoeken');
  root.innerHTML = `<h1>Zoeken</h1><div id="z-mode"></div>
    <div data-mode="name"><label class="sr" for="z-q">Titel, artiest of album</label>
      <input id="z-q" class="searchbox" type="search" placeholder="Titel, artiest of album"><div id="z-recent"></div></div>
    <form data-mode="sound" class="card" hidden><p class="muted">Beschrijf hoe het moet klinken. RoonSage luistert naar de muziek zelf, niet naar titels.</p>
      <label class="sr" for="z-sound">Omschrijving van de klank</label>
      <div class="change"><input id="z-sound" type="text" placeholder="Bijvoorbeeld: dromerige piano, of funk met blazers"><button class="btn primary">Zoek</button></div></form>
    <form data-mode="mix" class="card" hidden><p class="muted">Zoek muziek die klinkt als het ene, en juist niet als het andere.</p>
      <div class="fields"><div id="z-plus"></div><div id="z-minus"></div></div><button class="btn primary">Zoek</button></form>
    <form data-mode="dj" class="card" hidden><p class="muted">Nummers die in tempo en toonsoort soepel in elkaar overlopen.</p>
      <div class="fields"><div id="z-start"></div><label class="field">Aantal nummers<input id="z-count" type="number" inputmode="numeric" min="5" max="50" value="18"></label></div>
      <div class="row"><button class="btn primary">Bouw een set</button><button type="button" class="btn" id="z-next">Wat past hierna?</button></div></form>
    <div data-mode="map" class="card" hidden><p class="muted">Elk punt is een nummer. Wat op elkaar lijkt, ligt dicht bij elkaar; hoe lichter, hoe energieker.</p>
      <canvas id="z-map" aria-label="Kaart van je muziek"></canvas><div id="z-point" class="muted">Tik op een punt.</div></div>
    <div id="z-status"></div><ol id="z-list"></ol>`;
  setMode = segments($('#z-mode'), [['name', 'Op naam'], ['sound', 'Op klank'], ['mix', 'Klinkt als'], ['dj', 'DJ-set'], ['map', 'Kaart']], 'name', (m) => {
    $$('[data-mode]', root).forEach((el) => { el.hidden = el.dataset.mode !== m; });
    clear();
    if (m === 'name') byName();
    if (m === 'map') loadMap();
  });
  plus = trackPicker($('#z-plus'), { label: 'Klinkt als', max: 4 });
  minus = trackPicker($('#z-minus'), { label: 'Maar niet als', max: 4 });
  start = trackPicker($('#z-start'), { label: 'Begin met' });

  $('#z-q').oninput = () => { clearTimeout(timer); timer = setTimeout(byName, 250); };
  $('[data-mode=sound]').onsubmit = (e) => {
    e.preventDefault();
    const query = $('#z-sound').value.trim();
    if (query) find($('[data-mode=sound] button'), () => apiPost('/api/sonic/search', { query, limit: 30 }).then(d => d.tracks));
  };
  $('[data-mode=mix]').onsubmit = (e) => {
    e.preventDefault();
    if (!plus.keys().length) { toast('Kies minstens één nummer bij “Klinkt als”.', { bad: true }); return; }
    find($('[data-mode=mix] .primary'), () => apiPost('/api/sonic/alchemy', { plus: plus.keys(), minus: minus.keys(), limit: 30 }).then(d => d.tracks));
  };
  $('[data-mode=dj]').onsubmit = (e) => {
    e.preventDefault();
    busy($('[data-mode=dj] .primary'), async () => {
      const { tracks } = await apiPost('/api/dj/set', { seed_key: start.keys()[0] || null, track_count: Number($('#z-count').value) || 18 });
      if (!tracks?.length) throw new Error('Er zijn nog geen nummers met een bekend tempo en toonsoort.');
      location.hash = '#maken';
      show({ title: `DJ-set vanaf ${tracks[0].title}`, story: 'Op volgorde van tempo en toonsoort.', tracks });
    });
  };
  $('#z-next').onclick = () => {
    if (!start.keys().length) { toast('Kies eerst het nummer dat nu speelt.', { bad: true }); return; }
    find($('#z-next'), () => apiGet(`/api/dj/live?key=${encodeURIComponent(start.keys()[0])}`).then(d => d.suggestions));
  };
  $('#z-map').onclick = tapMap;
  window.addEventListener('resize', () => { if (points.length) drawMap(); });
}

function clear() { turn += 1; $('#z-status').innerHTML = ''; $('#z-list').innerHTML = ''; }

function results(tracks) {
  const n = tracks?.length || 0;
  $('#z-status').innerHTML = n ? `<p class="muted">${plural(n, 'nummer', 'nummers')}</p>` : empty('Niets gevonden.');
  trackList($('#z-list'), tracks || []);
}

function find(button, work) {
  clear();
  const mine = turn;
  $('#z-status').innerHTML = loading('Zoeken…');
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
    el.innerHTML = `<h2>Veel gedraaid deze maand</h2><div class="covers small">${(d.artists || []).slice(0, 18).map(a => `<button class="open album" data-q="${esc(a.artist)}">${cover(a.album_key, 'big')}<b>${esc(a.artist)}</b><small>${plural(a.plays, 'keer', 'keer')}</small></button>`).join('')}</div>`;
    el.onclick = (e) => { const b = e.target.closest('[data-q]'); if (b) lookUp(b.dataset.q); };
  } catch (e) { recentLoaded = false; el.innerHTML = problem(e); }
}

export function lookUp(q) {
  location.hash = '#zoeken';
  setMode('name');
  $('#z-q').value = q;
  byName();
}

/// Opens a tool with this track filled in.
export function withTrack(mode, track) {
  location.hash = '#zoeken';
  setMode(mode);
  (mode === 'dj' ? start : plus).set([track]);
  $(mode === 'dj' ? '#z-next' : '[data-mode=mix] .primary').click();
}

export const albumOf = (t) => playAlbum(t.artist, t.album);

// MARK: map

async function loadMap() {
  if (points.length) { drawMap(); return; }
  $('#z-point').innerHTML = loading('Kaart tekenen…');
  try {
    points = (await apiGet('/api/sonic/music-map?limit=1000')).points || [];
    $('#z-point').textContent = points.length ? 'Tik op een punt.' : 'Er is nog geen muziek op klank geanalyseerd.';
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
    g.beginPath(); g.arc(12 + p.x * (w - 24), 12 + (1 - p.y) * (h - 24), p === chosen ? 8 : 3.500, 0, 7); g.fill();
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
