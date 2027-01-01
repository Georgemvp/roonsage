import { apiGet, apiPost, apiPatch, apiDelete } from './api.js';
import { t, lang } from './i18n.js';
import { play, roonZones } from './roon.js';
import {
  $, $$, esc, toast, busy, loading, skeletonCards, empty, problem, ask, when, howOften, plural, money, mosaic, mixBalanceBar, trackList,
  energyLine, showFits, momentName, openSheet, closeSheet, dayNames,
} from './ui.js';

let root, list = [], poll, agendaDay = (new Date().getDay() + 6) % 7;
const open = new Set(), fits = new Map();

export function initSchedules() {
  root = $('#tab-automatisch');
  root.innerHTML = `
    <div class="ai-hero">
      <div class="ai-hero-top">
        <div>
          <h1 class="ai-hero-title">${esc(t('sched.heading'))}</h1>
          <div class="ai-context-strip" id="a-meta"></div>
        </div>
        <button type="button" class="btn primary sm" id="a-new-btn">+ ${esc(t('sched.newBtn'))}</button>
      </div>
      <p id="a-now" class="muted"></p>
    </div>
    <div id="a-week"><div class="skel-week" aria-hidden="true"><span class="skel-line short"></span><span class="skel-line med"></span></div></div>
    <div id="a-list" style="display:grid;gap:14px">${skeletonCards(3)}</div>
    <p id="a-cost" class="muted mono" style="font-size:12px"></p>`;
  $('#a-new-btn').onclick = openCreateSheet;
  root.addEventListener('click', click);
  root.addEventListener('change', change);
}

function openCreateSheet() {
  const d = openSheet(`<h3>${esc(t('sched.newBtn'))}</h3>
    <p class="muted">${esc(t('sched.newHint'))}</p>
    <form class="fields">
      <label class="field wide">${esc(t('sched.name'))}<input id="n-title" required placeholder="Sunday Morning Jazz"></label>
      <label class="field wide">${esc(t('sched.prompt'))}<textarea id="n-prompt" rows="3" required placeholder="${esc(t('mix.wishPlaceholder'))}"></textarea></label>
      <label class="field">${esc(t('mix.trackCount'))}<input id="n-count" type="number" min="5" max="100" value="25"></label>
      <label class="field">${esc(t('mix.howOften'))}<select id="n-often"><option value="daily">${esc(t('mix.daily'))}</option><option value="weekly" selected>${esc(t('mix.weekly'))}</option></select></label>
      <label class="field" id="n-day-field">${esc(t('mix.day'))}<select id="n-day">${dayNames().map((n, i) => `<option value="${i}">${esc(n)}</option>`).join('')}</select></label>
      <label class="field">${esc(t('mix.hour'))}<select id="n-hour">${Array.from({ length: 24 }, (_, h) => `<option value="${h}" ${h === 8 ? 'selected' : ''}>${String(h).padStart(2, '0')}:00</option>`).join('')}</select></label>
      <div class="row end wide"><button type="button" class="btn" data-close>${esc(t('common.cancel'))}</button><button class="btn primary">${esc(t('common.save'))}</button></div>
    </form>`);
  $('#n-often', d).onchange = (e) => { $('#n-day-field', d).hidden = e.target.value !== 'weekly'; };
  $('form', d).onsubmit = (e) => {
    e.preventDefault();
    busy($('form .primary', d), async () => {
      await apiPost('/api/schedules', {
        playlist_title: $('#n-title', d).value.trim(),
        request: { prompt: $('#n-prompt', d).value.trim(), track_count: Number($('#n-count', d).value) || 25 },
        frequency: $('#n-often', d).value,
        weekday: Number($('#n-day', d).value),
        hour: Number($('#n-hour', d).value),
        timezone: Intl.DateTimeFormat().resolvedOptions().timeZone,
      });
      closeSheet();
      toast(t('mix.enabledToast'));
      loadSchedules();
    });
  };
}

export async function loadSchedules() {
  clearTimeout(poll);
  try {
    const [day, sched] = await Promise.all([apiGet('/api/dayparts'), apiGet('/api/schedules')]);
    const w = day.weather;
    const desc = w ? (lang() === 'nl' ? w.nl : w.en) : '';
    const temp = w && w.temp != null ? t('sched.nowTemp', { t: Math.round(w.temp) }) : '';
    $('#a-now').textContent = t('sched.now', { now: momentName(day.now) }) + (w ? t('sched.nowWeather', { desc, temp }) : '') + t('sched.nowEnd');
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
    has(s => s.request?.day_mix) ? '' : offer('today', t('sched.todayTitle'), t('sched.todayDesc')),
  ].join('');
  $('#a-list').innerHTML = list.map(card).join('') + offers || empty(t('sched.empty'));
  const on = list.filter(s => s.enabled).length;
  const countStr = on === 1 ? t('sched.oneOn') : t('sched.manyOn', { n: on });
  $('#a-cost').textContent = !list.length ? '' : on
    ? t('sched.statusLine', { count: countStr }) + (sched.paid_provider && sched.cost_per_month ? t('sched.costMonth', { cost: money(sched.cost_per_month) }) : '')
    : t('sched.allOff');
  week();
  list.forEach(loadTracks);
}

// MARK: the week

const PARTS = [[0, 'night'], [6, 'morning'], [12, 'afternoon'], [18, 'evening']];
const REFRESH = [23, 5, 11, 17];      // the daypart mix is made an hour before its part begins
const tone = (s) => `--h:${(265 + list.indexOf(s) * 67) % 360}`;
/// "Dagdeelmix · avond" is the daypart mix; which part it is, is already said by the hour.
const nameOf = (s) => (s.frequency === 'dayparts' ? s.playlist_title.split(' · ')[0] : s.playlist_title);
const zoneOf = (s) => roonZones().find(z => z.id === s.request?.play_zone || z.name === s.request?.play_zone)?.name || s.request?.play_zone || '';

/// Every moment in the week at which something is made: minutes since Monday 00:00.
function moments() {
  return list.filter(s => s.enabled).flatMap((s) => {
    const days = s.frequency === 'weekly' ? [s.weekday] : [0, 1, 2, 3, 4, 5, 6];
    const hours = s.frequency === 'dayparts' ? REFRESH : [s.hour ?? 0];
    return days.flatMap(d => hours.map(h => ({ s, at: (d * 24 + h) * 60 })));
  }).sort((a, b) => a.at - b.at);
}

function week() {
  const el = $('#a-week'), on = list.filter(s => s.enabled);
  if (!on.length) { el.innerHTML = ''; return; }
  const now = new Date(), today = (now.getDay() + 6) % 7, minute = (today * 24 + now.getHours()) * 60 + now.getMinutes();
  const all = moments(), part = Math.floor(now.getHours() / 6);
  const latest = [...all].reverse().find(m => m.at <= minute) || all[all.length - 1], next = all.find(m => m.at > minute) || all[0];
  const label = (m) => `${dayNames()[Math.floor(m.at / 1440)]} ${String((m.at / 60) % 24).padStart(2, '0')}:00`;
  const chip = (m) => `<button class="wk-chip" style="${tone(m.s)}" data-week="${esc(m.s.id)}"><b>${esc(m.s.playlist_title)}</b><small>${String((m.at / 60) % 24).padStart(2, '0')}:00${m.s.request?.play_zone ? ` ▶ ${esc(zoneOf(m.s))}` : ''}</small></button>`;
  const big = (kind, m) => `<div class="wk-now" style="${tone(m.s)}"><span>${esc(t(`week.${kind}`))}</span><b>${esc(nameOf(m.s))}</b><small>${esc(label(m))}</small></div>`;
  // The daypart mix fills the whole week, so it is shown as the colour behind it.
  const base = on.find(s => s.frequency === 'dayparts');
  const renderAgenda = (d) => {
    const ag = $('.wk-agenda-list', el);
    if (!ag) return;
    $$('.wk-day-pill', el).forEach(b => b.setAttribute('aria-pressed', String(Number(b.dataset.aday) === d)));
    ag.innerHTML = PARTS.map(([from, name], p) => {
      const here = all.filter(m => m.s !== base && Math.floor(m.at / 1440) === d && Math.floor(((m.at / 60) % 24) / 6) === p);
      return `<div class="wk-agenda-row${d === today && p === part ? ' current' : ''}">
        <span class="wk-agenda-part">${esc(t(`week.${name}`))}<small>${String(from).padStart(2, '0')}–${String(from + 6).padStart(2, '0')}</small></span>
        <div class="wk-agenda-items">${here.length ? here.map(chip).join('') : `<small class="muted">${esc(base ? nameOf(base) : t('week.noPlansDay'))}</small>`}</div>
      </div>`;
    }).join('');
  };
  el.innerHTML = `<section class="card wk">
    <div class="wk-head">${big('now', latest)}${big('next', next)}</div>
    <div class="wk-scroll" tabindex="0" role="group" aria-label="${esc(t('week.aria'))}"><div class="wk-grid">
      <span></span>${dayNames().map((n, d) => `<span class="wk-day ${d === today ? 'today' : ''}">${esc(n)}</span>`).join('')}
      ${PARTS.map(([from, name], p) => `<span class="wk-part">${esc(t(`week.${name}`))}<small>${String(from).padStart(2, '0')}–${String(from + 6).padStart(2, '0')}</small></span>${dayNames().map((_, d) => {
        const here = all.filter(m => m.s !== base && Math.floor(m.at / 1440) === d && Math.floor(((m.at / 60) % 24) / 6) === p);
        return `<div class="wk-cell ${base ? 'filled' : ''} ${d === today && p === part ? 'current' : ''}" ${base ? `style="${tone(base)}"` : ''}>${here.length || !base ? here.map(chip).join('') : `<small class="wk-fill">${esc(nameOf(base))}</small>`}</div>`;
      }).join('')}`).join('')}
    </div></div>
    <div class="wk-agenda">
      <div class="wk-day-pills" role="group">${dayNames().map((n, d) => `<button type="button" class="wk-day-pill${d === today ? ' today' : ''}" data-aday="${d}" aria-pressed="${d === agendaDay}">${esc(n.slice(0, 2))}</button>`).join('')}</div>
      <div class="wk-agenda-list"></div>
    </div>
    ${base ? `<p class="wk-base" style="${tone(base)}"><i></i>${esc(t('week.base', { title: nameOf(base) }))}</p>` : ''}</section>`;
  renderAgenda(agendaDay);
  el.querySelector('.wk-day-pills').onclick = (e) => {
    const b = e.target.closest('[data-aday]');
    if (!b) return;
    agendaDay = Number(b.dataset.aday);
    renderAgenda(agendaDay);
  };
  const cell = $('.wk-day.today', el), box = $('.wk-scroll', el);
  box.scrollLeft = Math.max(0, cell.offsetLeft - 90);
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
      <div class="row" style="gap:6px"><span class="pill accent">${esc(howOften(s))}</span>${s.request?.play_zone ? `<span class="pill ok">▶ ${esc(zoneOf(s))}</span>` : ''}</div>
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
    if (open.has(s.id)) showFits($('ol', box), d.tracks);
    else fits.set(s.id, () => showFits($('ol', box), d.tracks));
  } catch (e) { const box = $('.plan-tracks', cardOf(s.id) || root); if (box) box.innerHTML = problem(e); }
}

function click(e) {
  const b = e.target.closest('button');
  if (!b) return;
  if (b.dataset.week) { more(list.find(x => x.id === b.dataset.week)); return; }
  if (b.dataset.make) {
    busy(b, async () => {
      await apiPost(`/api/${b.dataset.make}/playlist`, {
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
    if (box.hidden) open.delete(s.id); else { open.add(s.id); fits.get(s.id)?.(); fits.delete(s.id); }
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
  const prev = !box.checked;
  box.disabled = true;
  try { await apiPatch(`/api/schedules/${encodeURIComponent(id)}`, { enabled: box.checked }); }
  catch (err) { box.checked = prev; toast(err.message, { bad: true }); }
  loadSchedules();
}

/// The name is kept, not the id: Roon gives a zone another id when its speakers are grouped.
function zoneField(s) {
  const names = roonZones().map(z => z.name), now = zoneOf(s);
  if (now && !names.includes(now)) names.push(now);
  if (!names.length) return '';
  return `<label class="field wide">${esc(t('week.startIn'))}<select id="e-zone"><option value="">${esc(t('week.startNowhere'))}</option>${names.map(n => `<option ${n === now ? 'selected' : ''}>${esc(n)}</option>`).join('')}</select><small class="muted">${esc(t('week.startHint'))}</small></label>`;
}

function more(s) {
  const id = encodeURIComponent(s.id), days = s.frequency === 'dayparts';
  const d = openSheet(`<h3>${esc(s.playlist_title)}</h3>
    <form class="fields"><label class="field wide">${esc(t('sched.name'))}<input id="e-title" value="${esc(s.playlist_title)}"></label>
    <label class="field wide">${esc(t('sched.prompt'))}<textarea id="e-prompt" rows="4">${esc(s.request?.prompt || '')}</textarea></label>
    <label class="field">${esc(t('mix.trackCount'))}<input id="e-count" type="number" min="5" max="100" value="${esc(Number(s.request?.track_count) || 25)}"></label>
    ${days ? '' : `<label class="field">${esc(t('mix.howOften'))}<select id="e-often"><option value="daily">${esc(t('mix.daily'))}</option><option value="weekly" ${s.frequency === 'weekly' ? 'selected' : ''}>${esc(t('mix.weekly'))}</option></select></label>
    <label class="field" id="e-day-field" ${s.frequency === 'weekly' ? '' : 'hidden'}>${esc(t('mix.day'))}<select id="e-day">${dayNames().map((n, i) => `<option value="${i}" ${i === s.weekday ? 'selected' : ''}>${esc(n)}</option>`).join('')}</select></label>
    <label class="field">${esc(t('mix.hour'))}<select id="e-hour">${Array.from({ length: 24 }, (_, h) => `<option value="${h}" ${h === s.hour ? 'selected' : ''}>${String(h).padStart(2, '0')}:00</option>`).join('')}</select></label>`}
    ${zoneField(s)}
    <label class="check wide"><input type="checkbox" id="e-excl" ${s.request?.exclude_from_taste ? 'checked' : ''}> ${esc(t('sched.exclTaste'))}</label>
    <div class="row end wide"><button type="button" class="btn" data-close>${esc(t('common.cancel'))}</button><button class="btn primary">${esc(t('common.save'))}</button></div></form>
    <details id="e-past"><summary>${esc(t('sched.pastRuns'))}</summary><div>${loading()}</div></details>
    <button class="btn danger" id="e-del">${esc(t('sched.deleteBtn'))}</button>`);
  $('#e-often', d)?.addEventListener('change', (e) => { $('#e-day-field', d).hidden = e.target.value !== 'weekly'; });
  $('form', d).onsubmit = (e) => {
    e.preventDefault();
    busy($('form .primary', d), async () => {
      await apiPatch(`/api/schedules/${id}`, {
        playlist_title: $('#e-title', d).value.trim(),
        request: {
          prompt: $('#e-prompt', d).value.trim(),
          track_count: Number($('#e-count', d).value) || 25,
          exclude_from_taste: Boolean($('#e-excl', d)?.checked),
          ...($('#e-zone', d) ? { play_zone: $('#e-zone', d).value } : {}),
        },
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
