import { apiGet, apiPost } from './api.js';
import { t } from './i18n.js';
import { pauseDevice } from './device.js';
import { searchSound } from './search.js';
import { openArtistModal } from './artist.js';
import { $, $$, esc, safeHttpUrl, toast, busy, skeletonCards, empty, problem, initials, when, foldClass, foldMore } from './ui.js';

const PLAY_SVG = '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M7 4.5v15l12.5-7.5z"/></svg>';
const PAUSE_SVG = '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M6.5 5h4v14h-4zM13.5 5h4v14h-4z"/></svg>';
const THUMB_UP = '<svg class="ico" viewBox="0 0 24 24" aria-hidden="true"><path d="M7 10.5V21H3.5V10.5zM7 11l4-8.2c1.6 0 2.8 1.2 2.8 2.8v4h5.3a2 2 0 0 1 2 2.3l-1.2 7.2a2 2 0 0 1-2 1.7H7"/></svg>';
const THUMB_DOWN = '<svg class="ico" viewBox="0 0 24 24" aria-hidden="true"><path d="M17 13.5V3h3.5v10.5zM17 13l-4 8.2c-1.6 0-2.8-1.2-2.8-2.8v-4H4.9a2 2 0 0 1-2-2.3l1.2-7.2a2 2 0 0 1 2-1.7H17"/></svg>';
const CIRC = 2 * Math.PI * 20;

let root, items = [], status = null, poll = null, audio = null;
let playingID = null, playingTitle = '', playPct = 0, playState = '';
let filterMode = 'all', sortMode = 'match', advValue = 50, newsOnlyForYou = true;

export function initDiscover() {
  root = $('#tab-ontdekken');
  root.innerHTML = `
    <div class="ai-hero">
      <div class="ai-hero-top">
        <div>
          <h1 class="ai-hero-title">${esc(t('disc.heading'))}</h1>
          <div class="ai-context-strip" id="d-meta"></div>
        </div>
      </div>
      <p class="muted">${esc(t('disc.lead'))}</p>
      <form id="d-form" class="ai-prompt-box">
        <label class="sr" for="d-vibe">${esc(t('disc.vibeLabel'))}</label>
        <input id="d-vibe" type="text" placeholder="${esc(t('disc.vibePlaceholder'))}" autocomplete="off">
        <div class="ai-prompt-foot">
          <div class="ideas" id="d-chips"></div>
          <button class="btn primary" id="d-run">${esc(t('disc.findBtn'))}</button>
        </div>
      </form>
      <div id="d-running" class="ai-busy-line" role="status" hidden>
        <span class="ai-eq" aria-hidden="true"><i></i><i></i><i></i><i></i></span>
        <span>${esc(t('disc.running'))}</span>
      </div>
    </div>
    <div class="discover-toolbar loading" id="d-toolbar" aria-hidden="true" inert>
      <div class="chips" role="group">
        ${['all', 'new', 'missing', 'liked'].map(k => `<button type="button" class="chip" data-filter="${k}" aria-pressed="${k === 'all'}">${esc(t(`disc.filter${k[0].toUpperCase()}${k.slice(1)}`))}</button>`).join('')}
      </div>
      <div class="row" style="gap:10px">
        <label class="adventure-row" title="${esc(t('adv.label'))}"><small>${esc(t('adv.safe'))}</small><input id="d-adv" type="range" min="0" max="100" value="50" aria-label="${esc(t('adv.label'))}"><small>${esc(t('adv.bold'))}</small></label>
        <select id="d-sort" aria-label="Sort">
          <option value="match">${esc(t('disc.sortMatch'))}</option>
          <option value="name">${esc(t('disc.sortName'))}</option>
        </select>
      </div>
    </div>
    <div id="d-body">${skeletonCards(4)}</div>
    <div id="d-extras" style="display:grid;gap:16px"></div>`;

  const vibes = [t('disc.vibe1'), t('disc.vibe2'), t('disc.vibe3'), t('disc.vibe4')];
  $('#d-chips').innerHTML = vibes.map((v, i) => `<button type="button" class="chip" data-vibe="${i}">${esc(v)}</button>`).join('');
  $('#d-chips').onclick = (e) => {
    const b = e.target.closest('[data-vibe]');
    if (!b) return;
    $('#d-vibe').value = vibes[Number(b.dataset.vibe)];
    $('#d-form').requestSubmit();
  };

  $('#d-vibe').addEventListener('keydown', (e) => {
    if (e.key === 'Enter') {
      e.preventDefault();
      if (e.isComposing || e.keyCode === 229) return;
      $('#d-form').requestSubmit();
    }
  });

  $('#d-form').onsubmit = (e) => {
    e.preventDefault();
    const textQuery = $('#d-vibe').value.trim() || null;
    busy($('#d-run'), async () => {
      await apiPost('/api/discovery/run', { trigger: 'manual', textQuery });
      toast(t('disc.startedToast'));
      setRunning(true);
      clearTimeout(poll);
      poll = setTimeout(loadDiscover, 3500);
    });
  };

  root.addEventListener('click', onClick);
  $('#d-sort').addEventListener('change', (e) => { sortMode = e.target.value; render(); });
  $('#d-adv').addEventListener('input', (e) => { advValue = Number(e.target.value); render(); });
}

function setRunning(on) {
  $('#d-running').hidden = !on;
  $('#d-run').disabled = on;
}

export async function loadDiscover() {
  clearTimeout(poll);
  try {
    const [recs, run] = await Promise.all([
      apiGet('/api/discovery/recommendations?limit=60'),
      apiGet('/api/discovery/run-status').catch(() => null),
    ]);
    items = Array.isArray(recs) ? recs : (recs?.items || recs?.recommendations || []);
    status = run;
    const isRunning = run?.status === 'running';
    setRunning(isRunning);
    $('#d-meta').innerHTML = [
      run?.itemCount ? `<span class="pill accent">${esc(t('disc.countPill', { n: run.itemCount }))}</span>` : '',
      run?.createdAt ? `<span class="pill">${esc(t('disc.updatedPill', { when: when(run.createdAt) }))}</span>` : '',
    ].filter(Boolean).join('');
    render();
    loadExtras();
    if (isRunning) poll = setTimeout(loadDiscover, 4000);
  } catch (e) {
    $('#d-body').innerHTML = problem(e);
  }
}

async function loadExtras() {
  const box = $('#d-extras');
  if (!box) return;
  const [concertsRes, newsRes] = await Promise.all([
    apiGet('/api/discover/concerts').catch(() => null),
    apiGet('/api/discover/news').catch(() => null),
  ]);
  const parts = [];
  if (concertsRes?.configured && concertsRes.concerts?.length) {
    parts.push(`<section class="card"><h2>${esc(t('disc.concerts'))} · ${esc(concertsRes.city)}</h2>
      <div class="concert-list">${concertsRes.concerts.map((c, i) => `<div class="act-row">
        <div><b>${esc(c.artist)} — ${esc(c.title)}</b><small>${esc(c.date)} · ${esc(c.city)}</small></div>
        <button type="button" class="btn sm" data-ics="${i}">${esc(t('disc.ics'))}</button>
      </div>`).join('')}</div></section>`);
  }
  if (newsRes?.enabled && newsRes.items?.length) {
    const shown = newsOnlyForYou ? newsRes.items.filter(x => x.for_you) : newsRes.items;
    const list = shown.length ? shown : newsRes.items;
    parts.push(`<section class="card">
      <div class="row between"><h2>${esc(t('disc.news'))}</h2>
        <div class="segments"><button type="button" data-nfilt="you" aria-pressed="${newsOnlyForYou}">${esc(t('disc.newsForYou'))}</button><button type="button" data-nfilt="all" aria-pressed="${!newsOnlyForYou}">${esc(t('disc.newsAll'))}</button></div>
      </div>
      <ul class="news-list${foldClass('news', Math.min(12, list.length), 6)}">${list.slice(0, 12).map(n => { const href = safeHttpUrl(n.url); return `<li>${href ? `<a href="${esc(href)}" target="_blank" rel="noopener noreferrer">${esc(plain(n.title))}</a>` : `<span>${esc(plain(n.title))}</span>`}<small>${esc(n.source)}${n.artist ? ` · ✦ ${esc(n.artist)}` : ''}</small></li>`; }).join('')}</ul>${foldMore('news', Math.min(12, list.length), 6)}
    </section>`);
  }
  box.innerHTML = parts.join('');
  box.onclick = (e) => {
    const nf = e.target.closest('[data-nfilt]');
    if (nf) { newsOnlyForYou = nf.dataset.nfilt === 'you'; loadExtras(); return; }
    const ic = e.target.closest('[data-ics]');
    if (ic && concertsRes?.concerts) {
      const c = concertsRes.concerts[Number(ic.dataset.ics)];
      const icsEsc = (v) => String(v ?? '').replace(/[\r\n]+/g, ' ').replace(/\\/g, '\\\\').replace(/;/g, '\\;').replace(/,/g, '\\,');
      const dt = String(c.date || '').replace(/[^0-9]/g, '');
      const ics = `BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\nSUMMARY:${icsEsc(c.artist)} - ${icsEsc(c.title)}\r\nDTSTART;VALUE=DATE:${dt}\r\nLOCATION:${icsEsc(c.city)}\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n`;
      const a = document.createElement('a');
      const blobURL = URL.createObjectURL(new Blob([ics], { type: 'text/calendar' }));
      a.href = blobURL;
      a.download = `${String(c.artist || 'concert').replace(/[^a-zA-Z0-9_-]+/g, '-')}-${dt}.ics`;
      a.click();
      setTimeout(() => URL.revokeObjectURL(blobURL), 5000);
    }
  };
}

function render() {
  const active = items.filter(it => it.status !== 'rejected');
  const bar = $('#d-toolbar');
  bar.hidden = !active.length;
  bar.classList.remove('loading');
  bar.removeAttribute('aria-hidden');
  bar.removeAttribute('inert');
  if (!active.length) {
    $('#d-body').innerHTML = `<div class="card"><div class="empty-cta"><p class="empty">${esc(t('disc.empty'))}</p><button type="button" class="btn primary sm" data-disc-start>${esc(t('disc.scan'))}</button></div></div>`;
    $('[data-disc-start]', $('#d-body'))?.addEventListener('click', () => $('#d-run')?.click());
    return;
  }
  const advNorm = advValue / 100;
  const sortFn = sortMode === 'name'
    ? (a, b) => String(a.album || a.artist || '').localeCompare(String(b.album || b.artist || ''))
    : (a, b) => {
      // Lower adventurousness boosts familiar/high-match scores; higher boosts bold lower-match deep cuts.
      const sa = Number(a.score || 0), sb = Number(b.score || 0);
      const wa = advNorm > 0.5 ? sa * (1 - (advNorm - 0.5)) + (1 - sa) * (advNorm - 0.5) * 0.6 : sa;
      const wb = advNorm > 0.5 ? sb * (1 - (advNorm - 0.5)) + (1 - sb) * (advNorm - 0.5) * 0.6 : sb;
      return wb - wa;
    };
  const isNew = (it) => it.section === 'new' || it.section === 'newArtists' || (!it.section && it.kind === 'artist');
  const isMissing = (it) => it.section === 'missing' || it.section === 'missingAlbums' || (!it.section && it.kind === 'album');
  let filtered = active;
  if (filterMode === 'new') filtered = active.filter(isNew);
  else if (filterMode === 'missing') filtered = active.filter(isMissing);
  else if (filterMode === 'liked') filtered = active.filter(it => it.status === 'accepted');

  $$('#d-toolbar [data-filter]', root).forEach(b => b.setAttribute('aria-pressed', String(b.dataset.filter === filterMode)));

  if (!filtered.length) {
    $('#d-body').innerHTML = `<div class="card">${empty(t('common.nothingFound'))}</div>`;
    return;
  }
  const newArtists = filtered.filter(isNew).sort(sortFn);
  const missingAlbums = filtered.filter(isMissing).sort(sortFn);
  const shown = new Set([...newArtists, ...missingAlbums]);
  const rest = filtered.filter(it => !shown.has(it));
  const newList = rest.length ? [...newArtists, ...rest] : newArtists;
  $('#d-body').innerHTML = [
    newList.length ? group('new', t('disc.newArtists'), t('disc.newArtistsSub'), newList) : '',
    missingAlbums.length ? group('missing', t('disc.missingAlbums'), t('disc.missingAlbumsSub'), missingAlbums) : '',
  ].filter(Boolean).join('');
  syncPreviewButtons();
}

/// Feeds send titles with their HTML codes still in them (&#8217;).
const plain = (s) => new DOMParser().parseFromString(String(s || ''), 'text/html').body.textContent;

function group(key, title, sub, list) {
  return `<section class="panel-group" style="display:grid;gap:14px">
    <div class="section-head">
      <div class="sec-title"><h2>${esc(title)}</h2><span class="pill accent">${list.length}</span></div>
      <small>${esc(sub)}</small>
    </div>
    <div class="discover-grid${foldClass(`disc-${key}`, list.length, 6)}">${list.map(card).join('')}</div>${foldMore(`disc-${key}`, list.length, 6)}
  </section>`;
}

function card(it) {
  const title = it.kind === 'album' && it.album ? it.album : it.artist;
  const sub = it.kind === 'album' && it.album
    ? [it.artist, it.year].filter(Boolean).join(' · ')
    : [t('disc.newArtistType'), it.album || ''].filter(Boolean).join(' · ');
  const genres = (it.genres || []).slice(0, 3);
  const imgUrl = safeHttpUrl(it.imageURL);
  const art = imgUrl
    ? `<span class="cover big monogram" data-initials="${esc(initials(it.artist))}"><img loading="lazy" alt="" src="${esc(imgUrl)}"></span>`
    : `<span class="cover big monogram" data-initials="${esc(initials(it.artist))}"></span>`;
  const accepted = it.status === 'accepted';
  const scorePct = typeof it.score === 'number' && it.score > 0 ? Math.round(it.score * 100) : null;
  return `<article class="discover-card${accepted ? ' accepted' : ''}" data-id="${it.id}">
    <div class="discover-card-top">
      <div class="discover-art">
        ${art}
        <button type="button" class="discover-preview" data-preview="${it.id}" aria-label="${esc(t('disc.previewAria', { name: title }))}">
          <svg class="ring-prog" viewBox="0 0 44 44" aria-hidden="true"><circle cx="22" cy="22" r="20" stroke-dasharray="${CIRC.toFixed(1)}" stroke-dashoffset="${CIRC.toFixed(1)}"></circle></svg>
          <span class="prev-ico">${PLAY_SVG}</span>
        </button>
      </div>
      <div class="discover-info">
        <button type="button" class="artist-link" data-open-artist="${esc(it.artist)}"><b title="${esc(title)}">${esc(title)}</b></button>
        <small class="sub">${esc(sub || t('disc.aiPick'))}</small>
        ${it.explanation ? `<p class="why">${esc(it.explanation)}</p>` : ''}
        ${genres.length ? `<div class="discover-genres">${genres.map(g => `<span class="pill">${esc(g)}</span>`).join('')}</div>` : ''}
      </div>
    </div>
    <div class="discover-actions">
      <div class="row" style="gap:6px">
        ${scorePct != null ? `<span class="pill accent">${scorePct}% ${esc(t('disc.match'))}</span>` : ''}
        ${accepted ? `<span class="pill ok">${esc(t('disc.savedBadge'))}</span>` : ''}
        ${it.available === false ? `<span class="pill" title="${esc(t('disc.notInLibrary'))}">${esc(t('disc.notInLibrary'))}</span>` : ''}
      </div>
      <div class="discover-vote">
        <button type="button" class="vote-btn" data-wishlist="${it.id}" title="SoulSync">${esc(t('ss.wishlist'))}</button>
        ${accepted ? `<button type="button" class="vote-btn" data-similar="${esc(it.artist)}" title="${esc(t('disc.findSimilar'))}" aria-label="${esc(t('disc.findSimilar'))}">✦</button>` : ''}
        <button type="button" class="vote-btn up${accepted ? ' on' : ''}" data-accept="${it.id}" aria-pressed="${accepted}" aria-label="${esc(t('disc.likeAria', { name: title }))}">${THUMB_UP}</button>
        <button type="button" class="vote-btn down" data-reject="${it.id}" aria-label="${esc(t('disc.skipAria', { name: title }))}">${THUMB_DOWN}</button>
      </div>
    </div>
  </article>`;
}

function onClick(e) {
  const artBtn = e.target.closest('[data-open-artist]');
  if (artBtn) { openArtistModal(artBtn.dataset.openArtist); return; }
  const wl = e.target.closest('[data-wishlist]');
  if (wl) {
    const it = items.find(x => x.id === Number(wl.dataset.wishlist));
    if (it) busy(wl, async () => {
      await apiPost('/api/soulsync/wishlist', { artist: it.artist, album: it.album || '', kind: it.kind || 'album' });
      wl.textContent = t('ss.wishlisted');
      wl.disabled = true;
      toast(t('ss.wishlistToast'));
    });
    return;
  }
  const filt = e.target.closest('[data-filter]');
  if (filt) { filterMode = filt.dataset.filter; render(); return; }
  const sim = e.target.closest('[data-similar]');
  if (sim) { searchSound(sim.dataset.similar); return; }
  const prev = e.target.closest('[data-preview]');
  if (prev) { togglePreview(Number(prev.dataset.preview), prev); return; }
  const acc = e.target.closest('[data-accept]');
  if (acc) {
    const id = Number(acc.dataset.accept);
    busy(acc, async () => {
      await apiPost('/api/discovery/accept', { itemID: id });
      const it = items.find(x => x.id === id);
      if (it) it.status = 'accepted';
      toast(t('disc.acceptedToast'));
      render();
    });
    return;
  }
  const rej = e.target.closest('[data-reject]');
  if (rej) {
    const id = Number(rej.dataset.reject);
    busy(rej, async () => {
      await apiPost('/api/discovery/reject', { itemID: id, permanent: false });
      const it = items.find(x => x.id === id);
      if (it) it.status = 'rejected';
      toast(t('disc.rejectedToast'));
      render();
    });
  }
}

function syncPreviewBar() {
  const bar = $('#preview-bar');
  if (!bar) return;
  if (playingID == null || !playState) { bar.hidden = true; bar.innerHTML = ''; return; }
  bar.hidden = false;
  if (!bar.querySelector('[data-stop-preview]')) {
    bar.innerHTML = `<span class="ai-eq" aria-hidden="true"><i></i><i></i><i></i><i></i></span>
      <span class="preview-bar-title"></span>
      <button type="button" class="btn sm ghost" data-stop-preview>${esc(t('disc.stopPreview'))}</button>
      <span class="preview-bar-prog"><i style="width:0%"></i></span>`;
    bar.querySelector('[data-stop-preview]').onclick = stopPreview;
  }
  bar.querySelector('.preview-bar-title').textContent = playingTitle || 'Preview';
  bar.querySelector('.preview-bar-prog i').style.width = `${Math.round(playPct * 100)}%`;
}

function syncPreviewButtons() {
  $$('[data-preview]', root).forEach(btn => {
    const id = Number(btn.dataset.preview);
    const active = id === playingID && playState;
    $('.prev-ico', btn).innerHTML = active ? PAUSE_SVG : PLAY_SVG;
    const c = $('.ring-prog circle', btn);
    if (c) c.setAttribute('stroke-dashoffset', (CIRC * (1 - (active ? playPct : 0))).toFixed(1));
  });
  syncPreviewBar();
}

function stopPreview() {
  if (audio) audio.pause();
  playingID = null; playingTitle = ''; playPct = 0; playState = '';
  syncPreviewButtons();
}

document.addEventListener('device-play', () => { if (playState) stopPreview(); });

function ensurePreviewAudio() {
  if (!audio) {
    audio = new Audio();
    audio.addEventListener('timeupdate', () => {
      if (!audio.duration || playingID == null) return;
      playPct = Math.min(1, audio.currentTime / audio.duration);
      syncPreviewButtons();
    });
    audio.addEventListener('ended', stopPreview);
    audio.addEventListener('error', () => { stopPreview(); toast(t('disc.noPreview'), { bad: true }); });
  }
  return audio;
}

/// iOS Safari only unlocks <audio> inside the synchronous tap handler (before any await).
function unlockPreviewAudio(a) {
  const wav = new Uint8Array(46);
  const view = new DataView(wav.buffer);
  const text = (pos, s) => [...s].forEach((c, i) => { wav[pos + i] = c.charCodeAt(0); });
  text(0, 'RIFF'); view.setUint32(4, 38, true); text(8, 'WAVEfmt '); view.setUint32(16, 16, true);
  view.setUint16(20, 1, true); view.setUint16(22, 1, true); view.setUint32(24, 8000, true); view.setUint32(28, 16000, true);
  view.setUint16(32, 2, true); view.setUint16(34, 16, true); text(36, 'data'); view.setUint32(40, 2, true);
  const blobUrl = URL.createObjectURL(new Blob([wav], { type: 'audio/wav' }));
  a.src = blobUrl;
  a.play().catch(() => {}).finally(() => setTimeout(() => URL.revokeObjectURL(blobUrl), 2000));
}

async function togglePreview(id, btn) {
  if (playingID === id && playState) { stopPreview(); return; }
  stopPreview();
  pauseDevice();
  const a = ensurePreviewAudio();
  unlockPreviewAudio(a);
  playingID = id; playingTitle = items.find(x => x.id === id)?.artist || 'Preview'; playState = 'loading'; playPct = 0;
  syncPreviewButtons();
  try {
    const frag = await apiGet(`/api/discovery/fragment?id=${encodeURIComponent(id)}`);
    if (playingID !== id) return;
    if (!frag?.url) throw new Error(t('disc.noPreview'));
    a.src = frag.url;
    playState = 'playing';
    playingTitle = frag.title || playingTitle;
    await a.play();
    syncPreviewButtons();
    if (frag.title) toast(`♪ ${frag.title}`);
  } catch (err) {
    stopPreview();
    toast(err.message || t('disc.noPreview'), { bad: true });
  }
}
