import { apiGet, apiPost, toast } from './api.js';

function escapeHtml(s) {
  return String(s ?? '').replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
}

function renderList(elId, tracks) {
  const el = document.getElementById(elId);
  if (!el) return;
  el.innerHTML = (tracks || []).map((t, i) => `
    <div class="track-row">
      <div class="track-main">
        <div class="track-title">${i + 1}. ${escapeHtml(t.artist)} — ${escapeHtml(t.title)}</div>
      </div>
      <div class="track-pills">
        ${t.bpm ? `<span class="pill">${Math.round(t.bpm)} bpm</span>` : ''}
        ${t.camelot ? `<span class="pill gold">${escapeHtml(t.camelot)}</span>` : ''}
      </div>
    </div>`).join('') || '<div class="muted">Geen suggesties gevonden.</div>';
}

export function initDJTab() {
  document.getElementById('btn-dj-set')?.addEventListener('click', async () => {
    const seed = document.getElementById('dj-seed').value.trim() || null;
    const count = Number(document.getElementById('dj-count').value) || 18;
    try {
      const data = await apiPost('/api/dj/set', { seed_key: seed, track_count: count });
      renderList('dj-set-results', data.tracks);
    } catch (e) { toast(e.message); }
  });
  document.getElementById('btn-live-dj')?.addEventListener('click', async () => {
    const key = document.getElementById('live-dj-seed').value.trim();
    if (!key) return toast('Vul een track rating key in.');
    try {
      const data = await apiGet(`/api/dj/live?key=${encodeURIComponent(key)}`);
      renderList('live-dj-results', data.suggestions);
    } catch (e) { toast(e.message); }
  });
}
