import { apiGet, apiPost, apiDelete } from './api.js';
import { t } from './i18n.js';
import { play, playAlbum } from './roon.js';
import { show, sceneRail } from './mixes.js';
// The sound map is the heaviest part of this screen: it is loaded when somebody opens it.
let galaxyReady = null;
function loadGalaxy() {
  galaxyReady ??= import('./galaxy.js').then((g) => { g.initGalaxy($('#z-galaxy')); return g; })
    .catch((e) => { galaxyReady = null; throw e; });
  return galaxyReady.then(g => g.loadGalaxy());
}
import { openArtistModal, looksLikeMusicURL, resolveAndShowLink } from './artist.js';
import { $, $$, esc, toast, busy, loading, empty, problem, plural, cover, albumKey, trackList, trackPicker, segments } from './ui.js';

let root, setMode, plus, minus, start, smartSeeds, timer, turn = 0, recentLoaded = false, themesLoaded = false, activeTheme = '', lastSmartTracks = [];

export function initSearch() {
  root = $('#tab-zoeken');
  root.innerHTML = `
    <div class="ai-hero">
      <div class="ai-hero-top">
        <div>
          <h1 class="ai-hero-title">${esc(t('search.heading'))}</h1>
          <div class="ai-context-strip"><span class="pill accent">✦ ${esc(t('search.badge'))}</span></div>
        </div>
        <div id="z-mode"></div>
      </div>

      <div data-mode="sound" id="z-clap" hidden></div>
      <form data-mode="sound" class="ai-prompt-box">
        <p class="muted" style="font-size:13.5px">${esc(t('search.soundDesc'))}</p>
        <label class="sr" for="z-sound">${esc(t('search.soundLabel'))}</label>
        <div class="change">
          <input id="z-sound" type="text" placeholder="${esc(t('search.soundPlaceholder'))}" autocomplete="off">
          <button class="btn primary">${esc(t('search.btn'))}</button>
        </div>
        <div class="ideas" id="z-sound-chips"></div>
      </form>

      <div data-mode="name" hidden>
        <label class="sr" for="z-q">${esc(t('search.label'))}</label>
        <input id="z-q" type="search" placeholder="${esc(t('search.placeholder'))}">
        <div id="z-themes-wrap" class="theme-strip" hidden>
          <span class="search-group-label">✦ ${esc(t('search.themesHeading'))}</span>
          <div id="z-themes" class="chips"></div>
        </div>
      </div>

      <form data-mode="mix" class="ai-prompt-box" hidden>
        <p class="muted">${esc(t('search.mixDesc'))}</p>
        <div class="fields"><div id="z-plus"></div><div id="z-minus"></div></div>
        <button class="btn primary" style="justify-self:start">${esc(t('search.btn'))}</button>
      </form>

      <form data-mode="dj" class="ai-prompt-box" hidden>
        <p class="muted">${esc(t('search.djDesc'))}</p>
        <div class="fields"><div id="z-start"></div><label class="field">${esc(t('mix.trackCount'))}<input id="z-count" type="number" inputmode="numeric" min="5" max="50" value="18"></label></div>
        <div class="row"><button class="btn primary">${esc(t('search.djBuild'))}</button><button type="button" class="btn" id="z-next">${esc(t('search.djNext'))}</button></div>
      </form>

      <form data-mode="smart" class="ai-prompt-box" hidden>
        <p class="muted" style="font-size:13.5px">${esc(t('smart.desc'))}</p>
        <div class="smart-builder">
          <div class="fields">
            <label class="field wide">${esc(t('smart.genres'))}<input id="sm-genres" type="text" placeholder="Jazz, Ambient, Electronic"></label>
            <label class="field">${esc(t('smart.yearMin'))}<input id="sm-ymin" type="number" min="1900" max="2100" placeholder="1970"></label>
            <label class="field">${esc(t('smart.yearMax'))}<input id="sm-ymax" type="number" min="1900" max="2100" placeholder="2026"></label>
            <label class="field">${esc(t('smart.bpmMin'))}<input id="sm-bmin" type="number" min="40" max="250" placeholder="80"></label>
            <label class="field">${esc(t('smart.bpmMax'))}<input id="sm-bmax" type="number" min="40" max="250" placeholder="135"></label>
            <label class="field">${esc(t('smart.camelot'))}<input id="sm-camelot" type="text" maxlength="3" placeholder="8A"></label>
            <label class="field">${esc(t('smart.unplayedDays'))}<input id="sm-unplayed" type="number" min="0" max="3650" placeholder="30"></label>
            <label class="check"><input id="sm-excl-live" type="checkbox"> ${esc(t('mix.live'))}</label>
            <div class="wide" id="sm-seeds"></div>
          </div>
          <div class="row between" style="margin-top:8px;flex-wrap:wrap;gap:8px">
            <div class="row" style="gap:8px">
              <button type="submit" class="btn primary" id="sm-preview">${esc(t('smart.preview'))}</button>
              <span class="muted mono" id="sm-count" style="font-size:12px"></span>
            </div>
            <div class="row" style="gap:8px">
              <input id="sm-name" type="text" aria-label="${esc(t('smart.namePlaceholder'))}" placeholder="${esc(t('smart.namePlaceholder'))}" style="width:190px">
              <button type="button" class="btn" id="sm-save">${esc(t('smart.save'))}</button>
            </div>
          </div>
        </div>
        <div id="sm-saved-wrap" style="margin-top:14px" hidden>
          <span class="search-group-label">${esc(t('smart.saved'))}</span>
          <div id="sm-saved" class="chips" style="margin-top:6px"></div>
        </div>
      </form>

      <div data-mode="map" hidden>
        <p class="muted">${esc(t('search.mapDesc'))}</p>
      </div>
    </div>

    <div data-mode="map" class="card" id="z-galaxy" hidden></div>
    <div id="z-home">
      <div id="z-past" hidden></div>
      <div id="z-scenes-wrap" hidden>
        <div class="section-head"><h2>${esc(t('scenes.title'))}</h2><small class="muted">${esc(t('scenes.sub'))}</small></div>
        <div id="z-scenes" class="scene-rail"></div>
      </div>
      <button type="button" class="card z-map-card" id="z-to-map"><span class="z-stars" aria-hidden="true"></span><span><b>${esc(t('search.mapCard'))}</b><small class="muted">${esc(t('search.mapDesc'))}</small></span></button>
    </div>
    <div id="z-recent" hidden></div>
    <div id="z-status"></div>
    <ol id="z-list"></ol>`;

  void checkSoundModel();
  const soundChips = [t('search.chip1'), t('search.chip2'), t('search.chip3'), t('search.chip4'), t('search.chip5')];
  $('#z-sound-chips').innerHTML = soundChips.map((c, i) => `<button type="button" class="chip" data-sc="${i}">${esc(c)}</button>`).join('');
  $('#z-sound-chips').onclick = (e) => {
    const b = e.target.closest('[data-sc]');
    if (!b) return;
    $('#z-sound').value = soundChips[Number(b.dataset.sc)];
    $('[data-mode=sound]').requestSubmit();
  };

  setMode = segments($('#z-mode'), [
    ['sound', t('search.mode.sound')],
    ['name', t('search.mode.name')],
    ['mix', t('search.mode.mix')],
    ['dj', t('search.mode.dj')],
    ['smart', t('smart.mode')],
    ['map', t('search.mode.map')],
  ], 'sound', (m) => {
    $$('[data-mode]', root).forEach((el) => { el.hidden = el.dataset.mode !== m; });
    $('#z-mode button[aria-pressed="true"]')?.scrollIntoView({ inline: 'center', block: 'nearest', behavior: 'smooth' });
    $('#z-recent').hidden = m !== 'name' || $('#z-q').value.trim().length > 1;
    clear();
    $('#z-home').hidden = m !== 'sound';
    if (m === 'sound') loadHome();
    if (m === 'name') { byName(); loadTopThemes(); }
    if (m === 'smart') { loadSavedSmart(); previewSmart(); }
    if (m === 'map') loadGalaxy();
  });

  $('#z-themes')?.addEventListener('click', (e) => {
    const b = e.target.closest('[data-theme-chip]');
    if (b) searchTheme(b.dataset.themeChip);
  });

  plus = trackPicker($('#z-plus'), { label: t('search.plus'), max: 4 });
  minus = trackPicker($('#z-minus'), { label: t('search.minus'), max: 4 });
  start = trackPicker($('#z-start'), { label: t('search.djStart') });
  smartSeeds = trackPicker($('#sm-seeds'), { label: t('search.plus'), max: 3 });

  $('#z-q').oninput = () => { clearTimeout(timer); timer = setTimeout(byName, 250); };
  $('[data-mode=sound]').onsubmit = (e) => {
    e.preventDefault();
    const query = $('#z-sound').value.trim();
    if (!query) return;
    if (looksLikeMusicURL(query)) { busy($('[data-mode=sound] button.primary'), () => resolveAndShowLink(query)); return; }
    remember(query);
    find($('[data-mode=sound] button.primary'),
      () => apiPost('/api/sonic/search', { query, limit: 30 }).then(d => d.tracks),
      { title: query, story: t('search.soundStory', { q: query }) });
  };
  $('[data-mode=smart]').onsubmit = (e) => {
    e.preventDefault();
    previewSmart($('#sm-preview'));
  };
  $('#sm-save').onclick = () => busy($('#sm-save'), saveSmart);
  $('[data-mode=mix]').onsubmit = (e) => {
    e.preventDefault();
    if (!plus.keys().length) { toast(t('search.needPlus'), { bad: true }); return; }
    find($('[data-mode=mix] .primary'),
      () => apiPost('/api/sonic/alchemy', { plus: plus.keys(), minus: minus.keys(), limit: 30 }).then(d => d.tracks),
      { title: plus.tracks().map(x => x.title).join(' + ') || t('search.mode.mix'), story: t('search.mixStory') });
  };
  $('[data-mode=dj]').onsubmit = (e) => {
    e.preventDefault();
    busy($('[data-mode=dj] .primary'), async () => {
      const { tracks } = await apiPost('/api/dj/set', { seed_key: start.keys()[0] || null, track_count: Number($('#z-count').value) || 18 });
      if (!tracks?.length) throw new Error(t('search.noDJData'));
      location.hash = '#maken';
      show({ title: t('search.djTitle', { title: tracks[0].title }), story: t('search.djStory'), tracks });
    });
  };
  $('#z-next').onclick = () => {
    if (!start.keys().length) { toast(t('search.needSeed'), { bad: true }); return; }
    find($('#z-next'),
      () => apiGet(`/api/dj/live?key=${encodeURIComponent(start.keys()[0])}`).then(d => d.suggestions),
      { title: t('search.djTitle', { title: start.tracks()[0]?.title || '' }), story: t('search.djStory') });
  };
  $('#z-to-map').onclick = () => setMode('map');
  $('#z-past').onclick = (e) => {
    const b = e.target.closest('[data-past]');
    if (b) searchSound(past()[Number(b.dataset.past)]);
    else if (e.target.closest('[data-past-clear]')) { try { localStorage.removeItem(PAST); } catch (_) { /* ignore */ } drawPast(); }
  };
}

// MARK: before the first search

const PAST = 'roonsage_sound_searches';
let scenesLoaded = false;

function past() {
  try { const list = JSON.parse(localStorage.getItem(PAST) || '[]'); return Array.isArray(list) ? list.filter(x => typeof x === 'string') : []; } catch (_) { return []; }
}

function remember(query) {
  const list = [query, ...past().filter(q => q.toLowerCase() !== query.toLowerCase())].slice(0, 8);
  try { localStorage.setItem(PAST, JSON.stringify(list)); } catch (_) { /* this visit only */ }
}

function drawPast() {
  const list = past(), box = $('#z-past');
  box.hidden = !list.length;
  box.innerHTML = list.length ? `<div class="section-head"><h2>${esc(t('search.pastHeading'))}</h2><button type="button" class="btn sm ghost" data-past-clear>${esc(t('search.pastClear'))}</button></div>
    <div class="chips">${list.map((q, i) => `<button type="button" class="chip" data-past="${i}">${esc(q)}</button>`).join('')}</div>` : '';
}

function loadHome() {
  drawPast();
  if (scenesLoaded) return;
  scenesLoaded = true;
  sceneRail($('#z-scenes-wrap'), $('#z-scenes'));
}

/// Sound search needs a model that is downloaded once. Without it the search cannot work, so say that first, in plain
/// words, with the button that starts the download. The page checks by itself until the model is there.
async function checkSoundModel() {
  const box = $('#z-clap');
  if (!box) return;
  let manual = false, model = null;
  const ready = async () => {
    const h = await apiGet('/api/health').catch(() => null);
    manual = h?.analyzer?.clap_downloadable === false;
    // Only a clear "not ready" counts; an unknown answer leaves the search alone.
    const ok = !(h?.analyzer && h.analyzer.clap_ready === false);
    model = ok || manual ? null : (await apiGet('/api/analyzer/overview').catch(() => null))?.clap;
    return ok;
  };
  if (await ready()) return;
  const key = (downloading) => JSON.stringify([downloading, manual, model?.state === 'failed' && model.error, downloading && model?.download_progress]);
  const busyNow = () => ['downloading', 'loading'].includes(model?.state);
  let shown = '';
  const draw = (downloading) => {
    box.hidden = false;
    box.classList.add('card', 'z-clap');
    const p = Math.round((model?.download_progress || 0) * 100);
    const text = downloading ? t('sound.busy') : manual ? t('an.clapManual') : (model?.state === 'failed' && model.error) || t('search.clapBody');
    box.innerHTML = `<b>${esc(t('search.clapTitle'))}</b><p class="muted">${esc(text)}</p>
      ${downloading ? `<progress class="an-bar" value="${p}" max="100" aria-label="${esc(t('sound.busyTitle', { pct: p }))}"></progress>` : ''}
      ${downloading || manual ? '' : `<div class="row"><button type="button" class="btn primary sm" data-clap-go>${esc(t('sound.button'))}</button></div>`}`;
    shown = key(downloading);
    $('[data-clap-go]', box)?.addEventListener('click', (e) => busy(e.currentTarget, async () => {
      await apiPost('/api/analyzer/action', { action: 'download_clap' });
      draw(true);
      watch();
    }));
  };
  const watch = () => {
    clearInterval(timer2);
    timer2 = setInterval(async () => {
      if (!box.isConnected) { clearInterval(timer2); return; }
      if (document.hidden) return;
      if (!(await ready())) {
        if (model && box.isConnected && key(busyNow()) !== shown) draw(busyNow());
        return;
      }
      clearInterval(timer2);
      box.hidden = true;
      box.classList.remove('card', 'z-clap');
      box.innerHTML = '';
    }, 4000);
  };
  draw(busyNow());
  watch();
}
let timer2 = 0;

function clear() { turn += 1; $('#z-status').innerHTML = ''; $('#z-list').innerHTML = ''; }

function results(tracks, meta = {}) {
  const list = tracks || [];
  const n = list.length;
  const statusEl = $('#z-status');
  if (!n) {
    statusEl.innerHTML = empty(t('common.nothingFound'));
    trackList($('#z-list'), []);
    return;
  }
  const playableKeys = list.map(tr => tr.rating_key).filter(Boolean);
  let groupsHtml = '';
  if (meta.grouped && list.length > 2) {
    const artistMap = new Map();
    const albumMap = new Map();
    list.forEach(tr => {
      if (tr.artist) artistMap.set(tr.artist, (artistMap.get(tr.artist) || 0) + 1);
      if (tr.album && tr.artist) {
        const ak = `${tr.artist}|||${tr.album}`;
        if (!albumMap.has(ak)) albumMap.set(ak, { artist: tr.artist, album: tr.album, key: albumKey(tr) });
      }
    });
    const topArtists = [...artistMap.entries()].sort((a, b) => b[1] - a[1]).slice(0, 6);
    const topAlbums = [...albumMap.values()].slice(0, 4);
    if (topArtists.length || topAlbums.length) {
      groupsHtml = `<div class="search-groups">
        ${topArtists.length > 1 ? `<div class="search-group-block"><span class="search-group-label">${esc(t('search.groupArtists'))}</span><div class="chips">${topArtists.map(([a]) => `<button type="button" class="chip" data-artist-q="${esc(a)}">${esc(a)}</button>`).join('')}</div></div>` : ''}
        ${topAlbums.length ? `<div class="search-group-block"><span class="search-group-label">${esc(t('search.groupAlbums'))}</span><div class="search-album-strip">${topAlbums.map((al, i) => `<button type="button" class="search-album-btn" data-album-i="${i}">${cover(al.key, '', al.artist)}<span><b>${esc(al.album)}</b><small>${esc(al.artist)}</small></span></button>`).join('')}</div></div>` : ''}
        <span class="search-group-label">${esc(t('search.groupTracks'))}</span>
      </div>`;
    }
    statusEl.onclick = (e) => {
      const ab = e.target.closest('[data-artist-q]');
      if (ab) { openArtistModal(ab.dataset.artistQ); return; }
      const al = e.target.closest('[data-album-i]');
      if (al) { const pick = topAlbums[Number(al.dataset.albumI)]; if (pick) busy(al, () => playAlbum(pick.artist, pick.album)); }
    };
  } else {
    statusEl.onclick = null;
  }
  statusEl.innerHTML = `<div class="search-results-bar">
    <div class="row" style="gap:8px;flex-wrap:wrap">
      ${meta.themeBadge ? `<span class="pill accent">✦ ${esc(t('search.themeBadge', { theme: meta.themeBadge }))}</span>` : ''}
      <p class="muted mono" style="font-size:12px">${plural(n, t('mix.trackOne'), t('mix.trackMany'))}</p>
    </div>
    <div class="row">
      ${playableKeys.length ? `<button type="button" class="btn primary sm" id="z-play-all">▶ ${esc(t('search.playAll'))}</button>` : ''}
      <button type="button" class="btn sm" id="z-open-mix">${esc(t('search.openAsMix'))}</button>
    </div>
  </div>${groupsHtml}`;
  const playAllBtn = $('#z-play-all');
  if (playAllBtn) {
    playAllBtn.onclick = () => busy(playAllBtn, () => play({ title: meta.title || t('search.heading'), track_keys: playableKeys }));
  }
  $('#z-open-mix').onclick = () => {
    location.hash = '#maken';
    show({ title: meta.title || t('search.heading'), story: meta.story || '', tracks: list });
  };
  trackList($('#z-list'), list);
}

function find(button, work, meta = {}) {
  clear();
  $('#z-home').hidden = true;
  const mine = turn;
  $('#z-status').innerHTML = loading(t('search.searching'));
  busy(button, async () => {
    try { const tracks = await work(); if (mine === turn) results(tracks, meta); } catch (e) { if (mine === turn) $('#z-status').innerHTML = problem(e); }
  });
}

async function byName() {
  activeTheme = '';
  syncThemeChipPressed();
  const q = $('#z-q').value.trim();
  $('#z-recent').hidden = q.length > 1;
  if (looksLikeMusicURL(q)) {
    clear();
    $('#z-status').innerHTML = `<div class="row"><button type="button" class="btn primary sm" id="z-resolve-url">${esc(t('link.open'))}</button></div>`;
    $('#z-resolve-url').onclick = (e) => busy(e.currentTarget, () => resolveAndShowLink(q));
    return;
  }
  if (q.length < 2) { clear(); loadRecent(); return; }
  const mine = ++turn;
  try {
    const tracks = await apiGet(`/api/library/search?q=${encodeURIComponent(q)}&limit=60`);
    if (mine === turn) results(tracks, { title: q, story: '', grouped: true });
  } catch (e) { if (mine === turn) $('#z-status').innerHTML = problem(e); }
}

function smartRules() {
  const numVal = (sel) => { const v = Number($(sel)?.value); return Number.isFinite(v) && v > 0 ? v : null; };
  const genres = ($('#sm-genres')?.value || '').split(',').map(s => s.trim()).filter(Boolean);
  const rules = {
    exclude_live: !$('#sm-excl-live')?.checked,
    limit: 40,
  };
  if (genres.length) rules.genres = genres;
  if (numVal('#sm-ymin')) rules.year_min = numVal('#sm-ymin');
  if (numVal('#sm-ymax')) rules.year_max = numVal('#sm-ymax');
  if (numVal('#sm-bmin')) rules.bpm_min = numVal('#sm-bmin');
  if (numVal('#sm-bmax')) rules.bpm_max = numVal('#sm-bmax');
  const cam = ($('#sm-camelot')?.value || '').trim().toUpperCase();
  if (cam) rules.camelot = cam;
  if (numVal('#sm-unplayed')) rules.unplayed_days = numVal('#sm-unplayed');
  const seeds = smartSeeds?.keys?.() || [];
  if (seeds.length) rules.seed_keys = seeds;
  return rules;
}

function applySmartRules(rules = {}) {
  $('#sm-genres').value = Array.isArray(rules.genres) ? rules.genres.join(', ') : '';
  $('#sm-ymin').value = rules.year_min || '';
  $('#sm-ymax').value = rules.year_max || '';
  $('#sm-bmin').value = rules.bpm_min || '';
  $('#sm-bmax').value = rules.bpm_max || '';
  $('#sm-camelot').value = rules.camelot || '';
  $('#sm-unplayed').value = rules.unplayed_days || '';
  $('#sm-excl-live').checked = rules.exclude_live === false;
  previewSmart();
}

async function previewSmart(btn) {
  const run = async () => {
    const res = await apiPost('/api/smart-playlists/preview', smartRules());
    lastSmartTracks = res.tracks || [];
    $('#sm-count').textContent = t('smart.matches', { n: res.total ?? lastSmartTracks.length });
    results(lastSmartTracks, { title: $('#sm-name').value.trim() || t('smart.mode'), story: t('smart.desc') });
  };
  if (btn) busy(btn, run); else run().catch(e => { $('#z-status').innerHTML = problem(e); });
}

async function saveSmart() {
  const name = $('#sm-name').value.trim();
  if (!name) { toast(t('smart.needName'), { bad: true }); $('#sm-name').focus(); return; }
  await apiPost('/api/smart-playlists', { name, rules: smartRules() });
  toast(t('common.saved'));
  loadSavedSmart();
}

async function loadSavedSmart() {
  const wrap = $('#sm-saved-wrap'), box = $('#sm-saved');
  if (!wrap || !box) return;
  try {
    const { playlists } = await apiGet('/api/smart-playlists');
    if (!playlists?.length) { wrap.hidden = true; return; }
    wrap.hidden = false;
    box.innerHTML = playlists.map((p, i) => `<span class="chip" style="display:inline-flex;align-items:center;gap:6px">
      <button type="button" data-sm-load="${i}" style="background:none;border:0;color:inherit;font:inherit;cursor:pointer;padding:0">${esc(p.name)}</button>
      <button type="button" data-sm-del="${esc(p.id)}" aria-label="${esc(t('common.removeTitle', { title: p.name }))}" style="background:none;border:0;color:var(--tekst-2);cursor:pointer;padding:0 2px">×</button>
    </span>`).join('');
    box.onclick = (e) => {
      const l = e.target.closest('[data-sm-load]');
      if (l) {
        const p = playlists[Number(l.dataset.smLoad)];
        if (p) { $('#sm-name').value = p.name; applySmartRules(p.rules || {}); }
        return;
      }
      const d = e.target.closest('[data-sm-del]');
      if (d) {
        busy(d, async () => { await apiDelete(`/api/smart-playlists/${encodeURIComponent(d.dataset.smDel)}`); loadSavedSmart(); });
      }
    };
  } catch (_) { wrap.hidden = true; }
}

function syncThemeChipPressed() {
  $$('[data-theme-chip]', root).forEach(b => b.setAttribute('aria-pressed', String(b.dataset.themeChip === activeTheme)));
}

async function loadTopThemes() {
  if (themesLoaded) return;
  const wrap = $('#z-themes-wrap'), box = $('#z-themes');
  if (!wrap || !box) return;
  themesLoaded = true;
  try {
    const res = await apiGet('/api/lyric-themes/top?limit=18');
    const items = res?.themes || [];
    if (!items.length) { wrap.hidden = true; return; }
    wrap.hidden = false;
    box.innerHTML = items.map(it => `<button type="button" class="chip theme-chip" data-theme-chip="${esc(it.theme)}" aria-pressed="${it.theme === activeTheme}">✦ ${esc(it.theme)} <small class="muted">${it.count}</small></button>`).join('');
  } catch (_) {
    themesLoaded = false;
    wrap.hidden = true;
  }
}

export function searchTheme(theme) {
  const clean = String(theme || '').trim();
  if (!clean) return;
  location.hash = '#zoeken';
  setMode('name');
  loadTopThemes();
  activeTheme = clean.toLowerCase();
  $('#z-q').value = clean;
  $('#z-recent').hidden = true;
  syncThemeChipPressed();
  clear();
  const mine = turn;
  $('#z-status').innerHTML = loading(t('search.searching'));
  apiGet(`/api/library/search?theme=${encodeURIComponent(clean)}&limit=60`)
    .then((tracks) => {
      if (mine === turn) results(tracks, { title: `✦ ${clean}`, story: t('search.themeBadge', { theme: clean }), themeBadge: clean });
    })
    .catch((e) => { if (mine === turn) $('#z-status').innerHTML = problem(e); });
}

export const loadSearch = () => {
  if (!recentLoaded) loadRecent();
  loadTopThemes();
  if (!$('#z-home').hidden) loadHome();
  if (!$('[data-mode=map]', root).hidden) loadGalaxy();
};

async function loadRecent() {
  if (recentLoaded) return;
  recentLoaded = true;
  const el = $('#z-recent');
  el.innerHTML = loading();
  try {
    const d = await apiGet('/api/listening/recent?limit=24');
    el.innerHTML = `<div class="section-head" style="margin-bottom:12px"><h2>${esc(t('search.recentHeading'))}</h2></div>
      <div class="covers small">${(d.artists || []).slice(0, 18).map(a => `<article class="album artist-card"><button class="open" data-q="${esc(a.artist)}">${cover(a.album_key, 'big circle', a.artist)}<b>${esc(a.artist)}</b><small>${plural(a.plays, t('search.playOne'), t('search.playMany'))}</small></button></article>`).join('')}</div>`;
    el.onclick = (e) => { const b = e.target.closest('[data-q]'); if (b) lookUp(b.dataset.q); };
  } catch (e) { recentLoaded = false; el.innerHTML = problem(e); }
}

export function lookUp(q) {
  location.hash = '#zoeken';
  setMode('name');
  $('#z-q').value = q;
  byName();
}

export function searchSound(q) {
  location.hash = '#zoeken';
  setMode('sound');
  $('#z-sound').value = q;
  $('[data-mode=sound]').requestSubmit();
}

export function withTrack(mode, track) {
  location.hash = '#zoeken';
  setMode(mode);
  (mode === 'dj' ? start : plus).set([track]);
  $(mode === 'dj' ? '#z-next' : '[data-mode=mix] .primary').click();
}

export const albumOf = (tr) => playAlbum(tr.artist, tr.album);
