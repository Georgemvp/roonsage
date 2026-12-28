import { apiGet, apiPost } from './api.js';
import { t } from './i18n.js';
import { $, esc, num, plural, loading, problem, busy, trackList, toast } from './ui.js';
import { play, canPlay, nowPlaying, onRoon } from './roon.js';
import { show } from './mixes.js';

// The library as a sky: every song a dot, what sounds alike close together. Seeing a library as glowing clouds with the
// genres written in them comes from SUB/WAVE (github.com/perminder-klair/subwave, MIT).

const HUES = [265, 22, 160, 45, 325, 200, 95, 350, 235, 130, 10, 180, 300, 70];
let root, sky, ink, gl, map = null, by = 'genre', only = -1, view = { x: 0.5, y: 0.5, zoom: 1 };
let live = true, chosen = -1, picked = [], loop = null, drawing = false, again, frame = 0, indexOf = null, top = [], buffers, wired = false;

try { live = localStorage.getItem('roonsage.map.live') !== '0'; } catch (_) { /* no storage: show everything */ }

export function initGalaxy(el) {
  root = el;
  root.innerHTML = `
    <div class="gx-tools">
      <label class="sr" for="gx-by">${esc(t('gx.colour'))}</label>
      <select id="gx-by">${['genre', 'energy', 'year', 'plays'].map(k => `<option value="${k}">${esc(t(`gx.by.${k}`))}</option>`).join('')}</select>
      <button class="btn sm" id="gx-lasso" aria-pressed="false">${esc(t('gx.lasso'))}</button>
      <button class="chip" id="gx-live" aria-pressed="${live}">${esc(t('gx.live'))}</button>
      <button class="btn sm" id="gx-now">${esc(t('gx.now'))}</button>
      <span class="gx-gap"></span>
      <button class="icon-btn" id="gx-in" aria-label="${esc(t('gx.in'))}">+</button>
      <button class="icon-btn" id="gx-out" aria-label="${esc(t('gx.out'))}">−</button>
      <button class="btn sm" id="gx-reset">${esc(t('gx.reset'))}</button>
    </div>
    <div class="gx-sky"><canvas id="gx-gl"></canvas><canvas id="gx-ink" tabindex="0" role="img" aria-label="${esc(t('search.mapAria'))}"></canvas><p id="gx-note" class="gx-note"></p></div>
    <p id="gx-counts" class="muted"></p>
    <div id="gx-legend" class="chips"></div>
    <div id="gx-point" class="muted">${esc(t('gx.tap'))}</div>`;
  sky = $('#gx-gl'); ink = $('#gx-ink');
  gl = sky.getContext('webgl', { antialias: true, premultipliedAlpha: true });
  $('#gx-by').onchange = (e) => { by = e.target.value; only = -1; colours(); legend(); draw(); };
  $('#gx-lasso').onclick = () => setLasso($('#gx-lasso').getAttribute('aria-pressed') !== 'true');
  $('#gx-live').onclick = () => {
    live = !live;
    try { localStorage.setItem('roonsage.map.live', live ? '1' : '0'); } catch (_) { /* only for this visit */ }
    $('#gx-live').setAttribute('aria-pressed', String(live));
    if (!live && map?.live[chosen]) chosen = -1;
    picked = []; loop = null;
    if (map) { genres(); if (!top.some(x => x.g === only)) only = -1; colours(); legend(); counts(); draw(); }
  };
  $('#gx-now').onclick = findPlaying;
  $('#gx-in').onclick = () => zoom(1.7);
  $('#gx-out').onclick = () => zoom(1 / 1.7);
  $('#gx-reset').onclick = () => { view = { x: 0.5, y: 0.5, zoom: 1 }; draw(); };
  $('#gx-legend').onclick = (e) => {
    const b = e.target.closest('[data-g]');
    if (!b) return;
    only = only === Number(b.dataset.g) ? -1 : Number(b.dataset.g);
    colours(); legend(); draw();
  };
}

export async function loadGalaxy() {
  clearTimeout(again);
  if (!wired) {
    wired = true;
    wire();
    new ResizeObserver(() => draw()).observe(ink);
    window.addEventListener('roonsage:theme', () => { if (map) { colours(); draw(); } });
    onRoon(() => { if (map && ink.offsetParent) draw(); });
  }
  if (map?.count) { draw(); return; }
  $('#gx-note').innerHTML = loading(t('search.drawingMap'));
  try {
    const d = await apiGet('/api/sonic/galaxy');
    if (!d.count) {
      $('#gx-note').innerHTML = d.building ? loading(t('gx.building')) : esc(t('search.noMapData'));
      if (d.building) again = setTimeout(() => { if (ink.offsetParent) loadGalaxy(); }, 8000);
      return;
    }
    $('#gx-note').textContent = '';
    map = d;
    indexOf = new Map(d.ids.map((id, i) => [id, i]));
    genres();
    upload();
    colours();
    legend();
    counts();
    draw();
  } catch (e) { $('#gx-note').innerHTML = problem(e); }
}

// MARK: colours

/// The largest genres get a colour and a name, the name where most of their songs are.
function genres() {
  const counts = new Array(map.genres.length).fill(0);
  map.genre.forEach((g, i) => { if (g >= 0 && shown(i)) counts[g] += 1; });
  top = counts.map((n, g) => ({ g, n })).sort((a, b) => b.n - a.n).slice(0, HUES.length).filter(x => x.n > 0);
  const cells = 28;
  for (const x of top) {
    const grid = new Uint32Array(cells * cells);
    for (let i = 0; i < map.count; i += 1) if (map.genre[i] === x.g && shown(i)) grid[Math.min(cells - 1, (map.y[i] * cells) >> 12) * cells + Math.min(cells - 1, (map.x[i] * cells) >> 12)] += 1;
    let best = 0;
    for (let c = 1; c < grid.length; c += 1) if (grid[c] > grid[best]) best = c;
    x.x = ((best % cells) + 0.5) / cells;
    x.y = (Math.floor(best / cells) + 0.5) / cells;
  }
}

const shown = (i) => live || !map.live[i];
const dark = () => document.documentElement.getAttribute('data-modus') !== 'licht';
const rank = (g) => top.findIndex(x => x.g === g);
const hue = (r) => `hsl(${HUES[r]} ${dark() ? '85% 68%' : '70% 42%'})`;

function rgb(h, s, l) {
  const a = s * Math.min(l, 1 - l), f = (n) => { const k = (n + h / 30) % 12; return l - a * Math.max(-1, Math.min(k - 3, 9 - k, 1)); };
  return [f(0) * 255, f(8) * 255, f(4) * 255];
}

const years = () => { const v = map.year.filter(Boolean).sort((a, b) => a - b); return [v[Math.floor(v.length * 0.02)] || 1960, v[Math.floor(v.length * 0.98)] || 2025]; };

function colours() {
  if (!map) return;
  const out = new Uint8Array(map.count * 4), light = dark() ? 0.66 : 0.42, grey = dark() ? [120, 116, 140] : [150, 146, 168];
  const [from, to] = years(), ranks = map.genres.map((_, g) => rank(g));
  const scale = (v) => rgb(250 - 235 * v, 0.85, light);      // from blue by green to red
  for (let i = 0; i < map.count; i += 1) {
    let c = grey, a = 70;
    if (by === 'genre') { const r = map.genre[i] >= 0 ? ranks[map.genre[i]] : -1; if (r >= 0) { c = rgb(HUES[r], 0.85, light); a = 190; } }
    if (by === 'energy' && map.energy[i] >= 0) { c = scale(map.energy[i] / 100); a = 180; }
    if (by === 'year' && map.year[i]) { c = scale(Math.max(0, Math.min(1, (map.year[i] - from) / (to - from || 1)))); a = 180; }
    if (by === 'plays' && map.plays[i]) { c = scale(Math.min(1, Math.log2(1 + map.plays[i]) / 5)); a = 240; }
    if (only >= 0 && map.genre[i] !== only) a = 14;
    if (!shown(i)) a = 0;
    out.set([c[0], c[1], c[2], a], i * 4);
  }
  map.colour = out;
  if (!gl) return;
  gl.bindBuffer(gl.ARRAY_BUFFER, buffers.colour);
  gl.bufferData(gl.ARRAY_BUFFER, out, gl.STATIC_DRAW);
}

/// One dot per song, while a song on three albums was analysed three times: say both.
function counts() {
  const dots = live ? map.count : map.live.filter(v => !v).length;
  $('#gx-counts').textContent = t('gx.counts', { dots: num(dots), analysed: num(map.analysed), total: num(map.total) });
}

function legend() {
  const el = $('#gx-legend');
  if (by === 'genre') {
    el.innerHTML = top.map((x, r) => `<button class="chip" data-g="${x.g}" aria-pressed="${only === x.g}"><i class="gx-dot" style="background:${hue(r)}"></i>${esc(map.genres[x.g])} <small>${num(x.n)}</small></button>`).join('');
    return;
  }
  const [from, to] = years();
  const ends = { energy: [t('gx.calm'), t('gx.wild')], year: [from, to], plays: [t('gx.once'), t('gx.often')] }[by];
  el.innerHTML = `<span class="gx-scale"><span>${esc(ends[0])}</span><i></i><span>${esc(ends[1])}</span></span>`;
}

// MARK: drawing

const VERTEX = `attribute vec2 p; attribute vec4 c; uniform vec2 mid; uniform vec2 scale; uniform float size; varying vec4 v;
void main() { gl_Position = vec4((p / 4095.0 - mid) * scale * 2.0, 0.0, 1.0); gl_PointSize = size; v = c; }`;
const FRAGMENT = `precision mediump float; varying vec4 v; uniform float soft; uniform float power;
void main() { float d = length(gl_PointCoord - 0.5) * 2.0; if (d > 1.0) discard; gl_FragColor = vec4(v.rgb, v.a * power * (soft > 0.5 ? (1.0 - d) * (1.0 - d) : smoothstep(1.0, 0.55, d))); }`;

function upload() {
  if (!gl) return;
  const program = gl.createProgram();
  for (const [kind, code] of [[gl.VERTEX_SHADER, VERTEX], [gl.FRAGMENT_SHADER, FRAGMENT]]) {
    const s = gl.createShader(kind);
    gl.shaderSource(s, code); gl.compileShader(s); gl.attachShader(program, s);
  }
  gl.linkProgram(program);
  if (!gl.getProgramParameter(program, gl.LINK_STATUS)) { gl = null; return; }
  gl.useProgram(program);
  const points = new Uint16Array(map.count * 2);
  for (let i = 0; i < map.count; i += 1) { points[i * 2] = map.x[i]; points[i * 2 + 1] = map.y[i]; }
  buffers = { position: gl.createBuffer(), colour: gl.createBuffer() };
  gl.bindBuffer(gl.ARRAY_BUFFER, buffers.position);
  gl.bufferData(gl.ARRAY_BUFFER, points, gl.STATIC_DRAW);
  const p = gl.getAttribLocation(program, 'p'), c = gl.getAttribLocation(program, 'c');
  gl.enableVertexAttribArray(p);
  gl.vertexAttribPointer(p, 2, gl.UNSIGNED_SHORT, false, 0, 0);
  gl.bindBuffer(gl.ARRAY_BUFFER, buffers.colour);
  gl.enableVertexAttribArray(c);
  gl.vertexAttribPointer(c, 4, gl.UNSIGNED_BYTE, true, 0, 0);
  gl.enable(gl.BLEND);
  buffers.at = Object.fromEntries(['mid', 'scale', 'size', 'soft', 'power'].map(n => [n, gl.getUniformLocation(program, n)]));
}

/// The map is square; the window is not. The short side fits, so nothing is stretched.
function shape() {
  const w = ink.clientWidth, h = ink.clientHeight, side = Math.min(w, h) * 0.94 * view.zoom;
  return { w, h, side };
}
const toScreen = (x, y, s = shape()) => [(x - view.x) * s.side + s.w / 2, (view.y - y) * s.side + s.h / 2];
const toMap = (px, py, s = shape()) => [(px - s.w / 2) / s.side + view.x, view.y - (py - s.h / 2) / s.side];

function draw() {
  if (frame) return;
  frame = requestAnimationFrame(() => { frame = 0; if (map?.count && ink.clientWidth) paint(); });
}

function paint() {
  const s = shape(), r = Math.min(2, window.devicePixelRatio || 1);
  for (const c of [sky, ink]) {
    if (c.width !== Math.round(s.w * r) || c.height !== Math.round(s.h * r)) { c.width = Math.round(s.w * r); c.height = Math.round(s.h * r); }
  }
  const g = ink.getContext('2d');
  g.setTransform(r, 0, 0, r, 0, 0);
  g.clearRect(0, 0, s.w, s.h);
  const dot = Math.max(1.5, Math.min(9, 1.35 * view.zoom ** 0.55 * (map.count < 5000 ? 2.4 : 1)));
  if (gl) {
    gl.viewport(0, 0, sky.width, sky.height);
    gl.clearColor(0, 0, 0, 0);
    gl.clear(gl.COLOR_BUFFER_BIT);
    // Light adds up on a dark sky; on a light page it would only turn white.
    if (dark()) gl.blendFuncSeparate(gl.SRC_ALPHA, gl.ONE, gl.ONE, gl.ONE_MINUS_SRC_ALPHA);
    else gl.blendFuncSeparate(gl.SRC_ALPHA, gl.ONE_MINUS_SRC_ALPHA, gl.ONE, gl.ONE_MINUS_SRC_ALPHA);
    gl.uniform2f(buffers.at.mid, view.x, view.y);
    gl.uniform2f(buffers.at.scale, s.side / s.w, s.side / s.h);
    const pass = (size, soft, power) => {
      gl.uniform1f(buffers.at.size, size * r); gl.uniform1f(buffers.at.soft, soft); gl.uniform1f(buffers.at.power, power);
      gl.drawArrays(gl.POINTS, 0, map.count);
    };
    const crowd = Math.min(1, 9000 / map.count);
    // The same songs on a small screen lie on top of each other: less light each, or it all turns white.
    const room = dark() ? Math.min(1, (s.side / 640) ** 2) : 1;
    pass(Math.min(64, dot * 15), 1, (dark() ? 0.085 : 0.06) * (0.35 + crowd * 0.65) * Math.min(3, view.zoom ** 0.6) * room);
    pass(dot, 0, dark() ? 0.62 * Math.sqrt(room) : 0.75);
  } else {
    for (let i = 0; i < map.count; i += 1) {
      const [x, y] = toScreen(map.x[i] / 4095, map.y[i] / 4095, s);
      if (x < 0 || y < 0 || x > s.w || y > s.h) continue;
      const o = i * 4;
      g.fillStyle = `rgba(${map.colour[o]},${map.colour[o + 1]},${map.colour[o + 2]},${map.colour[o + 3] / 255})`;
      g.fillRect(x - dot / 2, y - dot / 2, dot, dot);
    }
  }
  names(g, s);
  const ring = (i, colour, size) => {
    const [x, y] = toScreen(map.x[i] / 4095, map.y[i] / 4095, s);
    g.strokeStyle = colour; g.lineWidth = 2.5;
    g.beginPath(); g.arc(x, y, size, 0, Math.PI * 2); g.stroke();
  };
  const text = getComputedStyle(document.documentElement).getPropertyValue('--tekst').trim() || '#fff';
  const playing = playingIndex();
  if (playing >= 0) { ring(playing, '#34d399', 9); ring(playing, 'rgba(52,211,153,.4)', 15); }
  if (chosen >= 0) ring(chosen, text, 10);
  if (picked.length) {
    const size = picked.length > 400 ? 1.1 : 2.6;
    g.fillStyle = text;
    for (const i of picked) { const [x, y] = toScreen(map.x[i] / 4095, map.y[i] / 4095, s); g.beginPath(); g.arc(x, y, size, 0, Math.PI * 2); g.fill(); }
  }
  if (loop?.length) {
    g.strokeStyle = text; g.lineWidth = 2; g.setLineDash([6, 5]); g.fillStyle = 'rgba(148,136,255,.16)';
    g.beginPath();
    loop.forEach(([mx, my], n) => { const [x, y] = toScreen(mx, my, s); if (n) g.lineTo(x, y); else g.moveTo(x, y); });
    g.closePath(); g.fill(); g.stroke(); g.setLineDash([]);
  }
}

function names(g, s) {
  if (by !== 'genre') return;
  const taken = [];
  g.textAlign = 'center'; g.textBaseline = 'middle';
  top.forEach((x, r) => {
    if (only >= 0 && x.g !== only) return;
    let [px, py] = toScreen(x.x, x.y, s);
    const size = Math.max(12, Math.min(26, 11 + Math.sqrt(x.n / map.count) * 26)), name = map.genres[x.g];
    if (px < 0 || py < 0 || px > s.w || py > s.h) return;
    g.font = `600 ${size}px Jost, system-ui, sans-serif`;
    const w = g.measureText(name).width / 2 + 6, h = size * 0.75;
    px = Math.max(w, Math.min(s.w - w, px));
    if (taken.some(b => Math.abs(b[0] - px) < b[2] + w && Math.abs(b[1] - py) < b[3] + h)) return;
    taken.push([px, py, w, h]);
    g.lineWidth = 4; g.lineJoin = 'round';
    g.strokeStyle = dark() ? 'rgba(8,8,14,.85)' : 'rgba(255,255,255,.9)';
    g.strokeText(name, px, py);
    g.fillStyle = hue(r);
    g.fillText(name, px, py);
  });
}

// MARK: moving and choosing

function zoom(by_, px = ink.clientWidth / 2, py = ink.clientHeight / 2) {
  const before = toMap(px, py);
  view.zoom = Math.max(0.8, Math.min(60, view.zoom * by_));
  const after = toMap(px, py);
  move(before[0] - after[0], before[1] - after[1]);
}

function move(dx, dy) {
  view.x = Math.max(0, Math.min(1, view.x + dx));
  view.y = Math.max(0, Math.min(1, view.y + dy));
  draw();
}

function setLasso(on) {
  $('#gx-lasso').setAttribute('aria-pressed', String(on));
  ink.classList.toggle('lasso', on);
  if (on) $('#gx-point').textContent = t('gx.lassoHint');
}

function wire() {
  const fingers = new Map();
  let moved = 0, spread = 0;
  const at = (e) => { const b = ink.getBoundingClientRect(); return [e.clientX - b.left, e.clientY - b.top]; };
  ink.onpointerdown = (e) => {
    if (!map?.count) return;
    ink.setPointerCapture(e.pointerId);
    fingers.set(e.pointerId, at(e));
    moved = 0;
    drawing = fingers.size === 1 && (ink.classList.contains('lasso') || e.shiftKey);
    if (drawing) { picked = []; chosen = -1; loop = [toMap(...at(e))]; } else loop = null;
    spread = 0;
  };
  ink.onpointermove = (e) => {
    const old = fingers.get(e.pointerId);
    if (!old) return;
    const p = at(e), s = shape();
    fingers.set(e.pointerId, p);
    moved += Math.hypot(p[0] - old[0], p[1] - old[1]);
    if (drawing) { loop.push(toMap(...p)); draw(); return; }
    if (fingers.size === 2) {
      const [a, b] = [...fingers.values()], d = Math.hypot(a[0] - b[0], a[1] - b[1]);
      if (spread) zoom(d / spread, (a[0] + b[0]) / 2, (a[1] + b[1]) / 2);
      spread = d;
    }
    move((old[0] - p[0]) / s.side / fingers.size, (p[1] - old[1]) / s.side / fingers.size);
  };
  const up = (e) => {
    if (!fingers.delete(e.pointerId)) return;
    spread = 0;
    if (drawing) { drawing = false; lassoed(); return; }
    if (e.type === 'pointerup' && moved < 8 && !fingers.size) tap(...at(e));
  };
  ink.onpointerup = up;
  ink.onpointercancel = up;
  ink.addEventListener('wheel', (e) => { e.preventDefault(); zoom(Math.exp(-e.deltaY * (e.ctrlKey ? 0.012 : 0.0022)), ...at(e)); }, { passive: false });
  ink.onkeydown = (e) => {
    const step = 0.08 / view.zoom;
    const go = { ArrowLeft: [-step, 0], ArrowRight: [step, 0], ArrowUp: [0, step], ArrowDown: [0, -step] }[e.key];
    if (go) { e.preventDefault(); move(...go); }
    if (e.key === '+' || e.key === '=') zoom(1.5);
    if (e.key === '-') zoom(1 / 1.5);
  };
}

const visible = (i) => shown(i) && (only < 0 || map.genre[i] === only);

function tap(px, py) {
  const s = shape();
  let best = -1, near = 24 ** 2;
  for (let i = 0; i < map.count; i += 1) {
    if (!visible(i)) continue;
    const [x, y] = toScreen(map.x[i] / 4095, map.y[i] / 4095, s), d = (x - px) ** 2 + (y - py) ** 2;
    if (d < near) { near = d; best = i; }
  }
  if (best >= 0) choose(best);
}

const lookUp = async (indexes) => (await apiPost('/api/sonic/tracks', { track_keys: indexes.map(i => map.ids[i]) })).tracks || [];

async function choose(i) {
  chosen = i; picked = []; loop = null;
  draw();
  const box = $('#gx-point');
  try {
    // The dot itself and the songs around it.
    const around = [];
    for (let k = 0; k < map.count; k += 1) if (k !== i && visible(k)) around.push([(map.x[k] - map.x[i]) ** 2 + (map.y[k] - map.y[i]) ** 2, k]);
    around.sort((a, b) => a[0] - b[0]);
    const tracks = await lookUp([i, ...around.slice(0, 5).map(a => a[1])]);
    if (chosen !== i) return;
    box.innerHTML = `<ol></ol><p class="muted gx-near">${esc(t('gx.near'))}</p><ol></ol>`;
    const [a, b] = box.querySelectorAll('ol');
    trackList(a, tracks.slice(0, 1));
    trackList(b, tracks.slice(1));
  } catch (e) { box.innerHTML = problem(e); }
}

function inside(x, y, poly) {
  let hit = false;
  for (let i = 0, j = poly.length - 1; i < poly.length; j = i, i += 1) {
    const [xi, yi] = poly[i], [xj, yj] = poly[j];
    if ((yi > y) !== (yj > y) && x < ((xj - xi) * (y - yi)) / (yj - yi) + xi) hit = !hit;
  }
  return hit;
}

function lassoed() {
  picked = [];
  const poly = loop;
  if (poly.length > 5) for (let i = 0; i < map.count; i += 1) if (visible(i) && inside(map.x[i] / 4095, map.y[i] / 4095, poly)) picked.push(i);
  const all = picked, box = $('#gx-point');
  setLasso(false);
  if (all.length < 5) { loop = null; picked = []; draw(); box.textContent = t('gx.tooFew'); return; }
  picked = all.length > 3000 ? [] : all;      // the outline says enough for a large area
  draw();
  const named = {};
  all.forEach((i) => { if (map.genre[i] >= 0) named[map.genre[i]] = (named[map.genre[i]] || 0) + 1; });
  const genre = Object.entries(named).sort((a, b) => b[1] - a[1]).slice(0, 2).map(([g]) => map.genres[g]).join(' & ');
  box.innerHTML = `<div class="gx-area"><div><b>${esc(plural(all.length, t('mix.trackOne'), t('mix.trackMany')))}</b>${genre ? `<small>${esc(genre)}</small>` : ''}</div>
    <div class="row"><button class="btn primary" data-a="mix">${esc(t('gx.makeMix'))}</button>${canPlay() ? `<button class="btn" data-a="play">${esc(t('gx.playNow'))}</button>` : ''}</div></div>`;
  box.onclick = (e) => {
    const b = e.target.closest('[data-a]');
    if (!b) return;
    busy(b, async () => {
      // A handful from the whole area, put in an order that runs well.
      const pool = [...all].sort(() => Math.random() - 0.5).slice(0, 1500).map(i => map.ids[i]);
      const { tracks } = await apiPost('/api/dj/set', { track_keys: pool, track_count: 25 });
      if (!tracks?.length) throw new Error(t('search.noDJData'));
      const title = genre ? t('gx.mixTitleGenre', { genre }) : t('gx.mixTitle');
      if (b.dataset.a === 'play') { await play({ title, track_keys: tracks.map(x => x.rating_key) }); return; }
      location.hash = '#maken';
      show({ title, story: t('gx.mixStory', { n: num(all.length) }), tracks });
    });
  };
}

function playingIndex() {
  const id = nowPlaying().track?.rating_key;
  return id && indexOf?.has(id) && shown(indexOf.get(id)) ? indexOf.get(id) : -1;
}

function findPlaying() {
  if (!map?.count) return;
  const i = playingIndex();
  if (i < 0) { toast(t('gx.notHere')); return; }
  view = { x: map.x[i] / 4095, y: map.y[i] / 4095, zoom: Math.max(view.zoom, 6) };
  choose(i);
}
