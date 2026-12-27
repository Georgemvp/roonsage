import { apiGet } from './api.js';
import { t } from './i18n.js';
import { lookUp } from './search.js';
import { $, esc, loading, empty, plural, cover, num } from './ui.js';

const GROUP_KEYS = ['heard', 'artist', 'new'];
const SIGNAL_KEYS = [
  'sound_now', 'sound', 'own_180', 'own_900', 'artist_21', 'artist_180',
  'artist_900', 'album_180', 'album_900', 'genre', 'era', 'popularity',
];
let root;

export function initTaste() {
  root = $('#tab-smaak');
  root.innerHTML = `<h1>${esc(t('taste.heading'))}</h1><div id="s-week"></div><div id="s-body">${loading()}</div>`;
  root.addEventListener('click', (e) => { const b = e.target.closest('[data-q]'); if (b) lookUp(b.dataset.q); });
}

const row = (title, names, albums) => (names?.length ? `<h2>${esc(title)}</h2><div class="covers small">${names.map(n => `<button class="open album" data-q="${esc(n)}">${cover(albums[n], 'big')}<b>${esc(n)}</b></button>`).join('')}</div>` : '');

export async function loadTaste() {
  const [taste, week, found] = await Promise.allSettled([apiGet('/api/taste/profile'), apiGet('/api/listening/week'), apiGet('/api/insights?days=30')]);
  if (week.status === 'fulfilled') {
    const w = week.value, most = [...(w.playlists || [])].sort((a, b) => b.heard - a.heard)[0];
    $('#s-week').innerHTML = `<div class="tiles"><div><b>${num(w.listens)}</b><span>${esc(t('taste.weekListens'))}</span></div>
      <div><b>${num(w.from_mixes)}</b><span>${esc(t('taste.weekMixes'))}</span></div>
      <div><b>${num(w.by_outcome?.skipped)}</b><span>${esc(t('taste.weekSkipped'))}</span></div>
      ${w.best_moment ? `<div><b>${esc(w.best_moment)}</b><span>${esc(t('taste.weekBest'))}</span></div>` : ''}</div>
      ${most?.heard ? `<p class="muted">${esc(t('taste.mostPlayed', { name: most.name, tracks: plural(most.heard, t('mix.trackOne'), t('mix.trackMany')) }))}</p>` : ''}`;
  }
  if (taste.status !== 'fulfilled') { $('#s-body').innerHTML = `<p class="empty bad">${esc(taste.reason.message)}</p>`; return; }
  const { profile: p, albums = {}, own = {}, target = {}, model = {} } = taste.value;
  const findings = found.status === 'fulfilled' ? found.value.findings || [] : [];
  const weights = Object.entries(model.weights || {}).filter(([k]) => SIGNAL_KEYS.includes(k)).sort((a, b) => b[1] - a[1]);
  const top = Math.max(...weights.map(([, v]) => Math.abs(v)), 0.01);
  $('#s-body').innerHTML = `
    ${row(t('taste.lately'), p.lately, albums)}${row(t('taste.favourites'), p.favourites, albums)}
    ${p.genres?.length ? `<p class="chips">${[...p.genres, ...(p.years || [])].map(g => `<span class="chip still">${esc(g)}</span>`).join('')}</p>` : ''}
    ${p.finds?.length ? `<h2>${esc(t('taste.finds'))}</h2><ul class="lines">${p.finds.map(f => `<li>${esc(f)}</li>`).join('')}</ul>` : ''}
    <section class="card"><h2>${esc(t('taste.balanceTitle'))}</h2><p class="muted">${esc(t('taste.balanceDesc'))}</p>
      <table class="shares"><thead><tr><th></th><th>${esc(t('taste.you'))}</th><th>${esc(t('taste.mixes'))}</th></tr></thead><tbody>${GROUP_KEYS.map(k => `<tr><th>${esc(t(`taste.group.${k}`))}</th>${[own[k], target[k]].map(v => `<td><span class="bar"><i style="width:${Math.round((v || 0) * 100)}%"></i></span>${Math.round((v || 0) * 100)}%</td>`).join('')}</tr>`).join('')}</tbody></table></section>
    <section class="card"><h2>${esc(t('taste.learnedTitle'))}</h2>
      ${model.trained ? `<p class="muted">${esc(t('taste.learnedDesc', { n: num(model.positives) }))}</p>
      <ul class="weights">${weights.map(([k, v]) => `<li><span>${esc(t(`sig.${k}`))}</span><span class="weight"><i class="${v < 0 ? 'neg' : 'pos'}" style="width:${Math.round(Math.abs(v) / top * 50)}%"></i></span></li>`).join('')}</ul>
      ${model.auc ? `<p class="muted">${esc(t('taste.auc', { pct: Math.round(model.auc * 100) }))}</p>` : ''}`
      : empty(t('taste.notEnough'))}</section>
    <section class="card"><h2>${esc(t('taste.insightsTitle'))}</h2>${findings.length ? `<ul class="lines">${findings.map(f => `<li>${esc(f.text)}</li>`).join('')}</ul>`
      : `<p class="muted">${esc(t('taste.noInsights'))}</p>`}</section>`;
}
