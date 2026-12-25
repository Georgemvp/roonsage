import { apiGet, apiPost, toast } from './api.js';
import { getSelectedZoneId } from './roon.js';

function escapeHtml(s) {
  return String(s ?? '').replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
}

async function searchLibrary() {
  const q = document.getElementById('lib-search')?.value.trim() || '';
  const el = document.getElementById('lib-results');
  try {
    const rows = await apiGet(`/api/library/search?q=${encodeURIComponent(q)}&limit=50`);
    el.innerHTML = (rows || []).map(t => `
      <div class="track-row">
        <div class="track-main">
          <div class="track-title">${escapeHtml(t.artist)} — ${escapeHtml(t.title)}</div>
          <div class="track-sub">${escapeHtml(t.album || '')} · <code>${escapeHtml(t.rating_key)}</code></div>
        </div>
        <div class="track-pills">
          ${t.bpm ? `<span class="pill">${Math.round(t.bpm)} bpm</span>` : ''}
          ${t.camelot ? `<span class="pill gold">${escapeHtml(t.camelot)}</span>` : ''}
          <button class="btn" data-play-a="${escapeHtml(t.artist)}" data-play-t="${escapeHtml(t.title)}">Speel</button>
        </div>
      </div>`).join('') || '<div class="muted">Geen resultaten.</div>';

    el.querySelectorAll('[data-play-t]').forEach(btn => {
      btn.addEventListener('click', async () => {
        const z = getSelectedZoneId();
        if (!z) return toast('Kies eerst een Roon zone.');
        await apiPost('/api/roon/play-album', { zone_id: z, artist: btn.dataset.playA, title: btn.dataset.playT });
        toast(`Start ${btn.dataset.playT}`);
      });
    });
  } catch (e) { toast(e.message); }
}

export function initLibraryTab() {
  document.getElementById('btn-lib-search')?.addEventListener('click', searchLibrary);
  document.getElementById('lib-search')?.addEventListener('keydown', (e) => { if (e.key === 'Enter') searchLibrary(); });
  document.getElementById('btn-lib-sync')?.addEventListener('click', async () => {
    await apiPost('/api/library/sync');
    toast('Bibliotheek-sync gestart.');
  });
  apiGet('/api/library/stats/cached').then(s => {
    const el = document.getElementById('lib-stats');
    if (el) el.textContent = `${s.total_tracks || 0} tracks · ${(s.genres || []).length} topgenres · ${(s.moods || []).length} moods`;
  }).catch(() => {});
}
