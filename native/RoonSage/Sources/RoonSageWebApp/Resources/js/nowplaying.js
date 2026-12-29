import { apiGet, apiPost, apiPut } from './api.js';
import { t, lang } from './i18n.js';
import { $, $$, esc, toast, busy } from './ui.js';
import { isLite, restSlot } from './motion.js';
import { openArtistModal } from './artist.js';
import { nowPlaying, onRoon, refreshRoon, chooseZone, zoneList, control, setVolume } from './roon.js';

// Full-screen Listening Room 2.0 — inspired by SUB/WAVE (github.com/perminder-klair/subwave, MIT):
// 6 looks (cover, drift + kaleidoscope unfocus, platter 2.0 + dive-to-needle, liquid glass lens,
// Unit SW-9 receiver, retro VFD), dual-layer 20s GPU crossfade washes, 5-bit cover color extraction,
// synced lyrics, AI DJ host + session booth log.

const LOOKS = ['cover', 'drift', 'vinyl', 'glass', 'unit', 'retro'];
const VOICES = ['off', 'facts', 'warm', 'expert', 'night'];
const still = matchMedia('(prefers-reduced-motion: reduce)');

const pref = (key, allowed) => {
  try { const v = localStorage.getItem(`roonsage_stage_${key}`); if (allowed.includes(v)) return v; } catch (_) { /* default */ }
  return allowed[0];
};
const keep = (key, v) => { try { localStorage.setItem(`roonsage_stage_${key}`, v); } catch (_) { /* session only */ } };

let el, stop, poll, frame, idle, lock;
let look = pref('look', LOOKS), voice = pref('voice', ['facts', ...VOICES]), aloud = pref('aloud', ['no', 'yes']) === 'yes';
let focused = false, logOpen = false;
let track = null, last = null, lines = [], line = -1, base = { at: 0, position: 0 }, turn = 0;
let trackMeta = { bpm: 110, energy: 0.55, camelot: '', year: null };
let nerdsData = null, lyricOffsetMs = 0, translatedLines = null;
let colors = { vibrant: [123, 108, 246], average: [72, 62, 130] };
let washFront = 0, lastSlot = -1;
let driftGl = null, glassPtr = null;
let hostCards = [], hostIdx = 0, hostTimer = null, hostPaused = false;
const boothLog = [];

const same = (a, b) => Boolean(a && b) && a.title === b.title && a.artist === b.artist && a.zone_id === b.zone_id;
const clock = (s) => `${Math.floor(s / 60)}:${String(Math.floor(s % 60)).padStart(2, '0')}`;

export function openStage() {
  el = $('#stage');
  if (el.open) return;
  build();
  el.showModal();
  $('.st-lyrics')?.focus({ preventScroll: true });
  track = null;
  lastSlot = -1;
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
  stopHostCycle();
  clearInterval(poll);
  clearTimeout(idle);
  cancelAnimationFrame(frame);
  destroyDriftGl();
  window.speechSynthesis?.cancel();
  lock?.release().catch(() => {});
  lock = null;
  if (document.fullscreenElement) document.exitFullscreen().catch(() => {});
  el.close();
}

const leave = () => { location.hash = '#maken'; };

async function awake() {
  try { lock = await navigator.wakeLock?.request('screen'); } catch (_) { lock = null; }
}
document.addEventListener('visibilitychange', () => {
  if (!el?.open) return;
  if (document.hidden) stopHostCycle();
  else { awake(); scheduleHostNext(); }
});

function wake() {
  if (!el) return;
  el.classList.remove('idle');
  clearTimeout(idle);
  idle = setTimeout(() => {
    if (!el.contains(document.activeElement) || !el.activeElement?.matches?.('select')) el.classList.add('idle');
  }, 5000);
}

function setFocus(on) {
  focused = Boolean(on);
  if (!el) return;
  el.classList.toggle('focused', focused);
  const btn = $('#st-focus');
  if (btn) btn.setAttribute('aria-pressed', String(focused));
  if (look === 'drift' && focused && !isLite()) startDriftGl();
  else destroyDriftGl();
}

function toggleBoothLog(open) {
  logOpen = open ?? !logOpen;
  const drawer = $('#st-booth-drawer');
  const btn = $('#st-log-btn');
  if (drawer) drawer.hidden = !logOpen;
  if (btn) btn.setAttribute('aria-pressed', String(logOpen));
  renderBoothLog();
}

function pushBooth(entry) {
  if (!entry?.text) return;
  if (boothLog[0]?.text === entry.text && boothLog[0]?.track === entry.track) return;
  boothLog.unshift({ ...entry, at: new Date() });
  if (boothLog.length > 16) boothLog.length = 16;
  renderBoothLog();
}

function renderBoothLog() {
  const list = $('#st-booth-list');
  if (!list) return;
  if (!boothLog.length) {
    list.innerHTML = `<p class="st-booth-empty">${esc(t('stage.boothEmpty'))}</p>`;
    return;
  }
  list.innerHTML = boothLog.map(item => `
    <article class="st-booth-item">
      <div class="st-booth-meta"><b>${esc(item.track || '')}</b><span class="mono">${item.at.toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' })}</span></div>
      <p>${esc(item.text)}</p>
    </article>`).join('');
}

function build() {
  const options = (list, name, value) => list.map(v => `<option value="${v}" ${v === value ? 'selected' : ''}>${esc(t(`stage.${name}.${v}`))}</option>`).join('');
  const lookPills = LOOKS.map(v => `<button type="button" data-look-pick="${v}" aria-pressed="${v === look}">${esc(t(`stage.look.${v}`).split(' (')[0])}</button>`).join('');
  el.innerHTML = `
    <div class="st-bg" aria-hidden="true"><i></i><i></i></div>
    <div class="st-washes" aria-hidden="true">
      <div class="st-wash st-wash-a"><div class="st-wlayer front"></div><div class="st-wlayer"></div></div>
      <div class="st-wash st-wash-b"><div class="st-wlayer front"></div><div class="st-wlayer"></div></div>
      <div class="st-wash st-wash-c"><div class="st-wlayer front"></div><div class="st-wlayer"></div></div>
    </div>
    <canvas class="st-unfocus-gl" id="st-unfocus-gl" aria-hidden="true"></canvas>
    <header class="st-top">
      <label class="sr" for="st-zone">${esc(t('roon.zone'))}</label><select id="st-zone"></select>
      <span class="st-gap"></span>
      <div class="st-look-bar" role="group" aria-label="${esc(t('stage.look'))}">${lookPills}</div>
      <label class="sr" for="st-voice">${esc(t('stage.voice'))}</label><select id="st-voice">${options(VOICES, 'voice', voice)}</select>
      <button class="icon-btn" id="st-focus" aria-pressed="${focused}" aria-label="${esc(t('stage.focus'))}" title="${esc(t('stage.focus'))}"><svg class="ico" viewBox="0 0 24 24"><circle cx="12" cy="12" r="9"/><path d="M14.3 8l5.7 10M9.7 8h11.5M7.4 12l5.7-10M9.7 16L4 6M14.3 16H2.8M16.6 12l-5.7 10"/></svg></button>
      <button class="icon-btn" id="st-log-btn" aria-pressed="${logOpen}" aria-label="${esc(t('stage.boothLog'))}" title="${esc(t('stage.boothLog'))}"><svg class="ico" viewBox="0 0 24 24"><path d="M4 6h16M4 12h12M4 18h8"/></svg></button>
      <button class="icon-btn" id="st-aloud" aria-pressed="${aloud}" aria-label="${esc(t('stage.aloud'))}" title="${esc(t('stage.aloud'))}"><svg class="ico" viewBox="0 0 24 24"><path d="M5 9v6h4l5 4V5L9 9zM17 9a4 4 0 0 1 0 6M19.5 6.5a8 8 0 0 1 0 11"/></svg></button>
      <button class="icon-btn" id="st-full" aria-label="${esc(t('stage.full'))}" title="${esc(t('stage.full'))}"><svg class="ico" viewBox="0 0 24 24"><path d="M4 9V4h5M20 9V4h-5M4 15v5h5M20 15v5h-5"/></svg></button>
      <button class="icon-btn st-mob-controls" id="st-mob-controls" aria-expanded="false" aria-controls="st-controls-pop" aria-label="${esc(t('stage.controls'))}"><svg class="ico-fill" viewBox="0 0 24 24"><circle cx="5" cy="12" r="2"/><circle cx="12" cy="12" r="2"/><circle cx="19" cy="12" r="2"/></svg></button>
      <button class="icon-btn" id="st-close" aria-label="${esc(t('common.close'))}"><svg class="ico" viewBox="0 0 24 24"><path d="M6 6l12 12M18 6L6 18"/></svg></button>
    </header>
    <div id="st-controls-pop" class="st-controls-pop" hidden>
      <label class="field">${esc(t('stage.look'))}<select id="st-look">${options(LOOKS, 'look', look)}</select></label>
      <label class="field">${esc(t('stage.voice'))}<select id="st-voice-mob">${options(VOICES, 'voice', voice)}</select></label>
      <div class="st-pop-row"><span>${esc(t('stage.focus'))}</span><button type="button" class="btn sm" id="st-focus-mob">${esc(t('theme.on'))}</button></div>
      <div class="st-pop-row"><span>${esc(t('stage.boothLog'))}</span><button type="button" class="btn sm" id="st-log-mob">${esc(t('stage.boothLog'))}</button></div>
      <div class="st-pop-row" id="st-aloud-mob-row"><span>${esc(t('stage.aloud'))}</span><button type="button" class="btn sm" id="st-aloud-mob">${esc(aloud ? t('theme.on') : t('theme.off'))}</button></div>
    </div>
    <main class="st-main">
      <div class="st-left">
        <div class="st-art"></div>
        <div class="st-words">
          <h2 class="st-title"></h2>
          <p class="st-artist artist-link" role="button" tabindex="0"></p>
          <p class="st-sound mono"></p>
          <div class="st-nerds-wrap">
            <button type="button" class="st-nerds-chip mono" id="st-nerds-btn" hidden aria-expanded="false" aria-controls="st-nerds-pop"></button>
            <div class="st-nerds-pop" id="st-nerds-pop" hidden></div>
          </div>
        </div>
        <div class="st-host" aria-live="polite" hidden></div>
      </div>
      <div class="st-lyrics-col">
        <div class="st-lyr-tools" id="st-lyr-tools" hidden>
          <span class="mono muted" id="st-off-label">0.0s</span>
          <button type="button" class="btn sm ghost" data-lyr-off="-200" aria-label="${esc(t('stage.offset'))} −0.2s">−0.2s</button>
          <button type="button" class="btn sm ghost" data-lyr-off="200" aria-label="${esc(t('stage.offset'))} +0.2s">+0.2s</button>
          <button type="button" class="btn sm" id="st-lyr-translate">${esc(t('stage.translate'))}</button>
        </div>
        <div class="st-lyrics" tabindex="0" aria-label="${esc(t('stage.lyrics'))}"></div>
      </div>
    </main>
    <aside class="st-booth-drawer" id="st-booth-drawer" hidden>
      <div class="st-booth-head"><strong>${esc(t('stage.boothLog'))}</strong><button type="button" class="icon-btn" id="st-log-close" aria-label="${esc(t('common.close'))}">×</button></div>
      <div class="st-booth-list" id="st-booth-list"></div>
    </aside>
    <footer class="st-foot">
      <span class="mono" id="st-at">0:00</span><span class="st-bar"><i></i><em class="st-bar-cue" id="st-bar-cue" hidden></em></span><span class="mono" id="st-of"></span>
      <div class="st-foot-row">
        <span class="st-vol-spacer"></span>
        <div class="st-buttons">
          <button class="icon-btn" data-do="previous" aria-label="${esc(t('roon.prev'))}"><svg class="ico-fill" viewBox="0 0 24 24"><path d="M6 5h2v14H6zM20 5v14L9 12z"/></svg></button>
          <button class="icon-btn main" data-do="playpause" aria-label="${esc(t('roon.playPause'))}"><svg class="ico-fill" viewBox="0 0 24 24"><path class="st-play" d="M7 4v16l13-8z"/><path class="st-pause" d="M6 5h4v14H6zM14 5h4v14h-4z"/></svg></button>
          <button class="icon-btn" data-do="next" aria-label="${esc(t('roon.next'))}"><svg class="ico-fill" viewBox="0 0 24 24"><path d="M16 5h2v14h-2zM4 5v14l11-7z"/></svg></button>
        </div>
        <div class="st-vol" id="st-vol"></div>
      </div>
    </footer>`;
  el.dataset.look = look;
  el.classList.toggle('focused', focused);
  const applyLook = (nextLook) => {
    look = nextLook;
    keep('look', look);
    el.dataset.look = look;
    if ($('#st-look')) $('#st-look').value = look;
    $$('[data-look-pick]', el).forEach(b => b.setAttribute('aria-pressed', String(b.dataset.lookPick === look)));
    if (look === 'drift' && focused && !isLite()) startDriftGl();
    else destroyDriftGl();
    drawArt();
    updateWashes();
  };
  el.oncancel = (e) => { e.preventDefault(); if (focused) setFocus(false); else leave(); };
  el.onpointermove = (e) => {
    wake();
    if (look === 'glass') {
      const r = el.getBoundingClientRect();
      glassPtr = { x: (e.clientX - r.left) / Math.max(1, r.width), y: (e.clientY - r.top) / Math.max(1, r.height), at: performance.now() };
    }
  };
  el.onpointerdown = wake;
  el.onkeydown = (e) => {
    wake();
    if (e.target.matches('select, button, input')) return;
    if (e.key >= '1' && e.key <= '6') { applyLook(LOOKS[Number(e.key) - 1]); return; }
    if (e.key === 'f' || e.key === 'F') { e.preventDefault(); setFocus(!focused); return; }
    if (e.key === 'Escape' && focused) { e.preventDefault(); setFocus(false); return; }
    const action = { ' ': 'playpause', ArrowRight: 'next', ArrowLeft: 'previous' }[e.key];
    if (action) { e.preventDefault(); control(action); }
  };
  el.onclick = (e) => {
    const lp = e.target.closest('[data-look-pick]');
    if (lp) { applyLook(lp.dataset.lookPick); return; }
    const pop = $('#st-controls-pop');
    if (pop && !pop.hidden && !pop.contains(e.target) && !e.target.closest('#st-mob-controls')) {
      pop.hidden = true;
      $('#st-mob-controls')?.setAttribute('aria-expanded', 'false');
    }
    const b = e.target.closest('[data-do]');
    if (b) { control(b.dataset.do); return; }
    if (e.target.closest('.st-platter-hit')) setFocus(!focused);
  };
  $('#st-close').onclick = leave;
  $('#st-focus').onclick = () => setFocus(!focused);
  $('#st-log-btn').onclick = () => toggleBoothLog();
  $('#st-log-close').onclick = () => toggleBoothLog(false);
  $('#st-full').hidden = !document.fullscreenEnabled;
  $('#st-full').onclick = () => (document.fullscreenElement ? document.exitFullscreen() : el.requestFullscreen()).catch(() => {});
  $('#st-zone').onchange = (e) => { chooseZone(e.target.value); e.target.blur(); };
  $('#st-look').onchange = (e) => { applyLook(e.target.value); e.target.blur(); };
  const setVoice = (v) => {
    voice = v; keep('voice', voice);
    if ($('#st-voice')) $('#st-voice').value = v;
    if ($('#st-voice-mob')) $('#st-voice-mob').value = v;
    host();
  };
  $('#st-voice').onchange = (e) => { setVoice(e.target.value); e.target.blur(); };
  $('#st-voice-mob').onchange = (e) => { setVoice(e.target.value); e.target.blur(); };
  $('#st-aloud').hidden = !window.speechSynthesis;
  $('#st-aloud-mob-row').hidden = !window.speechSynthesis;
  const toggleAloud = () => {
    aloud = !aloud;
    keep('aloud', aloud ? 'yes' : 'no');
    $('#st-aloud').setAttribute('aria-pressed', String(aloud));
    $('#st-aloud-mob').textContent = aloud ? t('theme.on') : t('theme.off');
    const text = hostCards[hostIdx]?.text || '';
    if (aloud && text) say(text); else window.speechSynthesis.cancel();
  };
  $('#st-aloud').onclick = toggleAloud;
  $('#st-aloud-mob').onclick = toggleAloud;
  $('#st-mob-controls').onclick = () => {
    const pop = $('#st-controls-pop');
    const showPop = pop.hidden;
    pop.hidden = !showPop;
    $('#st-mob-controls').setAttribute('aria-expanded', String(showPop));
    $('#st-focus-mob').textContent = focused ? t('theme.off') : t('theme.on');
  };
  $('#st-focus-mob').onclick = () => { setFocus(!focused); $('#st-controls-pop').hidden = true; $('#st-mob-controls').setAttribute('aria-expanded', 'false'); };
  $('#st-log-mob').onclick = () => { toggleBoothLog(); $('#st-controls-pop').hidden = true; $('#st-mob-controls').setAttribute('aria-expanded', 'false'); };

  const artistEl = $('.st-artist', el);
  const openCurrentArtist = () => { if (track?.artist) openArtistModal(track.artist); };
  artistEl.onclick = openCurrentArtist;
  artistEl.onkeydown = (e) => { if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); openCurrentArtist(); } };
  $('#st-nerds-btn', el).onclick = (e) => {
    e.stopPropagation();
    const pop = $('#st-nerds-pop', el);
    const next = pop.hidden;
    pop.hidden = !next;
    e.currentTarget.setAttribute('aria-expanded', String(next));
  };
  el.addEventListener('click', (e) => {
    const pop = $('#st-nerds-pop', el);
    if (pop && !pop.hidden && !pop.contains(e.target) && !e.target.closest('#st-nerds-btn')) {
      pop.hidden = true;
      $('#st-nerds-btn', el)?.setAttribute('aria-expanded', 'false');
    }
  });
  $('#st-lyr-tools', el).onclick = (e) => {
    const ob = e.target.closest('[data-lyr-off]');
    if (ob && track?.rating_key) {
      lyricOffsetMs = Math.max(-15000, Math.min(15000, lyricOffsetMs + Number(ob.dataset.lyrOff)));
      $('#st-off-label', el).textContent = `${(lyricOffsetMs / 1000).toFixed(1)}s`;
      apiPut('/api/lyrics/offset', { key: track.rating_key, offset_ms: lyricOffsetMs }).catch(() => {});
      line = -1;
      moveLyrics(Math.max(0, position()));
      return;
    }
    if (e.target.closest('#st-lyr-translate')) {
      const btn = $('#st-lyr-translate', el);
      if (translatedLines) {
        translatedLines = null;
        renderLyricsLines();
        btn.textContent = t('stage.translate');
        return;
      }
      const rawLines = lines.length ? lines.map(l => l.text) : $$('.st-lyrics p', el).map(p => p.textContent);
      if (!rawLines.length) return;
      btn.textContent = t('stage.translating');
      busy(btn, async () => {
        try {
          const res = await apiPost('/api/lyrics/translate', { lines: rawLines, target_lang: lang() });
          if (Array.isArray(res?.lines)) {
            translatedLines = res.lines;
            renderLyricsLines();
            btn.textContent = `${t('stage.translate')} ✓`;
          }
        } catch (err) {
          btn.textContent = t('stage.translate');
          toast(err.message, { bad: true });
        }
      });
    }
  };

  // Touch swipe gestures: art left/right = prev/next, art/top down = close, host left/right = fact cards
  const artEl = $('.st-art');
  let ax = 0, ay = 0, asw = false;
  artEl.addEventListener('pointerdown', (e) => { if (e.pointerType !== 'mouse') { ax = e.clientX; ay = e.clientY; asw = true; } });
  artEl.addEventListener('pointerup', (e) => {
    if (!asw) return;
    asw = false;
    const dx = e.clientX - ax, dy = e.clientY - ay;
    if (Math.abs(dx) > 55 && Math.abs(dx) > Math.abs(dy)) control(dx < 0 ? 'next' : 'previous');
    else if (dy > 90 && Math.abs(dy) > Math.abs(dx)) leave();
  });
  const topEl = $('.st-top');
  let ty = 0;
  topEl.addEventListener('pointerdown', (e) => { if (e.pointerType !== 'mouse' && !e.target.closest('button, select')) ty = e.clientY; else ty = 0; });
  topEl.addEventListener('pointerup', (e) => { if (ty && e.clientY - ty > 85) leave(); ty = 0; });

  const hostBox = $('.st-host');
  let hx = 0;
  hostBox.addEventListener('pointerdown', (e) => { if (e.pointerType !== 'mouse' && hostCards.length > 1) hx = e.clientX; else hx = 0; });
  hostBox.addEventListener('pointerup', (e) => {
    if (!hx || hostCards.length <= 1) return;
    const dx = e.clientX - hx; hx = 0;
    if (Math.abs(dx) > 45) {
      hostIdx = (hostIdx + (dx < 0 ? 1 : -1) + hostCards.length) % hostCards.length;
      renderHostCard(true);
      scheduleHostNext();
    }
  });
  hostBox.onclick = (e) => {
    if (hostCards.length <= 1) return;
    const step = e.target.closest('[data-h]');
    if (step) {
      hostIdx = (hostIdx + Number(step.dataset.h) + hostCards.length) % hostCards.length;
      renderHostCard(true);
      scheduleHostNext();
      return;
    }
    const dot = e.target.closest('[data-hi]');
    if (dot) {
      hostIdx = Number(dot.dataset.hi);
      renderHostCard(true);
      scheduleHostNext();
      return;
    }
    if (e.target.closest('.st-host-body')) {
      hostIdx = (hostIdx + 1) % hostCards.length;
      renderHostCard(true);
      scheduleHostNext();
    }
  };
  const pauseHost = () => { hostPaused = true; hostBox.classList.add('paused'); stopHostCycle(); };
  const resumeHost = () => { hostPaused = false; hostBox.classList.remove('paused'); scheduleHostNext(); };
  hostBox.addEventListener('pointerenter', pauseHost);
  hostBox.addEventListener('focusin', pauseHost);
  hostBox.addEventListener('pointerleave', resumeHost);
  hostBox.addEventListener('focusout', resumeHost);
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
  const volBox = $('#st-vol');
  if (volBox && !volBox.contains(document.activeElement)) {
    const v = now.zone?.volume;
    if (!v) volBox.innerHTML = '';
    else if (typeof v.value !== 'number') {
      volBox.innerHTML = `<button type="button" class="icon-btn" data-st-step="-1" aria-label="${esc(t('roon.quieter'))}">−</button><button type="button" class="icon-btn" data-st-step="1" aria-label="${esc(t('roon.louder'))}">+</button>`;
      volBox.onclick = (e) => { const b = e.target.closest('[data-st-step]'); if (b) setVolume('relative', Number(b.dataset.stStep)); };
    } else if (!volBox.querySelector('input')) {
      volBox.innerHTML = `<svg class="ico" viewBox="0 0 24 24" aria-hidden="true"><path d="M5 9v6h4l5 4V5L9 9zM17 9a4 4 0 0 1 0 6"/></svg><input type="range" aria-label="${esc(t('stage.volume'))}" min="${v.min}" max="${v.max}" step="${v.step || 1}" value="${v.value}">`;
      volBox.querySelector('input').onchange = (e) => setVolume('absolute', Number(e.target.value));
    } else {
      volBox.querySelector('input').value = v.value;
    }
  }
  if (next && typeof next.position === 'number') {
    const guess = position(now.on);
    if (!same(track, next) || !base.on === now.on || Math.abs(guess - next.position) > 1.6) base = { at: now.polledAt, position: next.position };
    base.on = now.on;
  }
  if (same(track, next) || (!track && !next && $('.st-title').textContent)) {
    if (same(track, next) && !artKeyOf(track) && artKeyOf(next)) {
      track = next;
      drawArt();
      colour();
    }
    return;
  }
  if (track) last = track;
  track = next || null;
  trackMeta = { bpm: 110, energy: 0.55, camelot: '', year: null };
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

// MARK: the looks

const artKeyOf = (tr) => tr?.art_key || tr?.album_key || (tr?.image_key ? `roon-img::${tr.image_key}` : '');
const art = () => {
  const k = artKeyOf(track);
  return k ? `/api/art/${encodeURIComponent(k)}?size=600` : '';
};

function hashSeed(str) {
  let h = 2166136261;
  for (let i = 0; i < str.length; i += 1) { h ^= str.charCodeAt(i); h = Math.imul(h, 16777619); }
  return h >>> 0;
}

// Platter 2.0 groove canvas: cuts concentric grooves shaped by a per-track amplitude contour
// so quiet intros and loud choruses are visible right on the vinyl surface.
function paintPlatterCanvas(canvas) {
  if (!canvas) return;
  const dpr = Math.min(2, window.devicePixelRatio || 1);
  const size = Math.max(240, Math.round((canvas.clientWidth || 320) * dpr));
  if (canvas.width !== size) { canvas.width = size; canvas.height = size; }
  const ctx = canvas.getContext('2d');
  const cx = size / 2, cy = size / 2, outer = size * 0.485, inner = size * 0.215;
  ctx.clearRect(0, 0, size, size);

  // Base vinyl disc
  const bg = ctx.createRadialGradient(cx, cy, inner, cx, cy, outer);
  bg.addColorStop(0, '#14141a');
  bg.addColorStop(0.5, '#0d0d12');
  bg.addColorStop(1, '#191922');
  ctx.beginPath(); ctx.arc(cx, cy, outer, 0, Math.PI * 2); ctx.fillStyle = bg; ctx.fill();

  // Concentric loudness-modulated grooves (outer -> inner = song start -> end)
  const seed = hashSeed(`${track?.title || ''}|${track?.artist || ''}`);
  const energy = trackMeta.energy ?? 0.55;
  const rings = 72;
  const [vr, vg, vb] = colors.vibrant;
  for (let i = 0; i < rings; i += 1) {
    const p = i / rings;
    const r = outer - (outer - inner) * p;
    // Musical envelope: gentle intro, rising chorus swells, bridge dip, outro fade
    const env = Math.sin(p * Math.PI) * 0.55 + Math.sin(p * Math.PI * 5 + (seed % 7)) * 0.28 + Math.cos(p * Math.PI * 11 + (seed % 13)) * 0.14;
    const loud = Math.max(0.08, Math.min(1, 0.3 + energy * 0.55 + env * 0.35));
    ctx.beginPath();
    ctx.arc(cx, cy, r, 0, Math.PI * 2);
    ctx.strokeStyle = loud > 0.72
      ? `rgba(${vr},${vg},${vb},${(0.14 + (loud - 0.72) * 0.65).toFixed(3)})`
      : `rgba(255,255,255,${(0.03 + loud * 0.12).toFixed(3)})`;
    ctx.lineWidth = (0.65 + loud * 1.15) * dpr;
    ctx.stroke();
  }

  // Specular anisotropic sheen
  const sheen = ctx.createConicGradient(0.4, cx, cy);
  sheen.addColorStop(0, 'rgba(255,255,255,0)');
  sheen.addColorStop(0.08, 'rgba(255,255,255,.15)');
  sheen.addColorStop(0.16, 'rgba(255,255,255,0)');
  sheen.addColorStop(0.5, 'rgba(255,255,255,0)');
  sheen.addColorStop(0.58, 'rgba(255,255,255,.12)');
  sheen.addColorStop(0.67, 'rgba(255,255,255,0)');
  sheen.addColorStop(1, 'rgba(255,255,255,0)');
  ctx.beginPath(); ctx.arc(cx, cy, outer, 0, Math.PI * 2); ctx.fillStyle = sheen; ctx.fill();
}

function drawArt() {
  const src = art(), img = src ? `<img alt="" src="${esc(src)}">` : '';
  const letter = `<b>${esc((track?.artist || '♪').trim()[0]?.toUpperCase() || '♪')}</b>`;
  const box = $('.st-art');
  if (!box) return;
  if (look === 'vinyl') {
    box.innerHTML = `<div class="st-platter-hit" title="${esc(t('stage.focus'))}">
      <div class="st-disc st-platter"><canvas class="st-grooves"></canvas><div class="st-label">${img || letter}</div><i></i></div>
      <div class="st-arm"></div>
      <div class="st-groove-lyric" aria-hidden="true"></div>
    </div>`;
    paintPlatterCanvas($('.st-grooves', box));
  } else if (look === 'drift') {
    box.innerHTML = `<div class="st-drift-sleeve">${img || letter}</div>`;
  } else if (look === 'glass') {
    const title = track?.title || t('roon.nothingPlaying');
    const artist = track?.artist || '';
    box.innerHTML = `<div class="st-glass-stage">
      <div class="st-glass-fog">${img || letter}</div>
      <div class="st-glass-marquee" aria-hidden="true">
        <div class="st-glass-row st-glass-r1"><span>${esc(title)} · ${esc(title)} · </span></div>
        <div class="st-glass-row st-glass-r2"><span>${esc(artist || title)} · ${esc(artist || title)} · </span></div>
      </div>
      <div class="st-glass-lens" id="st-glass-lens">
        <div class="st-glass-clear">${img || letter}</div>
        <span class="st-glass-lyric" id="st-glass-lyric">${esc(title)}</span>
      </div>
    </div>`;
  } else if (look === 'unit') {
    const title = track ? `${track.artist || ''} — ${track.title}` : t('roon.nothingPlaying');
    box.innerHTML = `<div class="st-unit">
      <div class="st-unit-head"><span class="st-unit-badge">UNIT SW-9</span><span class="st-unit-leds"><i class="led on"></i><i class="led"></i><span class="mono st-unit-meta"></span></span></div>
      <div class="st-unit-body">
        <div class="st-unit-art">${img || letter}</div>
        <div class="st-unit-screen">
          <div class="st-unit-dotline"><span>${esc(title)}</span></div>
          <div class="st-unit-time mono">0:00</div>
          <div class="st-unit-meters" aria-hidden="true">${'<i></i>'.repeat(14)}</div>
        </div>
        <div class="st-unit-knob" aria-hidden="true"><i class="st-knob-mark"></i></div>
      </div>
    </div>`;
    updateUnitMeta();
  } else if (look === 'retro') {
    box.innerHTML = `<div class="st-vfd"><div class="st-vfd-line"><span>${esc(track ? `${track.artist} - ${track.title}` : t('roon.nothingPlaying'))}</span></div><div class="st-vfd-time">0:00</div><div class="st-vfd-bars" aria-hidden="true">${'<i></i>'.repeat(18)}</div></div>`;
  } else {
    box.innerHTML = `<div class="st-cover">${img || letter}</div>`;
  }
}

function updateUnitMeta() {
  const m = $('.st-unit-meta');
  if (m) m.textContent = [trackMeta.bpm ? `${Math.round(trackMeta.bpm)} BPM` : '', trackMeta.camelot || ''].filter(Boolean).join(' · ') || 'STEREO';
}

// MARK: 5-bit quantized cover color extraction + dual-layer GPU wash crossfade (SUB/WAVE useCoverColors + crossfade.ts)

function updateWashes() {
  if (!el) return;
  const [vr, vg, vb] = colors.vibrant;
  const [ar, ag, ab] = colors.average;
  const next = washFront === 0 ? 1 : 0;
  const poolColors = [
    `rgba(${vr}, ${vg}, ${vb}, 0.52)`,
    `rgba(${ar}, ${ag}, ${ab}, 0.46)`,
    `rgba(${Math.round((vr + ar) / 2)}, ${Math.round((vg + ag) / 2)}, ${Math.round((vb + ab) / 2)}, 0.40)`,
  ];
  $$('.st-wash', el).forEach((w, idx) => {
    const layers = $$('.st-wlayer', w);
    if (layers.length < 2) return;
    layers[next].style.setProperty('--sw-wash-c', poolColors[idx]);
    layers[next].classList.add('front');
    layers[washFront].classList.remove('front');
  });
  washFront = next;
  el.style.setProperty('--st-vib', `rgb(${vr} ${vg} ${vb})`);
  el.style.setProperty('--st-avg', `rgb(${ar} ${ag} ${ab})`);
}

function colour() {
  const [a, b] = $$('.st-bg i', el), src = art();
  const show = b.classList.contains('on') ? a : b, hide = show === a ? b : a;
  show.style.backgroundImage = src ? `url("${src}")` : '';
  show.classList.add('on');
  hide.classList.remove('on');
  el.style.removeProperty('--st-acc');
  if (!src) {
    colors = { vibrant: [123, 108, 246], average: [68, 58, 128] };
    updateWashes();
    return;
  }
  const img = new Image(), mine = track;
  img.crossOrigin = 'anonymous';
  img.onload = () => {
    if (mine !== track) return;
    const c = document.createElement('canvas');
    c.width = 24; c.height = 24;
    const g = c.getContext('2d', { willReadFrequently: true });
    g.drawImage(img, 0, 0, 24, 24);
    const px = g.getImageData(0, 0, 24, 24).data;
    const buckets = new Map();
    let ar = 0, ag = 0, ab = 0, an = 0;
    for (let i = 0; i < px.length; i += 4) {
      if (px[i + 3] < 128) continue;
      const r = px[i], gr = px[i + 1], bl = px[i + 2];
      ar += r; ag += gr; ab += bl; an += 1;
      const max = Math.max(r, gr, bl), min = Math.min(r, gr, bl);
      const sat = max === 0 ? 0 : (max - min) / max;
      const lum = (r + gr + bl) / 765;
      const weight = (0.25 + sat) * (lum > 0.08 && lum < 0.94 ? 1 : 0.25);
      const key = ((r >> 3) << 10) | ((gr >> 3) << 5) | (bl >> 3);
      const bkt = buckets.get(key);
      if (bkt) { bkt.r += r; bkt.g += gr; bkt.b += bl; bkt.n += 1; bkt.score += weight; }
      else buckets.set(key, { r, g: gr, b: bl, n: 1, score: weight });
    }
    let best = null;
    for (const bkt of buckets.values()) if (!best || bkt.score > best.score) best = bkt;
    const avg = an ? [Math.round(ar / an), Math.round(ag / an), Math.round(ab / an)] : [72, 62, 130];
    const vib = best ? [Math.round(best.r / best.n), Math.round(best.g / best.n), Math.round(best.b / best.n)] : avg;
    colors = { vibrant: vib, average: avg };
    const [h, s] = hsl(vib[0], vib[1], vib[2]);
    if (s > 0.14) el.style.setProperty('--st-acc', `hsl(${Math.round(h * 360)} 78% 72%)`);
    updateWashes();
    if (look === 'vinyl') paintPlatterCanvas($('.st-grooves'));
  };
  img.src = src;
}

function hsl(r, g, b) {
  const x = Math.max(r, g, b) / 255, n = Math.min(r, g, b) / 255, d = x - n, l = (x + n) / 2;
  if (!d) return [0, 0, l];
  const h = x === r / 255 ? ((g - b) / 255 / d + 6) % 6 : x === g / 255 ? (b - r) / 255 / d + 2 : (r - g) / 255 / d + 4;
  return [h / 6, d / (1 - Math.abs(2 * l - 1)), l];
}

// MARK: Drift Unfocus Kaleidoscope WebGL Shader (SUB/WAVE drift/unfocus.ts)

const DRIFT_VERT = 'attribute vec2 aPos; void main() { gl_Position = vec4(aPos, 0.0, 1.0); }';
const DRIFT_FRAG = `precision mediump float;
uniform vec2 uRes; uniform float uTime; uniform vec3 uA; uniform vec3 uB; uniform float uBass;
const float TAU = 6.2831853;
mat2 rot(float a) { float c = cos(a), s = sin(a); return mat2(c, -s, s, c); }
void main() {
  vec2 p = (gl_FragCoord.xy - 0.5 * uRes) / min(uRes.x, uRes.y);
  float t = uTime, r = length(p);
  float seg = TAU / 6.0;
  float a = atan(p.y, p.x) + t * 0.05;
  a = abs(mod(a, seg) - 0.5 * seg);
  vec2 folded = r * vec2(cos(a), sin(a));
  float fold = 0.5 + 0.5 * sin(t * 0.11);
  vec2 q = mix(p * rot(t * 0.03), folded, 0.25 + 0.75 * fold) * 1.55;
  float amp = 0.52 + 0.3 * uBass, f = 1.3;
  for (int i = 0; i < 4; i++) {
    float fi = float(i);
    q += amp * vec2(sin(q.y * f + t * 0.28 + fi * 1.7), cos(q.x * f - t * 0.24 + fi * 2.3)) / f;
    q = q * rot(0.68 + 0.05 * sin(t * 0.13 + fi));
    f *= 1.35;
  }
  float field = 0.5 + 0.5 * sin(q.x * 1.9 + q.y * 1.4 + sin(r * 7.0 - t * 0.7) * 0.45);
  vec3 col = mix(uB * 0.55, uA * 0.85, field);
  col += 0.12 * vec3(sin(field * TAU), sin(field * TAU + 2.1), sin(field * TAU + 4.2));
  col *= 0.46 + 0.14 * uBass;
  gl_FragColor = vec4(clamp(col, 0.0, 0.85), 1.0);
}`;

function startDriftGl() {
  destroyDriftGl();
  const cv = $('#st-unfocus-gl');
  if (!cv) return;
  const gl = cv.getContext('webgl', { antialias: false, powerPreference: 'low-power' });
  if (!gl) return;
  const prog = gl.createProgram();
  for (const [kind, src] of [[gl.VERTEX_SHADER, DRIFT_VERT], [gl.FRAGMENT_SHADER, DRIFT_FRAG]]) {
    const s = gl.createShader(kind);
    gl.shaderSource(s, src); gl.compileShader(s); gl.attachShader(prog, s);
  }
  gl.linkProgram(prog);
  if (!gl.getProgramParameter(prog, gl.LINK_STATUS)) return;
  gl.useProgram(prog);
  const buf = gl.createBuffer();
  gl.bindBuffer(gl.ARRAY_BUFFER, buf);
  gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([-1, -1, 1, -1, -1, 1, 1, 1]), gl.STATIC_DRAW);
  const loc = gl.getAttribLocation(prog, 'aPos');
  gl.enableVertexAttribArray(loc);
  gl.vertexAttribPointer(loc, 2, gl.FLOAT, false, 0, 0);
  driftGl = {
    cv, gl, start: performance.now(),
    uRes: gl.getUniformLocation(prog, 'uRes'),
    uTime: gl.getUniformLocation(prog, 'uTime'),
    uA: gl.getUniformLocation(prog, 'uA'),
    uB: gl.getUniformLocation(prog, 'uB'),
    uBass: gl.getUniformLocation(prog, 'uBass'),
  };
}

function paintDriftGl(now) {
  if (!driftGl) return;
  const { cv, gl } = driftGl;
  const w = cv.clientWidth || 1, h = cv.clientHeight || 1;
  const scale = Math.min(1, 520 / Math.max(w, h));
  const bw = Math.max(1, Math.round(w * scale)), bh = Math.max(1, Math.round(h * scale));
  if (cv.width !== bw || cv.height !== bh) { cv.width = bw; cv.height = bh; }
  gl.viewport(0, 0, bw, bh);
  const tSec = (now - driftGl.start) / 1000;
  const bpm = trackMeta.bpm || 110;
  const bass = base.on ? (0.5 + 0.5 * Math.sin(tSec * (bpm / 60) * Math.PI * 2)) ** 2 * (trackMeta.energy || 0.55) : 0.15;
  gl.uniform2f(driftGl.uRes, bw, bh);
  gl.uniform1f(driftGl.uTime, tSec);
  gl.uniform3f(driftGl.uA, colors.vibrant[0] / 255, colors.vibrant[1] / 255, colors.vibrant[2] / 255);
  gl.uniform3f(driftGl.uB, colors.average[0] / 255, colors.average[1] / 255, colors.average[2] / 255);
  gl.uniform1f(driftGl.uBass, bass);
  gl.drawArrays(gl.TRIANGLE_STRIP, 0, 4);
}

function destroyDriftGl() {
  if (driftGl?.gl) driftGl.gl.getExtension('WEBGL_lose_context')?.loseContext();
  driftGl = null;
}

// MARK: lyrics

async function loadLyrics(mine) {
  const box = $('.st-lyrics');
  const tools = $('#st-lyr-tools');
  lines = []; line = -1; translatedLines = null; lyricOffsetMs = 0;
  box.innerHTML = '';
  if (tools) tools.hidden = true;
  if ($('#st-off-label')) $('#st-off-label').textContent = '0.0s';
  if ($('#st-lyr-translate')) $('#st-lyr-translate').textContent = t('stage.translate');
  el.classList.add('no-lyrics');
  if (!track) return;
  const q = new URLSearchParams({ title: track.title, artist: track.artist || '', album: track.album || '' });
  if (track.length) q.set('duration', Math.round(track.length));
  let d = null;
  try {
    const [lyr, off] = await Promise.all([
      apiGet(`/api/lyrics?${q}`),
      track.rating_key ? apiGet(`/api/lyrics/offset?key=${encodeURIComponent(track.rating_key)}`).catch(() => null) : null,
    ]);
    d = lyr;
    if (typeof off?.offset_ms === 'number') {
      lyricOffsetMs = off.offset_ms;
      if ($('#st-off-label')) $('#st-off-label').textContent = `${(lyricOffsetMs / 1000).toFixed(1)}s`;
    }
  } catch (_) { /* no lyrics is no problem */ }
  if (mine !== turn || !el.open) return;
  if (d?.synced?.length) {
    lines = d.synced;
    box.classList.add('synced');
    renderLyricsLines();
  } else if (d?.plain) {
    box.innerHTML = d.plain.split('\n').map(l => `<p>${esc(l) || '&nbsp;'}</p>`).join('');
    box.classList.remove('synced');
  } else return;
  if (tools) tools.hidden = false;
  box.scrollTop = 0;
  el.classList.remove('no-lyrics');
}

function renderLyricsLines() {
  const box = $('.st-lyrics');
  if (!box) return;
  if (lines.length) {
    box.innerHTML = lines.map((l, i) => {
      const tr = translatedLines?.[i];
      return `<p data-l="${i}">${esc(l.text) || '♪'}${tr && tr !== l.text ? `<span class="st-lyr-tr">${esc(tr)}</span>` : ''}</p>`;
    }).join('');
    line = -1;
    moveLyrics(Math.max(0, position()));
  } else if (translatedLines) {
    $$('p', box).forEach((p, i) => {
      const orig = p.firstChild?.textContent || p.textContent;
      const tr = translatedLines[i];
      p.innerHTML = `${esc(orig)}${tr && tr !== orig ? `<span class="st-lyr-tr">${esc(tr)}</span>` : ''}`;
    });
  }
}

function moveLyrics(at) {
  if (!lines.length) return;
  const shifted = at + (lyricOffsetMs / 1000);
  let i = lines.findIndex(l => l.time > shifted + 0.25) - 1;
  if (i === -2) i = lines.length - 1;
  if (i === line) return;
  line = i;
  const box = $('.st-lyrics');
  $$('p', box).forEach((p, n) => { p.classList.toggle('now', n === i); p.classList.toggle('past', n < i); });
  const p = box.children[Math.max(0, i)];
  const currentText = lines[Math.max(0, i)]?.text?.trim() || '';
  const grooveLine = $('.st-groove-lyric');
  if (grooveLine) grooveLine.textContent = currentText;
  const glassLine = $('#st-glass-lyric');
  if (glassLine && currentText) glassLine.textContent = currentText;
  box.scrollTo({ top: p.offsetTop - box.clientHeight * 0.38, behavior: still.matches || isLite() ? 'auto' : 'smooth' });
}

// MARK: sound and host

async function loadSound(mine) {
  el.style.setProperty('--st-beat', '1s');
  nerdsData = null;
  const soundLine = $('.st-sound', el);
  const chip = $('#st-nerds-btn', el), pop = $('#st-nerds-pop', el), cue = $('#st-bar-cue', el);
  if (soundLine) soundLine.hidden = false;
  if (chip) chip.hidden = true;
  if (pop) { pop.hidden = true; pop.innerHTML = ''; }
  if (cue) cue.hidden = true;
  if (!track?.rating_key) return;
  try {
    const [sonicRes, nerds] = await Promise.all([
      apiPost('/api/sonic/tracks', { track_keys: [track.rating_key] }).catch(() => null),
      apiGet(`/api/track/nerds?key=${encodeURIComponent(track.rating_key)}`).catch(() => null),
    ]);
    if (mine !== turn) return;
    const t0 = sonicRes?.tracks?.[0];
    if (t0) {
      const { bpm, camelot, year, energy } = t0;
      trackMeta = { bpm: bpm || 110, energy: typeof energy === 'number' ? energy : 0.55, camelot: camelot || '', year };
      if (bpm) el.style.setProperty('--st-beat', `${(60 / bpm).toFixed(3)}s`);
      $('.st-sound').textContent = [year, bpm ? `${Math.round(bpm)} bpm` : '', camelot].filter(Boolean).join(' · ');
      updateUnitMeta();
      if (look === 'vinyl') paintPlatterCanvas($('.st-grooves'));
    }
    if (nerds && chip && pop) {
      nerdsData = nerds;
      const year = nerds.year || trackMeta.year || '';
      const chipParts = [
        year ? String(year) : '',
        nerds.format || '',
        nerds.bpm ? `${Math.round(nerds.bpm)} BPM` : '',
        nerds.camelot || '',
        nerds.ending_kind ? nerds.ending_kind : '',
      ].filter(Boolean);
      if (chipParts.length) {
        chip.textContent = chipParts.join(' · ');
        chip.hidden = false;
        if (soundLine) soundLine.hidden = true;
        const rows = [
          [t('stage.format'), nerds.format || '—'],
          ['BPM', nerds.bpm ? `${Math.round(nerds.bpm)}${nerds.bpm_confidence ? ` (${Math.round(nerds.bpm_confidence * 100)}%)` : ''}` : '—'],
          ['Camelot', [nerds.camelot, nerds.key_root, nerds.key_mode].filter(Boolean).join(' ') || '—'],
          [t('stage.loudness'), nerds.loudness != null ? `${nerds.loudness.toFixed(1)} dB` : '—'],
          [t('stage.valence'), nerds.valence != null ? `${Math.round(nerds.valence * 100)}%` : '—'],
          [t('stage.ending'), nerds.ending_kind || '—'],
          [t('stage.plays'), String(nerds.plays ?? 0)],
          [t('stage.moods'), (nerds.moods || []).map(m => m.name).join(', ') || '—'],
        ];
        pop.innerHTML = `<strong>${esc(t('stage.nerds'))}</strong><dl>${rows.map(([k, v]) => `<dt>${esc(k)}</dt><dd class="mono">${esc(v)}</dd>`).join('')}</dl>`;
      }
      if (cue && nerds.wind_down && nerds.duration && nerds.wind_down > 0) {
        const pctLeft = Math.max(5, Math.min(98, ((nerds.duration - nerds.wind_down) / nerds.duration) * 100));
        cue.style.left = `${pctLeft.toFixed(1)}%`;
        cue.title = nerds.ending_kind || t('stage.ending');
        cue.hidden = false;
      }
    }
  } catch (_) { /* extra information only */ }
}

function stopHostCycle() {
  clearTimeout(hostTimer);
  hostTimer = null;
}

function scheduleHostNext() {
  stopHostCycle();
  if (hostCards.length <= 1 || hostPaused || document.hidden || !el?.open) return;
  const ms = hostCards[hostIdx]?.ai ? 18000 : 13000;
  hostTimer = setTimeout(() => {
    if (!el?.open || hostCards.length <= 1 || hostPaused || document.hidden) return;
    hostIdx = (hostIdx + 1) % hostCards.length;
    renderHostCard(true);
    scheduleHostNext();
  }, ms);
}

function renderHostCard(animate = false) {
  const box = $('.st-host');
  if (!box) return;
  if (!hostCards.length) {
    box.hidden = true;
    box.innerHTML = '';
    return;
  }
  box.hidden = false;
  const card = hostCards[hostIdx];
  const multi = hostCards.length > 1;
  const durSec = card.ai ? 18 : 13;
  box.innerHTML = `
    <div class="st-host-head">
      <div class="st-host-badges">
        <span class="st-host-tag${card.ai ? ' is-ai' : ''}">${card.ai ? '✦' : '♪'} ${esc(card.tag || t('stage.voice'))}</span>
        ${card.source ? `<span class="st-host-src">${esc(card.source)}</span>` : ''}
      </div>
      ${multi ? `<div class="st-host-nav">
        <button type="button" class="st-host-btn" data-h="-1" aria-label="${esc(t('stage.prevFact'))}">‹</button>
        <span class="st-host-cnt mono">${hostIdx + 1}/${hostCards.length}</span>
        <button type="button" class="st-host-btn" data-h="1" aria-label="${esc(t('stage.nextFact'))}">›</button>
      </div>` : ''}
    </div>
    <p class="st-host-body${animate ? ' swap' : ''}"${multi ? ` title="${esc(t('stage.nextFact'))}"` : ''}>${esc(card.text)}</p>
    ${multi ? `<div class="st-host-foot">
      <div class="st-host-dots">${hostCards.map((_, i) => `<button type="button" data-hi="${i}" class="${i === hostIdx ? 'on' : ''}" aria-label="${i + 1} / ${hostCards.length}"></button>`).join('')}</div>
      <span class="st-host-prog" aria-hidden="true"><i style="animation-duration:${durSec}s"></i></span>
    </div>` : ''}`;
  const bodyEl = $('.st-host-body', box);
  if (bodyEl) requestAnimationFrame(() => bodyEl.classList.toggle('has-more', bodyEl.scrollHeight > bodyEl.clientHeight + 4));
}

async function host() {
  const box = $('.st-host'), mine = track, asked = voice;
  stopHostCycle();
  hostCards = [];
  hostIdx = 0;
  window.speechSynthesis?.cancel();
  if (voice === 'off' || (!track?.rating_key && !track?.title)) {
    box.hidden = true;
    box.innerHTML = '';
    return;
  }
  if (voice !== 'facts') {
    box.hidden = false;
    box.innerHTML = `<div class="st-host-head"><div class="st-host-badges"><span class="st-host-tag is-ai">✦ ${esc(t('stage.hostThinking'))}</span></div></div>
      <div class="st-host-shimmer" aria-hidden="true"><i></i><i></i></div>`;
  } else {
    box.hidden = true;
    box.innerHTML = '';
  }
  const q = new URLSearchParams({ style: voice, lang: lang() });
  if (track.rating_key) q.set('key', track.rating_key);
  if (track.title) q.set('title', track.title);
  if (track.artist) q.set('artist', track.artist);
  if (track.album) q.set('album', track.album);
  if (last?.rating_key && last.zone_id === track.zone_id) q.set('previous', last.rating_key);
  try {
    const d = await apiGet(`/api/dj/host?${q}`);
    if (mine !== track || asked !== voice || !el.open) return;
    const rawCards = Array.isArray(d.cards) && d.cards.length
      ? d.cards
      : (d.text ? [{ tag: t(`stage.voice.${voice}`), source: d.ai ? 'AI DJ' : null, text: d.text, ai: Boolean(d.ai) }] : []);
    if (!rawCards.length) {
      box.hidden = true;
      box.innerHTML = '';
      return;
    }
    hostCards = rawCards;
    hostIdx = 0;
    renderHostCard(true);
    scheduleHostNext();
    pushBooth({ track: `${track.artist || ''} — ${track.title}`, text: hostCards[0].text });
    if (aloud) say(hostCards[0].text);
  } catch (_) {
    if (mine === track && asked === voice) {
      box.hidden = true;
      box.innerHTML = '';
    }
  }
}

function say(text) {
  if (!text || !window.speechSynthesis) return;
  const u = new SpeechSynthesisUtterance(text);
  u.lang = lang() === 'nl' ? 'nl-NL' : 'en-US';
  window.speechSynthesis.cancel();
  window.speechSynthesis.speak(u);
}

function tick(now) {
  if (!el.open) return;
  frame = requestAnimationFrame(tick);
  const slot = restSlot(now);
  if (slot !== lastSlot) {
    lastSlot = slot;
    if (driftGl && !isLite()) paintDriftGl(now);
    if (look === 'glass' && !isLite()) {
      const lens = $('#st-glass-lens');
      if (lens) {
        const ptrActive = glassPtr && (now - glassPtr.at) < 3500;
        const ox = ptrActive ? (glassPtr.x - 0.5) * 34 : Math.sin(now * 0.00055) * 16;
        const oy = ptrActive ? (glassPtr.y - 0.5) * 26 : Math.cos(now * 0.00043) * 12;
        lens.style.transform = `translate(${ox.toFixed(1)}px, ${oy.toFixed(1)}px)`;
      }
    }
  }
  if (!track) return;
  const length = track.length || 0, at = Math.max(0, length ? Math.min(length, position()) : position()), text = clock(at);
  if ($('#st-at').textContent !== text) {
    $('#st-at').textContent = text;
    $('#st-of').textContent = length ? clock(length) : '';
    const done = length ? at / length : 0;
    $('.st-bar i').style.width = `${done * 100}%`;
    el.style.setProperty('--st-done', done);
    const vfd = $('.st-vfd-time');
    if (vfd) vfd.textContent = text;
    const unitTime = $('.st-unit-time');
    if (unitTime) unitTime.textContent = text;
    const knob = $('.st-knob-mark');
    if (knob) knob.style.transform = `rotate(${(-135 + done * 270).toFixed(1)}deg)`;
  }
  moveLyrics(at);
}
