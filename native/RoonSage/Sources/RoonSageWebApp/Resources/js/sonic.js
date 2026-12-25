import { apiGet, apiPost, toast } from './api.js';

function escapeHtml(s) {
  return String(s ?? '').replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
}

function renderSonicTracks(elId, tracks) {
  const el = document.getElementById(elId);
  if (!el) return;
  el.innerHTML = (tracks || []).map(t => `
    <div class="track-row">
      <div class="track-main">
        <div class="track-title">${escapeHtml(t.artist)} — ${escapeHtml(t.title)}</div>
        <div class="track-sub">${escapeHtml(t.album || '')}</div>
      </div>
      <div class="track-pills">
        ${typeof t.score === 'number' ? `<span class="pill gold">${Math.round(t.score * 100)}%</span>` : ''}
        ${t.camelot ? `<span class="pill">${escapeHtml(t.camelot)}</span>` : ''}
        ${t.bpm ? `<span class="pill">${Math.round(t.bpm)} bpm</span>` : ''}
      </div>
    </div>`).join('') || '<div class="muted">Geen treffers.</div>';
}

function camelotColor(code) {
  const num = parseInt(code, 10) || 1;
  return `hsl(${(num * 30) % 360}, 72%, 58%)`;
}

async function loadMusicMap() {
  const canvas = document.getElementById('music-map');
  if (!canvas) return;
  try {
    const data = await apiGet('/api/sonic/music-map?limit=800');
    const pts = data.points || [];
    const ctx = canvas.getContext('2d');
    ctx.clearRect(0, 0, canvas.width, canvas.height);
    pts.forEach(p => {
      const x = 16 + p.x * (canvas.width - 32);
      const y = 16 + (1 - p.y) * (canvas.height - 32);
      ctx.fillStyle = p.camelot ? camelotColor(p.camelot) : '#9a9aab';
      ctx.beginPath();
      ctx.arc(x, y, 3.2, 0, Math.PI * 2);
      ctx.fill();
    });
    document.getElementById('map-hover').textContent = `${pts.length} nummers geprojecteerd op 2D CLAP-PCA.`;
  } catch (e) { toast(e.message); }
}

export function initSonicTab() {
  document.getElementById('btn-sonic-search')?.addEventListener('click', async () => {
    const query = document.getElementById('sonic-query').value.trim();
    if (!query) return;
    try {
      const data = await apiPost('/api/sonic/search', { query, limit: 20 });
      renderSonicTracks('sonic-results', data.tracks);
    } catch (e) { toast(e.message); }
  });
  document.getElementById('btn-alchemy')?.addEventListener('click', async () => {
    const plus = document.getElementById('alchemy-plus').value.split(',').map(s => s.trim()).filter(Boolean);
    const minus = document.getElementById('alchemy-minus').value.split(',').map(s => s.trim()).filter(Boolean);
    try {
      const data = await apiPost('/api/sonic/alchemy', { plus, minus, limit: 20 });
      renderSonicTracks('alchemy-results', data.tracks);
    } catch (e) { toast(e.message); }
  });
  document.getElementById('btn-load-map')?.addEventListener('click', loadMusicMap);
}
