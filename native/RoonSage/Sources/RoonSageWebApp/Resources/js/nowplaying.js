import { apiGet, apiPost, apiPut } from './api.js';
import { t, lang } from './i18n.js';
import { $, $$, esc, toast, busy } from './ui.js';
import { isLite, restSlot } from './motion.js';
const openArtistModal = (name) => import('./artist.js').then(m => m.openArtistModal(name));
import { DEVICE, setDeviceDuck } from './device.js';
import { nowPlaying, onRoon, refreshRoon, chooseZone, zoneList, control, seek, setVolume, addUpcoming, setRoonWhisper } from './roon.js';

// Full-screen Listening Room 2.0 — inspired by SUB/WAVE (github.com/perminder-klair/subwave, MIT):
// 6 looks (cover, drift + kaleidoscope unfocus, platter 2.0 + dive-to-needle, liquid glass lens,
// Unit SW-9 receiver, retro VFD), dual-layer 20s GPU crossfade washes, 5-bit cover color extraction,
// synced lyrics, look-adaptive AI DJ host + Liner Notes sheet + smart TTS/ducking + persistent booth log.

const LOOKS = ['cover', 'drift', 'vinyl', 'glass', 'unit', 'retro'];
const VOICES = ['off', 'facts', 'auto', 'warm', 'expert', 'night'];
const MOB_VIEWS = ['both', 'dj', 'lyrics'];
const BOOTH_KEY = 'roonsage_booth_log_v2';
const still = matchMedia('(prefers-reduced-motion: reduce)');
const safeURL = (u) => (typeof u === 'string' && /^https:\/\//i.test(u) ? u : null);

const pref = (key, allowed) => {
  try { const v = localStorage.getItem(`roonsage_stage_${key}`); if (allowed.includes(v)) return v; } catch (_) { /* default */ }
  return allowed[0];
};
const prefRaw = (key, fallback = '') => {
  try { const v = localStorage.getItem(`roonsage_stage_${key}`); return v === null ? fallback : v; } catch (_) { return fallback; }
};
const keep = (key, v) => { try { localStorage.setItem(`roonsage_stage_${key}`, v); } catch (_) { /* session only */ } };

let el, linerEl, stop, frame, idle, lock;
let look = pref('look', LOOKS), voice = pref('voice', ['auto', ...VOICES]), mobView = pref('mob_view', MOB_VIEWS), aloud = pref('aloud', ['no', 'yes']) === 'yes';
let speechVoice = prefRaw('speech_voice', ''), speechRate = Math.max(0.85, Math.min(1.25, Number(prefRaw('speech_rate', '1')) || 1));
let speechTiming = pref('speech_timing', ['auto', 'manual']), duckRoon = pref('duck_roon', ['no', 'yes']) === 'yes';
let focused = false, logOpen = false;
let track = null, last = null, lines = [], line = -1, base = { at: 0, position: 0 }, turn = 0;
let trackMeta = { bpm: 110, energy: 0.55, camelot: '', year: null };
let nerdsData = null, lyricOffsetMs = 0, translatedLines = null;
let colors = { vibrant: [123, 108, 246], average: [72, 62, 130] };
let washFront = 0, lastSlot = -1;
let driftGl = null, glassPtr = null;
let hostCards = [], hostIdx = 0, hostTimer = null, hostPaused = false, hostMeta = { resolvedStyle: null, transition: null };
let isSpeaking = false, speakingCardIdx = -1, preDuckRoonVol = null, preDuckZoneID = null, linerBound = false;
let seeking = false, seekFrac = 0, hostSwiped = false;
const boothLog = loadBoothLog();

function loadBoothLog() {
  try {
    const raw = sessionStorage.getItem(BOOTH_KEY);
    const parsed = raw ? JSON.parse(raw) : [];
    if (!Array.isArray(parsed)) return [];
    return parsed.slice(0, 24).map(item => ({ ...item, at: new Date(item.at || Date.now()) }));
  } catch (_) { return []; }
}

function saveBoothLog() {
  try {
    sessionStorage.setItem(BOOTH_KEY, JSON.stringify(boothLog.slice(0, 24).map(item => ({
      ...item, at: item.at instanceof Date ? item.at.toISOString() : String(item.at),
    }))));
  } catch (_) { /* quota or privacy mode */ }
}

const HOST_ICONS = {
  ai: '<path d="M12 3l1.7 4.7L18.5 9.5l-4.8 1.8L12 16l-1.7-4.7-4.8-1.8 4.8-1.8z"/>',
  library: '<path d="M12 20S4 15 4 9.3A4.3 4.3 0 0 1 12 7a4.3 4.3 0 0 1 8 2.3C20 15 12 20 12 20z"/>',
  recording: '<rect x="9" y="3" width="6" height="11" rx="3"/><path d="M5 11a7 7 0 0 0 14 0M12 18v3M8 21h8"/>',
  credits: '<path d="M4 7h10M4 12h16M4 17h8M17 5l2 2-5 5-2-2z"/>',
  connections: '<path d="M10 13a5 5 0 0 0 7.1 0l2.1-2.1a5 5 0 0 0-7.1-7.1L10.8 5M14 11a5 5 0 0 0-7.1 0l-2.1 2.1a5 5 0 0 0 7.1 7.1l1.3-1.3"/>',
  cross_link: '<circle cx="6" cy="6" r="2.5"/><circle cx="18" cy="6" r="2.5"/><circle cx="12" cy="18" r="2.5"/><path d="M8.3 7.1l3.1 8.5M15.7 7.1l-3.1 8.5M8.5 6h7"/>',
  album: '<circle cx="12" cy="12" r="9"/><circle cx="12" cy="12" r="3"/>',
  album_credits: '<path d="M4 21v-7M4 10V3M12 21v-9M12 8V3M20 21v-5M20 12V3M1 14h6M9 8h6M17 16h6"/>',
  theme: '<path d="M12 3l1.6 4.4L18 9l-4.4 1.6L12 15l-1.6-4.4L6 9l4.4-1.6zM5 19l4-1M15 19l4-1"/>',
  release: '<path d="M20.6 13.4l-7.2 7.2a2 2 0 0 1-2.8 0L3 13V3h10l7.6 7.6a2 2 0 0 1 0 2.8z"/><circle cx="7.5" cy="7.5" r="1.5"/>',
  lineup: '<circle cx="9" cy="8" r="3"/><circle cx="17" cy="9" r="2.5"/><path d="M3 19a6 6 0 0 1 12 0M14 19a4.5 4.5 0 0 1 7-3.6"/>',
  mood: '<path d="M3 12h3l2-6 3 12 3-8 2 4 2-2h3"/>',
  popularity: '<path d="M12 3l2.9 5.9 6.5.9-4.7 4.6 1.1 6.5L12 17.8 6.2 20.9l1.1-6.5L2.6 9.8l6.5-.9z"/>',
  similar: '<circle cx="6" cy="12" r="2.5"/><circle cx="18" cy="6" r="2.5"/><circle cx="18" cy="18" r="2.5"/><path d="M8.3 11l7.4-4M8.3 13l7.4 4"/>',
  up_next: '<path d="M4 5l11 7-11 7zM18 5v14"/>',
  story: '<path d="M4 5.5A2.5 2.5 0 0 1 6.5 3H20v16H6.5A2.5 2.5 0 0 0 4 21.5z"/><path d="M8 7h8M8 11h8"/>',
  notes: '<path d="M6 3h9l4 4v14H6z"/><path d="M14 3v5h5M9 13h6M9 17h4"/>',
  biography: '<circle cx="12" cy="8" r="3.5"/><path d="M5 20a7 7 0 0 1 14 0"/>',
  wiki: '<circle cx="12" cy="12" r="9"/><path d="M3 12h18M12 3a14 14 0 0 1 0 18M12 3a14 14 0 0 0 0 18"/>',
  fact: '<path d="M9 18V6l11-2v12"/><circle cx="6.5" cy="18" r="2.5"/><circle cx="17.5" cy="16" r="2.5"/>',
};
const hostIcon = (kind) => `<svg class="st-host-ico" viewBox="0 0 24 24" aria-hidden="true">${HOST_ICONS[kind] || HOST_ICONS.fact}</svg>`;

function getMatchingVoices() {
  if (!window.speechSynthesis) return [];
  const want = lang() === 'nl' ? 'nl' : 'en';
  const all = window.speechSynthesis.getVoices() || [];
  const matches = all.filter(v => (v.lang || '').toLowerCase().startsWith(want));
  const rank = (v) => {
    const n = `${v.name} ${v.voiceURI}`.toLowerCase();
    let s = 0;
    if (/premium|enhanced|siri|neural|natural/.test(n)) s += 10;
    if (/google/.test(n)) s += 6;
    if (v.localService) s += 2;
    return s;
  };
  return (matches.length ? matches : all).slice().sort((a, b) => rank(b) - rank(a) || a.name.localeCompare(b.name));
}

function pickSpeechVoice() {
  const list = getMatchingVoices();
  if (!list.length) return null;
  if (speechVoice) {
    const exact = window.speechSynthesis.getVoices().find(v => v.voiceURI === speechVoice);
    if (exact) return exact;
  }
  return list[0];
}

function duckPlayback(active) {
  const now = nowPlaying();
  if (now.zone?.id === DEVICE) {
    setDeviceDuck(active);
    return;
  }
  if (!duckRoon && !active && preDuckRoonVol === null) return;
  if (active) {
    if (!duckRoon || preDuckRoonVol !== null) return;
    const v = now.zone?.volume;
    if (!v || typeof v.value !== 'number') return;
    preDuckRoonVol = v.value;
    preDuckZoneID = now.zone.id;
    const span = (v.max ?? 100) - (v.min ?? 0);
    const dipped = Math.max(v.min ?? 0, Math.round(v.value - span * 0.22));
    if (dipped < v.value) setVolume('absolute', dipped);
  } else if (preDuckRoonVol !== null) {
    const restore = preDuckRoonVol;
    const zID = preDuckZoneID;
    preDuckRoonVol = null;
    preDuckZoneID = null;
    if (!zID || nowPlaying().zone?.id === zID) setVolume('absolute', restore);
  }
}

function stopSpeaking() {
  isSpeaking = false;
  speakingCardIdx = -1;
  window.speechSynthesis?.cancel();
  duckPlayback(false);
  $('.st-host')?.classList.remove('is-speaking');
  syncSpeakButtons();
}

function syncSpeakButtons() {
  if (el) {
    const btn = $('[data-h-speak]', el);
    if (btn) {
      const on = isSpeaking && speakingCardIdx === hostIdx;
      btn.setAttribute('aria-pressed', String(on));
      btn.title = t(on ? 'stage.stopSpeaking' : 'stage.speakCard');
      btn.setAttribute('aria-label', t(on ? 'stage.stopSpeaking' : 'stage.speakCard'));
    }
  }
  if (linerEl?.open) {
    $$('[data-liner-speak]', linerEl).forEach((b) => {
      const idx = Number(b.dataset.linerSpeak);
      const on = isSpeaking && speakingCardIdx === idx;
      b.setAttribute('aria-pressed', String(on));
      b.textContent = on ? `■ ${t('stage.stopSpeaking')}` : `♪ ${t('stage.speakCard')}`;
    });
  }
}

function speechSettingsHTML(prefix) {
  if (!window.speechSynthesis) return '';
  const voices = getMatchingVoices();
  const voiceOpts = `<option value="">${esc(t('stage.voiceDefault'))}</option>` +
    voices.map(v => `<option value="${esc(v.voiceURI)}" ${v.voiceURI === speechVoice ? 'selected' : ''}>${esc(v.name)} (${esc(v.lang)})</option>`).join('');
  return `
    <label class="field">${esc(t('stage.voiceChoice'))}<select data-speech-voice id="${prefix}-voice">${voiceOpts}</select></label>
    <label class="field">${esc(t('stage.speechRate'))} <span class="mono" data-speech-rate-lbl>${speechRate.toFixed(2)}×</span>
      <input type="range" data-speech-rate min="0.85" max="1.25" step="0.05" value="${speechRate}"></label>
    <label class="field">${esc(t('stage.speechTiming'))}<select data-speech-timing>
      <option value="auto" ${speechTiming === 'auto' ? 'selected' : ''}>${esc(t('stage.speechAuto'))}</option>
      <option value="manual" ${speechTiming === 'manual' ? 'selected' : ''}>${esc(t('stage.speechManual'))}</option>
    </select></label>
    <label class="check"><input type="checkbox" data-speech-duck-roon ${duckRoon ? 'checked' : ''}> ${esc(t('stage.duckRoon'))}</label>`;
}

function wireSpeechSettings(container) {
  if (!container) return;
  const vSel = $('[data-speech-voice]', container);
  if (vSel) vSel.onchange = (e) => { speechVoice = e.target.value; keep('speech_voice', speechVoice); };
  const rIn = $('[data-speech-rate]', container);
  if (rIn) rIn.oninput = (e) => {
    speechRate = Number(e.target.value) || 1;
    keep('speech_rate', String(speechRate));
    const lbl = $('[data-speech-rate-lbl]', container);
    if (lbl) lbl.textContent = `${speechRate.toFixed(2)}×`;
  };
  const tSel = $('[data-speech-timing]', container);
  if (tSel) tSel.onchange = (e) => { speechTiming = e.target.value; keep('speech_timing', speechTiming); };
  const dChk = $('[data-speech-duck-roon]', container);
  if (dChk) dChk.onchange = (e) => { duckRoon = Boolean(e.target.checked); keep('duck_roon', duckRoon ? 'yes' : 'no'); };
}

window.speechSynthesis?.addEventListener?.('voiceschanged', () => {
  const sel = $('#st-pop-speech-voice');
  if (sel) {
    sel.innerHTML = `<option value="">${esc(t('stage.voiceDefault'))}</option>` +
      getMatchingVoices().map(v => `<option value="${esc(v.voiceURI)}" ${v.voiceURI === speechVoice ? 'selected' : ''}>${esc(v.name)} (${esc(v.lang)})</option>`).join('');
  }
});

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
  frame = requestAnimationFrame(tick);
  wake();
  awake();
}

export function closeStage() {
  if (linerEl?.open) linerEl.close();
  if (!el?.open) return;
  stop?.();
  stopHostCycle();
  clearTimeout(idle);
  cancelAnimationFrame(frame);
  destroyDriftGl();
  stopSpeaking();
  lock?.release().catch(() => {});
  lock = null;
  if (document.fullscreenElement) document.exitFullscreen().catch(() => {});
  el.close();
}

/// Back to the page underneath; there is none when the address opened straight into this room.
const leave = () => { location.hash = `#${$('.panel.active')?.id.slice('tab-'.length) || 'maken'}`; };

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
  if (boothLog.length > 24) boothLog.length = 24;
  saveBoothLog();
  renderBoothLog();
}

function renderBoothLog() {
  const list = $('#st-booth-list');
  if (!list) return;
  if (!boothLog.length) {
    list.innerHTML = `<p class="st-booth-empty">${esc(t('stage.boothEmpty'))}</p>`;
    return;
  }
  list.innerHTML = boothLog.map((item, idx) => {
    const thumb = item.artKey
      ? `<img class="st-booth-thumb" src="/api/art/${encodeURIComponent(item.artKey)}?size=120" alt="" loading="lazy">`
      : `<span class="st-booth-thumb st-booth-ph">${esc((item.artist || '♪').trim()[0]?.toUpperCase() || '♪')}</span>`;
    const timeStr = item.at instanceof Date ? item.at.toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' }) : '';
    return `
      <article class="st-booth-item">
        <button type="button" class="st-booth-row" data-booth-idx="${idx}">
          ${thumb}
          <div class="st-booth-copy">
            <div class="st-booth-meta"><b>${esc(item.track || '')}</b><span class="mono">${esc(timeStr)}</span></div>
            <div class="st-booth-pills">
              ${item.styleLabel ? `<span class="st-booth-pill">${esc(item.styleLabel)}</span>` : ''}
              ${item.transition ? `<span class="st-booth-pill mono">${esc(item.transition)}</span>` : ''}
            </div>
            <p>${esc(item.text)}</p>
          </div>
        </button>
      </article>`;
  }).join('');
  list.onclick = (e) => {
    const b = e.target.closest('[data-booth-idx]');
    if (!b) return;
    const item = boothLog[Number(b.dataset.boothIdx)];
    if (item?.artist) openArtistModal(item.artist);
  };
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
      <details class="st-pop-details">
        <summary>${esc(t('stage.voiceChoice'))} &amp; ${esc(t('stage.speechRate'))}</summary>
        <div class="st-pop-speech" id="st-pop-speech">${speechSettingsHTML('st-pop-speech')}</div>
      </details>
    </div>
    <main class="st-main">
      <div class="st-left">
        <div class="st-track-bar">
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
        </div>
        <div class="st-host" aria-live="polite" hidden></div>
      </div>
      <div class="st-lyrics-col">
        <button type="button" class="st-lyr-trigger st-lyr-desk-btn" id="st-lyr-tools-btn" hidden aria-expanded="false" aria-controls="st-lyr-tools" aria-label="${esc(t('stage.lyricTools'))}" title="${esc(t('stage.lyricTools'))}">
          <svg class="ico" viewBox="0 0 24 24" aria-hidden="true"><path d="M5 8h10M10 6v2c0 4.2-2.2 7.2-5 9M7.5 11.5c1.3 2 3.1 3.7 5.5 5M14 19l3.2-8.5L20.5 19M15.1 16.2h4.3"/></svg>
        </button>
        <div class="st-lyrics" tabindex="0" aria-label="${esc(t('stage.lyrics'))}"></div>
      </div>
    </main>
    <div class="st-lyr-tools" id="st-lyr-tools" hidden>
      <div class="st-lyr-off-group">
        <button type="button" class="st-lyr-pill" data-lyr-off="-200" aria-label="${esc(t('stage.offset'))} −0.2s">−0.2s</button>
        <span class="mono" id="st-off-label">0.0s</span>
        <button type="button" class="st-lyr-pill" data-lyr-off="200" aria-label="${esc(t('stage.offset'))} +0.2s">+0.2s</button>
      </div>
      <button type="button" class="st-lyr-pill is-primary" id="st-lyr-translate">${esc(t('stage.translate'))}</button>
    </div>
    <aside class="st-booth-drawer" id="st-booth-drawer" hidden>
      <div class="st-booth-head"><strong>${esc(t('stage.boothLog'))}</strong><div class="st-booth-actions"><button type="button" class="btn sm ghost" id="st-log-clear">${esc(t('stage.clearLog'))}</button><button type="button" class="icon-btn" id="st-log-close" aria-label="${esc(t('common.close'))}">×</button></div></div>
      <div class="st-booth-list" id="st-booth-list"></div>
    </aside>
    <footer class="st-foot">
      <span class="mono st-time" id="st-at">0:00</span>
      <div class="st-bar" id="st-bar" role="slider" tabindex="0" aria-label="${esc(t('stage.seek'))}" aria-valuemin="0" aria-valuemax="100" aria-valuenow="0">
        <span class="st-bar-track"><i></i><em class="st-bar-cue" id="st-bar-cue" hidden></em></span>
      </div>
      <span class="mono st-time" id="st-of"></span>
      <div class="st-foot-row">
        <span class="st-vol-spacer"></span>
        <div class="st-buttons">
          <button class="icon-btn" data-do="previous" aria-label="${esc(t('roon.prev'))}"><svg class="ico-fill" viewBox="0 0 24 24"><path d="M6 5h2v14H6zM20 5v14L9 12z"/></svg></button>
          <button class="icon-btn main" data-do="playpause" aria-label="${esc(t('roon.playPause'))}"><svg class="ico-fill" viewBox="0 0 24 24"><path class="st-play" d="M7 4v16l13-8z"/><path class="st-pause" d="M6 5h4v14H6zM14 5h4v14h-4z"/></svg></button>
          <button class="icon-btn" data-do="next" aria-label="${esc(t('roon.next'))}"><svg class="ico-fill" viewBox="0 0 24 24"><path d="M16 5h2v14h-2zM4 5v14l11-7z"/></svg></button>
        </div>
        <div class="st-vol" id="st-vol"></div>
      </div>
      <div class="st-mob-dock">
        <div class="st-mob-tabs" role="tablist" aria-label="${esc(t('stage.mobViewLabel'))}">
          ${MOB_VIEWS.map(v => `<button type="button" role="tab" data-mob-pick="${v}" aria-selected="${v === mobView}">${esc(t(`stage.mobView.${v}`))}</button>`).join('')}
        </div>
        <button type="button" class="st-lyr-trigger" id="st-lyr-tools-mob" aria-expanded="false" aria-controls="st-lyr-tools" aria-label="${esc(t('stage.lyricTools'))}" title="${esc(t('stage.lyricTools'))}">
          <svg class="ico" viewBox="0 0 24 24" aria-hidden="true"><path d="M5 8h10M10 6v2c0 4.2-2.2 7.2-5 9M7.5 11.5c1.3 2 3.1 3.7 5.5 5M14 19l3.2-8.5L20.5 19M15.1 16.2h4.3"/></svg>
        </button>
      </div>
    </footer>`;
  el.dataset.look = look;
  el.dataset.mobView = mobView;
  el.classList.toggle('focused', focused);
  const setLyricToolsOpen = (open) => {
    const tools = $('#st-lyr-tools', el);
    if (!tools) return;
    tools.hidden = !open;
    $('#st-lyr-tools-btn', el)?.setAttribute('aria-expanded', String(open));
    $('#st-lyr-tools-mob', el)?.setAttribute('aria-expanded', String(open));
  };
  const applyMobView = (nextView) => {
    if (!MOB_VIEWS.includes(nextView)) return;
    mobView = nextView;
    keep('mob_view', mobView);
    el.dataset.mobView = mobView;
    $$('button[data-mob-pick]', el).forEach(b => b.setAttribute('aria-selected', String(b.dataset.mobPick === mobView)));
    if (mobView === 'dj') setLyricToolsOpen(false);
    if (mobView !== 'dj' && lines.length) {
      line = -1;
      moveLyrics(Math.max(0, position()));
    }
  };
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
    if (e.key === 'Escape') {
      const lyrTools = $('#st-lyr-tools', el);
      if (lyrTools && !lyrTools.hidden) { e.preventDefault(); setLyricToolsOpen(false); return; }
    }
    if (e.target.matches('select, button, input, [role="slider"]')) return;
    if (e.key >= '1' && e.key <= '6') { applyLook(LOOKS[Number(e.key) - 1]); return; }
    if (e.key === 'f' || e.key === 'F') { e.preventDefault(); setFocus(!focused); return; }
    if (e.key === 'Escape' && focused) { e.preventDefault(); setFocus(false); return; }
    const action = { ' ': 'playpause', ArrowRight: 'next', ArrowLeft: 'previous' }[e.key];
    if (action) { e.preventDefault(); control(action); }
  };
  el.onclick = (e) => {
    const mv = e.target.closest('button[data-mob-pick]');
    if (mv) { applyMobView(mv.dataset.mobPick); return; }
    const lp = e.target.closest('[data-look-pick]');
    if (lp) { applyLook(lp.dataset.lookPick); return; }
    const pop = $('#st-controls-pop');
    if (pop && !pop.hidden && !pop.contains(e.target) && !e.target.closest('#st-mob-controls')) {
      pop.hidden = true;
      $('#st-mob-controls')?.setAttribute('aria-expanded', 'false');
    }
    const lyrTools = $('#st-lyr-tools', el);
    if (lyrTools && !lyrTools.hidden && !lyrTools.contains(e.target) && !e.target.closest('#st-lyr-tools-btn, #st-lyr-tools-mob')) {
      setLyricToolsOpen(false);
    }
    const b = e.target.closest('[data-do]');
    if (b) { control(b.dataset.do); return; }
    if (e.target.closest('.st-platter-hit')) setFocus(!focused);
  };
  $('#st-close').onclick = leave;
  $('#st-focus').onclick = () => setFocus(!focused);
  $('#st-log-btn').onclick = () => toggleBoothLog();
  $('#st-log-close').onclick = () => toggleBoothLog(false);
  $('#st-log-clear').onclick = () => { boothLog.length = 0; saveBoothLog(); renderBoothLog(); };
  wireSpeechSettings($('#st-pop-speech', el));
  $('#st-full').hidden = !document.fullscreenEnabled;
  $('#st-full').onclick = () => (document.fullscreenElement ? document.exitFullscreen() : el.requestFullscreen()).catch(() => {});
  $('#st-zone').onchange = (e) => { chooseZone(e.target.value); e.target.blur(); };
  $('#st-look').onchange = (e) => { applyLook(e.target.value); e.target.blur(); };
  const setVoice = (v) => {
    voice = v; keep('voice', voice);
    if ($('#st-voice')) $('#st-voice').value = v;
    if ($('#st-voice-mob')) $('#st-voice-mob').value = v;
    if ($('#st-liner-voice')) $('#st-liner-voice').value = v;
    host();
  };
  $('#st-voice').onchange = (e) => { setVoice(e.target.value); e.target.blur(); };
  $('#st-voice-mob').onchange = (e) => {
    setVoice(e.target.value);
    e.target.blur();
    const pop = $('#st-controls-pop');
    if (pop) pop.hidden = true;
    $('#st-mob-controls')?.setAttribute('aria-expanded', 'false');
  };
  $('#st-aloud').hidden = !window.speechSynthesis;
  $('#st-aloud-mob-row').hidden = !window.speechSynthesis;
  const toggleAloud = () => {
    aloud = !aloud;
    keep('aloud', aloud ? 'yes' : 'no');
    $('#st-aloud').setAttribute('aria-pressed', String(aloud));
    $('#st-aloud-mob').textContent = aloud ? t('theme.on') : t('theme.off');
    const text = hostCards[hostIdx]?.full_text || hostCards[hostIdx]?.text || '';
    if (aloud && text) say(text, { force: true, cardIdx: hostIdx }); else stopSpeaking();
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
  const toggleLyricTools = (e) => {
    e.stopPropagation();
    const tools = $('#st-lyr-tools', el);
    if (!tools) return;
    setLyricToolsOpen(tools.hidden);
  };
  $('#st-lyr-tools-btn', el)?.addEventListener('click', toggleLyricTools);
  $('#st-lyr-tools-mob', el)?.addEventListener('click', toggleLyricTools);

  $('#st-lyr-tools', el).onclick = (e) => {
    const ob = e.target.closest('[data-lyr-off]');
    if (ob && track?.rating_key) {
      lyricOffsetMs = Math.max(-15000, Math.min(15000, lyricOffsetMs + Number(ob.dataset.lyrOff)));
      $('#st-off-label', el).textContent = `${(lyricOffsetMs / 1000).toFixed(1)}s`;
      syncLyricToolsState();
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
        syncLyricToolsState();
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
            syncLyricToolsState();
          }
        } catch (err) {
          btn.textContent = t('stage.translate');
          toast(err.message, { bad: true });
        }
      });
    }
  };

  // Interactive scrubber bar (tap, drag, keyboard)
  const bar = $('#st-bar', el);
  const fracFromEvent = (e) => {
    const r = bar.getBoundingClientRect();
    if (!r.width) return 0;
    return Math.max(0, Math.min(1, (e.clientX - r.left) / r.width));
  };
  bar.addEventListener('pointerdown', (e) => {
    if (!track?.length) return;
    e.stopPropagation();
    seeking = true;
    seekFrac = fracFromEvent(e);
    bar.classList.add('is-seeking');
    bar.setPointerCapture?.(e.pointerId);
    applyBarVisual(seekFrac * track.length, track.length);
    moveLyrics(seekFrac * track.length);
  });
  bar.addEventListener('pointermove', (e) => {
    if (!seeking || !track?.length) return;
    seekFrac = fracFromEvent(e);
    applyBarVisual(seekFrac * track.length, track.length);
    moveLyrics(seekFrac * track.length);
  });
  const finishSeek = (commit) => {
    if (!seeking) return;
    seeking = false;
    bar.classList.remove('is-seeking');
    if (commit && track?.length) {
      const targetSec = seekFrac * track.length;
      base = { at: performance.now(), position: targetSec, on: base.on };
      applyBarVisual(targetSec, track.length);
      moveLyrics(targetSec);
      seek(targetSec);
    }
  };
  bar.addEventListener('pointerup', (e) => {
    if (!seeking) return;
    seekFrac = fracFromEvent(e);
    finishSeek(true);
  });
  bar.addEventListener('pointercancel', () => finishSeek(false));
  bar.addEventListener('keydown', (e) => {
    if (!track?.length) return;
    const len = track.length, cur = Math.max(0, Math.min(len, position()));
    let nextSec = null;
    if (e.key === 'ArrowLeft' || e.key === 'ArrowDown') nextSec = Math.max(0, cur - 5);
    else if (e.key === 'ArrowRight' || e.key === 'ArrowUp') nextSec = Math.min(len, cur + 5);
    else if (e.key === 'Home') nextSec = 0;
    else if (e.key === 'End') nextSec = len;
    if (nextSec === null) return;
    e.preventDefault();
    base = { at: performance.now(), position: nextSec, on: base.on };
    applyBarVisual(nextSec, len);
    moveLyrics(nextSec);
    seek(nextSec);
  });

  // Tap a synced lyric line to seek directly to it
  $('.st-lyrics', el)?.addEventListener('click', (e) => {
    if (!lines.length || String(window.getSelection?.() || '')) return;
    const p = e.target.closest('p[data-l]');
    if (!p) return;
    const item = lines[Number(p.dataset.l)];
    if (!item) return;
    const sec = Math.max(0, item.time - (lyricOffsetMs / 1000));
    base = { at: performance.now(), position: sec, on: base.on };
    if (track?.length) applyBarVisual(sec, track.length);
    moveLyrics(sec);
    seek(sec);
  });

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
  hostBox.addEventListener('pointerdown', (e) => {
    hostSwiped = false;
    if (e.pointerType !== 'mouse' && hostCards.length > 1 && !e.target.closest('button, a')) hx = e.clientX;
    else hx = 0;
  });
  hostBox.addEventListener('pointerup', (e) => {
    if (!hx || hostCards.length <= 1) return;
    const dx = e.clientX - hx; hx = 0;
    if (Math.abs(dx) > 45) {
      hostSwiped = true;
      const dir = dx < 0 ? 1 : -1;
      hostIdx = (hostIdx + dir + hostCards.length) % hostCards.length;
      renderHostCard(dir);
      scheduleHostNext();
    }
  });
  hostBox.onclick = (e) => {
    if (hostSwiped) { hostSwiped = false; return; }
    if (e.target.closest('a')) return;
    const artistChip = e.target.closest('[data-host-artist]');
    if (artistChip) { openArtistModal(artistChip.dataset.hostArtist); return; }
    if (e.target.closest('[data-h-expand]')) { openLinerNotes(); return; }
    if (e.target.closest('[data-h-refresh]')) { host({ refresh: true }); return; }
    if (e.target.closest('[data-h-speak]')) {
      const card = hostCards[hostIdx];
      if (!card) return;
      if (isSpeaking && speakingCardIdx === hostIdx) stopSpeaking();
      else say(card.full_text || card.text, { force: true, cardIdx: hostIdx });
      return;
    }
    if (e.target.closest('[data-h-pause]')) {
      hostPaused = !hostPaused;
      hostBox.classList.toggle('paused', hostPaused);
      if (hostPaused) stopHostCycle(); else scheduleHostNext();
      renderHostCard(0);
      return;
    }
    const step = e.target.closest('[data-h]');
    if (step && hostCards.length > 1) {
      const dir = Number(step.dataset.h);
      hostIdx = (hostIdx + dir + hostCards.length) % hostCards.length;
      renderHostCard(dir);
      scheduleHostNext();
      return;
    }
    if (!e.target.closest('button') && !String(window.getSelection?.() || '')) {
      openLinerNotes();
    }
  };
  const pauseHost = () => { if (!hostPaused) { hostBox.classList.add('paused'); stopHostCycle(); } };
  const resumeHost = () => { if (!hostPaused) { hostBox.classList.remove('paused'); scheduleHostNext(); } };
  hostBox.addEventListener('pointerenter', pauseHost);
  hostBox.addEventListener('focusin', pauseHost);
  hostBox.addEventListener('pointerleave', resumeHost);
  hostBox.addEventListener('focusout', resumeHost);
}

function update() {
  if (!el?.open) return;
  const now = nowPlaying(), next = now.track;
  el.classList.toggle('playing', now.on);
  if (!frame && (now.on || (driftGl && !isLite()) || (look === 'glass' && !isLite()))) {
    frame = requestAnimationFrame(tick);
  }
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
  const artistLine = $('.st-artist');
  if (!track && !now.connected) {
    // Roon is not there: say what to do, and let one tap lead to it.
    artistLine.replaceChildren();
    const go = document.createElement('button');
    go.type = 'button'; go.className = 'btn sm'; go.textContent = t('roon.setupBtn');
    go.onclick = () => import('./onboarding.js').then(m => m.openOnboardingModal({ step: 0 }));
    artistLine.append(go);
  } else artistLine.textContent = [track?.artist, track?.album].filter(Boolean).join(' · ');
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
    const hueBins = new Map();
    let ar = 0, ag = 0, ab = 0, an = 0;
    for (let i = 0; i < px.length; i += 4) {
      if (px[i + 3] < 128) continue;
      const r = px[i], gr = px[i + 1], bl = px[i + 2];
      ar += r; ag += gr; ab += bl; an += 1;
      const [h, s, l] = hsl(r, gr, bl);
      if (l < 0.1 || l > 0.9 || s < 0.16) continue;
      const weight = s * s * (0.35 + Math.sin(l * Math.PI));
      const key = Math.floor(h * 18) % 18;
      const bkt = hueBins.get(key);
      if (bkt) { bkt.r += r * weight; bkt.g += gr * weight; bkt.b += bl * weight; bkt.w += weight; }
      else hueBins.set(key, { r: r * weight, g: gr * weight, b: bl * weight, w: weight });
    }
    let best = null;
    for (const bkt of hueBins.values()) if (!best || bkt.w > best.w) best = bkt;
    const avg = an ? [Math.round(ar / an), Math.round(ag / an), Math.round(ab / an)] : [72, 62, 130];
    if (best && best.w > 0) {
      const vib = [Math.round(best.r / best.w), Math.round(best.g / best.w), Math.round(best.b / best.w)];
      colors = { vibrant: vib, average: avg };
      const [h, s] = hsl(vib[0], vib[1], vib[2]);
      el.style.setProperty('--st-acc', `hsl(${Math.round(h * 360)} ${Math.round(Math.min(70, Math.max(46, s * 80)))}% 74%)`);
    } else {
      colors = { vibrant: avg, average: avg };
      el.style.setProperty('--st-acc', 'hsl(240 10% 84%)');
    }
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

function syncLyricToolsState() {
  if (!el) return;
  const tools = $('#st-lyr-tools', el);
  if (tools) tools.classList.toggle('no-sync', !lines.length);
  const active = Boolean(translatedLines) || lyricOffsetMs !== 0;
  $('#st-lyr-tools-btn', el)?.classList.toggle('is-active', active);
  $('#st-lyr-tools-mob', el)?.classList.toggle('is-active', active);
}

async function loadLyrics(mine) {
  const box = $('.st-lyrics');
  const tools = $('#st-lyr-tools');
  const deskBtn = $('#st-lyr-tools-btn');
  lines = []; line = -1; translatedLines = null; lyricOffsetMs = 0;
  box.innerHTML = '';
  if (tools) tools.hidden = true;
  if (deskBtn) { deskBtn.hidden = true; deskBtn.setAttribute('aria-expanded', 'false'); }
  $('#st-lyr-tools-mob')?.setAttribute('aria-expanded', 'false');
  if ($('#st-off-label')) $('#st-off-label').textContent = '0.0s';
  if ($('#st-lyr-translate')) $('#st-lyr-translate').textContent = t('stage.translate');
  syncLyricToolsState();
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
  box.scrollTop = 0;
  if (d?.synced?.length) {
    lines = d.synced;
    box.classList.add('synced');
    // Shown first: a hidden box cannot scroll to the line that is being sung.
    el.classList.remove('no-lyrics');
    renderLyricsLines();
  } else if (d?.plain) {
    box.innerHTML = d.plain.split('\n').map(l => `<p>${esc(l) || '&nbsp;'}</p>`).join('');
    box.classList.remove('synced');
  } else return;
  if (deskBtn) deskBtn.hidden = false;
  syncLyricToolsState();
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
  if (hostCards.length <= 1 || hostPaused || document.hidden || !el?.open || linerEl?.open) return;
  const ms = hostCards[hostIdx]?.ai ? 18000 : 13000;
  hostTimer = setTimeout(() => {
    if (!el?.open || hostCards.length <= 1 || hostPaused || document.hidden || linerEl?.open) return;
    hostIdx = (hostIdx + 1) % hostCards.length;
    renderHostCard(1);
    scheduleHostNext();
  }, ms);
}

function renderHostCard(dir = 0) {
  const box = $('.st-host');
  if (!box) return;
  if (!hostCards.length) {
    box.hidden = true;
    box.innerHTML = '';
    return;
  }
  box.hidden = false;
  const card = hostCards[hostIdx];
  const kind = card.kind || (card.ai ? 'ai' : 'fact');
  box.dataset.kind = kind;
  box.classList.toggle('is-speaking', isSpeaking && speakingCardIdx === hostIdx);
  const multi = hostCards.length > 1;
  const durSec = card.ai ? 18 : 13;
  const srcURL = safeURL(card.url);
  const sourceHTML = card.source
    ? `<span class="st-host-sep" aria-hidden="true">·</span>` + (srcURL
        ? `<a class="st-host-src is-link" href="${esc(srcURL)}" target="_blank" rel="noopener noreferrer" title="${esc(t('stage.openSource'))}">${esc(card.source)} ↗</a>`
        : `<span class="st-host-src">${esc(card.source)}</span>`)
    : '';
  const swapClass = dir > 0 ? ' swap-next' : (dir < 0 ? ' swap-prev' : '');
  const isThisSpeaking = isSpeaking && speakingCardIdx === hostIdx;
  const waveHTML = '<span class="st-host-wave" aria-hidden="true"><i></i><i></i><i></i></span>';
  box.innerHTML = `
    <div class="st-host-head">
      <div class="st-host-badges">
        <span class="st-host-tag${card.ai ? ' is-ai' : ''}" data-kind="${esc(kind)}">${hostIcon(kind)}${esc(card.tag || t('stage.voice'))}${waveHTML}</span>
        ${sourceHTML}
      </div>
      <div class="st-host-nav">
        <div class="st-host-extra">
          ${window.speechSynthesis ? `<button type="button" class="st-host-btn" data-h-speak aria-pressed="${isThisSpeaking}" aria-label="${esc(t(isThisSpeaking ? 'stage.stopSpeaking' : 'stage.speakCard'))}" title="${esc(t(isThisSpeaking ? 'stage.stopSpeaking' : 'stage.speakCard'))}">${isThisSpeaking ? '■' : '♪'}</button>` : ''}
          ${voice !== 'facts' ? `<button type="button" class="st-host-btn" data-h-refresh aria-label="${esc(t('stage.refreshHost'))}" title="${esc(t('stage.refreshHost'))}">↻</button>` : ''}
          ${multi ? `<button type="button" class="st-host-btn" data-h-pause aria-pressed="${hostPaused}" aria-label="${esc(t(hostPaused ? 'stage.resumeFacts' : 'stage.pauseFacts'))}" title="${esc(t(hostPaused ? 'stage.resumeFacts' : 'stage.pauseFacts'))}">${hostPaused ? '▶' : '❚❚'}</button>` : ''}
        </div>
        ${multi ? `<div class="st-host-pager">
          <button type="button" class="st-host-btn" data-h="-1" aria-label="${esc(t('stage.prevFact'))}">‹</button>
          <span class="st-host-cnt mono">${hostIdx + 1}/${hostCards.length}</span>
          <button type="button" class="st-host-btn" data-h="1" aria-label="${esc(t('stage.nextFact'))}">›</button>
        </div>` : ''}
        <button type="button" class="st-host-btn" data-h-expand aria-label="${esc(t('stage.linerNotes'))}" title="${esc(t('stage.linerNotes'))}">⤢</button>
      </div>
    </div>
    <p class="st-host-body${swapClass}" title="${esc(t('stage.linerNotes'))}">${esc(card.text)}</p>
    ${multi ? `<span class="st-host-prog" aria-hidden="true"><i style="animation-duration:${durSec}s"></i></span>` : ''}`;
  const bodyEl = $('.st-host-body', box);
  if (bodyEl) requestAnimationFrame(() => bodyEl.classList.toggle('has-more', bodyEl.scrollHeight > bodyEl.clientHeight + 4));
}

function renderLinerNotes() {
  if (!linerEl || !track) return;
  const artSrc = art();
  const resolvedLabel = hostMeta.resolvedStyle ? t(`stage.voice.${hostMeta.resolvedStyle}`) : t(`stage.voice.${voice}`);
  linerEl.innerHTML = `
    <div class="st-liner-shell">
      <header class="st-liner-head">
        <div class="st-liner-track">
          ${artSrc ? `<img class="st-liner-art" src="${esc(artSrc)}" alt="">` : ''}
          <div>
            <h1 id="st-liner-title">${esc(track.title)}</h1>
            <p>${esc([track.artist, track.album].filter(Boolean).join(' · '))}</p>
            <div class="st-booth-pills">
              <span class="st-booth-pill">${esc(resolvedLabel)}</span>
              ${hostMeta.transition ? `<span class="st-booth-pill mono">${esc(hostMeta.transition)}</span>` : ''}
            </div>
          </div>
        </div>
        <div class="st-liner-actions">
          <label class="sr" for="st-liner-voice">${esc(t('stage.voice'))}</label>
          <select id="st-liner-voice" class="st-liner-voice">${VOICES.map(v => `<option value="${v}" ${v === voice ? 'selected' : ''}>${esc(t(`stage.voice.${v}`))}</option>`).join('')}</select>
          ${voice !== 'facts' ? `<button type="button" class="btn sm" id="st-liner-refresh">↻ ${esc(t('stage.refreshHost'))}</button>` : ''}
          <button type="button" class="icon-btn" id="st-liner-close" aria-label="${esc(t('common.close'))}">×</button>
        </div>
      </header>
      ${window.speechSynthesis ? `<details class="st-liner-speech"><summary>${esc(t('stage.speechTiming'))} & ${esc(t('stage.voiceChoice'))}</summary><div class="st-liner-speech-grid" id="st-liner-speech-box">${speechSettingsHTML('st-liner-sp')}</div></details>` : ''}
      <div class="st-liner-grid">
        ${hostCards.map((c, idx) => {
          const kind = c.kind || (c.ai ? 'ai' : 'fact');
          const full = c.full_text || c.text;
          const link = safeURL(c.url);
          const isThisSpeaking = isSpeaking && speakingCardIdx === idx;
          const srcLabel = c.source ? `${c.source === 'Apple Intelligence' ? '✦ ' : ''}${c.source}` : '';
          return `<article class="st-liner-card${c.ai ? ' is-ai' : ''}" data-kind="${esc(kind)}">
            <div class="st-liner-card-head">
              <span class="st-host-tag${c.ai ? ' is-ai' : ''}" data-kind="${esc(kind)}">${hostIcon(kind)}${esc(c.tag || t('stage.voice'))}</span>
              ${srcLabel ? (link ? `<a class="st-host-src is-link" href="${esc(link)}" target="_blank" rel="noopener noreferrer">${esc(srcLabel)} ↗</a>` : `<span class="st-host-src${c.source === 'Apple Intelligence' ? ' is-apple-ai' : ''}">${esc(srcLabel)}</span>`) : ''}
            </div>
            <p class="st-liner-text">${esc(full)}</p>
            ${Array.isArray(c.artists) && c.artists.length ? `<div class="st-host-artists">${c.artists.map(name => `<button type="button" class="st-artist-chip" data-liner-artist="${esc(name)}">${esc(name)}</button>`).join('')}</div>` : ''}
            <div class="st-liner-card-foot">
              <button type="button" class="btn sm ghost" data-liner-copy="${idx}">${esc(t('stage.copyFact'))}</button>
              ${window.speechSynthesis ? `<button type="button" class="btn sm ghost" data-liner-speak="${idx}" aria-pressed="${isThisSpeaking}">${esc(isThisSpeaking ? `■ ${t('stage.stopSpeaking')}` : `♪ ${t('stage.speakCard')}`)}</button>` : ''}
            </div>
          </article>`;
        }).join('')}
      </div>
    </div>`;
  $('#st-liner-close', linerEl).onclick = () => linerEl.close();
  $('#st-liner-voice', linerEl)?.addEventListener('change', (e) => {
    voice = e.target.value; keep('voice', voice);
    if ($('#st-voice')) $('#st-voice').value = voice;
    if ($('#st-voice-mob')) $('#st-voice-mob').value = voice;
    host();
  });
  $('#st-liner-refresh', linerEl)?.addEventListener('click', () => host({ refresh: true }));
  wireSpeechSettings($('#st-liner-speech-box', linerEl));
  linerEl.onclick = (e) => {
    const aBtn = e.target.closest('[data-liner-artist]');
    if (aBtn) { linerEl.close(); openArtistModal(aBtn.dataset.linerArtist); return; }
    const cBtn = e.target.closest('[data-liner-copy]');
    if (cBtn) {
      const card = hostCards[Number(cBtn.dataset.linerCopy)];
      const txt = card?.full_text || card?.text || '';
      navigator.clipboard?.writeText(txt).then(() => {
        cBtn.textContent = t('stage.copied');
        setTimeout(() => { cBtn.textContent = t('stage.copyFact'); }, 1500);
      }).catch(() => {});
      return;
    }
    const sBtn = e.target.closest('[data-liner-speak]');
    if (sBtn) {
      const idx = Number(sBtn.dataset.linerSpeak);
      const card = hostCards[idx];
      if (!card) return;
      if (isSpeaking && speakingCardIdx === idx) stopSpeaking();
      else say(card.full_text || card.text, { force: true, cardIdx: idx });
    }
  };
}

function openLinerNotes() {
  linerEl = $('#st-liner');
  if (!linerEl || !hostCards.length || !track) return;
  if (!linerBound) {
    linerBound = true;
    linerEl.addEventListener('close', () => scheduleHostNext());
    // Safari closedby="any" fallback: only dismiss on press+release outside dialog bounds.
    if (!('closedBy' in HTMLDialogElement.prototype)) {
      const outside = (e) => {
        const r = linerEl.getBoundingClientRect();
        return e.clientX < r.left || e.clientX > r.right || e.clientY < r.top || e.clientY > r.bottom;
      };
      let pressedOut = false;
      linerEl.addEventListener('pointerdown', (e) => { pressedOut = outside(e); });
      linerEl.addEventListener('pointerup', (e) => { if (pressedOut && outside(e)) linerEl.close(); });
    }
  }
  stopHostCycle();
  renderLinerNotes();
  if (!linerEl.open) linerEl.showModal();
}

async function host({ refresh = false } = {}) {
  const box = $('.st-host'), mine = track, asked = voice;
  stopHostCycle();
  if (!refresh) {
    hostCards = [];
    hostIdx = 0;
    hostMeta = { resolvedStyle: null, transition: null };
    stopSpeaking();
  }
  if (voice === 'off' || (!track?.rating_key && !track?.title)) {
    hostCards = [];
    box.hidden = true;
    box.innerHTML = '';
    return;
  }
  if (voice !== 'facts') {
    box.hidden = false;
    box.dataset.kind = 'ai';
    box.innerHTML = `<div class="st-host-head"><div class="st-host-badges"><span class="st-host-tag is-ai" data-kind="ai">${hostIcon('ai')}${esc(t('stage.hostThinking'))}<span class="st-host-wave on" aria-hidden="true"><i></i><i></i><i></i></span></span></div></div>
      <div class="st-host-shimmer" aria-hidden="true"><i></i><i></i></div>`;
  } else {
    box.hidden = true;
    box.innerHTML = '';
  }
  const q = new URLSearchParams({ style: voice, lang: lang(), zone: track.zone_id || 'default' });
  if (track.rating_key) q.set('key', track.rating_key);
  if (track.title) q.set('title', track.title);
  if (track.artist) q.set('artist', track.artist);
  if (track.album) q.set('album', track.album);
  if (last && last.zone_id === track.zone_id) {
    if (last.rating_key) q.set('previous', last.rating_key);
    if (last.title) q.set('previous_title', last.title);
    if (last.artist) q.set('previous_artist', last.artist);
    if (last.album) q.set('previous_album', last.album);
  }
  addUpcoming(q);
  if (refresh) q.set('refresh', '1');
  try {
    const d = await apiGet(`/api/dj/host?${q}`);
    if (mine !== track || asked !== voice || !el.open) return;
    const rawCards = Array.isArray(d.cards) && d.cards.length
      ? d.cards
      : (d.text ? [{ tag: t(`stage.voice.${d.resolved_style || voice}`), kind: d.ai ? 'ai' : 'fact', source: d.ai ? 'AI DJ' : null, text: d.text, full_text: d.text, ai: Boolean(d.ai) }] : []);
    if (!rawCards.length) {
      hostCards = [];
      box.hidden = true;
      box.innerHTML = '';
      return;
    }
    hostCards = rawCards;
    hostIdx = 0;
    hostMeta = { resolvedStyle: d.resolved_style || voice, transition: d.transition || null };
    renderHostCard(1);
    scheduleHostNext();
    if (linerEl?.open) renderLinerNotes();
    setRoonWhisper(hostCards[0].text, track);
    pushBooth({
      track: `${track.artist || ''} — ${track.title}`,
      title: track.title || '',
      artist: track.artist || '',
      artKey: artKeyOf(track),
      styleLabel: t(`stage.voice.${hostMeta.resolvedStyle}`),
      transition: hostMeta.transition,
      text: hostCards[0].text,
    });
    if (aloud && (refresh || speechTiming === 'auto')) {
      say(hostCards[0].full_text || hostCards[0].text, { force: refresh, cardIdx: 0 });
    }
  } catch (_) {
    if (mine === track && asked === voice) {
      box.hidden = true;
      box.innerHTML = '';
    }
  }
}

function say(text, { force = false, cardIdx = 0 } = {}) {
  if (!text || !window.speechSynthesis) return;
  if (!force && speechTiming === 'manual') return;
  window.speechSynthesis.cancel();
  const u = new SpeechSynthesisUtterance(text);
  const picked = pickSpeechVoice();
  if (picked) { u.voice = picked; u.lang = picked.lang; }
  else { u.lang = lang() === 'nl' ? 'nl-NL' : 'en-US'; }
  u.rate = speechRate;
  speakingCardIdx = cardIdx;
  u.onstart = () => {
    isSpeaking = true;
    duckPlayback(true);
    $('.st-host')?.classList.add('is-speaking');
    syncSpeakButtons();
  };
  const done = () => {
    isSpeaking = false;
    speakingCardIdx = -1;
    duckPlayback(false);
    $('.st-host')?.classList.remove('is-speaking');
    syncSpeakButtons();
  };
  u.onend = done;
  u.onerror = done;
  window.speechSynthesis.speak(u);
}

function applyBarVisual(at, length) {
  const text = clock(at);
  const done = length ? Math.max(0, Math.min(1, at / length)) : 0;
  $('#st-at').textContent = text;
  $('#st-of').textContent = length ? clock(length) : '';
  const fill = $('.st-bar-track i');
  if (fill) fill.style.transform = `scaleX(${done.toFixed(4)})`;
  const bar = $('#st-bar');
  if (bar) {
    bar.setAttribute('aria-valuenow', String(Math.round(done * 100)));
    bar.setAttribute('aria-valuetext', length ? `${text} / ${clock(length)}` : text);
  }
  el.style.setProperty('--st-done', done);
  const vfd = $('.st-vfd-time');
  if (vfd) vfd.textContent = text;
  const unitTime = $('.st-unit-time');
  if (unitTime) unitTime.textContent = text;
  const knob = $('.st-knob-mark');
  if (knob) knob.style.transform = `rotate(${(-135 + done * 270).toFixed(1)}deg)`;
}

function tick(now) {
  if (!el.open) return;
  const needsAnim = Boolean(driftGl && !isLite()) || Boolean(look === 'glass' && !isLite());
  const isPlaying = el.classList.contains('playing');
  if (needsAnim || isPlaying || seeking) {
    frame = requestAnimationFrame(tick);
  } else {
    frame = 0;
  }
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
  if (!track || seeking) return;
  const length = track.length || 0, at = Math.max(0, length ? Math.min(length, position()) : position()), text = clock(at);
  if ($('#st-at').textContent !== text) applyBarVisual(at, length);
  moveLyrics(at);
}
