import { apiGet, apiPost } from './api.js';
import { t } from './i18n.js';
import { $, esc, num, plural, loading, problem, busy, trackList, toast } from './ui.js';
import { isLite } from './motion.js';
import { play, canPlay, nowPlaying, onRoon } from './roon.js';
import { show } from './mixes.js';

// Observatory 2.0 — inspired by SUB/WAVE (github.com/perminder-klair/subwave, MIT):
// staggered center-to-rim shader entrance, Gaussian nebula + luminous star halo, live listening trail,
// interactive 24-segment Camelot KeyWheel filter, smooth camera fly-to, and synapse neighbour links.

const HUES = [265, 22, 160, 45, 325, 200, 95, 350, 235, 130, 10, 180, 300, 70];
const CAMELOT_KEYS = [
  '1A', '2A', '3A', '4A', '5A', '6A', '7A', '8A', '9A', '10A', '11A', '12A',
  '1B', '2B', '3B', '4B', '5B', '6B', '7B', '8B', '9B', '10B', '11B', '12B',
];
const ENTRANCE_MS = 1070;

let root, sky, ink, gl, map = null, by = 'genre', only = -1, onlyKey = -1;
let view = { x: 0.5, y: 0.5, zoom: 1 }, fly = null;
let live = true, showTrail = true, chosen = -1, neighbours = [], picked = [], loop = null, drawing = false;
let again, frame = 0, indexOf = null, top = [], buffers, wired = false, entranceAt = 0;
let hoverIdx = -1, hoverTimer = null;
const hoverCache = new Map();

try { live = localStorage.getItem('roonsage.map.live') !== '0'; } catch (_) { /* default */ }

export function initGalaxy(el) {
  root = el;
  root.innerHTML = `
    <div class="gx-tools">
      <label class="sr" for="gx-by">${esc(t('gx.colour'))}</label>
      <select id="gx-by">${['genre', 'energy', 'year', 'plays'].map(k => `<option value="${k}">${esc(t(`gx.by.${k}`))}</option>`).join('')}</select>
      <button class="chip" id="gx-live" aria-pressed="${live}">${esc(t('gx.live'))}</button>
      <button class="chip" id="gx-trail" aria-pressed="${showTrail}">${esc(t('gx.trail'))}</button>
      <button class="chip gx-wheel-toggle" id="gx-wheel-toggle" aria-pressed="false">${esc(t('gx.keyWheelToggle'))}</button>
    </div>
    <div class="gx-stage">
      <div class="gx-sky">
        <canvas id="gx-gl"></canvas>
        <canvas id="gx-ink" tabindex="0" role="img" aria-label="${esc(t('search.mapAria'))}"></canvas>
        <div class="gx-hud tr">
          <button type="button" class="icon-btn" id="gx-in" aria-label="${esc(t('gx.in'))}" title="${esc(t('gx.in'))}">+</button>
          <button type="button" class="icon-btn" id="gx-out" aria-label="${esc(t('gx.out'))}" title="${esc(t('gx.out'))}">−</button>
          <button type="button" class="icon-btn" id="gx-reset" aria-label="${esc(t('gx.reset'))}" title="${esc(t('gx.reset'))}">↺</button>
          <button type="button" class="icon-btn" id="gx-now" aria-label="${esc(t('gx.now'))}" title="${esc(t('gx.now'))}">◎</button>
        </div>
        <div class="gx-hud bl">
          <button type="button" class="btn sm ghost" id="gx-lasso" aria-pressed="false">${esc(t('gx.lasso'))}</button>
        </div>
        <div class="gx-tooltip" id="gx-tooltip" hidden></div>
        <p id="gx-note" class="gx-note"></p>
      </div>
      <aside class="gx-wheel-card mob-collapsed" id="gx-wheel-card" hidden></aside>
    </div>
    <p id="gx-counts" class="muted"></p>
    <div id="gx-legend" class="chips"></div>
    <div id="gx-point" class="muted">${esc(t('gx.tap'))}</div>`;
  sky = $('#gx-gl'); ink = $('#gx-ink');
  gl = sky.getContext('webgl', { antialias: true, premultipliedAlpha: true });
  $('#gx-by').onchange = (e) => { by = e.target.value; only = -1; colours(); legend(); draw(); };
  $('#gx-lasso').onclick = () => setLasso($('#gx-lasso').getAttribute('aria-pressed') !== 'true');
  $('#gx-wheel-toggle').onclick = () => {
    const card = $('#gx-wheel-card');
    const collapsed = card.classList.toggle('mob-collapsed');
    $('#gx-wheel-toggle').setAttribute('aria-pressed', String(!collapsed));
  };
  $('#gx-trail').onclick = () => {
    showTrail = !showTrail;
    $('#gx-trail').setAttribute('aria-pressed', String(showTrail));
    draw();
  };
  $('#gx-live').onclick = () => {
    live = !live;
    try { localStorage.setItem('roonsage.map.live', live ? '1' : '0'); } catch (_) { /* visit only */ }
    $('#gx-live').setAttribute('aria-pressed', String(live));
    if (!live && map?.live[chosen]) { chosen = -1; neighbours = []; }
    picked = []; loop = null;
    if (map) { genres(); if (!top.some(x => x.g === only)) only = -1; colours(); legend(); renderKeyWheel(); counts(); draw(); }
  };
  $('#gx-now').onclick = findPlaying;
  $('#gx-in').onclick = () => zoom(1.7);
  $('#gx-out').onclick = () => zoom(1 / 1.7);
  $('#gx-reset').onclick = () => flyTo(0.5, 0.5, 1);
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
    entranceAt = isLite() ? 0 : performance.now();
    genres();
    upload();
    colours();
    legend();
    renderKeyWheel();
    counts();
    draw();
  } catch (e) { $('#gx-note').innerHTML = problem(e); }
}

// MARK: Camelot KeyWheel (SUB/WAVE observatory/panels.tsx)

function arcPath(cx, cy, r0, r1, a0, a1) {
  const x0 = cx + r1 * Math.cos(a0), y0 = cy + r1 * Math.sin(a0);
  const x1 = cx + r1 * Math.cos(a1), y1 = cy + r1 * Math.sin(a1);
  const x2 = cx + r0 * Math.cos(a1), y2 = cy + r0 * Math.sin(a1);
  const x3 = cx + r0 * Math.cos(a0), y3 = cy + r0 * Math.sin(a0);
  return `M${x0.toFixed(1)} ${y0.toFixed(1)} A${r1} ${r1} 0 0 1 ${x1.toFixed(1)} ${y1.toFixed(1)} L${x2.toFixed(1)} ${y2.toFixed(1)} A${r0} ${r0} 0 0 0 ${x3.toFixed(1)} ${y3.toFixed(1)} Z`;
}

function renderKeyWheel() {
  const card = $('#gx-wheel-card');
  if (!card || !map?.key?.length) { if (card) card.hidden = true; return; }
  const tally = new Int32Array(24);
  for (let i = 0; i < map.count; i += 1) {
    if (!shown(i)) continue;
    const k = map.key[i];
    if (k >= 0 && k < 24) tally[k] += 1;
  }
  const max = Math.max(1, ...tally);
  if (tally.every(v => v === 0)) { card.hidden = true; return; }
  card.hidden = false;
  const cx = 130, cy = 130, R0 = 42, R1 = 84, R2 = 122, seg = (Math.PI * 2) / 12;
  const ring = (r0, r1, offset) => Array.from({ length: 12 }, (_, i) => {
    const idx = offset + i, n = tally[idx];
    const a0 = -Math.PI / 2 + (i - 0.5) * seg, a1 = a0 + seg;
    const op = n ? (0.12 + (n / max) * 0.88).toFixed(2) : '0.06';
    const on = onlyKey === idx;
    return `<path data-k="${idx}" d="${arcPath(cx, cy, r0, r1, a0, a1)}" fill="var(--acc)" fill-opacity="${op}" class="kw-seg${on ? ' on' : ''}" tabindex="0" role="button" aria-pressed="${on}" aria-label="${CAMELOT_KEYS[idx]}: ${n}"><title>${CAMELOT_KEYS[idx]} · ${num(n)}</title></path>`;
  }).join('');
  const labels = Array.from({ length: 12 }, (_, i) => {
    const a = -Math.PI / 2 + i * seg;
    return `<text x="${(cx + (R2 + 9) * Math.cos(a)).toFixed(1)}" y="${(cy + (R2 + 9) * Math.sin(a) + 3).toFixed(1)}" text-anchor="middle" class="kw-num">${i + 1}</text>`;
  }).join('');
  const centerTop = onlyKey >= 0 ? CAMELOT_KEYS[onlyKey] : 'KEY';
  const centerSub = onlyKey >= 0 ? num(tally[onlyKey]) : 'WHEEL';
  card.innerHTML = `<div class="kw-head"><b>${esc(t('gx.keyWheel'))}</b>${onlyKey >= 0 ? `<button type="button" class="chip" id="gx-key-clear">${esc(t('gx.keyClear'))}</button>` : ''}</div>
    <svg viewBox="0 0 260 260" class="kw-svg">${ring(R0, R1, 0)}${ring(R1, R2, 12)}${labels}
      <text x="${cx}" y="${cy - 4}" text-anchor="middle" class="kw-c1">${esc(centerTop)}</text>
      <text x="${cx}" y="${cy + 13}" text-anchor="middle" class="kw-c2 mono">${esc(centerSub)}</text>
    </svg>
    <p class="kw-legend">${esc(t('gx.keyLegend'))}</p>`;
  card.onclick = (e) => {
    if (e.target.closest('#gx-key-clear')) { onlyKey = -1; colours(); renderKeyWheel(); draw(); return; }
    const segEl = e.target.closest('[data-k]');
    if (!segEl) return;
    const k = Number(segEl.dataset.k);
    onlyKey = onlyKey === k ? -1 : k;
    colours(); renderKeyWheel(); draw();
  };
}

// MARK: colours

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
  const scale = (v) => rgb(250 - 235 * v, 0.85, light);
  for (let i = 0; i < map.count; i += 1) {
    let c = grey, a = 70;
    if (by === 'genre') { const r = map.genre[i] >= 0 ? ranks[map.genre[i]] : -1; if (r >= 0) { c = rgb(HUES[r], 0.85, light); a = 195; } }
    if (by === 'energy' && map.energy[i] >= 0) { c = scale(map.energy[i] / 100); a = 185; }
    if (by === 'year' && map.year[i]) { c = scale(Math.max(0, Math.min(1, (map.year[i] - from) / (to - from || 1)))); a = 185; }
    if (by === 'plays' && map.plays[i]) { c = scale(Math.min(1, Math.log2(1 + map.plays[i]) / 5)); a = 240; }
    if (only >= 0 && map.genre[i] !== only) a = 14;
    if (onlyKey >= 0 && map.key && map.key[i] !== onlyKey) a = Math.min(a, 16);
    if (!shown(i)) a = 0;
    out.set([c[0], c[1], c[2], a], i * 4);
  }
  map.colour = out;
  if (!gl || !buffers) return;
  gl.bindBuffer(gl.ARRAY_BUFFER, buffers.colour);
  gl.bufferData(gl.ARRAY_BUFFER, out, gl.STATIC_DRAW);
}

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

// MARK: WebGL drawing with staggered center-to-rim entrance + nebula glow (SUB/WAVE ConstellationGalaxy)

const VERTEX = `attribute vec2 p; attribute vec4 c; attribute float d;
uniform vec2 mid; uniform vec2 scale; uniform float size; uniform float elapsed;
varying vec4 v;
void main() {
  float e = clamp((elapsed - d) / 450.0, 0.0, 1.0);
  float ease = 1.0 - pow(1.0 - e, 3.0);
  gl_Position = vec4((p / 4095.0 - mid) * scale * 2.0, 0.0, 1.0);
  gl_PointSize = size * ease;
  v = vec4(c.rgb, c.a * e);
}`;
const FRAGMENT = `precision mediump float; varying vec4 v; uniform float soft; uniform float power;
void main() {
  float d = length(gl_PointCoord - 0.5) * 2.0;
  if (d > 1.0) discard;
  float alpha = soft > 0.5 ? exp(-d * d * 3.8) : max(1.0 - smoothstep(0.45, 0.72, d), pow(max(0.0, 1.0 - d), 2.2) * 0.34);
  gl_FragColor = vec4(v.rgb, v.a * power * alpha);
}`;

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
  const delays = new Float32Array(map.count);
  for (let i = 0; i < map.count; i += 1) {
    points[i * 2] = map.x[i];
    points[i * 2 + 1] = map.y[i];
    // Radial distance from center drives staggered bloom entrance (0..620ms)
    const dx = map.x[i] / 4095 - 0.5, dy = map.y[i] / 4095 - 0.5;
    delays[i] = Math.min(620, Math.hypot(dx, dy) * 900);
  }
  buffers = { position: gl.createBuffer(), colour: gl.createBuffer(), delay: gl.createBuffer() };
  gl.bindBuffer(gl.ARRAY_BUFFER, buffers.position);
  gl.bufferData(gl.ARRAY_BUFFER, points, gl.STATIC_DRAW);
  const p = gl.getAttribLocation(program, 'p'), c = gl.getAttribLocation(program, 'c'), dl = gl.getAttribLocation(program, 'd');
  gl.enableVertexAttribArray(p);
  gl.vertexAttribPointer(p, 2, gl.UNSIGNED_SHORT, false, 0, 0);
  gl.bindBuffer(gl.ARRAY_BUFFER, buffers.delay);
  gl.bufferData(gl.ARRAY_BUFFER, delays, gl.STATIC_DRAW);
  gl.enableVertexAttribArray(dl);
  gl.vertexAttribPointer(dl, 1, gl.FLOAT, false, 0, 0);
  gl.bindBuffer(gl.ARRAY_BUFFER, buffers.colour);
  gl.enableVertexAttribArray(c);
  gl.vertexAttribPointer(c, 4, gl.UNSIGNED_BYTE, true, 0, 0);
  gl.enable(gl.BLEND);
  buffers.at = Object.fromEntries(['mid', 'scale', 'size', 'soft', 'power', 'elapsed'].map(n => [n, gl.getUniformLocation(program, n)]));
}

function shape() {
  const w = ink.clientWidth, h = ink.clientHeight, side = Math.min(w, h) * 0.94 * view.zoom;
  return { w, h, side };
}
const toScreen = (x, y, s = shape()) => [(x - view.x) * s.side + s.w / 2, (view.y - y) * s.side + s.h / 2];
const toMap = (px, py, s = shape()) => [(px - s.w / 2) / s.side + view.x, view.y - (py - s.h / 2) / s.side];

function flyTo(tx, ty, tz) {
  if (isLite()) { view = { x: tx, y: ty, zoom: tz }; fly = null; draw(); return; }
  fly = { from: { ...view }, to: { x: tx, y: ty, zoom: tz }, start: performance.now(), dur: 520 };
  draw();
}

function draw() {
  if (frame) return;
  frame = requestAnimationFrame((now) => {
    frame = 0;
    let keepGoing = false;
    if (fly) {
      const p = Math.min(1, (now - fly.start) / fly.dur);
      const ease = 1 - Math.pow(1 - p, 3);
      view.x = fly.from.x + (fly.to.x - fly.from.x) * ease;
      view.y = fly.from.y + (fly.to.y - fly.from.y) * ease;
      view.zoom = fly.from.zoom * Math.pow(fly.to.zoom / fly.from.zoom, ease);
      if (p < 1) keepGoing = true; else fly = null;
    }
    if (entranceAt && now - entranceAt < ENTRANCE_MS) keepGoing = true;
    else entranceAt = 0;
    if (map?.count && ink.clientWidth) paint(now);
    if (keepGoing) draw();
  });
}

function paint(now = performance.now()) {
  const s = shape(), r = Math.min(2, window.devicePixelRatio || 1);
  for (const c of [sky, ink]) {
    if (c.width !== Math.round(s.w * r) || c.height !== Math.round(s.h * r)) { c.width = Math.round(s.w * r); c.height = Math.round(s.h * r); }
  }
  const g = ink.getContext('2d');
  g.setTransform(r, 0, 0, r, 0, 0);
  g.clearRect(0, 0, s.w, s.h);
  const dot = Math.max(1.6, Math.min(9.5, 1.4 * view.zoom ** 0.55 * (map.count < 5000 ? 2.4 : 1)));
  if (gl && buffers) {
    gl.viewport(0, 0, sky.width, sky.height);
    gl.clearColor(0, 0, 0, 0);
    gl.clear(gl.COLOR_BUFFER_BIT);
    if (dark()) gl.blendFuncSeparate(gl.SRC_ALPHA, gl.ONE, gl.ONE, gl.ONE_MINUS_SRC_ALPHA);
    else gl.blendFuncSeparate(gl.SRC_ALPHA, gl.ONE_MINUS_SRC_ALPHA, gl.ONE, gl.ONE_MINUS_SRC_ALPHA);
    gl.uniform2f(buffers.at.mid, view.x, view.y);
    gl.uniform2f(buffers.at.scale, s.side / s.w, s.side / s.h);
    gl.uniform1f(buffers.at.elapsed, entranceAt ? (now - entranceAt) : 1e8);
    const pass = (size, soft, power) => {
      gl.uniform1f(buffers.at.size, size * r); gl.uniform1f(buffers.at.soft, soft); gl.uniform1f(buffers.at.power, power);
      gl.drawArrays(gl.POINTS, 0, map.count);
    };
    const crowd = Math.min(1, 9000 / map.count);
    const room = dark() ? Math.min(1, (s.side / 640) ** 2) : 1;
    // Soft Gaussian nebula pass + crisp star pass
    pass(Math.min(72, dot * 16), 1, (dark() ? 0.095 : 0.065) * (0.35 + crowd * 0.65) * Math.min(3, view.zoom ** 0.6) * room);
    pass(dot * 1.45, 0, dark() ? 0.68 * Math.sqrt(room) : 0.78);
  } else {
    for (let i = 0; i < map.count; i += 1) {
      const [x, y] = toScreen(map.x[i] / 4095, map.y[i] / 4095, s);
      if (x < 0 || y < 0 || x > s.w || y > s.h) continue;
      const o = i * 4;
      g.fillStyle = `rgba(${map.colour[o]},${map.colour[o + 1]},${map.colour[o + 2]},${map.colour[o + 3] / 255})`;
      g.fillRect(x - dot / 2, y - dot / 2, dot, dot);
    }
  }

  const cs = getComputedStyle(document.documentElement);
  const text = cs.getPropertyValue('--tekst').trim() || '#fff';
  const acc = cs.getPropertyValue('--acc-licht').trim() || '#9488ff';

  // Live listening trail across the star map (oldest -> newest -> onAir)
  const playing = playingIndex();
  if (showTrail && map.trail?.length) {
    const pts = map.trail.map(id => indexOf?.get(id)).filter(i => i != null && i >= 0 && shown(i));
    if (playing >= 0 && pts[pts.length - 1] !== playing) pts.push(playing);
    if (pts.length >= 2) {
      g.save();
      g.lineCap = 'round'; g.lineJoin = 'round';
      for (let k = 1; k < pts.length; k += 1) {
        const [x0, y0] = toScreen(map.x[pts[k - 1]] / 4095, map.y[pts[k - 1]] / 4095, s);
        const [x1, y1] = toScreen(map.x[pts[k]] / 4095, map.y[pts[k]] / 4095, s);
        const alpha = 0.16 + (k / pts.length) * 0.62;
        g.strokeStyle = dark() ? `rgba(52, 211, 153, ${alpha.toFixed(2)})` : `rgba(27, 119, 80, ${alpha.toFixed(2)})`;
        g.lineWidth = 1.2 + (k / pts.length) * 1.4;
        g.beginPath(); g.moveTo(x0, y0); g.lineTo(x1, y1); g.stroke();
      }
      pts.forEach((idx, k) => {
        const [x, y] = toScreen(map.x[idx] / 4095, map.y[idx] / 4095, s);
        g.fillStyle = dark() ? `rgba(52, 211, 153, ${(0.35 + (k / pts.length) * 0.6).toFixed(2)})` : 'rgba(27, 119, 80, .7)';
        g.beginPath(); g.arc(x, y, 2.5 + (k / pts.length) * 1.6, 0, Math.PI * 2); g.fill();
      });
      g.restore();
    }
  }

  // Synapse lines connecting chosen star to its nearest sonic neighbours
  if (chosen >= 0 && neighbours.length) {
    const [cx0, cy0] = toScreen(map.x[chosen] / 4095, map.y[chosen] / 4095, s);
    g.save();
    g.strokeStyle = acc;
    g.lineWidth = 1.25;
    neighbours.forEach((ni, idx) => {
      const [nx, ny] = toScreen(map.x[ni] / 4095, map.y[ni] / 4095, s);
      g.globalAlpha = 0.72 - idx * 0.08;
      g.beginPath(); g.moveTo(cx0, cy0); g.lineTo(nx, ny); g.stroke();
      g.beginPath(); g.arc(nx, ny, 4.2, 0, Math.PI * 2); g.stroke();
    });
    g.restore();
  }

  names(g, s);
  const ring = (i, colour, size) => {
    const [x, y] = toScreen(map.x[i] / 4095, map.y[i] / 4095, s);
    g.strokeStyle = colour; g.lineWidth = 2.5;
    g.beginPath(); g.arc(x, y, size, 0, Math.PI * 2); g.stroke();
  };
  if (playing >= 0) { ring(playing, '#34d399', 9); ring(playing, 'rgba(52,211,153,.4)', 15); }
  if (chosen >= 0) { ring(chosen, text, 10); ring(chosen, acc, 15); }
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
  fly = null;
  const before = toMap(px, py);
  view.zoom = Math.max(0.8, Math.min(60, view.zoom * by_));
  const after = toMap(px, py);
  move(before[0] - after[0], before[1] - after[1]);
}

function move(dx, dy) {
  fly = null;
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
    fly = null;
    ink.setPointerCapture(e.pointerId);
    fingers.set(e.pointerId, at(e));
    moved = 0;
    drawing = fingers.size === 1 && (ink.classList.contains('lasso') || e.shiftKey);
    if (drawing) { picked = []; chosen = -1; neighbours = []; loop = [toMap(...at(e))]; } else loop = null;
    spread = 0;
  };
  ink.onpointermove = (e) => {
    const old = fingers.get(e.pointerId);
    const p = at(e), s = shape();
    if (!old) {
      if (e.pointerType === 'mouse' && map?.count && !drawing) updateHover(p[0], p[1], s);
      return;
    }
    hideHover();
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
  ink.onpointerleave = hideHover;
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

const visible = (i) => shown(i) && (only < 0 || map.genre[i] === only) && (onlyKey < 0 || !map.key || map.key[i] === onlyKey);

function tap(px, py) {
  const s = shape();
  let best = -1, near = 24 ** 2;
  for (let i = 0; i < map.count; i += 1) {
    if (!visible(i)) continue;
    const [x, y] = toScreen(map.x[i] / 4095, map.y[i] / 4095, s), d = (x - px) ** 2 + (y - py) ** 2;
    if (d < near) { near = d; best = i; }
  }
  if (best >= 0) choose(best, { pan: true });
}

const lookUp = async (indexes) => (await apiPost('/api/sonic/tracks', { track_keys: indexes.map(i => map.ids[i]) })).tracks || [];

async function choose(i, { pan = false } = {}) {
  chosen = i; picked = []; loop = null;
  const around = [];
  for (let k = 0; k < map.count; k += 1) if (k !== i && visible(k)) around.push([(map.x[k] - map.x[i]) ** 2 + (map.y[k] - map.y[i]) ** 2, k]);
  around.sort((a, b) => a[0] - b[0]);
  neighbours = around.slice(0, 6).map(a => a[1]);
  if (pan) flyTo(map.x[i] / 4095, map.y[i] / 4095, Math.max(view.zoom, 3.2));
  else draw();
  const box = $('#gx-point');
  try {
    const tracks = await lookUp([i, ...neighbours]);
    if (chosen !== i) return;
    const lead = tracks[0];
    const allKeys = tracks.map(tr => tr.rating_key).filter(Boolean);
    box.innerHTML = `<ol></ol>
      <div class="gx-point-actions">
        ${canPlay() && allKeys.length ? `<button type="button" class="btn primary sm" data-gx-act="play">▶ ${esc(t('gx.playArea'))}</button>` : ''}
        <button type="button" class="btn sm" data-gx-act="mix">✦ ${esc(t('gx.mixAround'))}</button>
      </div>
      <p class="muted gx-near">${esc(t('gx.synapses'))}</p><ol></ol>`;
    const [a, b] = box.querySelectorAll('ol');
    trackList(a, tracks.slice(0, 1));
    trackList(b, tracks.slice(1));
    box.onclick = (e) => {
      const act = e.target.closest('[data-gx-act]');
      if (!act) return;
      if (act.dataset.gxAct === 'play') busy(act, () => play({ title: lead?.title || t('gx.mixTitle'), track_keys: allKeys }));
      else { location.hash = '#maken'; show({ title: lead ? `${lead.artist} — ${lead.title}` : t('gx.mixTitle'), story: '', tracks }); }
    };
  } catch (e) { box.innerHTML = problem(e); }
}

function hideHover() {
  clearTimeout(hoverTimer);
  hoverIdx = -1;
  const tip = $('#gx-tooltip');
  if (tip) tip.hidden = true;
}

function updateHover(px, py, s) {
  let best = -1, near = 16 ** 2;
  for (let i = 0; i < map.count; i += 1) {
    if (!visible(i)) continue;
    const [x, y] = toScreen(map.x[i] / 4095, map.y[i] / 4095, s), d = (x - px) ** 2 + (y - py) ** 2;
    if (d < near) { near = d; best = i; }
  }
  const tip = $('#gx-tooltip');
  if (!tip || best < 0) { hideHover(); return; }
  const left = Math.min(s.w - 230, Math.max(10, px));
  tip.style.left = `${left.toFixed(0)}px`;
  tip.style.top = `${Math.max(24, Math.min(s.h - 24, py)).toFixed(0)}px`;
  tip.hidden = false;
  if (best === hoverIdx) return;
  hoverIdx = best;
  const gName = map.genre[best] >= 0 ? map.genres[map.genre[best]] : '';
  const meta = [gName, map.year[best] || '', map.energy[best] >= 0 ? `${map.energy[best]}%` : ''].filter(Boolean).join(' · ');
  const cached = hoverCache.get(best);
  if (cached) {
    tip.innerHTML = `<b>${esc(cached.title)}</b><small>${esc(cached.artist || meta)}</small>`;
    return;
  }
  tip.innerHTML = `<b>${esc(gName || t('gx.hoverHint'))}</b><small>${esc(meta)}</small>`;
  clearTimeout(hoverTimer);
  const mine = best;
  hoverTimer = setTimeout(async () => {
    try {
      const tr = (await lookUp([mine]))[0];
      if (!tr) return;
      hoverCache.set(mine, tr);
      if (hoverIdx === mine && !tip.hidden) {
        tip.innerHTML = `<b>${esc(tr.title)}</b><small>${esc([tr.artist, meta].filter(Boolean).join(' · '))}</small>`;
      }
    } catch (_) { /* keep basic hover */ }
  }, 180);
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
  picked = all.length > 3000 ? [] : all;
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
  flyTo(map.x[i] / 4095, map.y[i] / 4095, Math.max(view.zoom, 6));
  choose(i);
}
