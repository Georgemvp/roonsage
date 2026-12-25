import { apiGet } from './api.js';
import { lookUp } from './search.js';
import { $, esc, loading, empty, plural, cover, num } from './ui.js';

const GROUPS = [['heard', 'Al eerder gehoord'], ['artist', 'Nieuw nummer, bekende artiest'], ['new', 'Artiest die je nog niet kent']];
const SIGNALS = {
  sound_now: 'Klinkt als wat je de laatste tijd draait', sound: 'Klinkt als wat je altijd al draait',
  own_180: 'Dit nummer draaide je het laatste halfjaar', own_900: 'Dit nummer draaide je de jaren daarvoor',
  artist_21: 'Deze artiest draaide je de laatste weken', artist_180: 'Deze artiest draaide je het laatste halfjaar',
  artist_900: 'Deze artiest draaide je de jaren daarvoor', album_180: 'Van dit album draaide je onlangs iets',
  album_900: 'Van dit album draaide je vroeger iets', genre: 'Genre dat je vaak kiest', era: 'Jaren die je vaak kiest',
  popularity: 'Bekend nummer',
};
let root;

export function initTaste() {
  root = $('#tab-smaak');
  root.innerHTML = `<h1>Jouw smaak</h1><div id="s-week"></div><div id="s-body">${loading()}</div>`;
  root.addEventListener('click', (e) => { const b = e.target.closest('[data-q]'); if (b) lookUp(b.dataset.q); });
}

const row = (title, names, albums) => (names?.length ? `<h2>${title}</h2><div class="covers small">${names.map(n => `<button class="open album" data-q="${esc(n)}">${cover(albums[n], 'big')}<b>${esc(n)}</b></button>`).join('')}</div>` : '');

export async function loadTaste() {
  const [taste, week, found] = await Promise.allSettled([apiGet('/api/taste/profile'), apiGet('/api/listening/week'), apiGet('/api/insights?days=30')]);
  if (week.status === 'fulfilled') {
    const w = week.value, most = [...(w.playlists || [])].sort((a, b) => b.heard - a.heard)[0];
    $('#s-week').innerHTML = `<div class="tiles"><div><b>${num(w.listens)}</b><span>nummers deze week</span></div>
      <div><b>${num(w.from_mixes)}</b><span>daarvan uit je mixen</span></div>
      <div><b>${num(w.by_outcome?.skipped)}</b><span>overgeslagen</span></div>
      ${w.best_moment ? `<div><b>${esc(w.best_moment)}</b><span>luister je het meest</span></div>` : ''}</div>
      ${most?.heard ? `<p class="muted">Meest geluisterd: ${esc(most.name)}, ${plural(most.heard, 'nummer', 'nummers')}.</p>` : ''}`;
  }
  if (taste.status !== 'fulfilled') { $('#s-body').innerHTML = `<p class="empty bad">${esc(taste.reason.message)}</p>`; return; }
  const { profile: p, albums = {}, own = {}, target = {}, model = {} } = taste.value;
  const findings = found.status === 'fulfilled' ? found.value.findings || [] : [];
  const weights = Object.entries(model.weights || {}).filter(([k]) => SIGNALS[k]).sort((a, b) => b[1] - a[1]);
  const top = Math.max(...weights.map(([, v]) => Math.abs(v)), 0.01);
  $('#s-body').innerHTML = `
    ${row('De laatste tijd', p.lately, albums)}${row('Al jaren', p.favourites, albums)}
    ${p.genres?.length ? `<p class="chips">${[...p.genres, ...(p.years || [])].map(g => `<span class="chip still">${esc(g)}</span>`).join('')}</p>` : ''}
    ${p.finds?.length ? `<h2>Nieuw voor je en vaker gedraaid</h2><ul class="lines">${p.finds.map(f => `<li>${esc(f)}</li>`).join('')}</ul>` : ''}
    <section class="card"><h2>Bekend en nieuw</h2><p class="muted">Links wat je zelf draait, rechts wat RoonSage nu in je geplande mixen stopt.</p>
      <table class="shares"><thead><tr><th></th><th>Jij</th><th>Mixen</th></tr></thead><tbody>${GROUPS.map(([k, name]) => `<tr><th>${name}</th>${[own[k], target[k]].map(v => `<td><span class="bar"><i style="width:${Math.round((v || 0) * 100)}%"></i></span>${Math.round((v || 0) * 100)}%</td>`).join('')}</tr>`).join('')}</tbody></table></section>
    <section class="card"><h2>Wat RoonSage van je leerde</h2>
      ${model.trained ? `<p class="muted">Uit ${num(model.positives)} keer dat je iets draaide. Naar rechts maakt een nummer kansrijker, naar links minder.</p>
      <ul class="weights">${weights.map(([k, v]) => `<li><span>${SIGNALS[k]}</span><span class="weight"><i class="${v < 0 ? 'neg' : 'pos'}" style="width:${Math.round(Math.abs(v) / top * 50)}%"></i></span></li>`).join('')}</ul>
      ${model.auc ? `<p class="muted">Bij de laatste controle zette RoonSage een nummer dat je echt draaide in ${Math.round(model.auc * 100)} van de 100 gevallen boven een willekeurig ander nummer.</p>` : ''}`
      : empty('Nog te weinig geluisterd om van te leren.')}</section>
    <section class="card"><h2>Opgevallen</h2>${findings.length ? `<ul class="lines">${findings.map(f => `<li>${esc(f.text)}</li>`).join('')}</ul>`
      : '<p class="muted">Nog niets dat er duidelijk uitspringt. Hoe meer je de geplande mixen draait, hoe meer hier komt te staan.</p>'}</section>`;
}
