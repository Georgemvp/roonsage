import { apiGet, apiPost, apiDelete } from './api.js';
import { mountOnboardingCard, openOnboardingModal, aiSkipped } from './onboarding.js';
import { t, lang } from './i18n.js';
import { streamSSE } from './sse.js';
import { play, playAlbum } from './roon.js';
import {
  $, $$, esc, toast, failed, busy, loading, skeletonCards, empty, problem, ask, when, plural, money, duration, num,
  foldClass, foldMore, cover, mosaic, albumKey, mixBalanceBar, trackList, trackPicker, segments, energyLine, wireEnergyLine, showFits, momentName, openSheet, closeSheet, dayNames,
} from './ui.js';

let root, setMode, seed = null, from, to, running = false;
let mix = null;
let held = new Set(), out = new Set();

export function initMixes() {
  root = $('#tab-maken');
  // The last screen of the first-run wizard: one tap, and a first mix is being made.
  document.addEventListener('roonsage:first-mix', () => promptAndRun(t('mix.starter1Prompt')));
  root.innerHTML = `
    <section id="m-onboarding" class="card onb-card" hidden></section>
    <div class="ai-hero" id="m-hero">
      <div class="hero-clip" aria-hidden="true"><div class="hero-glow" id="m-hero-glow"></div></div>
      <div class="ai-hero-top">
        <div>
          <h1 class="ai-hero-title">${esc(t('mix.heading'))}</h1>
          <div class="ai-context-strip" id="m-context"></div>
        </div>
        <div id="m-mode"></div>
      </div>

      <form id="m-wish" class="ai-prompt-box">
        <div id="m-seed"></div>
        <label class="sr" for="m-prompt">${esc(t('mix.wishLabel'))}</label>
        <textarea id="m-prompt" rows="3" placeholder="${esc(t('mix.wishPlaceholder'))}"></textarea>
        <div id="m-ideas" class="ideas"></div>
        <div class="ai-prompt-foot">
          <div class="ai-quick-controls">
            <label class="sr" for="m-count">${esc(t('mix.trackCount'))}</label>
            <select id="m-count" class="ai-inline-select">
              <option value="15">${esc(t('mix.countOpt', { n: 15 }))}</option>
              <option value="25" selected>${esc(t('mix.countOpt', { n: 25 }))}</option>
              <option value="40">${esc(t('mix.countOpt', { n: 40 }))}</option>
              <option value="60">${esc(t('mix.countOpt', { n: 60 }))}</option>
            </select>
            <label class="sr" for="m-arc">${esc(t('mix.arc'))}</label>
            <select id="m-arc" class="ai-inline-select">
              <option value="auto">${esc(t('mix.arc.auto'))}</option>
              <option value="build">${esc(t('mix.arc.build'))}</option>
              <option value="peak">${esc(t('mix.arc.peak'))}</option>
              <option value="steady">${esc(t('mix.arc.steady'))}</option>
              <option value="wind_down">${esc(t('mix.arc.wind_down'))}</option>
              <option value="high">${esc(t('mix.arc.high'))}</option>
            </select>
            <label class="adventure-row" title="${esc(t('adv.label'))}">
              <small>${esc(t('adv.safe'))}</small>
              <input id="m-adventure" type="range" min="0" max="100" value="50" aria-label="${esc(t('adv.label'))}">
              <small>${esc(t('adv.bold'))}</small>
            </label>
          </div>
          <button type="submit" class="btn primary big">${esc(t('mix.makeBtn'))}</button>
        </div>
        <details id="m-more-details">
          <summary>${esc(t('mix.moreOptions'))}<span id="m-filter-badges" class="filter-badges"></span></summary>
          <div class="fields">
            <label class="field">${esc(t('mix.season'))}<select id="m-season"><option value="subtle">${esc(t('mix.season.subtle'))}</option><option value="strong">${esc(t('mix.season.strong'))}</option><option value="off">${esc(t('mix.season.off'))}</option></select></label>
            <label class="check"><input id="m-weather" type="checkbox" checked> ${esc(t('mix.weather'))}</label>
            <label class="check"><input id="m-discovery" type="checkbox"> ${esc(t('mix.discovery'))}</label>
            <label class="check"><input id="m-live" type="checkbox"> ${esc(t('mix.live'))}</label>
            <fieldset class="wide"><legend>${esc(t('mix.decades'))}</legend><div id="m-decades" class="chips"></div></fieldset>
          </div>
        </details>
      </form>

      <form id="m-albums" class="ai-prompt-box" hidden>
        <label class="sr" for="m-album-wish">${esc(t('mix.albumLabel'))}</label>
        <input id="m-album-wish" type="text" placeholder="${esc(t('mix.albumPlaceholder'))}">
        <div class="ideas" id="m-album-ideas"></div>
        <div class="ai-prompt-foot">
          <span class="muted" style="font-size:12.5px">${esc(t('mix.albumHint'))}</span>
          <button type="submit" class="btn primary big">${esc(t('mix.albumBtn'))}</button>
        </div>
      </form>

      <form id="m-journey" class="ai-prompt-box" hidden>
        <p class="muted">${esc(t('mix.journeyIntro'))}</p>
        <div class="fields"><div id="m-from"></div><div id="m-to"></div>
          <label class="field">${esc(t('mix.trackCount'))}<input id="m-steps" type="number" inputmode="numeric" min="5" max="60" value="20"></label></div>
        <button type="submit" class="btn primary big">${esc(t('mix.journeyBtn'))}</button>
      </form>
    </div>

    <div id="m-busy" class="card ai-busy" hidden></div>
    <div id="m-album-wrap" hidden><div id="m-album-list" class="covers"></div></div>
    <article id="m-result" hidden></article>
    <div id="m-scenes-wrap" hidden>
      <div class="section-head"><div class="sec-title"><h2>${esc(t('scenes.title'))}</h2></div><small class="muted">${esc(t('scenes.sub'))}</small></div>
      <div id="m-scenes" class="scene-rail"></div>
    </div>
    <div class="section-head"><div class="sec-title"><span class="sec-ico" aria-hidden="true"><svg class="ico" viewBox="0 0 24 24"><path d="M12 8v4l3 2"/><circle cx="12" cy="12" r="9"/></svg></span><h2>${esc(t('mix.historyHeading'))}</h2></div></div>
    <div id="m-history">${skeletonCards(6)}</div><div id="m-history-more"></div>`;

  setMode = segments($('#m-mode'), [
    ['wish', t('mix.mode.wish')],
    ['albums', t('mix.mode.albums')],
    ['journey', t('mix.mode.journey')],
  ], 'wish', (m) => {
    for (const k of ['wish', 'journey', 'albums']) $(`#m-${k}`).hidden = k !== m;
    $('#m-album-wrap').hidden = m !== 'albums' || !$('#m-album-list').children.length;
  });

  from = trackPicker($('#m-from'), { label: t('mix.start') });
  to = trackPicker($('#m-to'), { label: t('mix.end') });
  void mountOnboardingCard($('#m-onboarding', root));

  // IME-safe Enter submit (Shift+Enter inserts newline)
  $('#m-prompt').addEventListener('keydown', (e) => {
    if (e.key === 'Enter' && !e.shiftKey) {
      e.preventDefault();
      if (e.isComposing || e.keyCode === 229) return;
      $('#m-wish').requestSubmit();
    } else if (e.key === 'Enter' && (e.metaKey || e.ctrlKey)) {
      e.preventDefault();
      $('#m-wish').requestSubmit();
    }
  });
  $('#m-album-wish').addEventListener('keydown', (e) => {
    if (e.key === 'Enter') {
      e.preventDefault();
      if (e.isComposing || e.keyCode === 229) return;
      $('#m-albums').requestSubmit();
    }
  });

  const albumIdeas = [t('mix.albumIdea1'), t('mix.albumIdea2'), t('mix.albumIdea3')];
  $('#m-album-ideas').innerHTML = albumIdeas.map((v, i) => `<button type="button" class="chip" data-ai="${i}">${esc(v)}</button>`).join('');
  $('#m-album-ideas').onclick = (e) => {
    const b = e.target.closest('[data-ai]');
    if (!b) return;
    $('#m-album-wish').value = albumIdeas[Number(b.dataset.ai)];
    $('#m-albums').requestSubmit();
  };

  $('#m-wish').onsubmit = (e) => { e.preventDefault(); make(wish()); };
  $('#m-journey').onsubmit = (e) => {
    e.preventDefault();
    if (!from.keys().length || !to.keys().length) { toast(t('mix.needBoth'), { bad: true }); return; }
    run('/api/journey/stream', { start_key: from.keys()[0], end_key: to.keys()[0], track_count: count('#m-steps', 20) });
  };
  $('#m-albums').onsubmit = (e) => { e.preventDefault(); busy($('#m-albums .primary'), albums); };
  $('#m-more-details').addEventListener('change', updateFilterBadges);

  loadContext();
  loadIdeas();
  loadDecades();
  loadHistory();
  loadScenes();
  maybeOpenDemoMix();
  resumeRun();
}

function updateFilterBadges() {
  const box = $('#m-filter-badges');
  if (!box) return;
  const tags = [];
  if ($('#m-season')?.value !== 'subtle') tags.push($('#m-season').selectedOptions[0]?.textContent || '');
  if (!$('#m-weather')?.checked) tags.push(t('mix.weather'));
  if ($('#m-discovery')?.checked) tags.push(t('mix.discovery'));
  if ($('#m-live')?.checked) tags.push(t('mix.live'));
  const decCount = $$('#m-decades [aria-pressed=true]').length;
  if (decCount) tags.push(t('mix.activeFilters', { n: decCount }));
  box.innerHTML = tags.filter(Boolean).map(x => `<span class="pill accent">${esc(x)}</span>`).join('');
}

const count = (sel, fallback) => {
  const n = $(sel), v = Math.round(Number(n.value));
  if (!v) return fallback;
  const min = Number(n.min) || 5, max = Number(n.max) || 100;
  return Math.min(max, Math.max(min, v));
};

function wish() {
  return {
    prompt: $('#m-prompt').value.trim(),
    track_count: count('#m-count', 25),
    energy_arc: $('#m-arc').value,
    adventurousness: Number($('#m-adventure')?.value ?? 50) / 100,
    seasonal: $('#m-season').value,
    use_weather: $('#m-weather').checked,
    discovery: $('#m-discovery').checked,
    exclude_live: !$('#m-live').checked,
    decades: $$('#m-decades [aria-pressed=true]').map(b => Number(b.dataset.year)),
    ...(seed ? { seed_track_key: seed.rating_key } : {}),
  };
}

function make(request) {
  if (!request.prompt && !request.seed_track_key && !request.discovery) {
    toast(t('mix.needPrompt'), { bad: true });
    $('#m-prompt').focus();
    return;
  }
  run('/api/generate/stream', request);
}

export function promptAndRun(text) {
  setMode('wish');
  $('#m-prompt').value = text;
  make(wish());
}

// null until the server has said whether an AI is set up. A mix without one comes from the library, and its note offers the setup.
let aiReady = null;

// The steps of a mix, as the server reports them. Each has a title and an explanation in i18n (`mix.step.*`).
const STEPS = ['fetching', 'searching', 'ai_working', 'matching', 'narrative'];
// The run that is being made, kept so the page finds it back after a phone closed or reloaded it.
const RUN = 'roonsage_mix_run';
const RUN_KEPT_MS = 3_600_000;
const newRunKey = () => Array.from(crypto.getRandomValues(new Uint8Array(12)), b => b.toString(16).padStart(2, '0')).join('');

function usualTime(low, high) {
  if (high < 60) return t('mix.time.short');
  const half = (s) => Math.max(0.5, Math.round(s / 30) / 2);
  const to = half(high), from = Math.min(half(low), to - 0.5);
  return t('mix.time.range', { from: num(from), to: num(to) });
}

/// The card that says what is happening. `guided` is a mix with its five steps; a journey is ready in seconds.
function progressCard(guided, started) {
  const box = $('#m-busy');
  const eq = '<span class="ai-eq" aria-hidden="true"><i></i><i></i><i></i><i></i></span>';
  const about = (step) => t(step === 'ai_working' && aiReady === false ? 'mix.step.ai_working.plain' : `mix.step.${step}.about`);
  box.innerHTML = `<div class="ai-busy-line">${eq}<b role="status" data-now></b><span class="mono muted" data-clock aria-hidden="true"></span></div>
    ${guided ? `<p class="muted" data-time></p>
    <ol class="mix-steps">${STEPS.map(s => `<li data-step="${s}"><b>${esc(t(`mix.step.${s}`))}</b><span>${esc(about(s))}</span></li>`).join('')}</ol>
    <p class="muted">${esc(t('mix.mayLeave'))}</p>` : ''}`;
  const now = $('[data-now]', box), clock = $('[data-clock]', box), time = $('[data-time]', box);
  let slow = 180;
  if (time) time.textContent = t(aiReady === false ? 'mix.time.short' : 'mix.time.unknown');
  const say = (text) => { if (now.textContent !== text) now.textContent = text; };
  const draw = () => {
    const s = Math.max(0, Math.floor((Date.now() - started) / 1000));
    clock.textContent = `${Math.floor(s / 60)}:${String(s % 60).padStart(2, '0')}`;
    if (time && s > slow) time.textContent = t('mix.time.slow');
  };
  draw();
  const timer = setInterval(draw, 1000);
  say(t('mix.starting'));
  box.hidden = false;
  box.scrollIntoView({ block: 'nearest', behavior: 'smooth' });
  return {
    say,
    step: (name) => {
      const at = STEPS.indexOf(name);
      if (!guided || at < 0) return;
      $$('[data-step]', box).forEach((li, i) => {
        li.className = i < at ? 'done' : (i === at ? 'now' : '');
        if (i === at) li.setAttribute('aria-current', 'step'); else li.removeAttribute('aria-current');
      });
      say(t('mix.stepOf', { n: at + 1, total: STEPS.length, what: t(`mix.step.${name}`) }));
    },
    usual: (low, high) => {
      if (!time || aiReady === false) return;
      slow = Math.max(60, high * 1.25);
      time.textContent = usualTime(low, high);
    },
    close: () => { clearInterval(timer); box.hidden = true; },
    fail: (message, again) => {
      clearInterval(timer);
      box.innerHTML = `<p class="bad" role="alert"><b>${esc(t('mix.failed'))}</b> ${esc(message)}</p>
        ${again ? `<div class="row"><button type="button" class="btn sm" data-again>${esc(t('err.retry'))}</button></div>` : ''}`;
      $('[data-again]', box)?.addEventListener('click', again);
    },
  };
}

/// Asks the server how a run is doing, until it is ready. Every 4 seconds once the connection is lost, and now and
/// then before that: a phone that changes network can keep a dead connection open without noticing.
async function follow(key, link, card) {
  let wasDone = false, misses = 0;
  for (let tick = 1; !link.over; tick++) {
    if (!link.lost || tick > 1) await new Promise((ok) => { link.wake = ok; setTimeout(ok, 4000); });
    if (link.over) return null;
    if (!link.lost && tick % 4) continue;
    let run;
    try {
      run = await apiGet(`/api/mix/status?run=${key}`);
      misses = 0;
    } catch (e) {
      if (link.lost && ++misses > 150) throw e;
      continue;
    }
    if (run.state === 'failed') throw new Error(run.message || t('sse.failed'));
    if (run.state === 'unknown' && link.lost) throw new Error(t('mix.gone'));
    if (run.state === 'running' && link.lost) card.step(run.step);
    if (run.state === 'done') {
      // While the connection works, the stream brings the mix itself: give it one more round.
      if (link.lost || wasDone) return run;
      wasDone = true;
    }
  }
  return null;
}

/// True only when the server answered and counted no tracks: a server that does not answer is another problem.
async function libraryIsEmpty() {
  const h = await apiGet('/api/health').catch(() => null);
  return Boolean(h) && Number(h.library_tracks) === 0;
}

/// Makes a mix or a journey and shows it. `kept` is a run from before the page was closed: only its outcome is fetched.
async function run(path, request, kept = null) {
  if (running) { toast(t('mix.alreadyRunning')); return; }
  // An empty library is the reason, not the request: say so, and point at the step that fixes it.
  if (!kept && await libraryIsEmpty()) {
    const box = $('#m-busy');
    box.innerHTML = `<p role="alert"><b>${esc(t('mix.emptyLib'))}</b></p><p class="muted">${esc(t('mix.emptyLibBody'))}</p>
      <div class="row"><button type="button" class="btn primary sm" data-empty-setup>${esc(t('mix.emptyLibBtn'))}</button></div>`;
    box.hidden = false;
    $('[data-empty-setup]', box).onclick = () => { box.hidden = true; void openOnboardingModal({ step: 0 }); };
    return;
  }
  running = true;
  const guided = kept !== null || path === '/api/generate/stream';
  const key = kept?.key ?? (guided ? newRunKey() : null);
  const started = kept?.started ?? Date.now();
  const card = progressCard(guided, started);
  const link = { lost: kept !== null, over: false, wake: null };
  $$('form .primary', root).forEach(b => { b.disabled = true; });
  const next = { title: '', story: '', tracks: [], request };
  let reasons = {};
  const stream = async () => {
    if (kept) return new Promise(() => {});
    try {
      await streamSSE(path, key ? { ...request, run_key: key } : request, {
        estimate: (d) => card.usual(d.low_s, d.high_s),
        progress: (d) => { if (guided) card.step(d.step); else card.say(d.message || t('mix.working')); },
        narrative: (d) => { next.title = d.playlist_title; next.note = d.ai === false ? d.note || '' : ''; next.story = next.note ? '' : d.narrative || ''; reasons = d.track_reasons || {}; },
        tracks: (d) => { next.tracks.push(...(d.batch || [])); },
        complete: (d) => { next.resultID = d.result_id; next.cost = d.estimated_cost; next.filled = d.backfilled; },
      });
      return null;
    } catch (e) {
      if (!key || !e.lost) throw e;
      link.lost = true;
      card.say(t('mix.stillWorking'));
      link.wake?.();
      return new Promise(() => {});
    }
  };
  try {
    if (key) store(RUN, JSON.stringify({ key, started }));
    const fetched = await Promise.race([stream(), ...(key ? [follow(key, link, card)] : [])]);
    if (fetched) {
      if (!fetched.result_id) throw new Error(t('mix.noTracks'));
      await openResult(fetched.result_id);
    } else {
      if (!next.tracks.length) throw new Error(t('mix.noTracks'));
      next.tracks.forEach((tr) => { tr.reason ||= reasons[tr.rating_key]; });
      const keys = new Set(next.tracks.map(tr => tr.rating_key));
      held = new Set([...held].filter(k => keys.has(k)));
      show(next);
    }
    card.close();
  } catch (e) {
    card.fail(e.message, kept ? null : () => run(path, request));
  } finally {
    link.over = true;
    link.wake?.();
    if (key) store(RUN, null);
    running = false;
    $$('form .primary', root).forEach(b => { b.disabled = false; });
    loadHistory();
  }
}

// Private browsing can refuse storage; the mix is then still under the earlier mixes.
function store(name, value) {
  try { if (value === null) localStorage.removeItem(name); else localStorage.setItem(name, value); } catch (_) { /* see above */ }
}

function resumeRun() {
  let kept = null;
  try { kept = JSON.parse(localStorage.getItem(RUN) || 'null'); } catch (_) { /* unreadable: nothing to resume */ }
  if (!/^[0-9a-f]{24}$/.test(kept?.key ?? '')) return;
  if (!(Date.now() - kept.started < RUN_KEPT_MS)) { store(RUN, null); return; }
  void run(null, null, kept);
}

function updateHeroGlow(tracks) {
  const glow = $('#m-hero-glow');
  if (!glow) return;
  const keys = [...new Set((tracks || []).map(albumKey).filter(Boolean))].slice(0, 4);
  glow.innerHTML = keys.map(k => `<img alt="" src="/api/art/${encodeURIComponent(k)}">`).join('');
}

export function show(next, { scroll = true } = {}) {
  mix = next;
  if (!running) $('#m-busy').hidden = true;
  if (!mix.request?.keep_keys && !mix.request?.leave_out_keys) { held = new Set(); out = new Set(); }
  updateHeroGlow(mix.tracks);
  const el = $('#m-result');
  const facts = [
    plural(mix.tracks.length, t('mix.trackOne'), t('mix.trackMany')),
    duration(mix.tracks),
    mix.cost ? t('mix.cost', { cost: money(mix.cost) }) : '',
  ].filter(Boolean);
  el.className = 'mix-stage unfold';
  el.innerHTML = `
    <header class="mix-head">${mosaic(mix.tracks, 'huge')}<div>
      ${mix.request && !mix.note ? `<span class="pill accent" style="justify-self:start">✦ ${esc(t('mix.aiCurated'))}</span>` : ''}
      <div class="title-edit-wrap">
        <label class="sr" for="r-title">${esc(t('mix.nameLabel'))}</label>
        <input id="r-title" class="title" aria-label="${esc(t('mix.editTitleAria'))}" value="${esc(mix.title || t('mix.defaultTitle'))}">
        <svg class="ico title-edit-ico" viewBox="0 0 24 24" aria-hidden="true"><path d="M12 20h9M16.5 3.5a2.1 2.1 0 0 1 3 3L7 19l-4 1 1-4Z"/></svg>
      </div>
      ${mix.story ? `<div class="ai-note"><span>${esc(mix.story)}</span></div>` : ''}
      ${mix.note ? `<div class="ai-note" id="r-without-ai"><span>${esc(mix.note)}</span>${aiReady === false ? `<button type="button" class="btn sm" data-setup-ai>${esc(t('mix.needAiBtn'))}</button>` : ''}</div>` : ''}
      <p class="muted mono" style="font-size:12px">${esc(facts.join(' · '))}</p>
      <div class="row">
        <button class="btn primary" data-do="save">${esc(mix.playlistID ? t('mix.updatePlaylist') : t('mix.savePlaylist'))}</button>
        <button class="btn" data-do="play">${esc(t('common.play'))}</button>
        ${mix.resultID ? `<button class="btn" data-do="plan">${esc(t('mix.planBtn'))}</button>` : ''}
        ${mix.resultID ? `<button class="btn danger sm" data-do="del">${esc(t('common.delete'))}</button>` : ''}
      </div></div></header>
    ${mix.filled ? `<p class="note-warn">${esc(t('mix.filled', { n: mix.filled }))}</p>` : ''}
    ${mixBalanceBar(mix.tracks)}
    ${energyLine(mix.tracks)}
    ${mix.request?.prompt !== undefined ? `<div class="quick-adj" id="r-quick-adj">${[
      t('mix.adjCalm'), t('mix.adjEnergy'), t('mix.adjNew'), t('mix.adjShort'),
    ].map(lbl => `<button type="button" class="chip" data-adj="${esc(lbl)}">${esc(lbl)}</button>`).join('')}</div>
    <form id="r-change" class="change"><label class="sr" for="r-more">${esc(t('mix.adjustLabel'))}</label>
      <input id="r-more" type="text" placeholder="${esc(t('mix.adjustPlaceholder'))}"><button class="btn primary sm">${esc(t('mix.adjustBtn'))}</button>
      <small id="r-held" class="muted"></small></form>` : ''}
    <ol id="r-tracks"></ol>`;
  el.hidden = false;
  drawTracks();
  wireEnergyLine(el, $('#r-tracks'));
  el.onclick = (e) => {
    const adj = e.target.closest('[data-adj]');
    if (adj && $('#r-more')) { $('#r-more').value = adj.dataset.adj; $('#r-change').requestSubmit(); return; }
    if (e.target.closest('[data-setup-ai]')) { void openOnboardingModal({ step: 2, onConfigured: loadContext }); return; }
    const b = e.target.closest('[data-do]');
    if (b) busy(b, { save, play: playMix, plan, del: deleteOpenMix }[b.dataset.do]);
  };
  $('#r-change')?.addEventListener('submit', (e) => {
    e.preventDefault();
    const more = $('#r-more').value.trim();
    if (!more && !held.size && !out.size) { toast(t('mix.needAdjust')); return; }
    const base = mix.request.prompt;
    run('/api/generate/stream', {
      ...mix.request, prompt: [base, more].filter(Boolean).join('. '), keep_keys: [...held], leave_out_keys: [...out],
    });
  });
  if (scroll) el.scrollIntoView({ behavior: 'smooth', block: 'start' });
}

function drawTracks() {
  trackList($('#r-tracks'), mix.tracks, {
    numbered: true,
    mark: tr => (held.has(tr.rating_key) ? t('mix.keptMark') : ''),
    extra: (tr) => [
      ...(mix.request?.prompt === undefined ? [] : [{
        label: held.has(tr.rating_key) ? t('mix.unkeep') : t('mix.keep'),
        run: () => { if (!held.delete(tr.rating_key)) held.add(tr.rating_key); drawTracks(); },
      }]),
      { label: t('mix.removeTrack'), run: () => { out.add(tr.rating_key); held.delete(tr.rating_key); mix.tracks = mix.tracks.filter(x => x !== tr); drawTracks(); } },
    ],
  });
  showFits($('#r-tracks'), mix.tracks);
  const note = $('#r-held');
  if (note) note.textContent = [held.size ? t('mix.keptCount', { n: held.size }) : '', out.size ? t('mix.removedCount', { n: out.size }) : ''].filter(Boolean).join(', ');
}

const title = () => $('#r-title').value.trim() || t('mix.defaultTitle');

async function save() {
  const body = { title: title(), narrative: mix.story, track_keys: mix.tracks.map(tr => tr.rating_key) };
  const r = mix.playlistID
    ? await apiPost('/api/playlist/update', { ...body, playlist_id: mix.playlistID }) : await apiPost('/api/playlist', body);
  if (r.plex?.skipped) {
    if (!r.roon?.written) throw new Error(t('mix.saveFailed', { msg: r.error || t('mix.roonNotWritten') }));
    toast(t('mix.savedRoon'));
    return true;
  }
  const roon = r.roon?.written, wrong = [r.success ? '' : `Plex: ${r.error}`, r.roon && !roon ? `Roon: ${r.roon.error || t('mix.roonNotWritten')}` : ''].filter(Boolean);
  if (r.playlist_id) { mix.playlistID = r.playlist_id; $('[data-do=save]').textContent = t('mix.updatePlaylist'); }
  if (!r.success && !roon) throw new Error(t('mix.saveFailed', { msg: wrong.join(' ') }));
  if (wrong.length) toast(t('mix.savedPartial', { msg: wrong.join(' ') }), { bad: true });
  else toast(roon ? t('mix.savedBoth') : t('mix.savedPlex'));
  return r.success;
}

const playMix = () => play({ title: title(), track_keys: mix.tracks.map(tr => tr.rating_key) });

async function deleteOpenMix() {
  if (!mix?.resultID) return;
  if (!await ask(t('mix.deleteHistoryQ'), t('mix.deleteHistoryYes'), t('mix.deleteHistoryBody'))) return;
  await apiDelete(`/api/results/${encodeURIComponent(mix.resultID)}`);
  $('#m-result').hidden = true;
  mix = null;
  toast(t('common.deleted'));
  loadHistory();
}

async function plan() {
  if (!mix.playlistID && !(await save())) return;
  const d = openSheet(`<h3>${esc(t('mix.planTitle'))}</h3>
    <p class="muted">${esc(t('mix.planBody'))}</p>
    <div class="fields"><label class="field">${esc(t('mix.howOften'))}<select id="s-often"><option value="weekly">${esc(t('mix.weekly'))}</option><option value="daily">${esc(t('mix.daily'))}</option></select></label>
    <label class="field" id="s-day-field">${esc(t('mix.day'))}<select id="s-day">${dayNames().map((n, i) => `<option value="${i}" ${i === 6 ? 'selected' : ''}>${esc(n)}</option>`).join('')}</select></label>
    <label class="field">${esc(t('mix.hour'))}<select id="s-hour">${Array.from({ length: 24 }, (_, h) => `<option value="${h}" ${h === 7 ? 'selected' : ''}>${String(h).padStart(2, '0')}:00</option>`).join('')}</select></label></div>
    <div class="row end"><button class="btn" data-close>${esc(t('common.cancel'))}</button><button class="btn primary" id="s-ok">${esc(t('mix.enable'))}</button></div>`);
  $('#s-often', d).onchange = (e) => { $('#s-day-field', d).hidden = e.target.value !== 'weekly'; };
  $('#s-ok', d).onclick = (e) => busy(e.target, async () => {
    await apiPost('/api/schedules', {
      result_id: mix.resultID, playlist_id: mix.playlistID, playlist_title: title(), frequency: $('#s-often', d).value,
      weekday: Number($('#s-day', d).value), hour: Number($('#s-hour', d).value),
      timezone: Intl.DateTimeFormat().resolvedOptions().timeZone,
    });
    closeSheet();
    toast(t('mix.enabledToast'));
  });
}

// MARK: starting points & context

export function startFrom(track) {
  seed = track;
  setMode('wish');
  $('#m-seed').innerHTML = `<span class="pick">${cover(albumKey(track), '', track.artist)}<span><b>${esc(t('mix.likeTitle', { title: track.title }))}</b><small>${esc(track.artist)}</small></span><button type="button" aria-label="${esc(t('mix.removeSeed'))}">×</button></span>`;
  $('#m-seed button').onclick = () => { seed = null; $('#m-seed').innerHTML = ''; };
  root.scrollIntoView({ behavior: 'smooth' });
}

async function loadContext() {
  const el = $('#m-context');
  if (!el) return;
  const get = (p) => apiGet(p).catch(() => null);
  const [cfg, day, health] = await Promise.all([get('/api/config'), get('/api/dayparts'), get('/api/health')]);
  const pills = [];
  if (cfg) aiReady = Boolean(cfg.llm_configured);
  if (cfg?.llm_configured) pills.push(`<span class="pill ok"><span class="pill-dot"></span>${esc(cfg.llm_model || cfg.llm_provider)}</span>`);
  else if (cfg) pills.push(aiSkipped() ? `<span class="pill">${esc(t('onb.noAiPill'))}</span>` : `<span class="pill bad">${esc(t('set.notConfigured'))}</span>`);
  if (day?.now) {
    const w = day.weather ? `${lang() === 'nl' ? day.weather.nl : day.weather.en}${day.weather.temp != null ? ` ${Math.round(day.weather.temp)}°` : ''}` : '';
    pills.push(`<span class="pill">${esc([momentName(day.now), w].filter(Boolean).join(' · '))}</span>`);
  }
  const analyzed = health?.analyzer?.embedded || health?.audio?.embedded || 0;
  if (analyzed > 0) pills.push(`<span class="pill accent">${esc(t('mix.analyzedPill', { n: num(analyzed) }))}</span>`);
  el.innerHTML = pills.join('');
}

async function loadIdeas() {
  let ideas = [];
  try {
    const d = await apiGet('/api/listening/ideas');
    const some = (list, n) => [...(list || [])].sort(() => Math.random() - 0.5).slice(0, n);
    ideas = [
      ...some(d.moment, 2).map(a => [t('mix.idea.moment', { a }), t('mix.idea.momentPrompt', { a }), true]),
      ...some(d.missed, 2).map(a => [t('mix.idea.missed', { a }), t('mix.idea.missedPrompt', { a }), true]),
      ...some(d.lately, 1).map(a => [t('mix.idea.lately', { a }), t('mix.idea.latelyPrompt', { a }), true]),
      ...some(d.genres, 1).map(g => [t('mix.idea.genre', { g }), t('mix.idea.genrePrompt', { g }), false]),
    ];
  } catch (_) { /* fall back to curated starters */ }
  if (!ideas.length) {
    ideas = [
      [t('mix.starter1Label'), t('mix.starter1Prompt'), false],
      [t('mix.starter2Label'), t('mix.starter2Prompt'), false],
      [t('mix.starter3Label'), t('mix.starter3Prompt'), false],
      [t('mix.starter4Label'), t('mix.starter4Prompt'), false],
    ];
  }
  $('#m-ideas').innerHTML = ideas.map(([label, , personal], i) => `<button type="button" class="chip${personal ? ' personal' : ''}" data-i="${i}">${esc(label)}</button>`).join('');
  $('#m-ideas').onclick = (e) => {
    const b = e.target.closest('button');
    if (b) { $('#m-prompt').value = ideas[Number(b.dataset.i)][1]; $('#m-prompt').focus(); }
  };
}

async function loadDecades() {
  try {
    const { decades } = await apiGet('/api/library/stats/cached');
    $('#m-decades').innerHTML = (decades || []).map(d => parseInt(d.name, 10)).filter(y => y >= 1950).sort((a, b) => a - b)
      .map(y => `<button type="button" class="chip" aria-pressed="false" data-year="${y}">${y < 2000 ? esc(t('mix.decadeOld', { y: String(y).slice(2), y2: String(y).slice(2) })) : `${y}–${y + 9}`}</button>`).join('');
    $('#m-decades').onclick = (e) => {
      const b = e.target.closest('button');
      if (b) { b.setAttribute('aria-pressed', String(b.getAttribute('aria-pressed') !== 'true')); updateFilterBadges(); }
    };
  } catch (_) { $('#m-decades').closest('fieldset').hidden = true; }
}

async function albums() {
  const wrap = $('#m-album-wrap'), el = $('#m-album-list'), prompt = $('#m-album-wish').value.trim();
  if (!prompt) throw new Error(t('mix.needAlbumPrompt'));
  wrap.hidden = false;
  el.innerHTML = loading(t('mix.searchingAlbums'));
  try {
    const { albums: list } = await apiPost('/api/recommend/generate', { prompt, count: 6 });
    el.innerHTML = (list || []).map((a, i) => `<article class="album">${cover(albumKey(a), 'big', a.artist)}
      <b>${esc(a.album)}</b><small>${esc(a.artist)}${a.year ? ` · ${a.year}` : ''}</small>${a.reason ? `<p class="track-why">${esc(a.reason)}</p>` : ''}
      <button type="button" class="btn sm primary" data-i="${i}">${esc(t('track.playAlbum'))}</button></article>`).join('') || empty(t('mix.noAlbums'));
    el.onclick = (e) => {
      const b = e.target.closest('button');
      if (b) { const a = list[Number(b.dataset.i)]; busy(b, () => playAlbum(a.artist, a.album)); }
    };
  } catch (e) { el.innerHTML = ''; throw e; }
}

// MARK: earlier mixes

async function maybeOpenDemoMix() {
  if (!new URLSearchParams(location.search).has('demo-mix')) return;
  try {
    const { results } = await apiGet('/api/results?limit=1');
    if (results?.[0]?.id) await openResult(results[0].id, false);
  } catch (_) { /* ignore */ }
}

async function openResult(id, scroll = true) {
  const d = await apiGet(`/api/results/${encodeURIComponent(id)}`);
  const tracks = JSON.parse(d.snapshot_json || '[]');
  if (!tracks.length) throw new Error(t('mix.noSnapshot'));
  let request = {};
  try { request = JSON.parse(d.request_json || '{}'); } catch (_) { /* older mixes have none */ }
  const { keep_keys: _k, leave_out_keys: _l, without_ai: note = '', ...rest } = request;
  show({ title: d.title, story: d.subtitle && !d.subtitle.startsWith(d.prompt || '\n') ? d.subtitle : '', note, tracks, request: { ...rest, prompt: d.prompt || rest.prompt || '' }, resultID: d.id }, { scroll });
}

export async function loadHistory() {
  const el = $('#m-history');
  try {
    const { results } = await apiGet('/api/results?limit=24');
    const total = results?.length || 0;
    el.className = `covers${foldClass('history', total, 6)}`;
    $('#m-history-more').innerHTML = foldMore('history', total, 6);
    $('#m-history-more').onclick = () => el.classList.remove('folded');
    if (results?.length && !mix) updateHeroGlow(results.slice(0, 4).map(r => ({ album_key: r.art_key })));
    el.innerHTML = (results || []).map(r => `<article class="album">
      <div class="album-art-wrap">
        <button class="open" data-open="${esc(r.id)}" tabindex="-1" aria-hidden="true">${cover(r.art_key, 'big', r.title)}</button>
        <button type="button" class="album-play-btn" data-play-id="${esc(r.id)}" aria-label="${esc(t('mix.quickPlay'))}"><svg viewBox="0 0 24 24" aria-hidden="true"><path d="M7 4.5v15l12.5-7.5z"/></svg></button>
      </div>
      <button class="open" data-open="${esc(r.id)}"><b>${esc(r.title)}</b>
      <small>${[esc(when(r.created_at)), plural(r.track_count, t('mix.trackOne'), t('mix.trackMany'))].filter(Boolean).join(' · ')}</small></button>
      <button class="corner" data-del="${esc(r.id)}" aria-label="${esc(t('common.removeTitle', { title: r.title }))}">×</button></article>`).join('') || empty(t('mix.noHistory'));
    el.onclick = async (e) => {
      const b = e.target.closest('button');
      if (!b) return;
      if (b.dataset.playId) {
        busy(b, async () => {
          const d = await apiGet(`/api/results/${encodeURIComponent(b.dataset.playId)}`);
          const trs = JSON.parse(d.snapshot_json || '[]');
          const keys = trs.map(x => x.rating_key).filter(Boolean);
          if (!keys.length) throw new Error(t('mix.noSnapshot'));
          await play({ title: d.title, track_keys: keys });
        });
      } else if (b.dataset.open) busy(b, () => openResult(b.dataset.open, true));
      else if (await ask(t('mix.deleteHistoryQ'), t('mix.deleteHistoryYes'), t('mix.deleteHistoryBody'))) {
        try { await apiDelete(`/api/results/${encodeURIComponent(b.dataset.del)}`); loadHistory(); } catch (err) { failed(err); }
      }
    };
  } catch (e) { el.innerHTML = problem(e); }
}

/// Another random mix from the scene on every tap.
const sceneMix = (sc) => apiPost('/api/sonic/scenes/mix', { id: sc.id });

/// The scene is handed over as it is while this device plays: Safari needs the player to start inside the tap.
const playScene = (sc) => play({ title: sc.title, scene: sc.id });

const sceneRetry = new WeakMap();

const loadScenes = () => sceneRail($('#m-scenes-wrap'), $('#m-scenes'));

export async function sceneRail(wrap, rail, isRetry = false) {
  if (!wrap || !rail) return;
  if (!isRetry) clearTimeout(sceneRetry.get(rail));
  try {
    const res = await apiGet(`/api/sonic/scenes?lang=${lang()}`);
    const scenes = res?.scenes || [];
    if (!scenes.length) { wrap.hidden = true; return; }
    wrap.hidden = false;
    const prevScroll = rail.scrollLeft;
    rail.innerHTML = scenes.map((sc, i) => `<article class="scene-card${sc.ai_curated ? ' is-curated' : ''}" data-scene="${i}">
      ${mosaic((sc.art_keys || []).map(k => ({ album_key: k })), '')}
      <b>${esc(sc.title)}</b>
      ${sc.tagline ? `<p class="scene-tagline">${esc(sc.tagline)}</p>` : ''}
      <small class="mono muted">${plural(sc.track_count, t('mix.trackOne'), t('mix.trackMany'))} · ${esc(sc.avg_bpm)} bpm</small>
      <div class="row" style="gap:6px"><button type="button" class="btn primary sm" data-sc-play="${i}" aria-label="${esc(t('common.playFor', { title: sc.title }))}">▶</button><button type="button" class="btn sm" data-sc-open="${i}">${esc(t('scenes.openMix'))}</button></div>
    </article>`).join('');
    if (isRetry) rail.scrollLeft = prevScroll;
    rail.onclick = (e) => {
      const p = e.target.closest('[data-sc-play]');
      if (p) { const sc = scenes[Number(p.dataset.scPlay)]; if (sc) busy(p, () => playScene(sc)); return; }
      const o = e.target.closest('[data-sc-open]');
      if (o) {
        const sc = scenes[Number(o.dataset.scOpen)];
        if (sc) busy(o, async () => {
          const { tracks } = await sceneMix(sc);
          location.hash = '#maken';
          show({ title: sc.title, story: sc.tagline || t('scenes.sub'), tracks: tracks || [] });
        });
      }
    };
    if (res?.ai_pending && !isRetry) {
      sceneRetry.set(rail, setTimeout(() => sceneRail(wrap, rail, true), 5500));
    }
  } catch (_) { if (!isRetry) wrap.hidden = true; }
}
