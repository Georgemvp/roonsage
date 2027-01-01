import { apiGet, apiPost } from './api.js';
import { t, locale, lang } from './i18n.js';
import { play, canPlay } from './roon.js';
import { openArtistModal } from './artist.js';
import { $, esc, num, toast, busy, skeletonKpis, skeletonCards, empty, cover } from './ui.js';

let root, data = null, yearStory = null, storyTurn = 0, lastStoryStatus = '', curYear = new Date().getFullYear();

export function initYear() {
  root = $('#tab-jaar');
  if (!root) return;
  root.innerHTML = `<div class="page-head year-head">
      <div><h1 id="y-heading">${esc(t('year.heading'))}</h1></div>
      <div class="row" id="y-actions">
        <select id="y-year" aria-label="${esc(t('year.pick'))}"></select>
        <button type="button" class="btn sm" id="y-play" disabled>▶ ${esc(t('year.playTop'))}</button>
        <button type="button" class="btn sm" id="y-save" disabled>${esc(t('year.savePlaylist'))}</button>
        <button type="button" class="btn primary sm" id="y-export" disabled>↓ ${esc(t('year.exportCard'))}</button>
      </div>
    </div>
    <div id="y-body" style="display:grid;gap:18px">${skeletonKpis(4)}${skeletonCards(3)}</div>`;

  $('#y-year').onchange = (e) => { curYear = Number(e.target.value); loadYear(); };
  $('#y-play').onclick = (e) => {
    const keys = (data?.top_tracks || []).map(x => x.rating_key).filter(Boolean);
    if (keys.length && canPlay()) busy(e.currentTarget, () => play({ title: `${t('year.heading')} ${curYear}`, track_keys: keys }));
  };
  $('#y-save').onclick = (e) => {
    const keys = (data?.top_tracks || []).map(x => x.rating_key).filter(Boolean);
    if (!keys.length) return;
    busy(e.currentTarget, async () => {
      await apiPost('/api/playlist', { title: `Your ${curYear}`, narrative: `Top tracks of ${curYear}`, track_keys: keys });
      toast(t('year.savedToast', { year: curYear }));
    });
  };
  $('#y-export').onclick = exportPNG;
  root.addEventListener('click', (e) => {
    const art = e.target.closest('[data-yr-artist]');
    if (art) openArtistModal(art.dataset.yrArtist);
  });
}

export async function loadYear() {
  if (!root) return;
  try {
    data = await apiGet(`/api/year-in-review?year=${curYear}`);
    const years = data.available_years?.length ? data.available_years : [curYear];
    $('#y-year').innerHTML = years.map(y => `<option value="${y}" ${y === data.year ? 'selected' : ''}>${y}</option>`).join('');
    $('#y-heading').textContent = `${t('year.heading')} · ${data.year}`;
    const hasTop = Boolean(data.top_tracks?.some(x => x.rating_key));
    $('#y-play').disabled = !hasTop || !canPlay();
    $('#y-save').disabled = !hasTop;
    $('#y-export').disabled = !data.total_plays;
    render();
  } catch (e) {
    $('#y-body').innerHTML = `<div class="card"><p class="bad">${esc(e.message)}</p></div>`;
  }
}

function renderHeatmap(year, daily) {
  const map = new Map((daily || []).map(d => [d.date, d.count]));
  // Shades by rank, not by the busiest day: one day of 255 plays would turn all others pale.
  const ranked = [...map.values()].filter(Boolean).sort((a, b) => a - b);
  const step = [0.25, 0.5, 0.8].map(q => ranked[Math.floor(ranked.length * q)]);
  const start = new Date(`${year}-01-01T12:00:00Z`), today = new Date().toISOString().slice(0, 10);
  const lead = (start.getUTCDay() + 6) % 7;   // days of the first week that belong to last year
  const cells = [], months = [];
  for (let i = 0; i < 366; i += 1) {
    const dt = new Date(start.getTime() + i * 86400000);
    if (dt.getUTCFullYear() !== year) break;
    const key = dt.toISOString().slice(0, 10);
    const c = map.get(key) || 0;
    const lvl = c === 0 ? 0 : 1 + step.filter(s => c > s).length;
    const col = Math.floor((i + lead) / 7) + 1;
    if (dt.getUTCDate() === 1) months.push(`<span style="grid-column:${col} / span 4">${esc(dt.toLocaleDateString(locale(), { month: 'short', timeZone: 'UTC' }))}</span>`);
    cells.push(`<i class="hm-${lvl}${key > today ? ' later' : ''}" style="grid-area:${((i + lead) % 7) + 2} / ${col}" title="${esc(dayLabel(key))}: ${c}"></i>`);
  }
  return `<div class="year-heatmap" role="img" aria-label="${esc(t('year.heatmap'))}">${months.join('')}${cells.join('')}</div>`;
}

const dayLabel = (key) => new Date(`${key}T12:00:00Z`).toLocaleDateString(locale(), { day: 'numeric', month: 'short', timeZone: 'UTC' });

/// A narrow screen shows part of the calendar: start at the newest weeks of a running year.
function showNewest() {
  const box = $('.year-heatmap', root);
  if (box && data.year === new Date().getFullYear()) box.scrollLeft = box.scrollWidth * ((new Date().getMonth() + 1) / 12) - box.clientWidth;
}

function render() {
  if (!data?.total_plays) {
    $('#y-body').innerHTML = `<div class="card"><div class="empty-cta"><p class="empty">${esc(t('year.empty', { year: curYear }))}</p><a class="btn sm primary" href="#instellingen">${esc(t('onb.importHistory'))}</a></div></div>`;
    return;
  }
  const hours = Math.round((data.estimated_minutes || 0) / 60);
  const maxG = Math.max(1, ...(data.top_genres || []).map(g => g.plays));
  yearStory = null;
  $('#y-body').innerHTML = `
    <p id="y-story-status" class="sr" role="status"></p>
    <div id="y-story"></div>
    <div class="kpis">
      <div class="kpi"><span class="kpi-label">${esc(t('year.plays'))}</span><span class="kpi-val">${num(data.total_plays)}</span></div>
      <div class="kpi"><span class="kpi-label">${esc(t('year.hours'))}</span><span class="kpi-val">${esc(t('common.hoursShort', { n: num(hours) }))}</span></div>
      <div class="kpi"><span class="kpi-label">${esc(t('year.artists'))}</span><span class="kpi-val">${num(data.distinct_artists)}</span></div>
      <div class="kpi ok"><span class="kpi-label">${esc(t('year.streak'))}</span><span class="kpi-val">${esc(t('year.days', { n: data.longest_streak || 0 }))}</span>${data.biggest_day ? `<span class="kpi-sub">${esc(t('year.biggestDay'))}: ${esc(dayLabel(data.biggest_day.date))} (${num(data.biggest_day.count)})</span>` : ''}</div>
    </div>
    <section class="card">
      <h2>${esc(t('year.heatmap'))}</h2>
      ${renderHeatmap(data.year, data.daily)}
    </section>
    <div class="taste-bento">
      <section class="card">
        <h2>${esc(t('year.topArtists'))}</h2>
        <div class="covers small">${(data.top_artists || []).slice(0, 6).map((a, i) => `<article class="album artist-card"><button type="button" class="open" data-yr-artist="${esc(a.artist)}">${cover(a.album_key, 'big circle', a.artist)}<b>${esc(a.artist)}</b><small>#${i + 1} · ${num(a.plays)}×</small></button></article>`).join('')}</div>
      </section>
      <section class="card">
        <h2>${esc(t('year.topTracks'))}</h2>
        <ul class="artist-top-list">${(data.top_tracks || []).slice(0, 8).map((tr, i) => `<li>
          <span class="mono muted">${i + 1}</span>
          <span class="artist-tr-title"><b>${esc(tr.title)}</b><small>${esc(tr.artist)}</small></span>
          <span class="mono muted">${num(tr.plays)}×</span>
        </li>`).join('')}</ul>
      </section>
    </div>
    ${data.top_genres?.length ? `<section class="card">
      <h2>${esc(t('year.topGenres'))}</h2>
      ${data.top_genres.map(g => `<div class="usage-bd-row"><div><span>${esc(g.genre)}</span><b>${num(g.plays)}</b></div><div class="usage-bd-track"><i style="width:${Math.max(5, Math.round((g.plays / maxG) * 100))}%"></i></div></div>`).join('')}
    </section>` : ''}`;
  showNewest();
  loadYearStory(data.year, false);
}

async function loadYearStory(year, refresh = false) {
  const box = $('#y-story', root);
  const statusEl = $('#y-story-status', root);
  if (!box) return;
  const mine = ++storyTurn;
  box.hidden = false;
  box.innerHTML = `<article class="card ai-story-card skeleton" aria-busy="true" inert aria-hidden="true">
    <div class="ai-story-head"><span class="pill accent">${esc(t('year.storyTitle'))}</span></div>
    <h2></h2>
    <p></p>
  </article>`;
  const announce = (msg) => {
    if (!statusEl) return;
    let text = msg;
    if (text && text === lastStoryStatus) text += '\u00A0';
    lastStoryStatus = text;
    statusEl.textContent = text;
  };
  announce(t('year.storyLoading'));
  try {
    const res = await apiGet(`/api/year-in-review/story?year=${year}&lang=${lang()}${refresh ? '&refresh=1' : ''}`);
    if (mine !== storyTurn) return;
    announce('');
    if (!res?.available) {
      box.hidden = true;
      box.innerHTML = '';
      yearStory = null;
      return;
    }
    yearStory = { ...res, year };
    const paras = Array.isArray(res.paragraphs) ? res.paragraphs : [];
    box.innerHTML = `<article class="card ai-story-card reveal-card">
      <div class="ai-story-head">
        <div class="row" style="gap:8px;flex-wrap:wrap">
          <span class="pill accent">✦ ${esc(res.persona || t('year.storyTitle'))}</span>
          <span class="ai-source-tag">✦ ${esc(res.source || 'Apple Intelligence')}</span>
        </div>
        <button type="button" class="icon-btn" id="y-story-refresh" aria-label="${esc(t('year.storyRefresh'))}" title="${esc(t('year.storyRefresh'))}">↻</button>
      </div>
      <h2 class="ai-story-headline">${esc(res.headline || '')}</h2>
      ${paras.map(p => `<p class="ai-story-para">${esc(p)}</p>`).join('')}
      ${res.highlight ? `<blockquote class="ai-story-quote">${esc(res.highlight)}</blockquote>` : ''}
    </article>`;
    $('#y-story-refresh', box)?.addEventListener('click', () => loadYearStory(year, true));
  } catch (_) {
    if (mine !== storyTurn) return;
    announce('');
    box.hidden = true;
    box.innerHTML = '';
    yearStory = null;
  }
}

function exportPNG() {
  if (!data) return;
  const cv = document.createElement('canvas');
  cv.width = 1080; cv.height = 1350;
  const ctx = cv.getContext('2d');
  const bg = ctx.createLinearGradient(0, 0, 1080, 1350);
  bg.addColorStop(0, '#191430'); bg.addColorStop(0.5, '#0e0d15'); bg.addColorStop(1, '#09221d');
  ctx.fillStyle = bg; ctx.fillRect(0, 0, 1080, 1350);
  ctx.fillStyle = '#9488ff'; ctx.font = '700 32px system-ui, sans-serif';
  ctx.fillText(`ROONSAGE · ${data.year}`, 80, 120);
  if (yearStory && yearStory.year === data.year && yearStory.persona) {
    ctx.fillStyle = '#c4b5fd'; ctx.font = '600 30px system-ui, sans-serif';
    ctx.fillText(`✦ ${yearStory.persona}`, 80, 168);
  }
  ctx.fillStyle = '#ffffff'; ctx.font = '700 92px system-ui, sans-serif';
  ctx.fillText(`${num(data.total_plays)} plays`, 80, 260);
  ctx.fillStyle = '#b6b1c6'; ctx.font = '500 38px system-ui, sans-serif';
  ctx.fillText(`${Math.round((data.estimated_minutes || 0) / 60)} hours · ${num(data.distinct_artists)} artists · ${data.longest_streak}d streak`, 80, 326);
  if (yearStory && yearStory.year === data.year && yearStory.headline) {
    ctx.fillStyle = '#e8e4f0'; ctx.font = 'italic 500 32px system-ui, sans-serif';
    ctx.fillText(String(yearStory.headline).slice(0, 56), 80, 382);
  }
  ctx.fillStyle = '#9488ff'; ctx.font = '700 28px system-ui, sans-serif';
  ctx.fillText(t('year.topArtists').toUpperCase(), 80, 440);
  ctx.fillStyle = '#f5f5f8'; ctx.font = '600 44px system-ui, sans-serif';
  (data.top_artists || []).slice(0, 5).forEach((a, i) => ctx.fillText(`${i + 1}. ${a.artist}`, 80, 520 + i * 74));
  ctx.fillStyle = '#34d399'; ctx.font = '700 28px system-ui, sans-serif';
  ctx.fillText(t('year.topTracks').toUpperCase(), 80, 940);
  ctx.fillStyle = '#e8e4f0'; ctx.font = '500 36px system-ui, sans-serif';
  (data.top_tracks || []).slice(0, 5).forEach((tr, i) => ctx.fillText(`${i + 1}. ${tr.title} — ${tr.artist}`, 80, 1010 + i * 58));
  const link = document.createElement('a');
  link.download = `roonsage-year-${data.year}.png`;
  link.href = cv.toDataURL('image/png');
  link.click();
}
