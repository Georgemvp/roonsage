import { apiGet, apiPost, toast } from './api.js';

let currentZoneId = '';
let lastNowPlaying = null;

export function getSelectedZoneId() {
  return currentZoneId;
}

export async function refreshRoonBar() {
  try {
    const data = await apiGet('/api/roon');
    const sel = document.getElementById('zone-select');
    const zones = data.zones || [];
    if (!currentZoneId && zones.length) currentZoneId = zones[0].zone_id;
    sel.innerHTML = zones.map(z =>
      `<option value="${z.zone_id}" ${z.zone_id === currentZoneId ? 'selected' : ''}>${z.display_name}</option>`
    ).join('') || '<option value="">Geen zones</option>';

    const active = zones.find(z => z.zone_id === currentZoneId) || zones[0];
    const titleEl = document.getElementById('np-title');
    const artistEl = document.getElementById('np-artist');
    if (active && active.now_playing) {
      lastNowPlaying = active.now_playing;
      titleEl.textContent = active.now_playing.title || '—';
      artistEl.textContent = `${active.now_playing.artist || ''} · ${active.display_name}`;
    } else {
      lastNowPlaying = null;
      titleEl.textContent = data.status === 'connected' ? 'Niets actief' : 'Roon niet verbonden';
      artistEl.textContent = active ? active.display_name : 'Kies een zone';
    }
    if (active && typeof active.volume === 'number') {
      document.getElementById('zone-volume').value = Math.round(active.volume);
    }
  } catch (_) {}
}

export function initRoonBar(onMoreLike) {
  document.getElementById('zone-select')?.addEventListener('change', (e) => {
    currentZoneId = e.target.value;
    refreshRoonBar();
  });
  for (const [id, action] of [['btn-prev', 'previous'], ['btn-playpause', 'playpause'], ['btn-next', 'next']]) {
    document.getElementById(id)?.addEventListener('click', async () => {
      if (!currentZoneId) return;
      try {
        await apiPost('/api/roon/control', { zone_id: currentZoneId, action });
        setTimeout(refreshRoonBar, 350);
      } catch (e) { toast(`Roon fout: ${e.message}`); }
    });
  }
  document.getElementById('zone-volume')?.addEventListener('change', async (e) => {
    if (!currentZoneId) return;
    try {
      await apiPost('/api/roon/volume', { zone_id: currentZoneId, how: 'absolute', value: Number(e.target.value) });
    } catch (_) {}
  });
  document.getElementById('btn-more-like')?.addEventListener('click', () => {
    if (lastNowPlaying && onMoreLike) onMoreLike(lastNowPlaying);
    else toast('Er speelt nu geen nummer.');
  });
  refreshRoonBar();
  setInterval(refreshRoonBar, 4000);
}
