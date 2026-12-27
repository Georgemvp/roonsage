import { apiGet, apiPost, apiPatch, apiDelete } from './api.js';
import { t, lang } from './i18n.js';
import { play } from './roon.js';
import {
  $, esc, toast, busy, loading, empty, problem, ask, when, howOften, plural, money, mosaic, mixBalanceBar, trackList,
  energyLine, openSheet, closeSheet, dayNames,
} from './ui.js';

let root, list = [], poll;
const open = new Set();

export function initSchedules() {
  root = $('#tab-automatisch');
  root.innerHTML = `
    <div class="ai-hero">
      <div class="ai-hero-top">
        <div>
          <h1 class="ai-hero-title">${esc(t('sched.heading'))}</h1>
          <div class="ai-context-strip" id="a-meta"></div>
        </div>
      </div>
      <p id="a-now" class="muted"></p>
    </div>
    <div id="a-list" style="display:grid;gap:14px">${loading()}</div>
    <p id="a-cost" class="muted mono" style="font-size:12px"></p>`;
  root.addEventListener('click', click);
  root.addEventListener('change', change);
}

export async function loadSchedules() {
  clearTimeout(poll);
  try {
    const [day, sched] = await Promise.all([apiGet('/api/dayparts'), apiGet('/api/schedules')]);
    const w = day.weather;
    const desc = w ? (lang() === 'nl' ? w.nl : w.en) : '';
    const temp = w && w.temp != null ? t('sched.nowTemp', { t: Math.round(w.temp) }) : '';
    $('#a-now').textContent = t('sched.now', { now: day.now }) + (w ? t('sched.nowWeather', { desc, temp }) : '') + t('sched.nowEnd');
    list = sched.schedules || [];
    const on = list.filter(s => s.enabled).length;
    $('#a-meta').innerHTML = [
      `<span class="pill accent">✦ ${esc(on === 1 ? t('sched.oneActive') : t('sched.manyActive', { n: on }))}</span>`,
      sched.paid_provider && sched.cost_per_month ? `<span class="pill">${esc(t('sched.costPill', { cost: money(sched.cost_per_month) }))}</span>` : '',
    ].filter(Boolean).join('');
    draw(sched);
    if (list.some(s => s.is_running)) poll = setTimeout(loadSchedules, 5000);
  } catch (e) { $('#a-list').innerHTML = problem(e); }
}

function draw(sched) {
  const has = (test) => list.some(test);
  const offers = [
    has(s => s.frequency === 'dayparts') ? '' : offer('dayparts', t('sched.daypartTitle'), t('sched.daypartDesc')),
    has(s => s.request?.discovery) ? '' : offer('discovery', t('sched.discoveryTitle'), t('sched.discoveryDesc')),
  ].join('');
  $('#a-list').innerHTML = list.map(card).join('') + offers || empty(t('sched.empty'));
  const on = list.filter(s => s.enabled).length;
  const countStr = on === 1 ? t('sched.oneOn') : t('sched.manyOn', { n: on });
  $('#a-cost').textContent = !list.length ? '' : on
    ? t('sched.statusLine', { count: countStr }) + (sched.paid_provider && sched.cost_per_month ? t('sched.costMonth', { cost: money(sched.cost_per_month) }) : '')
    : t('sched.allOff');
  list.forEach(loadTracks);
}

const offer = (kind, title, text) => `<article class="card plan offer"><div><span class="pill accent" style="margin-bottom:6px">✦ ${esc(t('sched.aiTemplate'))}</span><h2>${esc(title)}</h2><p class="muted" style="margin-top:4px">${esc(text)}</p></div><button class="btn primary" data-make="${kind}">${esc(t('sched.makeOffer'))}</button></article>`;

function card(s) {
  const state = s.is_running ? `<span class="spin"></span>${esc(t('sched.running'))}`
    : s.last_error ? `<span class="bad">${esc(t('sched.failed', { err: s.last_error }))}</span>`
      : [s.last_run_at ? t('sched.refreshed', { when: when(s.last_run_at) }) : t('sched.notYet'), s.enabled ? t('sched.next', { when: when(s.next_run_at) }) : ''].filter(Boolean).map(esc).join(' · ');
  return `<article class="card plan ${s.enabled ? '' : 'off'}" data-id="${esc(s.id)}">
    <span class="plan-cover"></span>
    <div class="plan-main">
      <h2>${esc(s.playlist_title)}</h2>
      <div class="row" style="gap:6px"><span class="pill accent">${esc(howOften(s))}</span></div>
      <p class="muted" style="font-size:13px">${state}</p>
    </div>
    <label class="switch"><input type="checkbox" ${s.enabled ? 'checked' : ''} aria-label="${esc(t('sched.toggleAria', { title: s.playlist_title }))}"><i></i></label>
    <div class="row plan-buttons">
      <button class="btn primary sm" data-do="play">${esc(t('common.play'))}</button>
      <button class="btn sm" data-do="run" ${s.is_running ? 'disabled' : ''}>${esc(t('sched.refresh'))}</button>
      <button class="btn sm" data-do="tracks" aria-expanded="${open.has(s.id)}">${esc(t('sched.tracks'))}</button>
      <button class="btn sm" data-do="more">${esc(t('sched.edit'))}</button>
    </div>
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
    if (!d.tracks?.length) { box.innerHTML = empty(t('sched.noTracks')); return; }
    box.innerHTML = `${d.narrative ? `<div class="ai-note"><span>${esc(d.narrative)}</span></div>` : ''}${mixBalanceBar(d.tracks)}${energyLine(d.tracks)}<ol></ol>`;
    trackList($('ol', box), d.tracks, {
      numbered: true, schedule: s.id,
      mark: tr => (tr.banned ? t('sched.markBanned') : tr.skipped ? t('sched.markSkipped') : tr.heard ? t('sched.markHeard') : ''),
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
      toast(t('sched.makingToast'));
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
      toast(t('sched.refreshToast'));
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
    <form class="fields"><label class="field wide">${esc(t('sched.name'))}<input id="e-title" value="${esc(s.playlist_title)}"></label>
    <label class="field wide">${esc(t('sched.prompt'))}<textarea id="e-prompt" rows="4">${esc(s.request?.prompt || '')}</textarea></label>
    <label class="field">${esc(t('mix.trackCount'))}<input id="e-count" type="number" min="5" max="100" value="${s.request?.track_count || 25}"></label>
    ${days ? '' : `<label class="field">${esc(t('mix.howOften'))}<select id="e-often"><option value="daily">${esc(t('mix.daily'))}</option><option value="weekly" ${s.frequency === 'weekly' ? 'selected' : ''}>${esc(t('mix.weekly'))}</option></select></label>
    <label class="field" id="e-day-field" ${s.frequency === 'weekly' ? '' : 'hidden'}>${esc(t('mix.day'))}<select id="e-day">${dayNames().map((n, i) => `<option value="${i}" ${i === s.weekday ? 'selected' : ''}>${esc(n)}</option>`).join('')}</select></label>
    <label class="field">${esc(t('mix.hour'))}<select id="e-hour">${Array.from({ length: 24 }, (_, h) => `<option value="${h}" ${h === s.hour ? 'selected' : ''}>${String(h).padStart(2, '0')}:00</option>`).join('')}</select></label>`}
    <div class="row end wide"><button type="button" class="btn" data-close>${esc(t('common.cancel'))}</button><button class="btn primary">${esc(t('common.save'))}</button></div></form>
    <details id="e-past"><summary>${esc(t('sched.pastRuns'))}</summary><div>${loading()}</div></details>
    <button class="btn danger" id="e-del">${esc(t('sched.deleteBtn'))}</button>`);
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
      toast(t('common.saved'));
      loadSchedules();
    });
  };
  $('#e-past', d).ontoggle = async (e) => {
    if (!e.target.open) return;
    const box = $('#e-past div', d);
    try {
      const { runs } = await apiGet(`/api/schedules/${id}/history`);
      box.innerHTML = `<ul class="lines">${runs.map(r => `<li><b>${esc(when(r.run_at))}</b> ${r.error ? `<span class="bad">${esc(r.error)}</span>`
        : esc([r.label, plural(r.tracks, t('mix.trackOne'), t('mix.trackMany')), r.report ? t('sched.report', { heard: r.report.heard ?? 0, skipped: r.report.skipped ?? 0 }) : ''].filter(Boolean).join(' · '))}</li>`).join('')}</ul>` || empty(t('sched.nothingYet'));
    } catch (err) { box.innerHTML = problem(err); }
  };
  $('#e-del', d).onclick = async () => {
    closeSheet();
    if (!await ask(t('sched.deleteQ', { title: s.playlist_title }), t('sched.deleteBtn'), t('sched.deleteBody'))) return;
    try { await apiDelete(`/api/schedules/${id}`); toast(t('common.deleted')); } catch (e) { toast(e.message, { bad: true }); }
    loadSchedules();
  };
}
