import { apiGet, apiPost, toast } from './api.js';

function escapeHtml(s) {
  return String(s ?? '').replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
}

export async function loadAnalyzer() {
  try {
    const [st, diag, cfg] = await Promise.all([
      apiGet('/api/analyzer/status'),
      apiGet('/api/analyzer/diagnostics'),
      apiGet('/api/config'),
    ]);
    const a = st.analyzer || {};
    const c = st.calibration || {};
    document.getElementById('analyzer-status-box').innerHTML = `
      <div>Tracks: <strong>${a.tracks ?? '—'}</strong> · CLAP: <strong>${a.clapReady ? 'gereed' : 'niet geladen'}</strong></div>
      <div>Kalibratie: <strong>${escapeHtml(c.version || 'nog niet gedraaid')}</strong>
        ${c.energy_cv_auc ? ` · Energie AUC ${c.energy_cv_auc}` : ''}
        ${c.valence_cv_auc ? ` · Valentie AUC ${c.valence_cv_auc}` : ''}</div>
    `;
    document.getElementById('diagnostics-box').innerHTML = `
      <div>Status: <strong>${escapeHtml(diag.overallStatus || diag.status || 'ok')}</strong></div>
      <div>Actieve alerts: <strong>${(diag.activeAlerts || []).length}</strong></div>
    `;

    document.getElementById('cfg-provider').value = cfg.llm_provider || 'mistral';
    document.getElementById('cfg-model').value = cfg.llm_model || '';
    document.getElementById('cfg-lang').value = cfg.playlist_language || 'Dutch';
    document.getElementById('cfg-roondir').value = cfg.roon_playlist_dir || '';
    document.getElementById('cfg-lbuser').value = cfg.listenbrainz_user || '';
    document.getElementById('cfg-lat').value = cfg.weather_lat ?? 52.10;
    document.getElementById('cfg-lon').value = cfg.weather_lon ?? 5.18;
  } catch (_) {}
}

export function initAnalyzerTab() {
  document.getElementById('btn-calibrate')?.addEventListener('click', async () => {
    toast('Kalibratie gestart...');
    try {
      const rep = await apiPost('/api/analyzer/calibrate');
      toast(`Kalibratie klaar: ${rep.version || 'ok'}`);
      loadAnalyzer();
    } catch (e) { toast(e.message); }
  });
  document.getElementById('btn-moods-sync')?.addEventListener('click', async () => {
    toast('Plex moods synchroniseren...');
    try {
      const rep = await apiPost('/api/moods/sync');
      toast(`${rep.moods} moods (${rep.links} koppelingen) gesynchroniseerd.`);
    } catch (e) { toast(e.message); }
  });
  document.getElementById('settings-form')?.addEventListener('submit', async (e) => {
    e.preventDefault();
    try {
      await apiPost('/api/config', {
        llm_provider: document.getElementById('cfg-provider').value,
        llm_model: document.getElementById('cfg-model').value.trim(),
        llm_api_key: document.getElementById('cfg-apikey').value.trim(),
        playlist_language: document.getElementById('cfg-lang').value,
        roon_playlist_dir: document.getElementById('cfg-roondir').value.trim(),
        listenbrainz_user: document.getElementById('cfg-lbuser').value.trim(),
        weather_lat: Number(document.getElementById('cfg-lat').value),
        weather_lon: Number(document.getElementById('cfg-lon').value),
      });
      document.getElementById('cfg-apikey').value = '';
      document.getElementById('cfg-status').textContent = 'Opgeslagen ✓';
      toast('Instellingen opgeslagen.');
    } catch (err) { toast(err.message); }
  });
}
