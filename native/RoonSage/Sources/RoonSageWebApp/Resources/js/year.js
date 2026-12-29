import { apiGet, apiPost } from './api.js';
import { t } from './i18n.js';
import { play, canPlay } from './roon.js';
import { openArtistModal } from './artist.js';
import { $, esc, num, toast, busy, skeletonKpis, skeletonCards, empty, cover } from './ui.js';

let root, data = null, curYear = new Date().getFullYear();

export function initYear() {
  root = $('#tab-jaar');
  if (!root) return;
  root.innerHTML = `<div class="page-head">
      <div><h1 id="y-heading">${esc(t('year.heading'))}</h1></div>
      <div class="row" id="y-actions">
        <select id="y-year" aria-label="Year" style="width:auto"></select>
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
  const max = Math.max(1, ...map.values());
  const start = new Date(`${year}-01-01T12:00:00Z`);
  const cells = [];
  for (let i = 0; i < 366; i += 1) {
    const dt = new Date(start.getTime() + i * 86400000);
    if (dt.getUTCFullYear() !== year) break;
    const key = dt.toISOString().slice(0, 10);
    const c = map.get(key) || 0;
    const lvl = c === 0 ? 0 : Math.min(4, Math.ceil((c / max) * 4));
    cells.push(`<i class="hm-${lvl}" title="${esc(key)}: ${c}"></i>`);
  }
  return `<div class="year-heatmap" role="img" aria-label="${esc(t('year.heatmap'))}">${cells.join('')}</div>`;
}

function render() {
  if (!data?.total_plays) {
    $('#y-body').innerHTML = `<div class="card">${empty(t('year.empty', { year: curYear }))}</div>`;
    return;
  }
  const hours = Math.round((data.estimated_minutes || 0) / 60);
  const maxG = Math.max(1, ...(data.top_genres || []).map(g => g.plays));
  $('#y-body').innerHTML = `
    <div class="kpis">
      <div class="kpi"><span class="kpi-label">${esc(t('year.plays'))}</span><span class="kpi-val">${num(data.total_plays)}</span></div>
      <div class="kpi"><span class="kpi-label">${esc(t('year.hours'))}</span><span class="kpi-val">${num(hours)}h</span></div>
      <div class="kpi"><span class="kpi-label">${esc(t('year.artists'))}</span><span class="kpi-val">${num(data.distinct_artists)}</span></div>
      <div class="kpi ok"><span class="kpi-label">${esc(t('year.streak'))}</span><span class="kpi-val">${esc(t('year.days', { n: data.longest_streak || 0 }))}</span>${data.biggest_day ? `<span class="kpi-sub">${esc(t('year.biggestDay'))}: ${esc(data.biggest_day.date)} (${data.biggest_day.count})</span>` : ''}</div>
    </div>
    <section class="card">
      <h2>${esc(t('year.heatmap'))}</h2>
      ${renderHeatmap(data.year, data.daily)}
    </section>
    <div class="taste-bento">
      <section class="card">
        <h2>${esc(t('year.topArtists'))}</h2>
        <div class="covers small">${(data.top_artists || []).slice(0, 6).map((a, i) => `<article class="album artist-card"><button type="button" class="open" data-yr-artist="${esc(a.artist)}">${cover(a.album_key, 'big circle', a.artist)}<b>#${i + 1} ${esc(a.artist)}</b><small>${num(a.plays)}×</small></button></article>`).join('')}</div>
      </section>
      <section class="card">
        <h2>${esc(t('year.topTracks'))}</h2>
        <ul class="artist-top-list">${(data.top_tracks || []).slice(0, 8).map((tr, i) => `<li>
          <span class="mono muted">${i + 1}</span>
          <span class="artist-tr-title">${esc(tr.title)}<small>${esc(tr.artist)}</small></span>
          <span class="mono muted">${num(tr.plays)}×</span>
        </li>`).join('')}</ul>
      </section>
    </div>
    ${data.top_genres?.length ? `<section class="card">
      <h2>${esc(t('year.topGenres'))}</h2>
      ${data.top_genres.map(g => `<div class="usage-bd-row"><div><span>${esc(g.genre)}</span><b>${num(g.plays)}</b></div><div class="usage-bd-track"><i style="width:${Math.max(5, Math.round((g.plays / maxG) * 100))}%"></i></div></div>`).join('')}
    </section>` : ''}`;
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
  ctx.fillStyle = '#ffffff'; ctx.font = '700 92px system-ui, sans-serif';
  ctx.fillText(`${num(data.total_plays)} plays`, 80, 240);
  ctx.fillStyle = '#b6b1c6'; ctx.font = '500 38px system-ui, sans-serif';
  ctx.fillText(`${Math.round((data.estimated_minutes || 0) / 60)} hours · ${num(data.distinct_artists)} artists · ${data.longest_streak}d streak`, 80, 310);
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
