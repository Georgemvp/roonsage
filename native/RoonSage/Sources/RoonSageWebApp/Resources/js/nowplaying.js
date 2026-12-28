import { apiGet, apiPost } from './api.js';
import { t, lang } from './i18n.js';
import { $, $$, esc } from './ui.js';
import { nowPlaying, onRoon, refreshRoon, chooseZone, zoneList, control } from './roon.js';

// The full screen "now playing" page, with lyrics that move along. The idea of a listening screen with several looks
// (record player, retro display) comes from SUB/WAVE (github.com/perminder-klair/subwave, MIT).

const LOOKS = ['cover', 'vinyl', 'retro'];
const VOICES = ['off', 'facts', 'warm', 'expert', 'night'];
const still = matchMedia('(prefers-reduced-motion: reduce)');

const pref = (key, allowed) => {
  try { const v = localStorage.getItem(`roonsage_stage_${key}`); if (allowed.includes(v)) return v; } catch (_) { /* default */ }
  return allowed[0];
};
const keep = (key, v) => { try { localStorage.setItem(`roonsage_stage_${key}`, v); } catch (_) { /* session only */ } };

let el, stop, poll, frame, idle, lock;
let look = pref('look', LOOKS), voice = pref('voice', ['facts', ...VOICES]), aloud = pref('aloud', ['no', 'yes']) === 'yes';
let track = null, last = null, lines = [], line = -1, base = { at: 0, position: 0 }, turn = 0;

const same = (a, b) => Boolean(a && b) && a.title === b.title && a.artist === b.artist && a.zone_id === b.zone_id;
const clock = (s) => `${Math.floor(s / 60)}:${String(Math.floor(s % 60)).padStart(2, '0')}`;

export function openStage() {
  el = $('#stage');
  if (el.open) return;
  build();
  el.showModal();
  $('.st-lyrics').focus({ preventScroll: true });
  track = null;
  stop = onRoon(update);
  update();
  refreshRoon();
  poll = setInterval(() => { if (!document.hidden) refreshRoon(); }, 2000);
  frame = requestAnimationFrame(tick);
  wake();
  awake();
}

export function closeStage() {
  if (!el?.open) return;
  stop?.();
  clearInterval(poll);
  clearTimeout(idle);
  cancelAnimationFrame(frame);
  window.speechSynthesis?.cancel();
  lock?.release().catch(() => {});
  lock = null;
  if (document.fullscreenElement) document.exitFullscreen().catch(() => {});
  el.close();
}

const leave = () => { location.hash = '#maken'; };

/// Keeps a tablet from going dark. Browsers allow it only over https.
async function awake() {
  try { lock = await navigator.wakeLock?.request('screen'); } catch (_) { lock = null; }
}
document.addEventListener('visibilitychange', () => { if (!document.hidden && el?.open) awake(); });

/// The buttons step aside when nobody touches the screen.
function wake() {
  el.classList.remove('idle');
  clearTimeout(idle);
  idle = setTimeout(() => { if (!el.contains(document.activeElement) || !document.activeElement.matches('select')) el.classList.add('idle'); }, 5000);
}

function build() {
  const options = (list, name, value) => list.map(v => `<option value="${v}" ${v === value ? 'selected' : ''}>${esc(t(`stage.${name}.${v}`))}</option>`).join('');
  el.innerHTML = `
    <div class="st-bg" aria-hidden="true"><i></i><i></i></div>
    <header class="st-top">
      <label class="sr" for="st-zone">${esc(t('roon.zone'))}</label><select id="st-zone"></select>
      <span class="st-gap"></span>
      <label class="sr" for="st-look">${esc(t('stage.look'))}</label><select id="st-look">${options(LOOKS, 'look', look)}</select>
      <label class="sr" for="st-voice">${esc(t('stage.voice'))}</label><select id="st-voice">${options(VOICES, 'voice', voice)}</select>
      <button class="icon-btn" id="st-aloud" aria-pressed="${aloud}" aria-label="${esc(t('stage.aloud'))}" title="${esc(t('stage.aloud'))}"><svg class="ico" viewBox="0 0 24 24"><path d="M5 9v6h4l5 4V5L9 9zM17 9a4 4 0 0 1 0 6M19.5 6.5a8 8 0 0 1 0 11"/></svg></button>
      <button class="icon-btn" id="st-full" aria-label="${esc(t('stage.full'))}" title="${esc(t('stage.full'))}"><svg class="ico" viewBox="0 0 24 24"><path d="M4 9V4h5M20 9V4h-5M4 15v5h5M20 15v5h-5"/></svg></button>
      <button class="icon-btn" id="st-close" aria-label="${esc(t('common.close'))}"><svg class="ico" viewBox="0 0 24 24"><path d="M6 6l12 12M18 6L6 18"/></svg></button>
    </header>
    <main class="st-main">
      <div class="st-left">
        <div class="st-art"></div>
        <div class="st-words"><h2 class="st-title"></h2><p class="st-artist"></p><p class="st-sound mono"></p></div>
        <p class="st-host" aria-live="polite"></p>
      </div>
      <div class="st-lyrics" tabindex="0" aria-label="${esc(t('stage.lyrics'))}"></div>
    </main>
    <footer class="st-foot">
      <span class="mono" id="st-at">0:00</span><span class="st-bar"><i></i></span><span class="mono" id="st-of"></span>
      <div class="st-buttons">
        <button class="icon-btn" data-do="previous" aria-label="${esc(t('roon.prev'))}"><svg class="ico-fill" viewBox="0 0 24 24"><path d="M6 5h2v14H6zM20 5v14L9 12z"/></svg></button>
        <button class="icon-btn main" data-do="playpause" aria-label="${esc(t('roon.playPause'))}"><svg class="ico-fill" viewBox="0 0 24 24"><path class="st-play" d="M7 4v16l13-8z"/><path class="st-pause" d="M6 5h4v14H6zM14 5h4v14h-4z"/></svg></button>
        <button class="icon-btn" data-do="next" aria-label="${esc(t('roon.next'))}"><svg class="ico-fill" viewBox="0 0 24 24"><path d="M16 5h2v14h-2zM4 5v14l11-7z"/></svg></button>
      </div>
    </footer>`;
  el.dataset.look = look;
  el.oncancel = (e) => { e.preventDefault(); leave(); };
  el.onpointermove = wake;
  el.onpointerdown = wake;
  el.onkeydown = (e) => {
    wake();
    if (e.target.matches('select, button')) return;
    const action = { ' ': 'playpause', ArrowRight: 'next', ArrowLeft: 'previous' }[e.key];
    if (action) { e.preventDefault(); control(action); }
  };
  el.onclick = (e) => { const b = e.target.closest('[data-do]'); if (b) control(b.dataset.do); };
  $('#st-close').onclick = leave;
  $('#st-full').hidden = !document.fullscreenEnabled;
  $('#st-full').onclick = () => (document.fullscreenElement ? document.exitFullscreen() : el.requestFullscreen()).catch(() => {});
  $('#st-zone').onchange = (e) => { chooseZone(e.target.value); e.target.blur(); };
  $('#st-look').onchange = (e) => { look = e.target.value; keep('look', look); el.dataset.look = look; drawArt(); e.target.blur(); };
  $('#st-voice').onchange = (e) => { voice = e.target.value; keep('voice', voice); host(); e.target.blur(); };
  $('#st-aloud').hidden = !window.speechSynthesis;
  $('#st-aloud').onclick = (e) => {
    aloud = !aloud;
    keep('aloud', aloud ? 'yes' : 'no');
    e.currentTarget.setAttribute('aria-pressed', String(aloud));
    if (aloud) say($('.st-host').textContent); else window.speechSynthesis.cancel();
  };
}

function update() {
  if (!el?.open) return;
  const now = nowPlaying(), next = now.track;
  el.classList.toggle('playing', now.on);
  const zones = $('#st-zone');
  if (document.activeElement !== zones || !zones.options.length) {
    const html = zoneList().map(z => `<option value="${esc(z.id)}" ${z.id === now.zone?.id ? 'selected' : ''}>${esc(z.name)}</option>`).join('');
    if (zones.innerHTML !== html) zones.innerHTML = html;
  }
  if (next && typeof next.position === 'number') {
    // Roon rounds to whole seconds: only jump when the difference is more than that.
    const guess = position(now.on);
    if (!same(track, next) || !base.on === now.on || Math.abs(guess - next.position) > 1.6) base = { at: now.polledAt, position: next.position };
    base.on = now.on;
  }
  if (same(track, next) || (!track && !next && $('.st-title').textContent)) return;
  if (track) last = track;
  track = next || null;
  $('.st-title').textContent = track?.title || (now.connected ? t('roon.nothingPlaying') : t('roon.notConnected'));
  $('.st-artist').textContent = [track?.artist, track?.album].filter(Boolean).join(' · ');
  $('.st-sound').textContent = '';
  drawArt();
  colour();
  turn += 1;
  loadLyrics(turn);
  loadSound(turn);
  host();
}

const position = (on = base.on) => base.position + (on ? (performance.now() - base.at) / 1000 : 0);

// MARK: the look

const art = () => (track?.album_key ? `/api/art/${encodeURIComponent(track.album_key)}` : '');

function drawArt() {
  const src = art(), img = src ? `<img alt="" src="${esc(src)}">` : '';
  const letter = `<b>${esc((track?.artist || '♪').trim()[0]?.toUpperCase() || '♪')}</b>`;
  $('.st-art').innerHTML = look === 'vinyl'
    ? `<div class="st-disc">${img || letter}<i></i></div><div class="st-arm"></div>`
    : look === 'retro'
      ? `<div class="st-vfd"><div class="st-vfd-line"><span>${esc(track ? `${track.artist} - ${track.title}` : t('roon.nothingPlaying'))}</span></div><div class="st-vfd-time">0:00</div><div class="st-vfd-bars" aria-hidden="true">${'<i></i>'.repeat(18)}</div></div>`
      : `<div class="st-cover">${img || letter}</div>`;
}

/// Takes the two strongest colours out of the cover for the background and the lines.
function colour() {
  const [a, b] = $$('.st-bg i', el), src = art();
  const show = b.classList.contains('on') ? a : b, hide = show === a ? b : a;
  show.style.backgroundImage = src ? `url("${src}")` : '';
  show.classList.add('on');
  hide.classList.remove('on');
  el.style.removeProperty('--st-acc');
  if (!src) return;
  const img = new Image(), mine = track;
  img.onload = () => {
    if (mine !== track) return;
    const c = document.createElement('canvas');
    c.width = 24; c.height = 24;
    const g = c.getContext('2d', { willReadFrequently: true });
    g.drawImage(img, 0, 0, 24, 24);
    const px = g.getImageData(0, 0, 24, 24).data, bins = new Array(12).fill(0);
    for (let i = 0; i < px.length; i += 4) {
      const [h, s, l] = hsl(px[i], px[i + 1], px[i + 2]);
      if (l > 0.12 && l < 0.92) bins[Math.floor(h * 12) % 12] += s * s;
    }
    const top = bins.indexOf(Math.max(...bins));
    // A black and white cover keeps the theme's own colour.
    if (bins[top] > 6) el.style.setProperty('--st-acc', `hsl(${top * 30 + 15} 78% 72%)`);
  };
  img.src = src;
}

function hsl(r, g, b) {
  const x = Math.max(r, g, b) / 255, n = Math.min(r, g, b) / 255, d = x - n, l = (x + n) / 2;
  if (!d) return [0, 0, l];
  const h = x === r / 255 ? ((g - b) / 255 / d + 6) % 6 : x === g / 255 ? (b - r) / 255 / d + 2 : (r - g) / 255 / d + 4;
  return [h / 6, d / (1 - Math.abs(2 * l - 1)), l];
}

// MARK: lyrics

async function loadLyrics(mine) {
  const box = $('.st-lyrics');
  lines = []; line = -1;
  box.innerHTML = '';
  el.classList.add('no-lyrics');
  if (!track) return;
  const q = new URLSearchParams({ title: track.title, artist: track.artist || '', album: track.album || '' });
  if (track.length) q.set('duration', Math.round(track.length));
  let d = null;
  try { d = await apiGet(`/api/lyrics?${q}`); } catch (_) { /* no lyrics is no problem */ }
  if (mine !== turn || !el.open) return;
  if (d?.synced?.length) {
    lines = d.synced;
    box.innerHTML = lines.map((l, i) => `<p data-l="${i}">${esc(l.text) || '♪'}</p>`).join('');
    box.classList.add('synced');
  } else if (d?.plain) {
    box.innerHTML = d.plain.split('\n').map(l => `<p>${esc(l) || '&nbsp;'}</p>`).join('');
    box.classList.remove('synced');
  } else return;
  box.scrollTop = 0;
  el.classList.remove('no-lyrics');
}

function moveLyrics(at) {
  if (!lines.length) return;
  let i = lines.findIndex(l => l.time > at + 0.25) - 1;
  if (i === -2) i = lines.length - 1;
  if (i === line) return;
  line = i;
  const box = $('.st-lyrics');
  $$('p', box).forEach((p, n) => { p.classList.toggle('now', n === i); p.classList.toggle('past', n < i); });
  const p = box.children[Math.max(0, i)];
  box.scrollTo({ top: p.offsetTop - box.clientHeight * 0.38, behavior: still.matches ? 'auto' : 'smooth' });
}

// MARK: sound and host

async function loadSound(mine) {
  el.style.setProperty('--st-beat', '1s');
  if (!track?.rating_key) return;
  try {
    const { tracks } = await apiPost('/api/sonic/tracks', { track_keys: [track.rating_key] });
    if (mine !== turn || !tracks?.[0]) return;
    const { bpm, camelot, year } = tracks[0];
    if (bpm) el.style.setProperty('--st-beat', `${(60 / bpm).toFixed(3)}s`);
    $('.st-sound').textContent = [year, bpm ? `${Math.round(bpm)} bpm` : '', camelot].filter(Boolean).join(' · ');
  } catch (_) { /* extra information only */ }
}

async function host() {
  const box = $('.st-host'), mine = track, asked = voice;
  box.textContent = '';
  window.speechSynthesis?.cancel();
  if (voice === 'off' || !track?.rating_key) return;
  const q = new URLSearchParams({ key: track.rating_key, style: voice, lang: lang() });
  if (last?.rating_key && last.zone_id === track.zone_id) q.set('previous', last.rating_key);
  try {
    const d = await apiGet(`/api/dj/host?${q}`);
    if (mine !== track || asked !== voice || !el.open || !d.text) return;
    box.textContent = d.text;
    if (aloud) say(d.text);
  } catch (_) { /* the music goes on without it */ }
}

/// On this device, not over the Roon speakers.
function say(text) {
  if (!text || !window.speechSynthesis) return;
  const u = new SpeechSynthesisUtterance(text);
  u.lang = lang() === 'nl' ? 'nl-NL' : 'en-US';
  window.speechSynthesis.cancel();
  window.speechSynthesis.speak(u);
}

function tick() {
  if (!el.open) return;
  frame = requestAnimationFrame(tick);
  if (!track) return;
  const length = track.length || 0, at = Math.max(0, length ? Math.min(length, position()) : position()), text = clock(at);
  if ($('#st-at').textContent !== text) {
    $('#st-at').textContent = text;
    $('#st-of').textContent = length ? clock(length) : '';
    $('.st-bar i').style.width = `${length ? (at / length) * 100 : 0}%`;
    el.style.setProperty('--st-done', length ? at / length : 0);
    const vfd = $('.st-vfd-time');
    if (vfd) vfd.textContent = text;
  }
  moveLyrics(at);
}
