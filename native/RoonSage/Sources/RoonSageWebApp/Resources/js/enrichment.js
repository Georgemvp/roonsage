import { apiGet, apiPost } from './api.js';
import { t, lang, locale } from './i18n.js';
import { openArtistModal } from './artist.js';
import { $, $$, esc, safeHttpUrl, num, toast, busy, loading, empty, problem, skeletonTracks, cover, segments, when, openSheet } from './ui.js';

// What was fetched per artist, album and song: the page, and the window with everything about one of them.

const NAMES = { musicbrainz: 'MusicBrainz', wikipedia: 'Wikipedia', deezer: 'Deezer', audiodb: 'TheAudioDB', lastfm: 'Last.fm', discogs: 'Discogs', genius: 'Genius' };
const sourceName = (id) => NAMES[id] || t(`enr.source.${id}`);
const STATES = ['all', 'found', 'empty', 'missing'];
const YEARS = new Set(['begin_year', 'end_year', 'original_year']);
const PAGE = 60;

let root, timer, turn = 0, items = [], order = [], total = 0;
const wanted = { kind: 'artist', state: 'all', source: '', sort: 'recent', q: '' };

export function initEnrichment() {
  root = $('#tab-verrijking');
  if (!root) return;
  root.innerHTML = `
    <div class="page-head"><div><h1>${esc(t('enr.heading'))}</h1><p class="lead">${esc(t('enr.lead'))}</p></div></div>
    <div class="card enr-filters">
      <div class="enr-line">
        <div id="en-kind"></div>
        <input id="en-q" type="search" autocomplete="off">
      </div>
      <div class="chips" id="en-states" role="group" aria-label="${esc(t('enr.stateLabel'))}"></div>
      <div class="enr-line">
        <label class="field">${esc(t('enr.sourceLabel'))}<select id="en-source"></select></label>
        <label class="field">${esc(t('enr.sortLabel'))}<select id="en-sort">
          <option value="recent">${esc(t('enr.sortRecent'))}</option><option value="name">${esc(t('enr.sortName'))}</option>
        </select></label>
      </div>
    </div>
    <div id="en-list" class="enr-list"></div>
    <button type="button" class="btn" id="en-more" hidden>${esc(t('enr.more'))}</button>`;

  segments($('#en-kind'), ['artist', 'album', 'song'].map(k => [k, t(`enr.kind.${k}`)]), wanted.kind, (kind) => {
    wanted.kind = kind;
    wanted.source = '';
    placeholder();
    load();
  });
  placeholder();
  $('#en-q').oninput = (e) => { wanted.q = e.target.value.trim(); clearTimeout(timer); timer = setTimeout(load, 250); };
  $('#en-states').onclick = (e) => {
    const b = e.target.closest('[data-state]');
    if (b) { wanted.state = b.dataset.state; load(); }
  };
  $('#en-source').onchange = (e) => { wanted.source = e.target.value; load(); };
  $('#en-sort').onchange = (e) => { wanted.sort = e.target.value; load(); };
  $('#en-more').onclick = (e) => busy(e.currentTarget, () => load(items.length));
  $('#en-list').onclick = (e) => {
    const b = e.target.closest('[data-i]');
    if (b) openEnrichment({ kind: wanted.kind, ...items[Number(b.dataset.i)] });
  };
}

export const loadEnrichment = () => load();

function placeholder() {
  const text = t(`enr.search.${wanted.kind}`);
  $('#en-q').placeholder = text;
  $('#en-q').setAttribute('aria-label', text);
}

async function load(offset = 0) {
  if (!root) return;
  const mine = ++turn, list = $('#en-list');
  if (!offset && !list.children.length) list.innerHTML = skeletonTracks(8);
  try {
    const page = await apiGet(`/api/enrichment/items?${new URLSearchParams({ ...wanted, offset, limit: PAGE })}`);
    if (mine !== turn) return;
    total = page.total;
    order = page.sources.map(s => s.id);
    items = offset ? [...items, ...page.items] : page.items;
    drawFilters(page);
    const rows = page.items.map((item, i) => row(item, offset + i)).join('');
    if (offset) list.insertAdjacentHTML('beforeend', rows);
    else list.innerHTML = rows || empty(t('enr.nothing'));
    $('#en-more').hidden = items.length >= total;
  } catch (e) {
    if (mine !== turn) return;
    if (offset) throw e;
    list.innerHTML = problem(e);
    $('#en-more').hidden = true;
  }
}

function drawFilters(page) {
  $('#en-states').innerHTML = STATES.map(s => `<button type="button" class="chip" data-state="${s}" aria-pressed="${wanted.state === s}">${esc(t(`enr.state.${s}`))} <small>${num(page.counts[s])}</small></button>`).join('');
  $('#en-source').innerHTML = `<option value="">${esc(t('enr.allSources'))}</option>${page.sources.map(s => `<option value="${esc(s.id)}" ${s.id === wanted.source ? 'selected' : ''}>${esc(sourceName(s.id))} (${num(s.found)})</option>`).join('')}`;
}

/// Only the sources that were asked; a list of what was not says nothing.
const badges = (sources) => order.map(id => [id, sources[id]]).filter(([, state]) => state !== 'missing')
  .map(([id, state]) => `<span class="enr-badge is-${state}"><i aria-hidden="true">${state === 'found' ? '✓' : '–'}</i>${esc(sourceName(id))}<span class="sr"> ${esc(t(`enr.state.${state}`))}</span></span>`).join('')
  || `<span class="enr-badge">${esc(t('enr.state.missing'))}</span>`;

function row(item, i) {
  const about = wanted.kind === 'artist' ? '' : [item.artist, wanted.kind === 'song' ? item.album : ''].filter(Boolean).join(' · ');
  return `<button type="button" class="enr-row" data-i="${i}">
    ${cover(item.art_key, wanted.kind === 'artist' ? 'circle' : '', item.artist)}
    <span class="enr-main"><b>${esc(item.title)}</b>${about ? `<small>${esc(about)}</small>` : ''}<span class="enr-badges">${badges(item.sources)}</span></span>
    <small class="enr-when">${esc(when(item.fetched_at))}</small>
  </button>`;
}

// MARK: One artist, album or song

/// `item` needs kind and artist, and for an album or song the title.
export async function openEnrichment(item) {
  const title = item.kind === 'artist' ? item.artist : item.title;
  const d = openSheet(`<h2>${esc(title)}</h2>${loading()}`);
  const ask = { kind: item.kind, artist: item.artist, title, lang: lang() };
  if (item.wiki_key) ask.wiki_key = item.wiki_key;
  const body = $('.sheet-body', d);
  try {
    draw(body, item, ask, await apiGet(`/api/enrichment/item?${new URLSearchParams(ask)}`));
  } catch (e) {
    if (body.isConnected) body.innerHTML = `<h2>${esc(title)}</h2>${problem(e)}<button type="button" class="btn" data-close>${esc(t('common.close'))}</button>`;
  }
}

function draw(body, item, ask, answer) {
  // Another window took its place while this one was waiting.
  if (!body.isConnected) return;
  const about = item.kind === 'artist' ? t('enr.one.artist') : `${t(`enr.one.${item.kind}`)} · ${answer.artist}`;
  const others = [
    `<button type="button" class="btn sm" data-go="profile">${esc(t('artist.profileBtn', { name: answer.artist }))}</button>`,
    item.kind !== 'artist' ? `<button type="button" class="btn sm" data-go="artist">${esc(t('enr.ofArtist'))}</button>` : '',
    item.kind === 'song' && item.album ? `<button type="button" class="btn sm" data-go="album">${esc(t('enr.ofAlbum'))}</button>` : '',
  ].join('');
  body.innerHTML = `<div class="sheet-head">${cover(item.art_key, item.kind === 'artist' ? 'big circle' : 'big', answer.artist)}<div><h2>${esc(ask.title)}</h2><p class="muted">${esc(about)}</p></div></div>
    <div class="row enr-go">${others}</div>
    ${answer.can_fetch ? `<button type="button" class="btn primary" data-fetch>${esc(t('enr.fetch'))}</button>` : ''}
    ${answer.sources.map(section).join('')}
    <button type="button" class="btn" data-close>${esc(t('common.close'))}</button>`;

  body.onclick = (e) => {
    const go = e.target.closest('[data-go]')?.dataset.go;
    if (go === 'profile') openArtistModal(answer.artist);
    if (go === 'artist') openEnrichment({ kind: 'artist', artist: answer.artist });
    if (go === 'album') openEnrichment({ kind: 'album', artist: item.artist, title: item.album, art_key: item.art_key });
    const b = e.target.closest('[data-fetch]');
    if (b) busy(b, async () => {
      const found = (a) => a.sources.filter(s => s.state === 'found').length;
      const fresh = await apiPost('/api/enrichment/item', ask);
      const more = found(fresh) - found(answer);
      toast(more > 0 ? t('enr.fetched', { n: more }) : t('enr.fetchedNone'));
      draw(body, item, ask, fresh);
      if (root?.classList.contains('active')) load();
    });
  };
}

function section(source) {
  const reason = source.state === 'found' ? '' : source.blocked ? t(`enr.blocked.${source.blocked}`)
    : source.state === 'empty' ? t('enr.emptyHint') : t(source.id === 'lyrics' ? 'enr.lyricsHint' : 'enr.missingHint');
  return `<section class="enr-source is-${esc(source.state)}">
    <div class="enr-source-head"><h3>${esc(sourceName(source.id))}</h3><span class="pill ${source.state === 'found' ? 'ok' : ''}">${esc(t(`enr.state.${source.state}`))}</span>
      ${source.fetched_at ? `<small class="muted">${esc(when(source.fetched_at))}</small>` : ''}</div>
    ${reason ? `<p class="muted">${esc(reason)}</p>` : ''}
    ${source.fields.map(field).join('')}
    ${safeHttpUrl(source.url) ? `<a class="enr-link" href="${esc(safeHttpUrl(source.url))}" target="_blank" rel="noopener noreferrer">${esc(t('enr.openAt', { name: sourceName(source.id) }))} ↗</a>` : ''}
  </section>`;
}

function field(f) {
  if (f.type === 'story') return story(f);
  const name = t(`enr.f.${f.id}`);
  let value;
  if (f.type === 'list') value = `<span class="chips">${f.value.map(v => `<span class="chip still">${esc(v)}</span>`).join('')}</span>`;
  else if (f.type === 'number') value = esc(YEARS.has(f.id) ? f.value : num(f.value));
  else value = esc(f.id === 'type' ? kindOfArtist(f.value) : day(f.value));
  return `<div class="enr-field"><span>${esc(name)}</span><div>${value}</div></div>`;
}

const kindOfArtist = (v) => (['Person', 'Group', 'Orchestra', 'Choir'].includes(v) ? t(`enr.type.${v}`) : v);

/// "1985-05-17" and Genius' "May 17, 1985" in the language of the page; anything else stays as it is.
function day(v) {
  if (!/^(\d{4}-\d\d-\d\d|[A-Z][a-z]+ \d{1,2}, \d{4})$/.test(v)) return v;
  const d = new Date(v.includes(',') ? v : `${v}T12:00:00`);
  return Number.isNaN(d.getTime()) ? v : d.toLocaleDateString(locale(), { day: 'numeric', month: 'long', year: 'numeric' });
}

function story(f) {
  const translated = lang() === 'nl' && f.dutch;
  const name = translated ? `${t(`enr.f.${f.id === 'bio_en' ? 'bio' : f.id}`)} · ${t('enr.translated')}` : t(`enr.f.${f.id}`);
  return `<div class="enr-story"><h4>${esc(name)}</h4>${folded(translated ? f.dutch : f.value)}${translated ? `<details><summary>${esc(t('enr.original'))}</summary><p>${esc(f.value)}</p></details>` : ''}</div>`;
}

const folded = (text) => (text.length > 600
  ? `<details class="enr-fold"><summary><span>${esc(text.slice(0, 480))}…</span> <b>${esc(t('enr.readAll'))}</b></summary><p>${esc(text)}</p></details>`
  : `<p>${esc(text)}</p>`);
