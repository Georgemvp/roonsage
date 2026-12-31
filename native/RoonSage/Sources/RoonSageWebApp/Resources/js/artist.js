import { apiGet, apiPost, apiDelete } from './api.js';
import { t, lang } from './i18n.js';
import { play, playAlbum, canPlay } from './roon.js';
import { promptAndRun } from './mixes.js';
import { searchSound, searchTheme } from './search.js';
import { openEnrichment } from './enrichment.js';
import { $, esc, num, toast, failed, busy, loading, cover, openSheet, closeSheet, when } from './ui.js';

// MARK: Rich Artist Modal ("Jij & deze artiest")

export async function openArtistModal(name) {
  const clean = String(name || '').trim();
  if (!clean) return;
  const d = openSheet(`<div class="artist-modal"><h3>${esc(clean)}</h3>${loading()}</div>`);
  try {
    const p = await apiGet(`/api/artist/profile?name=${encodeURIComponent(clean)}&lang=${lang()}`);
    const enr = p.enrichment || {};
    const months = p.months || [];
    const maxM = Math.max(1, ...months.map(m => m.plays || 0));
    const metaPills = [
      enr.country || enr.area || '',
      enr.begin_year ? `${enr.begin_year}${enr.end_year ? `–${enr.end_year}` : '–'}` : '',
      enr.deezer_fans ? `${num(enr.deezer_fans)} fans` : (enr.lastfm_listeners ? `${num(enr.lastfm_listeners)} listeners` : ''),
    ].filter(Boolean);
    const fullBio = typeof enr.bio === 'string' && enr.bio.length > 20 ? enr.bio : '';
    const bioShort = fullBio.length > 680 ? fullBio.slice(0, 680) : fullBio;
    const members = Array.isArray(enr.members) ? enr.members.slice(0, 8) : [];
    const similar = Array.isArray(enr.similar) ? enr.similar.slice(0, 8).map(s => typeof s === 'string' ? s : (s?.name || '')).filter(Boolean) : [];
    const themes = Array.isArray(p.lyric_themes) ? p.lyric_themes.slice(0, 6) : [];
    const conns = Array.isArray(p.cross_connections) ? p.cross_connections.slice(0, 3) : [];
    const excluded = Boolean(p.taste_excluded);
    const connLabel = (k) => {
      if (k === 'studio') return t('artist.connStudio');
      if (k === 'mixer') return t('artist.connMixer');
      return t('artist.connProducer');
    };

    d.innerHTML = `<div class="sheet-body artist-modal">
      <div class="sheet-head">
        ${cover(p.art_key, 'big circle', p.name)}
        <div style="display:grid;gap:6px">
          <h2>${esc(p.name)}</h2>
          ${metaPills.length ? `<div class="row" style="gap:6px">${metaPills.map(m => `<span class="pill">${esc(m)}</span>`).join('')}</div>` : ''}
          <div class="row" style="gap:8px;margin-top:4px">
            <button type="button" class="btn primary sm" data-am="mix">✦ ${esc(t('artist.mixBtn', { name: p.name }))}</button>
            <button type="button" class="btn sm${excluded ? ' danger' : ''}" data-am="excl" aria-pressed="${excluded}">${excluded ? '✓ ' : '⊘ '}${esc(t('artist.excludeTaste'))}</button>
            <button type="button" class="btn sm" data-am="facts">${esc(t('enr.browse'))}</button>
          </div>
        </div>
      </div>

      <section class="artist-stats">
        <h3>${esc(t('artist.youAnd'))}</h3>
        <div class="artist-kpi-row">
          <div><span class="kpi-label">${esc(t('artist.plays'))}</span><b>${num(p.total_plays || 0)}</b></div>
          <div><span class="kpi-label">${esc(t('artist.rank'))}</span><b>${p.rank ? `#${num(p.rank)}` : '—'}</b></div>
          <div><span class="kpi-label">${esc(t('artist.first'))}</span><b>${p.first_played ? esc(String(p.first_played).slice(0, 10)) : '—'}</b></div>
          <div><span class="kpi-label">${esc(t('artist.last'))}</span><b>${p.last_played ? esc(String(p.last_played).slice(0, 10)) : '—'}</b></div>
        </div>
        ${months.some(m => m.plays > 0) ? `<div class="artist-months" aria-label="12 months">${months.map(m => `<i title="${esc(m.month)}: ${m.plays}" style="height:${m.plays ? Math.max(10, Math.round((m.plays / maxM) * 100)) : 4}%"></i>`).join('')}</div>` : ''}
      </section>
      <div id="am-story" data-artist="${esc(p.name)}"></div>

      ${p.top_tracks?.length ? `<section class="artist-sec">
        <h3>${esc(t('artist.topTracks'))}</h3>
        <ul class="artist-top-list">${p.top_tracks.map((tr, i) => `<li>
          <span class="mono muted">${i + 1}</span>
          <span class="artist-tr-title">${esc(tr.title)}<small>${esc(tr.album || '')}</small></span>
          <span class="mono muted">${num(tr.plays)}×</span>
          ${tr.rating_key && canPlay() ? `<button type="button" class="icon-btn" data-play-tr="${i}" aria-label="Play">▶</button>` : ''}
        </li>`).join('')}</ul>
      </section>` : ''}

      ${p.albums?.length ? `<section class="artist-sec">
        <h3>${esc(t('artist.ownedAlbums'))}</h3>
        <div class="search-album-strip">${p.albums.slice(0, 6).map((al, i) => `<button type="button" class="search-album-btn" data-play-al="${i}">${cover(al.album_key, '', p.name)}<span><b>${esc(al.album)}</b><small>${esc([al.year, `${al.track_count} tracks`].filter(Boolean).join(' · '))}</small></span></button>`).join('')}</div>
      </section>` : ''}

      ${p.missing_albums?.length ? `<section class="artist-sec">
        <h3>${esc(t('artist.missingAlbums'))}</h3>
        <div class="search-album-strip">${p.missing_albums.slice(0, 4).map((al, i) => `<div class="search-album-btn"><span><b>${esc(al.album)}</b><small>${esc(al.year || '')}</small></span><button type="button" class="btn sm" data-wish-al="${i}">${esc(t('ss.wishlist'))}</button></div>`).join('')}</div>
      </section>` : ''}

      ${conns.length ? `<section class="artist-sec">
        <h3>${esc(t('artist.connections'))}</h3>
        <div class="artist-conn-list">${conns.map(c => `<div class="artist-conn-row">
          <span class="artist-conn-meta">${esc(connLabel(c.kind))} <b>${esc(c.name)}</b></span>
          <div class="chips">${(c.artists || []).map(a => `<button type="button" class="chip" data-sim-art="${esc(a)}">${esc(a)}</button>`).join('')}</div>
        </div>`).join('')}</div>
      </section>` : ''}

      ${themes.length ? `<section class="artist-sec">
        <h3>${esc(t('artist.lyricThemes'))}${p.lyric_mood ? ` <span class="pill">${esc(p.lyric_mood)}</span>` : ''}</h3>
        <div class="chips">${themes.map(th => `<button type="button" class="chip theme-chip" data-theme-q="${esc(th.theme)}">✦ ${esc(th.theme)} <small class="muted">${num(th.count)}</small></button>`).join('')}</div>
      </section>` : ''}

      ${fullBio ? `<section class="artist-sec"><h3>${esc(t('artist.bio'))}${enr.bio_translated ? ' <span class="ai-source-tag">✦ Apple Intelligence</span>' : ''}</h3>${fullBio.length > 680 ? `<p class="muted" style="font-size:13px">${esc(bioShort)}…</p><details class="artist-bio-more"><summary>${esc(t('artist.readMore'))}</summary><p class="muted" style="font-size:13px;margin-top:6px">${esc(fullBio)}</p></details>` : `<p class="muted" style="font-size:13px">${esc(fullBio)}</p>`}</section>` : ''}
      ${members.length ? `<section class="artist-sec"><h3>${esc(t('artist.members'))}</h3><div class="chips">${members.map(m => `<span class="chip still">${esc(typeof m === 'string' ? m : (m.name || ''))}</span>`).join('')}</div></section>` : ''}
      ${similar.length ? `<section class="artist-sec"><h3>${esc(t('artist.similar'))}</h3><div class="chips">${similar.map(s => `<button type="button" class="chip" data-sim-art="${esc(s)}">${esc(s)}</button>`).join('')}</div></section>` : ''}
      <button type="button" class="btn" data-close>${esc(t('common.close'))}</button>
    </div>`;

    const storySlot = $('#am-story', d);
    if (storySlot) {
      apiGet(`/api/artist/story?name=${encodeURIComponent(p.name)}&lang=${lang()}`).then((st) => {
        if (!d.isConnected || $('#am-story', d)?.dataset.artist !== p.name || !st?.available) return;
        storySlot.innerHTML = `<article class="artist-ai-portrait reveal-card">
          <div class="row between" style="gap:8px;flex-wrap:wrap">
            <b class="artist-ai-tagline">${esc(st.tagline || t('artist.youAnd'))}</b>
            <span class="ai-source-tag">✦ ${esc(st.source || 'Apple Intelligence')}</span>
          </div>
          <p>${esc(st.portrait || '')}</p>
        </article>`;
      }).catch(() => {});
    }

    d.onclick = (e) => {
      if (e.target.closest('[data-close]')) { closeSheet(); return; }
      const thBtn = e.target.closest('[data-theme-q]');
      if (thBtn) { closeSheet(); searchTheme(thBtn.dataset.themeQ); return; }
      const sim = e.target.closest('[data-sim-art]');
      if (sim) { openArtistModal(sim.dataset.simArt); return; }
      const ptr = e.target.closest('[data-play-tr]');
      if (ptr) {
        const tr = p.top_tracks[Number(ptr.dataset.playTr)];
        if (tr?.rating_key) busy(ptr, () => play({ title: tr.title, track_keys: [tr.rating_key] }));
        return;
      }
      const pal = e.target.closest('[data-play-al]');
      if (pal) {
        const al = p.albums[Number(pal.dataset.playAl)];
        if (al) busy(pal, () => playAlbum(p.name, al.album));
        return;
      }
      const wal = e.target.closest('[data-wish-al]');
      if (wal) {
        const al = p.missing_albums[Number(wal.dataset.wishAl)];
        if (al) busy(wal, async () => {
          await apiPost('/api/soulsync/wishlist', { artist: p.name, album: al.album, kind: 'album' });
          wal.textContent = t('ss.wishlisted');
          wal.disabled = true;
          toast(t('ss.wishlistToast'));
        });
        return;
      }
      const act = e.target.closest('[data-am]')?.dataset.am;
      if (act === 'mix') {
        closeSheet();
        location.hash = '#maken';
        promptAndRun(`A rich mix centered around ${p.name}`);
      } else if (act === 'facts') {
        openEnrichment({ kind: 'artist', artist: p.name, art_key: p.art_key });
      } else if (act === 'excl') {
        const btn = e.target.closest('[data-am]');
        busy(btn, async () => {
          const isExcl = btn.getAttribute('aria-pressed') === 'true';
          if (isExcl) {
            const list = await apiGet('/api/taste/exclusions');
            const hit = (list.exclusions || []).find(x => x.kind === 'artist' && x.label.toLowerCase() === p.name.toLowerCase());
            if (hit) await apiDelete(`/api/taste/exclusions/${encodeURIComponent(hit.id)}`);
            btn.setAttribute('aria-pressed', 'false');
            btn.classList.remove('danger');
            btn.textContent = `⊘ ${t('artist.excludeTaste')}`;
            toast(t('artist.includedToast', { name: p.name }));
          } else {
            await apiPost('/api/taste/exclusions', { kind: 'artist', value: p.name, label: p.name });
            btn.setAttribute('aria-pressed', 'true');
            btn.classList.add('danger');
            btn.textContent = `✓ ${t('artist.excludeTaste')}`;
            toast(t('artist.excludedToast', { name: p.name }));
          }
        });
      }
    };
  } catch (err) {
    d.innerHTML = `<div class="sheet-body"><h3>${esc(clean)}</h3><p class="bad">${esc(err.message)}</p><button class="btn" data-close>${esc(t('common.close'))}</button></div>`;
  }
}

// MARK: Universal Music Link Resolver

export const looksLikeMusicURL = (s) => /^https?:\/\/(?:[\w.-]+\.)?(spotify\.com|music\.apple\.com|tidal\.com|qobuz\.com|deezer\.com|youtube\.com|youtu\.be|music\.youtube\.com|bandcamp\.com|soundcloud\.com|musicbrainz\.org|discogs\.com|song\.link|odesli\.co|album\.link)\//i.test(String(s || '').trim());

export async function resolveAndShowLink(url) {
  const d = openSheet(`<h3>${esc(t('link.title'))}</h3>${loading(t('link.checking'))}`);
  try {
    const res = await apiPost('/api/links/resolve', { url });
    const r = res.resolved || {};
    const label = [r.artist, r.title].filter(Boolean).join(' — ') || url;
    const matches = res.matched_tracks || [];
    d.innerHTML = `<div class="sheet-body">
      <h3>${esc(label)}</h3>
      <div class="row" style="gap:6px">
        <span class="pill">${esc(r.source || 'link')}</span>
        <span class="pill ${res.in_library ? 'ok' : 'warn'}">${esc(res.in_library ? t('link.inLibrary') : t('link.notInLibrary'))}</span>
      </div>
      <div class="row">
        ${matches[0]?.rating_key && canPlay() ? `<button type="button" class="btn primary sm" data-lnk="play">▶ ${esc(t('common.play'))}</button>` : ''}
        <button type="button" class="btn sm" data-lnk="mix">✦ ${esc(t('track.mixLike'))}</button>
        <button type="button" class="btn sm" data-lnk="sonic">≈ ${esc(t('nav.search'))}</button>
        ${!res.in_library && r.artist ? `<button type="button" class="btn sm" data-lnk="wish">${esc(t('ss.wishlist'))}</button>` : ''}
      </div>
      <button type="button" class="btn" data-close>${esc(t('common.close'))}</button>
    </div>`;
    d.onclick = (e) => {
      if (e.target.closest('[data-close]')) { closeSheet(); return; }
      const act = e.target.closest('[data-lnk]')?.dataset.lnk;
      if (act === 'play' && matches[0]) busy(e.target, () => play({ title: matches[0].title, track_keys: [matches[0].rating_key] }));
      else if (act === 'mix') { closeSheet(); location.hash = '#maken'; promptAndRun(`Music like ${label}`); }
      else if (act === 'sonic') { closeSheet(); searchSound(label); }
      else if (act === 'wish') busy(e.target, async () => {
        await apiPost('/api/soulsync/wishlist', { artist: r.artist, title: r.title, album: r.album || '', kind: r.kind || 'track' });
        toast(t('ss.wishlistToast'));
      });
    };
  } catch (err) {
    d.innerHTML = `<div class="sheet-body"><h3>${esc(t('link.title'))}</h3><p class="bad">${esc(err.message)}</p><button class="btn" data-close>${esc(t('common.close'))}</button></div>`;
  }
}

// MARK: Global Activity Drawer & Provider Outage Pauses

/// A task or status the server added later is shown under its own name.
const known = (key, fallback) => { const text = t(key); return text === key ? fallback : text; };

export function initActivityDrawer() {
  const btn = $('#activity-btn');
  const drawer = $('#activity-drawer');
  const dot = $('#activity-dot');
  if (!btn || !drawer) return;
  let timer = null;

  const render = async () => {
    try {
      const data = await apiGet('/api/activity');
      const tasks = data.tasks || [];
      const provs = data.providers || [];
      const paused = provs.filter(p => !p.available);
      const anyBusy = Boolean(data.enrichment?.running || tasks.some(x => x.running));
      if (dot) dot.hidden = !anyBusy && !paused.length;
      if (drawer.hidden) return;
      drawer.innerHTML = `
        <div class="act-head"><strong>${esc(t('act.title'))}</strong><button type="button" class="icon-btn" id="act-close" aria-label="${esc(t('common.close'))}">×</button></div>
        <div class="act-body">
          <section class="act-sec">
            <h4>${esc(t('act.providers'))}</h4>
            ${paused.length ? paused.map(p => `<div class="act-row warn">
              <div><b>${esc(p.provider)}</b><small>${esc(t('act.pausedUntil', { time: when(p.disabled_until) || p.disabled_until || '' }))}</small></div>
              <button type="button" class="btn sm" data-resume="${esc(p.provider)}">${esc(t('act.resume'))}</button>
            </div>`).join('') : `<p class="muted" style="font-size:12.5px">${esc(t('act.allHealthy'))}</p>`}
          </section>
          <section class="act-sec">
            <h4>${esc(t('act.tasks'))}</h4>
            ${tasks.length ? tasks.map(tk => `<div class="act-row${tk.running ? ' running' : ''}">
              <div><b>${esc(known(`act.task.${tk.name}`, tk.name))}</b><small>${esc(tk.running ? `● ${t('act.running')}` : [known(`act.status.${tk.last_status}`, tk.last_status), when(tk.last_run_at)].filter(Boolean).join(' · '))}</small></div>
              <button type="button" class="btn sm ghost" data-run-task="${esc(tk.name)}" ${tk.running ? 'disabled' : ''}>${esc(t('act.retry'))}</button>
            </div>`).join('') : `<p class="muted" style="font-size:12.5px">${esc(t('act.none'))}</p>`}
          </section>
          ${data.recent_runs?.length ? `<section class="act-sec">
            <h4>${esc(t('act.recentRuns'))}</h4>
            ${data.recent_runs.slice(0, 6).map(r => `<div class="act-row"><div><b>${esc(String(r.title))}</b><small>${esc(when(r.at))}</small></div><span class="pill ${r.ok ? 'ok' : 'bad'}">${r.ok ? 'OK' : 'ERR'}</span></div>`).join('')}
          </section>` : ''}
        </div>`;
      $('#act-close', drawer).onclick = close;
    } catch (e) {
      if (!drawer.hidden) drawer.innerHTML = `<div class="act-head"><strong>${esc(t('act.title'))}</strong><button type="button" class="icon-btn" id="act-close">×</button></div><p class="bad" style="padding:12px">${esc(e.message)}</p>`;
    }
  };

  const close = () => { drawer.hidden = true; btn.setAttribute('aria-expanded', 'false'); clearInterval(timer); timer = null; };
  btn.onclick = (e) => {
    e.stopPropagation();
    if (drawer.hidden) {
      drawer.hidden = false;
      btn.setAttribute('aria-expanded', 'true');
      render();
      timer = setInterval(render, 4000);
    } else close();
  };
  drawer.onclick = (e) => {
    const resBtn = e.target.closest('[data-resume]');
    if (resBtn) {
      busy(resBtn, async () => { await apiPost('/api/providers/resume', { provider: resBtn.dataset.resume }); toast(resBtn.dataset.resume); render(); });
      return;
    }
    const tkBtn = e.target.closest('[data-run-task]');
    if (tkBtn) {
      busy(tkBtn, async () => { await apiPost('/api/activity/retry', { task: tkBtn.dataset.runTask }); render(); });
    }
  };
  document.addEventListener('click', (e) => { if (!drawer.hidden && !drawer.contains(e.target) && !btn.contains(e.target)) close(); });
  document.addEventListener('keydown', (e) => { if (e.key === 'Escape' && !drawer.hidden) { close(); btn.focus(); } });
  render();
  setInterval(() => { if (!document.hidden && drawer.hidden) render(); }, 30000);
}
