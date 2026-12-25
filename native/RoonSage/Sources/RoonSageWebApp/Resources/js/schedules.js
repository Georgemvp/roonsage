import { apiGet, apiPost, apiPatch, apiDelete, toast } from './api.js';
import { getSelectedZoneId } from './roon.js';

function escapeHtml(s) {
  return String(s ?? '').replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
}

export async function loadSchedules() {
  try {
    const [dp, disc, sched] = await Promise.all([
      apiGet('/api/dayparts'),
      apiGet('/api/discovery'),
      apiGet('/api/schedules'),
    ]);
    const w = dp.weather ? ` · ${dp.weather.temp ?? '?'}°C ${dp.weather.nl || ''}` : '';
    document.getElementById('dagdeel-info').textContent = `Volgende: ${dp.coming?.label || '—'}${w}`;
    const lastHist = (disc.history || [])[0];
    document.getElementById('discovery-info').textContent = lastHist
      ? `Laatste hoek: ${lastHist.label} (${lastHist.tracks} tracks)`
      : 'Klaar om je eerste hoek te kiezen';

    const list = document.getElementById('schedules-list');
    const items = sched.schedules || [];
    list.innerHTML = items.map(s => `
      <div class="list-item">
        <div>
          <strong>${escapeHtml(s.playlist_title)}</strong>
          <div class="muted">${escapeHtml(s.frequency)} · volgende: ${escapeHtml((s.next_run_at || '').slice(0, 16).replace('T', ' '))}</div>
        </div>
        <div class="row gap">
          <button class="btn" data-run="${escapeHtml(s.id)}">Draai nu</button>
          <button class="btn" data-play="${escapeHtml(s.playlist_title)}">Speel</button>
          <button class="btn" data-toggle="${escapeHtml(s.id)}" data-enabled="${s.enabled}">${s.enabled ? 'Aan' : 'Uit'}</button>
          <button class="icon-btn" data-del="${escapeHtml(s.id)}">🗑</button>
        </div>
      </div>`).join('') || '<div class="muted">Geen geplande mixen ingesteld.</div>';

    list.querySelectorAll('[data-run]').forEach(btn => {
      btn.addEventListener('click', async () => {
        await apiPost(`/api/schedules/${encodeURIComponent(btn.dataset.run)}/run`);
        toast('Verversing gestart op de achtergrond.');
      });
    });
    list.querySelectorAll('[data-play]').forEach(btn => {
      btn.addEventListener('click', async () => {
        const z = getSelectedZoneId();
        if (!z) return toast('Kies eerst een Roon zone.');
        await apiPost('/api/roon/play', { zone_id: z, title: btn.dataset.play });
        toast(`Speelt ${btn.dataset.play}`);
      });
    });
    list.querySelectorAll('[data-toggle]').forEach(btn => {
      btn.addEventListener('click', async () => {
        const next = btn.dataset.enabled !== 'true';
        await apiPatch(`/api/schedules/${encodeURIComponent(btn.dataset.toggle)}`, { enabled: next });
        loadSchedules();
      });
    });
    list.querySelectorAll('[data-del]').forEach(btn => {
      btn.addEventListener('click', async () => {
        await apiDelete(`/api/schedules/${encodeURIComponent(btn.dataset.del)}`);
        loadSchedules();
      });
    });
  } catch (e) { toast(e.message); }
}

export function initSchedulesTab() {
  document.getElementById('btn-dagdeel-start')?.addEventListener('click', async () => {
    await apiPost('/api/dayparts/playlist', { track_count: 25 });
    toast('Dagdeelmix gestart!');
    setTimeout(loadSchedules, 1200);
  });
  document.getElementById('btn-discovery-start')?.addEventListener('click', async () => {
    await apiPost('/api/discovery/playlist', { track_count: 25 });
    toast('Ontdekkingsmix gestart!');
    setTimeout(loadSchedules, 1200);
  });
  document.getElementById('btn-refresh-schedules')?.addEventListener('click', loadSchedules);
}
