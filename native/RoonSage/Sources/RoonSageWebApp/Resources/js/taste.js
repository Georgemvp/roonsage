import { apiGet, apiDelete } from './api.js';
import { t, lang } from './i18n.js';
import { searchSound } from './search.js';
import { openArtistModal } from './artist.js';
import { animateCounters, animateRings } from './motion.js';
import { $, esc, skeletonCards, skeletonKpis, skeletonHero, empty, plural, cover, num, toast, problem } from './ui.js';

const GROUP_KEYS = ['heard', 'artist', 'new'];
const SIGNAL_KEYS = [
  'sound_now', 'sound', 'own_180', 'own_900', 'artist_21', 'artist_180',
  'artist_900', 'album_180', 'album_900', 'genre', 'era', 'popularity',
];
const RING_R = 54;
const RING_C = 2 * Math.PI * RING_R;
let root, insightDays = 30, tasteStoryTurn = 0;

export function initTaste() {
  root = $('#tab-smaak');
  root.innerHTML = `<div class="page-head"><div><h1>${esc(t('taste.heading'))}</h1></div></div><div id="s-hero">${skeletonHero()}</div><div id="s-week">${skeletonKpis(4)}</div><div id="s-body" style="display:grid;gap:18px">${skeletonCards(4)}</div>`;
  root.addEventListener('click', (e) => {
    const delEx = e.target.closest('[data-del-excl]');
    if (delEx) {
      apiDelete(`/api/taste/exclusions/${encodeURIComponent(delEx.dataset.delExcl)}`).then(() => { toast(t('common.deleted')); loadTaste(); });
      return;
    }
    const per = e.target.closest('[data-days]');
    if (per) { insightDays = Number(per.dataset.days); refreshInsights(); return; }
    const tag = e.target.closest('[data-taste-q]');
    if (tag) { searchSound(tag.dataset.tasteQ); return; }
    const b = e.target.closest('[data-q]');
    if (b) openArtistModal(b.dataset.q);
  });
}

async function refreshInsights() {
  const box = $('#s-insights-list');
  if (!box) return;
  root.querySelectorAll('[data-days]').forEach(b => b.setAttribute('aria-pressed', String(Number(b.dataset.days) === insightDays)));
  try {
    const found = await apiGet(`/api/insights?days=${insightDays}`);
    const findings = found.findings || [];
    box.innerHTML = findings.length ? `<ul class="lines">${findings.map(f => `<li>${esc(f.text)}</li>`).join('')}</ul>`
      : `<p class="muted">${esc(t('taste.noInsights'))}</p>`;
  } catch (_) { /* keep existing */ }
}

const artistCard = (title, names, albums) => (names?.length
  ? `<section class="card"><h2>${esc(title)}</h2>
     <div class="covers small">${names.map(n => `<article class="album artist-card"><button class="open" data-q="${esc(n)}">${cover(albums[n], 'big circle', n)}<b>${esc(n)}</b></button></article>`).join('')}</div></section>`
  : '');

export async function loadTaste() {
  const [taste, week, found, excl] = await Promise.allSettled([
    apiGet('/api/taste/profile'), apiGet('/api/listening/week'),
    apiGet(`/api/insights?days=${insightDays}`), apiGet('/api/taste/exclusions'),
  ]);
  if (week.status === 'fulfilled') {
    const w = week.value, most = [...(w.playlists || [])].sort((a, b) => b.heard - a.heard)[0];
    $('#s-week').innerHTML = `<div class="kpis">
      <div class="kpi"><span class="kpi-label">${esc(t('taste.weekListens'))}</span><span class="kpi-val" data-count="${Number(w.listens || 0)}">${num(w.listens)}</span></div>
      <div class="kpi"><span class="kpi-label">${esc(t('taste.weekMixes'))}</span><span class="kpi-val" data-count="${Number(w.from_mixes || 0)}">${num(w.from_mixes)}</span></div>
      <div class="kpi"><span class="kpi-label">${esc(t('taste.weekSkipped'))}</span><span class="kpi-val" data-count="${Number(w.by_outcome?.skipped || 0)}">${num(w.by_outcome?.skipped)}</span></div>
      <div class="kpi"><span class="kpi-label">${esc(t('taste.weekBest'))}</span><span class="kpi-val kpi-word">${esc(w.best_moment || '—')}</span></div>
    </div>${most?.heard ? `<p class="muted" style="margin-top:8px;font-size:13.5px">${esc(t('taste.mostPlayed', { name: most.name, tracks: plural(most.heard, t('mix.trackOne'), t('mix.trackMany')) }))}</p>` : ''}`;
    animateCounters($('#s-week'));
  }
  if (week.status !== 'fulfilled') { $('#s-week').innerHTML = ''; $('#s-week').hidden = true; } else $('#s-week').hidden = false;
  if (taste.status !== 'fulfilled') { $('#s-hero').innerHTML = ''; $('#s-body').innerHTML = problem(taste.reason); return; }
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
      <div id="s-taste-story" class="taste-story pending" aria-hidden="true"><span class="skel-line med"></span><span class="skel-line"></span></div>
    </div>
  </div>`;
  animateRings($('#s-hero'));
  loadTasteStory();

  const tags = [...(p.genres || []), ...(p.years || [])];
  const exclList = excl.status === 'fulfilled' ? (excl.value.exclusions || []) : [];
  const artistsBento = [artistCard(t('taste.lately'), p.lately, albums), artistCard(t('taste.favourites'), p.favourites, albums)].filter(Boolean).join('');
  $('#s-body').innerHTML = `
    <a class="card year-banner" href="#jaar">
      <div><span class="pill accent">✦ ${new Date().getFullYear()}</span><h2>${esc(t('taste.yearBannerTitle'))}</h2><p class="muted">${esc(t('taste.yearBannerDesc'))}</p></div>
      <span class="btn primary sm">${esc(t('taste.yearBannerBtn'))} →</span>
    </a>
    ${artistsBento ? `<div class="taste-bento">${artistsBento}</div>` : ''}
    ${tags.length ? `<div style="display:grid;gap:6px"><div class="chips">${tags.map(g => `<button type="button" class="chip taste-tag" data-taste-q="${esc(g)}">${esc(g)}</button>`).join('')}</div><small class="muted">${esc(t('taste.clickGenreHint'))}</small></div>` : ''}
    ${p.finds?.length ? `<section class="card"><h2>${esc(t('taste.finds'))}</h2><ul class="lines">${p.finds.map(f => `<li>${esc(f)}</li>`).join('')}</ul></section>` : ''}
    <div class="taste-bento">
      <section class="card"><h2>${esc(t('taste.balanceTitle'))}</h2><p class="muted">${esc(t('taste.balanceDesc'))}</p>
        <table class="shares"><thead><tr><th></th><th>${esc(t('taste.you'))}</th><th>${esc(t('taste.mixes'))}</th></tr></thead><tbody>${GROUP_KEYS.map(k => `<tr class="g-${k}"><th>${esc(t(`taste.group.${k}`))}</th>${[own[k], target[k]].map(v => `<td><span class="bar"><i style="width:${Math.round((v || 0) * 100)}%"></i></span>${Math.round((v || 0) * 100)}%</td>`).join('')}</tr>`).join('')}</tbody></table></section>
      <section class="card"><h2>${esc(t('taste.learnedTitle'))}</h2>
        ${model.trained ? `<p class="muted">${esc(t('taste.learnedDesc', { n: num(model.positives) }))}</p>
          <div class="weights-axis"><span></span><span><span>← ${esc(t('taste.avoid'))}</span><span>${esc(t('taste.prefer'))} →</span></span></div>
          <ul class="weights">${weights.map(([k, v]) => `<li class="w-row"><span>${esc(t(`sig.${k}`))}</span><span class="weight"><i class="${v < 0 ? 'neg' : 'pos'}" style="width:${Math.round(Math.abs(v) / top * 50)}%"></i></span><span class="w-val">${v >= 0 ? '+' : ''}${v.toFixed(1)}</span></li>`).join('')}</ul>`
        : empty(t('taste.notEnough'))}</section>
    </div>
    <section class="card">
      <div class="taste-period">
        <h2>${esc(t('taste.insightsTitle'))}</h2>
        <div class="segments" role="group">
          ${[7, 30, 90].map(d => `<button type="button" data-days="${d}" aria-pressed="${d === insightDays}">${esc(t(`taste.period${d}`))}</button>`).join('')}
        </div>
      </div>
      <div id="s-insights-list">${findings.length ? `<ul class="lines">${findings.map(f => `<li>${esc(f.text)}</li>`).join('')}</ul>`
        : `<p class="muted">${esc(t('taste.noInsights'))}</p>`}</div>
    </section>
    <section class="card">
      <h2>${esc(t('taste.exclTitle'))}</h2>
      <p class="muted">${esc(t('taste.exclDesc'))}</p>
      ${exclList.length ? `<div class="chips">${exclList.map(x => `<span class="chip">${esc(x.label)} <button type="button" class="excl-x" data-del-excl="${esc(x.id)}" aria-label="${esc(t('common.delete'))}">×</button></span>`).join('')}</div>` : empty(t('taste.exclEmpty'))}
    </section>`;
}

async function loadTasteStory() {
  const el = $('#s-taste-story', root);
  if (!el) return;
  const mine = ++tasteStoryTurn;
  try {
    const res = await apiGet(`/api/taste/story?lang=${lang()}`);
    if (mine !== tasteStoryTurn) return;
    if (!res?.available) { el.hidden = true; return; }
    el.hidden = false;
    el.classList.remove('pending');
    el.removeAttribute('aria-hidden');
    el.innerHTML = `<div class="row" style="gap:8px;flex-wrap:wrap;align-items:baseline">
      <b class="taste-story-headline">${esc(res.headline || '')}</b>
      <span class="ai-source-tag">✦ ${esc(res.source || 'Apple Intelligence')}</span>
    </div>
    <p class="taste-story-text">${esc(res.summary || '')}</p>`;
    el.classList.add('reveal-card');
  } catch (_) {
    if (mine === tasteStoryTurn) el.hidden = true;
  }
}
