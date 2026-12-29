import { apiGet, apiPost } from './api.js';
import { t } from './i18n.js';
import { $, $$, esc, toast, busy, loading, empty, problem, initials, when } from './ui.js';

const PLAY_SVG = '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M7 4.5v15l12.5-7.5z"/></svg>';
const PAUSE_SVG = '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M6.5 5h4v14h-4zM13.5 5h4v14h-4z"/></svg>';
const THUMB_UP = '<svg class="ico" viewBox="0 0 24 24" aria-hidden="true"><path d="M7 10.5V21H3.5V10.5zM7 11l4-8.2c1.6 0 2.8 1.2 2.8 2.8v4h5.3a2 2 0 0 1 2 2.3l-1.2 7.2a2 2 0 0 1-2 1.7H7"/></svg>';
const THUMB_DOWN = '<svg class="ico" viewBox="0 0 24 24" aria-hidden="true"><path d="M17 13.5V3h3.5v10.5zM17 13l-4 8.2c-1.6 0-2.8-1.2-2.8-2.8v-4H4.9a2 2 0 0 1-2-2.3l1.2-7.2a2 2 0 0 1 2-1.7H17"/></svg>';
const CIRC = 2 * Math.PI * 20;

let root, items = [], status = null, poll = null, audio = null;
let playingID = null, playPct = 0, playState = '';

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
          <div class="chips" id="d-chips"></div>
          <button class="btn primary" id="d-run">${esc(t('disc.findBtn'))}</button>
        </div>
      </form>
      <div id="d-running" class="ai-busy-line" role="status" hidden>
        <span class="ai-eq" aria-hidden="true"><i></i><i></i><i></i><i></i></span>
        <span>${esc(t('disc.running'))}</span>
      </div>
    </div>
    <div id="d-body">${loading()}</div>`;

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
    if (isRunning) poll = setTimeout(loadDiscover, 4000);
  } catch (e) {
    $('#d-body').innerHTML = problem(e);
  }
}

function render() {
  const active = items.filter(it => it.status !== 'rejected');
  if (!active.length) {
    $('#d-body').innerHTML = `<div class="card">${empty(t('disc.empty'))}</div>`;
    return;
  }
  const newArtists = active.filter(it => it.section === 'new' || it.section === 'newArtists' || (!it.section && it.kind === 'artist'));
  const missingAlbums = active.filter(it => it.section === 'missing' || it.section === 'missingAlbums' || (!it.section && it.kind === 'album'));
  const shown = new Set([...newArtists, ...missingAlbums]);
  const rest = active.filter(it => !shown.has(it));
  const newList = rest.length ? [...newArtists, ...rest] : newArtists;
  $('#d-body').innerHTML = [
    newList.length ? group(t('disc.newArtists'), t('disc.newArtistsSub'), newList) : '',
    missingAlbums.length ? group(t('disc.missingAlbums'), t('disc.missingAlbumsSub'), missingAlbums) : '',
  ].filter(Boolean).join('');
  syncPreviewButtons();
}

function group(title, sub, list) {
  return `<section class="panel-group" style="display:grid;gap:14px">
    <div class="section-head">
      <div class="sec-title"><h2>${esc(title)}</h2><span class="pill accent">${list.length}</span></div>
      <small>${esc(sub)}</small>
    </div>
    <div class="discover-grid">${list.map(card).join('')}</div>
  </section>`;
}

function card(it) {
  const title = it.kind === 'album' && it.album ? it.album : it.artist;
  const sub = it.kind === 'album' && it.album
    ? [it.artist, it.year].filter(Boolean).join(' · ')
    : (it.genres || []).slice(0, 2).join(', ');
  const genres = (it.genres || []).slice(0, 3);
  const art = it.imageURL
    ? `<span class="cover big monogram" data-initials="${esc(initials(it.artist))}"><img loading="lazy" alt="" src="${esc(it.imageURL)}"></span>`
    : `<span class="cover big monogram" data-initials="${esc(initials(it.artist))}"></span>`;
  const accepted = it.status === 'accepted';
  const scorePct = typeof it.score === 'number' && it.score > 0 ? Math.round(it.score * 100) : null;
  return `<article class="discover-card${accepted ? ' accepted' : ''}" data-id="${it.id}">
    <div class="discover-art">
      ${art}
      <button type="button" class="discover-preview" data-preview="${it.id}" aria-label="${esc(t('disc.previewAria', { name: title }))}">
        <svg class="ring-prog" viewBox="0 0 44 44" aria-hidden="true"><circle cx="22" cy="22" r="20" stroke-dasharray="${CIRC.toFixed(1)}" stroke-dashoffset="${CIRC.toFixed(1)}"></circle></svg>
        <span class="prev-ico">${PLAY_SVG}</span>
      </button>
    </div>
    <b title="${esc(title)}">${esc(title)}</b>
    <small class="sub">${esc(sub || t('disc.aiPick'))}</small>
    ${it.explanation ? `<p class="why">${esc(it.explanation)}</p>` : ''}
    ${genres.length ? `<div class="discover-genres">${genres.map(g => `<span class="pill">${esc(g)}</span>`).join('')}</div>` : ''}
    <div class="discover-actions">
      ${scorePct != null ? `<span class="pill accent">${scorePct}% ${esc(t('disc.match'))}</span>` : '<span></span>'}
      <div class="discover-vote">
        <button type="button" class="vote-btn up${accepted ? ' on' : ''}" data-accept="${it.id}" aria-pressed="${accepted}" aria-label="${esc(t('disc.likeAria', { name: title }))}">${THUMB_UP}</button>
        <button type="button" class="vote-btn down" data-reject="${it.id}" aria-label="${esc(t('disc.skipAria', { name: title }))}">${THUMB_DOWN}</button>
      </div>
    </div>
  </article>`;
}

function onClick(e) {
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

function syncPreviewButtons() {
  $$('[data-preview]', root).forEach(btn => {
    const id = Number(btn.dataset.preview);
    const active = id === playingID && playState;
    $('.prev-ico', btn).innerHTML = active ? PAUSE_SVG : PLAY_SVG;
    const c = $('.ring-prog circle', btn);
    if (c) c.setAttribute('stroke-dashoffset', (CIRC * (1 - (active ? playPct : 0))).toFixed(1));
  });
}

function stopPreview() {
  if (audio) audio.pause();
  playingID = null; playPct = 0; playState = '';
  syncPreviewButtons();
}

async function togglePreview(id, btn) {
  if (playingID === id && playState) { stopPreview(); return; }
  stopPreview();
  playingID = id; playState = 'loading'; playPct = 0;
  syncPreviewButtons();
  try {
    const frag = await apiGet(`/api/discovery/fragment?id=${encodeURIComponent(id)}`);
    if (!frag?.url) throw new Error(t('disc.noPreview'));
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
    audio.src = frag.url;
    playState = 'playing';
    await audio.play();
    syncPreviewButtons();
    if (frag.title) toast(`♪ ${frag.title}`);
  } catch (err) {
    stopPreview();
    toast(err.message || t('disc.noPreview'), { bad: true });
  }
}
