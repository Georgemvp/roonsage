import { apiGet, apiPost } from './api.js';
import { t } from './i18n.js';
import { playAlbum } from './roon.js';
import { show } from './mixes.js';
import { $, $$, esc, toast, busy, loading, empty, problem, plural, cover, trackList, trackPicker, segments } from './ui.js';

let root, setMode, plus, minus, start, timer, turn = 0, points = [], selectedPoint = null, recentLoaded = false;

export function initSearch() {
  root = $('#tab-zoeken');
  root.innerHTML = `
    <div class="ai-hero">
      <div class="ai-hero-top">
        <div>
          <h1 class="ai-hero-title">${esc(t('search.heading'))}</h1>
          <div class="ai-context-strip"><span class="pill accent">✦ CLAP 512-dim Neural Audio</span></div>
        </div>
        <div id="z-mode"></div>
      </div>

      <form data-mode="sound" class="ai-prompt-box">
        <p class="muted" style="font-size:13.5px">${esc(t('search.soundDesc'))}</p>
        <label class="sr" for="z-sound">${esc(t('search.soundLabel'))}</label>
        <div class="change">
          <input id="z-sound" type="text" placeholder="${esc(t('search.soundPlaceholder'))}" autocomplete="off">
          <button class="btn primary">${esc(t('search.btn'))}</button>
        </div>
        <div class="chips" id="z-sound-chips"></div>
      </form>

      <div data-mode="name" hidden>
        <label class="sr" for="z-q">${esc(t('search.label'))}</label>
        <input id="z-q" type="search" placeholder="${esc(t('search.placeholder'))}">
      </div>

      <form data-mode="mix" hidden style="display:grid;gap:14px">
        <p class="muted">${esc(t('search.mixDesc'))}</p>
        <div class="fields"><div id="z-plus"></div><div id="z-minus"></div></div>
        <button class="btn primary" style="justify-self:start">${esc(t('search.btn'))}</button>
      </form>

      <form data-mode="dj" hidden style="display:grid;gap:14px">
        <p class="muted">${esc(t('search.djDesc'))}</p>
        <div class="fields"><div id="z-start"></div><label class="field">${esc(t('mix.trackCount'))}<input id="z-count" type="number" inputmode="numeric" min="5" max="50" value="18"></label></div>
        <div class="row"><button class="btn primary">${esc(t('search.djBuild'))}</button><button type="button" class="btn" id="z-next">${esc(t('search.djNext'))}</button></div>
      </form>

      <div data-mode="map" hidden>
        <p class="muted">${esc(t('search.mapDesc'))}</p>
      </div>
    </div>

    <div data-mode="map" class="card" hidden>
      <canvas id="z-map" aria-label="${esc(t('search.mapAria'))}"></canvas>
      <div id="z-point" class="muted">${esc(t('search.mapTap'))}</div>
    </div>
    <div id="z-recent" hidden></div>
    <div id="z-status"></div>
    <ol id="z-list"></ol>`;

  const soundChips = [t('search.chip1'), t('search.chip2'), t('search.chip3'), t('search.chip4'), t('search.chip5')];
  $('#z-sound-chips').innerHTML = soundChips.map((c, i) => `<button type="button" class="chip" data-sc="${i}">${esc(c)}</button>`).join('');
  $('#z-sound-chips').onclick = (e) => {
    const b = e.target.closest('[data-sc]');
    if (!b) return;
    $('#z-sound').value = soundChips[Number(b.dataset.sc)];
    $('[data-mode=sound]').requestSubmit();
  };

  setMode = segments($('#z-mode'), [
    ['sound', t('search.mode.sound')],
    ['name', t('search.mode.name')],
    ['mix', t('search.mode.mix')],
    ['dj', t('search.mode.dj')],
    ['map', t('search.mode.map')],
  ], 'sound', (m) => {
    $$('[data-mode]', root).forEach((el) => { el.hidden = el.dataset.mode !== m; });
    $('#z-recent').hidden = m !== 'name' || $('#z-q').value.trim().length > 1;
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
    if (query) find($('[data-mode=sound] button.primary'), () => apiPost('/api/sonic/search', { query, limit: 30 }).then(d => d.tracks));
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
  window.addEventListener('resize', () => { if (points.length) drawMap(selectedPoint); });
  window.addEventListener('roonsage:theme', () => { if (points.length) drawMap(selectedPoint); });
}

function clear() { turn += 1; $('#z-status').innerHTML = ''; $('#z-list').innerHTML = ''; }

function results(tracks) {
  const n = tracks?.length || 0;
  $('#z-status').innerHTML = n ? `<p class="muted mono" style="font-size:12px">${plural(n, t('mix.trackOne'), t('mix.trackMany'))}</p>` : empty(t('common.nothingFound'));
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

export const loadSearch = () => {
  if (!recentLoaded) loadRecent();
  if (!$('[data-mode=map]', root).hidden && points.length) drawMap(selectedPoint);
};

async function loadRecent() {
  if (recentLoaded) return;
  recentLoaded = true;
  const el = $('#z-recent');
  el.innerHTML = loading();
  try {
    const d = await apiGet('/api/listening/recent?limit=24');
    el.innerHTML = `<div class="section-head" style="margin-bottom:12px"><h2>${esc(t('search.recentHeading'))}</h2></div>
      <div class="covers small">${(d.artists || []).slice(0, 18).map(a => `<article class="album artist-card"><button class="open" data-q="${esc(a.artist)}">${cover(a.album_key, 'big circle', a.artist)}<b>${esc(a.artist)}</b><small>${plural(a.plays, t('search.playOne'), t('search.playMany'))}</small></button></article>`).join('')}</div>`;
    el.onclick = (e) => { const b = e.target.closest('[data-q]'); if (b) lookUp(b.dataset.q); };
  } catch (e) { recentLoaded = false; el.innerHTML = problem(e); }
}

export function lookUp(q) {
  location.hash = '#zoeken';
  setMode('name');
  $('#z-q').value = q;
  byName();
}

export function searchSound(q) {
  location.hash = '#zoeken';
  setMode('sound');
  $('#z-sound').value = q;
  $('[data-mode=sound]').requestSubmit();
}

export function withTrack(mode, track) {
  location.hash = '#zoeken';
  setMode(mode);
  (mode === 'dj' ? start : plus).set([track]);
  $(mode === 'dj' ? '#z-next' : '[data-mode=mix] .primary').click();
}

export const albumOf = (tr) => playAlbum(tr.artist, tr.album);

async function loadMap() {
  if (points.length) { drawMap(selectedPoint); return; }
  $('#z-point').innerHTML = loading(t('search.drawingMap'));
  try {
    points = (await apiGet('/api/sonic/music-map?limit=1000')).points || [];
    $('#z-point').textContent = points.length ? t('search.mapTap') : t('search.noMapData');
    drawMap(selectedPoint);
  } catch (e) { $('#z-point').innerHTML = problem(e); }
}

function drawMap(chosen) {
  const c = $('#z-map'), w = c.clientWidth, h = c.clientHeight, r = window.devicePixelRatio || 1;
  if (!w) return;
  c.width = w * r; c.height = h * r;
  const g = c.getContext('2d');
  g.scale(r, r);
  const cs = getComputedStyle(document.documentElement);
  const bg = cs.getPropertyValue('--map-bg').trim() || '#0d0c13';
  const grid = cs.getPropertyValue('--map-grid').trim() || 'rgba(200,196,214,.08)';
  const acc = cs.getPropertyValue('--acc').trim() || '#7b6cf6';
  const accLight = cs.getPropertyValue('--acc-licht').trim() || '#9488ff';
  const ok = cs.getPropertyValue('--ok').trim() || '#34d399';
  const text = cs.getPropertyValue('--tekst').trim() || '#ffffff';

  g.fillStyle = bg;
  g.fillRect(0, 0, w, h);

  // Subtle radar grid
  g.strokeStyle = grid;
  g.lineWidth = 1;
  for (let i = 1; i < 4; i += 1) {
    g.beginPath(); g.moveTo(0, (h / 4) * i); g.lineTo(w, (h / 4) * i); g.stroke();
    g.beginPath(); g.moveTo((w / 4) * i, 0); g.lineTo((w / 4) * i, h); g.stroke();
  }

  for (const p of points) {
    const e = typeof p.energy === 'number' ? Math.max(0, Math.min(1, p.energy)) : 0.45;
    const x = 16 + p.x * (w - 32), y = 16 + (1 - p.y) * (h - 32);
    if (p === chosen) continue;
    g.globalAlpha = 0.45 + e * 0.5;
    g.fillStyle = e > 0.72 ? accLight : (e > 0.4 ? acc : ok);
    g.beginPath(); g.arc(x, y, 2.8 + e * 2.1, 0, Math.PI * 2); g.fill();
  }
  g.globalAlpha = 1;
  if (chosen) {
    const x = 16 + chosen.x * (w - 32), y = 16 + (1 - chosen.y) * (h - 32);
    const halo = g.createRadialGradient(x, y, 3, x, y, 24);
    halo.addColorStop(0, accLight);
    halo.addColorStop(1, 'transparent');
    g.fillStyle = halo;
    g.beginPath(); g.arc(x, y, 24, 0, Math.PI * 2); g.fill();
    g.fillStyle = text;
    g.beginPath(); g.arc(x, y, 6.5, 0, Math.PI * 2); g.fill();
  }
}

function tapMap(e) {
  const c = $('#z-map'), w = c.clientWidth, h = c.clientHeight;
  let best = null, near = 30 ** 2;
  for (const p of points) {
    const d = (16 + p.x * (w - 32) - e.offsetX) ** 2 + (16 + (1 - p.y) * (h - 32) - e.offsetY) ** 2;
    if (d < near) { near = d; best = p; }
  }
  if (!best) return;
  selectedPoint = best;
  drawMap(best);
  $('#z-point').innerHTML = '<ol></ol>';
  trackList($('#z-point ol'), [best]);
}
