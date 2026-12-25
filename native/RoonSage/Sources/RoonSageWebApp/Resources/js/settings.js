import { apiGet, apiPost } from './api.js';
import { $, esc, toast, busy, loading, num, when, problem } from './ui.js';

let root, config = {}, models = {}, poll;

export function initSettings() {
  root = $('#tab-instellingen');
  root.innerHTML = `<h1>Instellingen</h1><div id="i-status" class="tiles status">${loading()}</div>
    <form id="i-form" class="card"></form>
    <section class="card"><h2>Onderhoud</h2><div class="jobs">
      <div><b>Bibliotheek</b><p class="muted" id="i-lib"></p><button class="btn" id="i-sync">Opnieuw inlezen uit Plex</button></div>
      <div><b>Stemmingen</b><p class="muted">Haalt op welke stemming Plex aan elk nummer geeft.</p><button class="btn" id="i-moods">Ophalen</button></div>
      <div><b>Energie en sfeer</b><p class="muted" id="i-cal"></p><button class="btn" id="i-calibrate">Opnieuw ijken</button></div></div></section>
    <details class="card" id="i-tech"><summary>Technische meldingen</summary><div></div></details>`;
  $('#i-sync').onclick = (e) => busy(e.target, async () => { await apiPost('/api/library/sync'); toast('De bibliotheek wordt opnieuw ingelezen.'); setTimeout(status, 1500); });
  $('#i-moods').onclick = (e) => busy(e.target, async () => { const r = await apiPost('/api/moods/sync'); toast(`${num(r.moods)} stemmingen opgehaald.`); });
  $('#i-calibrate').onclick = (e) => busy(e.target, async () => { await apiPost('/api/analyzer/calibrate'); toast('Klaar.'); status(); });
  $('#i-form').onsubmit = (e) => { e.preventDefault(); busy($('#i-form .primary'), save); };
}

export async function loadSettings() {
  status();
  try {
    [config, models] = await Promise.all([apiGet('/api/config'), apiGet('/api/models').then(d => d.providers || {})]);
    form();
  } catch (e) { $('#i-form').innerHTML = problem(e); }
}

const tile = (ok, name, text) => `<div class="${ok ? 'ok' : 'wrong'}"><b>${ok ? '✓' : '!'} ${name}</b><span>${esc(text)}</span></div>`;

async function status() {
  clearTimeout(poll);
  const get = (p) => apiGet(p).catch(() => null);
  const [lib, an, roon, cfg, diag] = await Promise.all(['/api/library/status', '/api/analyzer/status', '/api/roon', '/api/config', '/api/analyzer/diagnostics'].map(get));
  const a = an?.analyzer || {}, cal = an?.calibration || {};
  $('#i-status').innerHTML = [
    tile(lib?.plex_connected, 'Plex', lib?.plex_connected ? `${num(lib.track_count)} nummers` : 'Niet bereikbaar'),
    tile(roon?.status === 'connected', 'Roon', roon?.status === 'connected' ? `${num(roon.zones.length)} zones` : 'Niet verbonden'),
    tile(cfg?.llm_configured, 'AI', cfg?.llm_configured ? cfg.llm_model : 'Nog niet ingesteld'),
    tile(a.status === 'ok' && a.clap_ready, 'Klank', a.total ? `${num(a.embedded)} van ${num(a.total)} nummers` : 'Niet beschikbaar'),
  ].join('');
  $('#i-lib').textContent = lib?.is_syncing ? 'Wordt nu ingelezen…' : lib?.error || (lib?.synced_at ? `Laatst ingelezen: ${when(lib.synced_at)}.` : '');
  $('#i-cal').textContent = cal.calibrated ? `Geijkt op ${num(cal.labelled_count)} nummers, ${when(cal.updated_at)}.` : 'Nog niet geijkt.';
  const alerts = diag?.activeAlerts || [];
  $('#i-tech div').innerHTML = `<p class="muted">RoonSage ${esc(cfg?.version || '')}</p>${alerts.length ? `<ul class="lines">${alerts.map(x => `<li><b>${esc(x.title)}</b> ${esc(x.detail)}</li>`).join('')}</ul>` : '<p>Geen meldingen.</p>'}`;
  if (lib?.is_syncing) poll = setTimeout(status, 5000);
}

function form() {
  const c = config, opt = (v, text, now) => `<option value="${esc(v)}" ${String(v).toLowerCase() === String(now).toLowerCase() ? 'selected' : ''}>${esc(text)}</option>`;
  $('#i-form').innerHTML = `<h2>Mixen maken</h2><div class="fields">
    <label class="field">Taal van titels en uitleg<select name="playlist_language">${opt('dutch', 'Nederlands', c.playlist_language)}${opt('english', 'Engels', c.playlist_language)}</select></label>
    <label class="field">Je naam op ListenBrainz<input name="listenbrainz_user" value="${esc(c.listenbrainz_user)}" autocapitalize="off" autocomplete="off"></label>
    <label class="field wide">Map voor Roon-playlists<input name="roon_playlist_dir" value="${esc(c.roon_playlist_dir)}" autocapitalize="off"></label></div>
    <h2>Weer</h2><div class="fields"><label class="check wide"><input type="checkbox" name="weather_enabled" ${c.weather_enabled ? 'checked' : ''}> Laat het weer meewegen</label>
    <label class="field">Breedtegraad<input name="weather_lat" inputmode="decimal" value="${coord(c.weather_lat)}"></label>
    <label class="field">Lengtegraad<input name="weather_lon" inputmode="decimal" value="${coord(c.weather_lon)}"></label></div>
    <h2>AI</h2><div class="fields"><label class="field">Dienst<select name="llm_provider">${(c.llm_providers || []).map(p => opt(p, p === 'Custom' ? 'Ander adres' : p, c.llm_provider)).join('')}</select></label>
    <label class="field">Model<input name="llm_model" value="${esc(c.llm_model)}" list="i-models" autocapitalize="off" autocomplete="off"><datalist id="i-models"></datalist></label>
    <label class="field wide" id="i-url">Adres<input name="llm_base_url" value="${esc(c.llm_base_url)}" inputmode="url" autocapitalize="off"></label>
    <label class="field wide">Sleutel<input name="llm_api_key" type="password" autocomplete="new-password" placeholder="${c.has_api_key ? 'Ingesteld. Laat leeg om hem te houden.' : 'Nog geen sleutel'}"></label></div>
    <button class="btn primary">Bewaar</button>`;
  const provider = $('[name=llm_provider]', root);
  const suit = () => {
    const custom = provider.value === 'Custom', key = custom && /mistral/.test(c.llm_base_url) ? 'mistral' : provider.value.toLowerCase();
    $('#i-url').hidden = !custom && provider.value !== 'Ollama';
    $('#i-models').innerHTML = (models[key] || []).filter(m => !m.legacy).map(m => `<option value="${esc(m.id)}">${esc(m.label)}</option>`).join('');
  };
  provider.onchange = () => { $('[name=llm_model]', root).value = ''; suit(); };
  suit();
}

const coord = (v) => (typeof v === 'number' ? String(Math.round(v * 100) / 100).replace('.', ',') : '');

async function save() {
  const f = new FormData($('#i-form')), body = Object.fromEntries(f);
  body.weather_enabled = f.has('weather_enabled');
  for (const [k, max] of [['weather_lat', 90], ['weather_lon', 180]]) {
    const v = Number(String(body[k]).replace(',', '.'));
    if (body[k] === '') { delete body[k]; continue; }
    if (!Number.isFinite(v) || Math.abs(v) > max) throw new Error('De plaats voor het weer klopt niet.');
    body[k] = v;
  }
  if (!body.llm_api_key) delete body.llm_api_key;
  await apiPost('/api/config', body);
  toast('Bewaard.');
  loadSettings();
}
