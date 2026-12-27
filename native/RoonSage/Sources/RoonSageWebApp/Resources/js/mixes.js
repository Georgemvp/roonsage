import { apiGet, apiPost, apiDelete } from './api.js';
import { t } from './i18n.js';
import { streamSSE } from './sse.js';
import { play, playAlbum } from './roon.js';
import {
  $, $$, esc, toast, failed, busy, loading, empty, problem, ask, when, plural, money, duration, cover, mosaic, albumKey,
  trackList, trackPicker, segments, energyLine, openSheet, closeSheet, dayNames,
} from './ui.js';

const STEPS = { fetching: 15, ai_working: 45, matching: 75, narrative: 88 };
let root, setMode, seed = null, from, to, running = false;
/// The mix on the page: { title, story, tracks, request, resultID, playlistID, cost }.
let mix = null;
let held = new Set(), out = new Set();

export function initMixes() {
  root = $('#tab-maken');
  root.innerHTML = `
    <h1>${esc(t('mix.heading'))}</h1>
    <div id="m-mode"></div>
    <form id="m-wish" class="card">
      <div id="m-seed"></div>
      <label class="sr" for="m-prompt">${esc(t('mix.wishLabel'))}</label>
      <textarea id="m-prompt" rows="3" placeholder="${esc(t('mix.wishPlaceholder'))}"></textarea>
      <div id="m-ideas" class="ideas"></div>
      <details><summary>${esc(t('mix.moreOptions'))}</summary><div class="fields">
        <label class="field">${esc(t('mix.trackCount'))}<input id="m-count" type="number" inputmode="numeric" min="5" max="100" value="25"></label>
        <label class="field">${esc(t('mix.arc'))}<select id="m-arc"><option value="auto">${esc(t('mix.arc.auto'))}</option><option value="build">${esc(t('mix.arc.build'))}</option><option value="peak">${esc(t('mix.arc.peak'))}</option><option value="steady">${esc(t('mix.arc.steady'))}</option><option value="wind_down">${esc(t('mix.arc.wind_down'))}</option><option value="high">${esc(t('mix.arc.high'))}</option></select></label>
        <label class="field">${esc(t('mix.season'))}<select id="m-season"><option value="subtle">${esc(t('mix.season.subtle'))}</option><option value="strong">${esc(t('mix.season.strong'))}</option><option value="off">${esc(t('mix.season.off'))}</option></select></label>
        <label class="check"><input id="m-weather" type="checkbox" checked> ${esc(t('mix.weather'))}</label>
        <label class="check"><input id="m-discovery" type="checkbox"> ${esc(t('mix.discovery'))}</label>
        <label class="check"><input id="m-live" type="checkbox"> ${esc(t('mix.live'))}</label>
        <fieldset class="wide"><legend>${esc(t('mix.decades'))}</legend><div id="m-decades" class="chips"></div></fieldset>
      </div></details>
      <button class="btn primary big">${esc(t('mix.makeBtn'))}</button>
    </form>
    <form id="m-journey" class="card" hidden>
      <p class="muted">${esc(t('mix.journeyIntro'))}</p>
      <div class="fields"><div id="m-from"></div><div id="m-to"></div>
        <label class="field">${esc(t('mix.trackCount'))}<input id="m-steps" type="number" inputmode="numeric" min="5" max="60" value="20"></label></div>
      <button class="btn primary big">${esc(t('mix.journeyBtn'))}</button>
    </form>
    <form id="m-albums" class="card" hidden>
      <label class="sr" for="m-album-wish">${esc(t('mix.albumLabel'))}</label>
      <input id="m-album-wish" type="text" placeholder="${esc(t('mix.albumPlaceholder'))}">
      <button class="btn primary big">${esc(t('mix.albumBtn'))}</button>
      <div id="m-album-list" class="covers"></div>
    </form>
    <div id="m-busy" class="card busybox" role="status" hidden></div>
    <article id="m-result" hidden></article>
    <h2>${esc(t('mix.historyHeading'))}</h2><div id="m-history" class="covers">${loading()}</div>`;

  setMode = segments($('#m-mode'), [['wish', t('mix.mode.wish')], ['journey', t('mix.mode.journey')], ['albums', t('mix.mode.albums')]], 'wish', (m) => {
    for (const k of ['wish', 'journey', 'albums']) $(`#m-${k}`).hidden = k !== m;
  });
  from = trackPicker($('#m-from'), { label: t('mix.start') });
  to = trackPicker($('#m-to'), { label: t('mix.end') });

  $('#m-wish').onsubmit = (e) => { e.preventDefault(); make(wish()); };
  $('#m-journey').onsubmit = (e) => {
    e.preventDefault();
    if (!from.keys().length || !to.keys().length) { toast(t('mix.needBoth'), { bad: true }); return; }
    run('/api/journey/stream', { start_key: from.keys()[0], end_key: to.keys()[0], track_count: count('#m-steps', 20) });
  };
  $('#m-albums').onsubmit = (e) => { e.preventDefault(); busy($('#m-albums .btn'), albums); };
  loadIdeas();
  loadDecades();
  loadHistory();
}

const count = (sel, fallback) => {
  const n = $(sel), v = Math.round(Number(n.value));
  return v ? Math.min(Number(n.max), Math.max(Number(n.min), v)) : fallback;
};

function wish() {
  return {
    prompt: $('#m-prompt').value.trim(),
    track_count: count('#m-count', 25),
    energy_arc: $('#m-arc').value,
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

async function run(path, request) {
  if (running) { toast(t('mix.alreadyRunning')); return; }
  running = true;
  const box = $('#m-busy');
  const say = (text, pct) => { box.innerHTML = `<p><span class="spin"></span>${esc(text)}</p><div class="bar"><i style="width:${pct}%"></i></div>`; };
  $$('form .primary', root).forEach(b => { b.disabled = true; });
  say(t('mix.starting'), 5);
  box.hidden = false;
  box.scrollIntoView({ block: 'nearest', behavior: 'smooth' });
  const next = { title: '', story: '', tracks: [], request };
  let reasons = {};
  try {
    await streamSSE(path, request, {
      progress: (d) => say(d.message || t('mix.working'), STEPS[d.step] || 30),
      narrative: (d) => { next.title = d.playlist_title; next.story = d.narrative || ''; reasons = d.track_reasons || {}; },
      tracks: (d) => { next.tracks.push(...(d.batch || [])); },
      complete: (d) => { next.resultID = d.result_id; next.cost = d.estimated_cost; next.filled = d.backfilled; },
    });
    if (!next.tracks.length) throw new Error(t('mix.noTracks'));
    next.tracks.forEach((tr) => { tr.reason ||= reasons[tr.rating_key]; });
    box.hidden = true;
    const keys = new Set(next.tracks.map(tr => tr.rating_key));
    held = new Set([...held].filter(k => keys.has(k)));
    show(next);
    loadHistory();
  } catch (e) {
    box.innerHTML = `<p class="bad"><b>${esc(t('mix.failed'))}</b> ${esc(e.message)}</p>`;
  } finally {
    running = false;
    $$('form .primary', root).forEach(b => { b.disabled = false; });
  }
}

export function show(next) {
  mix = next;
  if (!mix.request?.keep_keys && !mix.request?.leave_out_keys) { held = new Set(); out = new Set(); }
  const el = $('#m-result');
  const facts = [plural(mix.tracks.length, t('mix.trackOne'), t('mix.trackMany')), duration(mix.tracks), mix.cost ? t('mix.cost', { cost: money(mix.cost) }) : ''].filter(Boolean);
  el.innerHTML = `
    <header class="mix-head">${mosaic(mix.tracks, 'huge')}<div>
      <label class="sr" for="r-title">${esc(t('mix.nameLabel'))}</label><input id="r-title" class="title" value="${esc(mix.title || t('mix.defaultTitle'))}">
      ${mix.story ? `<p>${esc(mix.story)}</p>` : ''}<p class="muted">${esc(facts.join(' · '))}</p>
      <div class="row"><button class="btn primary" data-do="save">${esc(mix.playlistID ? t('mix.updatePlaylist') : t('mix.savePlaylist'))}</button>
      <button class="btn" data-do="play">${esc(t('common.play'))}</button>
      ${mix.resultID ? `<button class="btn" data-do="plan">${esc(t('mix.planBtn'))}</button>` : ''}</div></div></header>
    ${mix.filled ? `<p class="note">${esc(t('mix.filled', { n: mix.filled }))}</p>` : ''}
    ${energyLine(mix.tracks)}
    ${mix.request?.prompt !== undefined ? `<form id="r-change" class="change"><label class="sr" for="r-more">${esc(t('mix.adjustLabel'))}</label>
      <input id="r-more" type="text" placeholder="${esc(t('mix.adjustPlaceholder'))}"><button class="btn">${esc(t('mix.adjustBtn'))}</button>
      <small id="r-held" class="muted"></small></form>` : ''}
    <ol id="r-tracks"></ol>`;
  el.hidden = false;
  drawTracks();
  el.onclick = (e) => {
    const b = e.target.closest('[data-do]');
    if (b) busy(b, { save, play: playMix, plan }[b.dataset.do]);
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
  el.scrollIntoView({ behavior: 'smooth', block: 'start' });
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

// MARK: starting points

export function startFrom(track) {
  seed = track;
  setMode('wish');
  $('#m-seed').innerHTML = `<span class="pick">${cover(albumKey(track))}<span><b>${esc(t('mix.likeTitle', { title: track.title }))}</b><small>${esc(track.artist)}</small></span><button type="button" aria-label="${esc(t('mix.removeSeed'))}">×</button></span>`;
  $('#m-seed button').onclick = () => { seed = null; $('#m-seed').innerHTML = ''; };
  root.scrollIntoView();
}

async function loadIdeas() {
  try {
    const d = await apiGet('/api/listening/ideas');
    const some = (list, n) => [...(list || [])].sort(() => Math.random() - 0.5).slice(0, n);
    const ideas = [
      ...some(d.moment, 2).map(a => [t('mix.idea.moment', { a }), t('mix.idea.momentPrompt', { a })]),
      ...some(d.missed, 2).map(a => [t('mix.idea.missed', { a }), t('mix.idea.missedPrompt', { a })]),
      ...some(d.lately, 1).map(a => [t('mix.idea.lately', { a }), t('mix.idea.latelyPrompt', { a })]),
      ...some(d.genres, 1).map(g => [t('mix.idea.genre', { g }), t('mix.idea.genrePrompt', { g })]),
    ];
    $('#m-ideas').innerHTML = ideas.map(([label], i) => `<button type="button" class="chip" data-i="${i}">${esc(label)}</button>`).join('');
    $('#m-ideas').onclick = (e) => {
      const b = e.target.closest('button');
      if (b) { $('#m-prompt').value = ideas[Number(b.dataset.i)][1]; $('#m-prompt').focus(); }
    };
  } catch (_) { /* only suggestions; the field works without them */ }
}

async function loadDecades() {
  try {
    const { decades } = await apiGet('/api/library/stats/cached');
    $('#m-decades').innerHTML = (decades || []).map(d => parseInt(d.name, 10)).filter(y => y >= 1950).sort((a, b) => a - b)
      .map(y => `<button type="button" class="chip" aria-pressed="false" data-year="${y}">${y < 2000 ? esc(t('mix.decadeOld', { y: String(y).slice(2), y2: String(y).slice(2) })) : `${y}–${y + 9}`}</button>`).join('');
    $('#m-decades').onclick = (e) => {
      const b = e.target.closest('button');
      if (b) b.setAttribute('aria-pressed', String(b.getAttribute('aria-pressed') !== 'true'));
    };
  } catch (_) { $('#m-decades').closest('fieldset').hidden = true; }
}

async function albums() {
  const el = $('#m-album-list'), prompt = $('#m-album-wish').value.trim();
  if (!prompt) throw new Error(t('mix.needAlbumPrompt'));
  el.innerHTML = loading(t('mix.searchingAlbums'));
  try {
    const { albums: list } = await apiPost('/api/recommend/generate', { prompt, count: 6 });
    el.innerHTML = (list || []).map((a, i) => `<article class="album">${cover(albumKey(a), 'big')}
      <b>${esc(a.album)}</b><small>${esc(a.artist)}${a.year ? ` · ${a.year}` : ''}</small>${a.reason ? `<p>${esc(a.reason)}</p>` : ''}
      <button type="button" class="btn" data-i="${i}">${esc(t('track.playAlbum'))}</button></article>`).join('') || empty(t('mix.noAlbums'));
    el.onclick = (e) => {
      const b = e.target.closest('button');
      if (b) { const a = list[Number(b.dataset.i)]; busy(b, () => playAlbum(a.artist, a.album)); }
    };
  } catch (e) { el.innerHTML = ''; throw e; }
}

// MARK: earlier mixes

export async function loadHistory() {
  const el = $('#m-history');
  try {
    const { results } = await apiGet('/api/results?limit=24');
    el.innerHTML = results.map(r => `<article class="album"><button class="open" data-open="${esc(r.id)}">${cover(r.art_key, 'big')}<b>${esc(r.title)}</b>
      <small>${esc(when(r.created_at))} · ${plural(r.track_count, t('mix.trackOne'), t('mix.trackMany'))}</small></button>
      <button class="icon corner" data-del="${esc(r.id)}" aria-label="${esc(t('common.removeTitle', { title: r.title }))}">×</button></article>`).join('') || empty(t('mix.noHistory'));
    el.onclick = async (e) => {
      const b = e.target.closest('button');
      if (!b) return;
      if (b.dataset.open) {
        busy(b, async () => {
          const d = await apiGet(`/api/results/${encodeURIComponent(b.dataset.open)}`);
          const tracks = JSON.parse(d.snapshot_json || '[]');
          if (!tracks.length) throw new Error(t('mix.noSnapshot'));
          let request = {};
          try { request = JSON.parse(d.request_json || '{}'); } catch (_) { /* older mixes have none */ }
          const { keep_keys: _k, leave_out_keys: _l, ...rest } = request;
          show({ title: d.title, story: d.subtitle && !d.subtitle.startsWith(d.prompt || '\n') ? d.subtitle : '', tracks, request: { ...rest, prompt: d.prompt || rest.prompt || '' }, resultID: d.id });
        });
      } else if (await ask(t('mix.deleteHistoryQ'), t('mix.deleteHistoryYes'), t('mix.deleteHistoryBody'))) {
        try { await apiDelete(`/api/results/${encodeURIComponent(b.dataset.del)}`); loadHistory(); } catch (err) { failed(err); }
      }
    };
  } catch (e) { el.innerHTML = problem(e); }
}
