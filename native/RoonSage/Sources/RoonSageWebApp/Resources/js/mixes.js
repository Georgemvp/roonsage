import { apiGet, apiPost, apiDelete } from './api.js';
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
    <h1>Waar heb je zin in?</h1>
    <div id="m-mode"></div>
    <form id="m-wish" class="card">
      <div id="m-seed"></div>
      <label class="sr" for="m-prompt">Je wens</label>
      <textarea id="m-prompt" rows="3" placeholder="Bijvoorbeeld: rustige zondagmiddag zonder zang, met af en toe iets wat ik lang niet hoorde"></textarea>
      <div id="m-ideas" class="ideas"></div>
      <details><summary>Meer keuzes</summary><div class="fields">
        <label class="field">Aantal nummers<input id="m-count" type="number" inputmode="numeric" min="5" max="100" value="25"></label>
        <label class="field">Verloop<select id="m-arc"><option value="auto">Kies zelf</option><option value="build">Steeds energieker</option><option value="peak">Naar een piek en terug</option><option value="steady">Gelijkmatig</option><option value="wind_down">Steeds rustiger</option><option value="high">De hele tijd energiek</option></select></label>
        <label class="field">Seizoen<select id="m-season"><option value="subtle">Een beetje meewegen</option><option value="strong">Sterk meewegen</option><option value="off">Niet meewegen</option></select></label>
        <label class="check"><input id="m-weather" type="checkbox" checked> Houd rekening met het weer</label>
        <label class="check"><input id="m-discovery" type="checkbox"> Zoek in een hoek die ik zelden draai</label>
        <label class="check"><input id="m-live" type="checkbox"> Liveopnames mogen ook</label>
        <fieldset class="wide"><legend>Alleen uit deze jaren</legend><div id="m-decades" class="chips"></div></fieldset>
      </div></details>
      <button class="btn primary big">Maak mijn mix</button>
    </form>
    <form id="m-journey" class="card" hidden>
      <p class="muted">Kies een begin en een eind. RoonSage zoekt de nummers ertussen, zodat de klank stap voor stap verandert.</p>
      <div class="fields"><div id="m-from"></div><div id="m-to"></div>
        <label class="field">Aantal nummers<input id="m-steps" type="number" inputmode="numeric" min="5" max="60" value="20"></label></div>
      <button class="btn primary big">Maak de reis</button>
    </form>
    <form id="m-albums" class="card" hidden>
      <label class="sr" for="m-album-wish">Wat voor album</label>
      <input id="m-album-wish" type="text" placeholder="Bijvoorbeeld: een warm soulalbum voor bij het koken">
      <button class="btn primary big">Zoek albums</button>
      <div id="m-album-list" class="covers"></div>
    </form>
    <div id="m-busy" class="card busybox" role="status" hidden></div>
    <article id="m-result" hidden></article>
    <h2>Eerder gemaakt</h2><div id="m-history" class="covers">${loading()}</div>`;

  setMode = segments($('#m-mode'), [['wish', 'Mijn wens'], ['journey', 'Muzikale reis'], ['albums', 'Een album']], 'wish', (m) => {
    for (const k of ['wish', 'journey', 'albums']) $(`#m-${k}`).hidden = k !== m;
  });
  from = trackPicker($('#m-from'), { label: 'Begin' });
  to = trackPicker($('#m-to'), { label: 'Eind' });

  $('#m-wish').onsubmit = (e) => { e.preventDefault(); make(wish()); };
  $('#m-journey').onsubmit = (e) => {
    e.preventDefault();
    if (!from.keys().length || !to.keys().length) { toast('Kies een begin en een eind.', { bad: true }); return; }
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
    toast('Vertel eerst waar je zin in hebt.', { bad: true });
    $('#m-prompt').focus();
    return;
  }
  run('/api/generate/stream', request);
}

async function run(path, request) {
  if (running) { toast('Er wordt al een mix gemaakt.'); return; }
  running = true;
  const box = $('#m-busy');
  const say = (text, pct) => { box.innerHTML = `<p><span class="spin"></span>${esc(text)}</p><div class="bar"><i style="width:${pct}%"></i></div>`; };
  $$('form .primary', root).forEach(b => { b.disabled = true; });
  say('Beginnen…', 5);
  box.hidden = false;
  box.scrollIntoView({ block: 'nearest', behavior: 'smooth' });
  const next = { title: '', story: '', tracks: [], request };
  let reasons = {};
  try {
    await streamSSE(path, request, {
      progress: (d) => say(d.message || 'Bezig…', STEPS[d.step] || 30),
      narrative: (d) => { next.title = d.playlist_title; next.story = d.narrative || ''; reasons = d.track_reasons || {}; },
      tracks: (d) => { next.tracks.push(...(d.batch || [])); },
      complete: (d) => { next.resultID = d.result_id; next.cost = d.estimated_cost; next.filled = d.backfilled; },
    });
    if (!next.tracks.length) throw new Error('Hier zijn geen nummers bij gevonden. Probeer een andere omschrijving.');
    next.tracks.forEach((t) => { t.reason ||= reasons[t.rating_key]; });
    box.hidden = true;
    // Tracks that were held stay held in the new version.
    const keys = new Set(next.tracks.map(t => t.rating_key));
    held = new Set([...held].filter(k => keys.has(k)));
    show(next);
    loadHistory();
  } catch (e) {
    box.innerHTML = `<p class="bad"><b>Het is niet gelukt.</b> ${esc(e.message)}</p>`;
  } finally {
    running = false;
    $$('form .primary', root).forEach(b => { b.disabled = false; });
  }
}

/// Puts a list of tracks on this page as a mix that can be played, saved and changed.
export function show(next) {
  mix = next;
  if (!mix.request?.keep_keys && !mix.request?.leave_out_keys) { held = new Set(); out = new Set(); }
  const el = $('#m-result');
  const facts = [plural(mix.tracks.length, 'nummer', 'nummers'), duration(mix.tracks), mix.cost ? `kosten: ${money(mix.cost)}` : ''].filter(Boolean);
  el.innerHTML = `
    <header class="mix-head">${mosaic(mix.tracks, 'huge')}<div>
      <label class="sr" for="r-title">Naam van de mix</label><input id="r-title" class="title" value="${esc(mix.title || 'Nieuwe mix')}">
      ${mix.story ? `<p>${esc(mix.story)}</p>` : ''}<p class="muted">${esc(facts.join(' · '))}</p>
      <div class="row"><button class="btn primary" data-do="save">${mix.playlistID ? 'Playlist bijwerken' : 'Bewaar als playlist'}</button>
      <button class="btn" data-do="play">Speel</button>
      ${mix.resultID ? '<button class="btn" data-do="plan">Elke keer vernieuwen…</button>' : ''}</div></div></header>
    ${mix.filled ? `<p class="note">${plural(mix.filled, 'nummer is', 'nummers zijn')} op klank aangevuld, omdat de AI er te weinig koos.</p>` : ''}
    ${energyLine(mix.tracks)}
    ${mix.request?.prompt !== undefined ? `<form id="r-change" class="change"><label class="sr" for="r-more">Wat moet er anders</label>
      <input id="r-more" type="text" placeholder="Bijsturen: rustiger, meer van vroeger, minder gitaar…"><button class="btn">Pas aan</button>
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
    if (!more && !held.size && !out.size) { toast('Schrijf erbij wat er anders moet.'); return; }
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
    mark: t => (held.has(t.rating_key) ? 'blijft staan' : ''),
    extra: (t) => [
      ...(mix.request?.prompt === undefined ? [] : [{
        label: held.has(t.rating_key) ? 'Niet meer vasthouden' : 'Vasthouden bij een nieuwe versie',
        run: () => { if (!held.delete(t.rating_key)) held.add(t.rating_key); drawTracks(); },
      }]),
      { label: 'Uit deze mix halen', run: () => { out.add(t.rating_key); held.delete(t.rating_key); mix.tracks = mix.tracks.filter(x => x !== t); drawTracks(); } },
    ],
  });
  const note = $('#r-held');
  if (note) note.textContent = [held.size ? `${held.size} vastgehouden` : '', out.size ? `${out.size} eruit` : ''].filter(Boolean).join(', ');
}

const title = () => $('#r-title').value.trim() || 'Nieuwe mix';

async function save() {
  const body = { title: title(), narrative: mix.story, track_keys: mix.tracks.map(t => t.rating_key) };
  const r = mix.playlistID
    ? await apiPost('/api/playlist/update', { ...body, playlist_id: mix.playlistID }) : await apiPost('/api/playlist', body);
  const roon = r.roon?.written, wrong = [r.success ? '' : `Plex: ${r.error}`, r.roon && !roon ? `Roon: ${r.roon.error || 'niet geschreven'}` : ''].filter(Boolean);
  if (r.playlist_id) { mix.playlistID = r.playlist_id; $('[data-do=save]').textContent = 'Playlist bijwerken'; }
  if (!r.success && !roon) throw new Error(`Niet bewaard. ${wrong.join(' ')}`);
  if (wrong.length) toast(`Deels bewaard. ${wrong.join(' ')}`, { bad: true });
  else toast(roon ? 'Bewaard in Plex en Roon.' : 'Bewaard in Plex.');
  return r.success;
}

const playMix = () => play({ title: title(), track_keys: mix.tracks.map(t => t.rating_key) });

async function plan() {
  if (!mix.playlistID && !(await save())) return;
  const d = openSheet(`<h3>Vernieuw deze playlist vanzelf</h3>
    <p class="muted">RoonSage maakt hem dan steeds opnieuw met dezelfde wens, en leert van wat je draait en overslaat.</p>
    <div class="fields"><label class="field">Hoe vaak<select id="s-often"><option value="weekly">Elke week</option><option value="daily">Elke dag</option></select></label>
    <label class="field" id="s-day-field">Dag<select id="s-day">${dayNames.map((n, i) => `<option value="${i}" ${i === 6 ? 'selected' : ''}>${n}</option>`).join('')}</select></label>
    <label class="field">Uur<select id="s-hour">${Array.from({ length: 24 }, (_, h) => `<option value="${h}" ${h === 7 ? 'selected' : ''}>${String(h).padStart(2, '0')}:00</option>`).join('')}</select></label></div>
    <div class="row end"><button class="btn" data-close>Annuleren</button><button class="btn primary" id="s-ok">Zet aan</button></div>`);
  $('#s-often', d).onchange = (e) => { $('#s-day-field', d).hidden = e.target.value !== 'weekly'; };
  $('#s-ok', d).onclick = (e) => busy(e.target, async () => {
    await apiPost('/api/schedules', {
      result_id: mix.resultID, playlist_id: mix.playlistID, playlist_title: title(), frequency: $('#s-often', d).value,
      weekday: Number($('#s-day', d).value), hour: Number($('#s-hour', d).value),
      timezone: Intl.DateTimeFormat().resolvedOptions().timeZone,
    });
    closeSheet();
    toast('Staat aan. Je vindt hem bij Automatisch.');
  });
}

// MARK: starting points

export function startFrom(track) {
  seed = track;
  setMode('wish');
  $('#m-seed').innerHTML = `<span class="pick">${cover(albumKey(track))}<span><b>Zoals ${esc(track.title)}</b><small>${esc(track.artist)}</small></span><button type="button" aria-label="Weghalen">×</button></span>`;
  $('#m-seed button').onclick = () => { seed = null; $('#m-seed').innerHTML = ''; };
  root.scrollIntoView();
}

async function loadIdeas() {
  try {
    const d = await apiGet('/api/listening/ideas');
    const some = (list, n) => [...(list || [])].sort(() => Math.random() - 0.5).slice(0, n);
    const ideas = [
      ...some(d.moment, 2).map(a => [`Rond ${a}, passend bij dit moment`, `Muziek in de sfeer van ${a} die past bij dit moment van de dag`]),
      ...some(d.missed, 2).map(a => [`Lang niet gehoord: ${a}`, `Muziek rond ${a}, die ik lang niet gedraaid heb`]),
      ...some(d.lately, 1).map(a => [`Verder met ${a}`, `Muziek die past bij ${a}, met ook artiesten die ik minder ken`]),
      ...some(d.genres, 1).map(g => [`${g} voor nu`, `${g} die past bij dit moment`]),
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
      .map(y => `<button type="button" class="chip" aria-pressed="false" data-year="${y}">${y < 2000 ? `Jaren ${String(y).slice(2)}` : `${y}–${y + 9}`}</button>`).join('');
    $('#m-decades').onclick = (e) => {
      const b = e.target.closest('button');
      if (b) b.setAttribute('aria-pressed', String(b.getAttribute('aria-pressed') !== 'true'));
    };
  } catch (_) { $('#m-decades').closest('fieldset').hidden = true; }
}

async function albums() {
  const el = $('#m-album-list'), prompt = $('#m-album-wish').value.trim();
  if (!prompt) throw new Error('Vertel eerst wat voor album je zoekt.');
  el.innerHTML = loading('Albums zoeken…');
  try {
    const { albums: list } = await apiPost('/api/recommend/generate', { prompt, count: 6 });
    el.innerHTML = (list || []).map((a, i) => `<article class="album">${cover(albumKey(a), 'big')}
      <b>${esc(a.album)}</b><small>${esc(a.artist)}${a.year ? ` · ${a.year}` : ''}</small>${a.reason ? `<p>${esc(a.reason)}</p>` : ''}
      <button type="button" class="btn" data-i="${i}">Speel album</button></article>`).join('') || empty('Geen album gevonden. Probeer een andere omschrijving.');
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
      <small>${esc(when(r.created_at))} · ${plural(r.track_count, 'nummer', 'nummers')}</small></button>
      <button class="icon corner" data-del="${esc(r.id)}" aria-label="${esc(r.title)} weggooien">×</button></article>`).join('') || empty('Nog niets gemaakt. Begin hierboven.');
    el.onclick = async (e) => {
      const b = e.target.closest('button');
      if (!b) return;
      if (b.dataset.open) {
        busy(b, async () => {
          const d = await apiGet(`/api/results/${encodeURIComponent(b.dataset.open)}`);
          const tracks = JSON.parse(d.snapshot_json || '[]');
          if (!tracks.length) throw new Error('De nummers van deze mix zijn niet bewaard.');
          let request = {};
          try { request = JSON.parse(d.request_json || '{}'); } catch (_) { /* older mixes have none */ }
          const { keep_keys: _k, leave_out_keys: _l, ...rest } = request;
          show({ title: d.title, story: d.subtitle && !d.subtitle.startsWith(d.prompt || '\n') ? d.subtitle : '', tracks, request: { ...rest, prompt: d.prompt || rest.prompt || '' }, resultID: d.id });
        });
      } else if (await ask('Deze mix uit de lijst halen?', 'Weghalen', 'Een bewaarde playlist in Plex en Roon blijft bestaan.')) {
        try { await apiDelete(`/api/results/${encodeURIComponent(b.dataset.del)}`); loadHistory(); } catch (err) { failed(err); }
      }
    };
  } catch (e) { el.innerHTML = problem(e); }
}
