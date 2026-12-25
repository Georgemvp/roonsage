import { apiGet, apiPost, apiPatch, apiDelete } from './api.js';
import { play } from './roon.js';
import {
  $, $$, esc, toast, busy, loading, empty, problem, ask, when, howOften, plural, money, mosaic, trackList,
  energyLine, openSheet, closeSheet, dayNames,
} from './ui.js';

let root, list = [], poll;
const open = new Set();

export function initSchedules() {
  root = $('#tab-automatisch');
  root.innerHTML = `<h1>Automatisch</h1><p id="a-now" class="lead"></p><div id="a-list">${loading()}</div><p id="a-cost" class="muted"></p>`;
  root.addEventListener('click', click);
  root.addEventListener('change', change);
}

export async function loadSchedules() {
  clearTimeout(poll);
  try {
    const [day, sched] = await Promise.all([apiGet('/api/dayparts'), apiGet('/api/schedules')]);
    const w = day.weather;
    $('#a-now').textContent = `Het is ${day.now}${w ? `, ${w.nl}${w.temp != null ? ` en ${Math.round(w.temp)} graden` : ''}` : ''}. Daar houden de mixen rekening mee.`;
    list = sched.schedules || [];
    draw(sched);
    if (list.some(s => s.is_running)) poll = setTimeout(loadSchedules, 5000);
  } catch (e) { $('#a-list').innerHTML = problem(e); }
}

function draw(sched) {
  const has = (test) => list.some(test);
  const offers = [
    has(s => s.frequency === 'dayparts') ? '' : offer('dayparts', 'Dagdeelmix', 'Eén playlist die voor elk dagdeel nieuw wordt, passend bij de dag, het tijdstip en het weer.'),
    has(s => s.request?.discovery) ? '' : offer('discovery', 'Ontdekkingsmix', 'Elke week muziek uit een hoek van je eigen bibliotheek die je zelden draait.'),
  ].join('');
  $('#a-list').innerHTML = list.map(card).join('') + offers || empty('Nog niets gepland. Maak een mix en kies “Elke keer vernieuwen”.');
  const on = list.filter(s => s.enabled).length;
  $('#a-cost').textContent = !list.length ? '' : on
    ? `${plural(on, 'playlist staat', 'playlists staan')} aan.${sched.paid_provider && sched.cost_per_month ? ` De AI kost daarvoor ongeveer ${money(sched.cost_per_month)} per maand.` : ''}`
    : 'Alles staat uit: er wordt nu niets vanzelf vernieuwd.';
  list.forEach(loadTracks);
}

const offer = (kind, title, text) => `<article class="card plan offer"><div><h2>${title}</h2><p class="muted">${text}</p></div><button class="btn primary" data-make="${kind}">Maak hem</button></article>`;

function card(s) {
  const state = s.is_running ? '<span class="spin"></span>Wordt nu vernieuwd…'
    : s.last_error ? `<span class="bad">Laatste keer mislukt: ${esc(s.last_error)}</span>`
      : [s.last_run_at ? `Vernieuwd ${esc(when(s.last_run_at))}` : 'Nog niet gemaakt', s.enabled ? `volgende keer ${esc(when(s.next_run_at))}` : ''].filter(Boolean).join(', ');
  return `<article class="card plan ${s.enabled ? '' : 'off'}" data-id="${esc(s.id)}">
    <span class="plan-cover"></span>
    <div class="plan-main"><h2>${esc(s.playlist_title)}</h2><p>${esc(howOften(s))}</p><p class="muted">${state}</p></div>
    <label class="switch"><input type="checkbox" ${s.enabled ? 'checked' : ''} aria-label="${esc(s.playlist_title)} aan of uit"><i></i></label>
    <div class="row plan-buttons"><button class="btn" data-do="play">Speel</button><button class="btn" data-do="run" ${s.is_running ? 'disabled' : ''}>Vernieuw</button>
      <button class="btn" data-do="tracks" aria-expanded="${open.has(s.id)}">Nummers</button><button class="btn" data-do="more">Wijzig</button></div>
    <div class="plan-tracks" ${open.has(s.id) ? '' : 'hidden'}></div></article>`;
}

const cardOf = (id) => $(`[data-id="${CSS.escape(id)}"]`, root);

async function loadTracks(s) {
  try {
    const d = await apiGet(`/api/schedules/${encodeURIComponent(s.id)}/tracks`);
    const el = cardOf(s.id);
    if (!el) return;
    $('.plan-cover', el).innerHTML = mosaic(d.tracks || [], 'big');
    const box = $('.plan-tracks', el);
    if (!d.tracks?.length) { box.innerHTML = empty('Nog geen nummers.'); return; }
    box.innerHTML = `${d.narrative ? `<p>${esc(d.narrative)}</p>` : ''}${energyLine(d.tracks)}<ol></ol>`;
    trackList($('ol', box), d.tracks, {
      numbered: true, schedule: s.id,
      mark: t => (t.banned ? 'doet niet meer mee' : t.skipped ? 'overgeslagen' : t.heard ? 'gehoord' : ''),
    });
  } catch (e) { const box = $('.plan-tracks', cardOf(s.id) || root); if (box) box.innerHTML = problem(e); }
}

function click(e) {
  const b = e.target.closest('button');
  if (!b) return;
  if (b.dataset.make) {
    busy(b, async () => {
      await apiPost(b.dataset.make === 'dayparts' ? '/api/dayparts/playlist' : '/api/discovery/playlist', {
        track_count: 25, timezone: Intl.DateTimeFormat().resolvedOptions().timeZone,
      });
      toast('Wordt gemaakt. Dat duurt ongeveer een minuut.');
      await loadSchedules();
    });
    return;
  }
  const s = list.find(x => x.id === b.closest('[data-id]')?.dataset.id);
  if (!s || !b.dataset.do) return;
  if (b.dataset.do === 'tracks') {
    const box = $('.plan-tracks', cardOf(s.id));
    box.hidden = !box.hidden;
    b.setAttribute('aria-expanded', String(!box.hidden));
    if (box.hidden) open.delete(s.id); else open.add(s.id);
  }
  if (b.dataset.do === 'play') busy(b, () => play({ title: s.playlist_title, schedule_id: s.id }));
  if (b.dataset.do === 'more') more(s);
  if (b.dataset.do === 'run') {
    busy(b, async () => {
      await apiPost(`/api/schedules/${encodeURIComponent(s.id)}/run`);
      toast('Wordt vernieuwd. Dat duurt ongeveer een minuut.');
      clearTimeout(poll);
      poll = setTimeout(loadSchedules, 1500);
    });
  }
}

async function change(e) {
  const box = e.target.closest('.switch input');
  if (!box) return;
  const id = box.closest('[data-id]').dataset.id;
  box.disabled = true;
  try { await apiPatch(`/api/schedules/${encodeURIComponent(id)}`, { enabled: box.checked }); } catch (err) { toast(err.message, { bad: true }); }
  loadSchedules();
}

function more(s) {
  const id = encodeURIComponent(s.id), days = s.frequency === 'dayparts';
  const d = openSheet(`<h3>${esc(s.playlist_title)}</h3>
    <form class="fields"><label class="field wide">Naam<input id="e-title" value="${esc(s.playlist_title)}"></label>
    <label class="field wide">Wens<textarea id="e-prompt" rows="4">${esc(s.request?.prompt || '')}</textarea></label>
    <label class="field">Aantal nummers<input id="e-count" type="number" min="5" max="100" value="${s.request?.track_count || 25}"></label>
    ${days ? '' : `<label class="field">Hoe vaak<select id="e-often"><option value="daily">Elke dag</option><option value="weekly" ${s.frequency === 'weekly' ? 'selected' : ''}>Elke week</option></select></label>
    <label class="field" id="e-day-field" ${s.frequency === 'weekly' ? '' : 'hidden'}>Dag<select id="e-day">${dayNames.map((n, i) => `<option value="${i}" ${i === s.weekday ? 'selected' : ''}>${n}</option>`).join('')}</select></label>
    <label class="field">Uur<select id="e-hour">${Array.from({ length: 24 }, (_, h) => `<option value="${h}" ${h === s.hour ? 'selected' : ''}>${String(h).padStart(2, '0')}:00</option>`).join('')}</select></label>`}
    <div class="row end wide"><button type="button" class="btn" data-close>Annuleren</button><button class="btn primary">Bewaar</button></div></form>
    <details id="e-past"><summary>Vorige keren</summary><div>${loading()}</div></details>
    <button class="btn danger" id="e-del">Planning verwijderen</button>`);
  $('#e-often', d)?.addEventListener('change', (e) => { $('#e-day-field', d).hidden = e.target.value !== 'weekly'; });
  $('form', d).onsubmit = (e) => {
    e.preventDefault();
    busy($('form .primary', d), async () => {
      await apiPatch(`/api/schedules/${id}`, {
        playlist_title: $('#e-title', d).value.trim(),
        request: { prompt: $('#e-prompt', d).value.trim(), track_count: Number($('#e-count', d).value) || 25 },
        ...(days ? {} : { frequency: $('#e-often', d).value, weekday: Number($('#e-day', d).value), hour: Number($('#e-hour', d).value) }),
      });
      closeSheet();
      toast('Bewaard.');
      loadSchedules();
    });
  };
  $('#e-past', d).ontoggle = async (e) => {
    if (!e.target.open) return;
    const box = $('#e-past div', d);
    try {
      const { runs } = await apiGet(`/api/schedules/${id}/history`);
      box.innerHTML = `<ul class="lines">${runs.map(r => `<li><b>${esc(when(r.run_at))}</b> ${r.error ? `<span class="bad">${esc(r.error)}</span>`
        : esc([r.label, plural(r.tracks, 'nummer', 'nummers'), r.report ? `${r.report.heard ?? 0} gehoord, ${r.report.skipped ?? 0} overgeslagen` : ''].filter(Boolean).join(' · '))}</li>`).join('')}</ul>` || empty('Nog niets.');
    } catch (err) { box.innerHTML = problem(err); }
  };
  $('#e-del', d).onclick = async () => {
    closeSheet();
    if (!await ask(`“${s.playlist_title}” niet meer vernieuwen?`, 'Planning verwijderen', 'De playlist zelf blijft in Plex en Roon staan.')) return;
    try { await apiDelete(`/api/schedules/${id}`); toast('Verwijderd.'); } catch (e) { toast(e.message, { bad: true }); }
    loadSchedules();
  };
}
