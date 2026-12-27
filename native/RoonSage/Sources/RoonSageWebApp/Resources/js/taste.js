import { apiGet } from './api.js';
import { t } from './i18n.js';
import { lookUp } from './search.js';
import { animateCounters, animateRings } from './motion.js';
import { $, esc, loading, empty, plural, cover, num } from './ui.js';

const GROUP_KEYS = ['heard', 'artist', 'new'];
const SIGNAL_KEYS = [
  'sound_now', 'sound', 'own_180', 'own_900', 'artist_21', 'artist_180',
  'artist_900', 'album_180', 'album_900', 'genre', 'era', 'popularity',
];
const RING_R = 54;
const RING_C = 2 * Math.PI * RING_R;
let root;

export function initTaste() {
  root = $('#tab-smaak');
  root.innerHTML = `<div class="page-head"><div><h1>${esc(t('taste.heading'))}</h1></div></div><div id="s-hero"></div><div id="s-week"></div><div id="s-body" style="display:grid;gap:18px">${loading()}</div>`;
  root.addEventListener('click', (e) => { const b = e.target.closest('[data-q]'); if (b) lookUp(b.dataset.q); });
}

const row = (title, names, albums) => (names?.length
  ? `<div class="section-head"><h2>${esc(title)}</h2></div>
     <div class="covers small">${names.map(n => `<article class="album artist-card"><button class="open" data-q="${esc(n)}">${cover(albums[n], 'big circle', n)}<b>${esc(n)}</b></button></article>`).join('')}</div>`
  : '');

export async function loadTaste() {
  const [taste, week, found] = await Promise.allSettled([apiGet('/api/taste/profile'), apiGet('/api/listening/week'), apiGet('/api/insights?days=30')]);
  if (week.status === 'fulfilled') {
    const w = week.value, most = [...(w.playlists || [])].sort((a, b) => b.heard - a.heard)[0];
    $('#s-week').innerHTML = `<div class="kpis">
      <div class="kpi"><span class="kpi-label">${esc(t('taste.weekListens'))}</span><span class="kpi-val" data-count="${Number(w.listens || 0)}">${num(w.listens)}</span></div>
      <div class="kpi"><span class="kpi-label">${esc(t('taste.weekMixes'))}</span><span class="kpi-val" data-count="${Number(w.from_mixes || 0)}">${num(w.from_mixes)}</span></div>
      <div class="kpi"><span class="kpi-label">${esc(t('taste.weekSkipped'))}</span><span class="kpi-val" data-count="${Number(w.by_outcome?.skipped || 0)}">${num(w.by_outcome?.skipped)}</span></div>
      <div class="kpi"><span class="kpi-label">${esc(t('taste.weekBest'))}</span><span class="kpi-val" style="font-size:22px">${esc(w.best_moment || '—')}</span></div>
    </div>${most?.heard ? `<p class="muted" style="margin-top:8px;font-size:13.5px">${esc(t('taste.mostPlayed', { name: most.name, tracks: plural(most.heard, t('mix.trackOne'), t('mix.trackMany')) }))}</p>` : ''}`;
    animateCounters($('#s-week'));
  }
  if (taste.status !== 'fulfilled') { $('#s-body').innerHTML = `<p class="empty bad">${esc(taste.reason.message)}</p>`; return; }
  const { profile: p, albums = {}, own = {}, target = {}, model = {} } = taste.value;
  const findings = found.status === 'fulfilled' ? found.value.findings || [] : [];
  const weights = Object.entries(model.weights || {}).filter(([k]) => SIGNAL_KEYS.includes(k)).sort((a, b) => b[1] - a[1]);
  const top = Math.max(...weights.map(([, v]) => Math.abs(v)), 0.01);

  const aucPct = model.auc ? Math.round(model.auc * 100) : 0;
  const offset = RING_C * (1 - (model.trained ? aucPct / 100 : 0));
  $('#s-hero').innerHTML = `<div class="taste-hero">
    <div class="score-ring-wrap">
      <svg viewBox="0 0 132 132" aria-hidden="true">
        <circle class="score-ring-track" cx="66" cy="66" r="${RING_R}" stroke-width="10"></circle>
        <circle class="score-ring-arc" cx="66" cy="66" r="${RING_R}" stroke-width="10" stroke-dasharray="${RING_C.toFixed(1)}" stroke-dashoffset="${offset.toFixed(1)}" data-target-offset="${offset.toFixed(1)}"></circle>
      </svg>
      <div class="score-ring-center">
        <span class="taste-auc-num">${model.trained && aucPct ? `${aucPct}%` : '—'}</span>
        <small>${esc(model.trained ? t('taste.aucShort') : t('taste.training'))}</small>
      </div>
    </div>
    <div class="taste-hero-copy">
      <span class="pill accent" style="justify-self:start">✦ ${esc(t('taste.modelBadge'))}</span>
      <h2>${esc(model.trained ? t('taste.heroTitleReady') : t('taste.heroTitleIdle'))}</h2>
      <p>${esc(model.trained ? t('taste.heroDesc', { n: num(model.positives) }) : t('taste.notEnough'))}</p>
      ${model.auc ? `<p class="mono" style="font-size:12px">${esc(t('taste.auc', { pct: aucPct }))}</p>` : ''}
    </div>
  </div>`;
  animateRings($('#s-hero'));

  $('#s-body').innerHTML = `
    ${row(t('taste.lately'), p.lately, albums)}
    ${row(t('taste.favourites'), p.favourites, albums)}
    ${p.genres?.length ? `<p class="chips">${[...p.genres, ...(p.years || [])].map(g => `<span class="chip still">${esc(g)}</span>`).join('')}</p>` : ''}
    ${p.finds?.length ? `<section class="card"><h2>${esc(t('taste.finds'))}</h2><ul class="lines">${p.finds.map(f => `<li>${esc(f)}</li>`).join('')}</ul></section>` : ''}
    <section class="card"><h2>${esc(t('taste.balanceTitle'))}</h2><p class="muted">${esc(t('taste.balanceDesc'))}</p>
      <table class="shares"><thead><tr><th></th><th>${esc(t('taste.you'))}</th><th>${esc(t('taste.mixes'))}</th></tr></thead><tbody>${GROUP_KEYS.map(k => `<tr class="g-${k}"><th>${esc(t(`taste.group.${k}`))}</th>${[own[k], target[k]].map(v => `<td><span class="bar"><i style="width:${Math.round((v || 0) * 100)}%"></i></span>${Math.round((v || 0) * 100)}%</td>`).join('')}</tr>`).join('')}</tbody></table></section>
    <section class="card"><h2>${esc(t('taste.learnedTitle'))}</h2>
      ${model.trained ? `<p class="muted">${esc(t('taste.learnedDesc', { n: num(model.positives) }))}</p><ul class="weights">${weights.map(([k, v]) => `<li><span>${esc(t(`sig.${k}`))}</span><span class="weight"><i class="${v < 0 ? 'neg' : 'pos'}" style="width:${Math.round(Math.abs(v) / top * 50)}%"></i></span></li>`).join('')}</ul>`
      : empty(t('taste.notEnough'))}</section>
    <section class="card"><h2>${esc(t('taste.insightsTitle'))}</h2>${findings.length ? `<ul class="lines">${findings.map(f => `<li>${esc(f.text)}</li>`).join('')}</ul>`
      : `<p class="muted">${esc(t('taste.noInsights'))}</p>`}</section>`;
}
