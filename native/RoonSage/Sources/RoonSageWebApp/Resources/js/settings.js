import { apiGet, apiPost } from './api.js';
import { t, lang, setLang } from './i18n.js';
import { $, esc, toast, busy, loading, num, when, problem } from './ui.js';

let root, config = {}, models = {}, poll;

export function initSettings() {
  root = $('#tab-instellingen');
  root.innerHTML = `<h1>${esc(t('set.heading'))}</h1><div id="i-status" class="tiles status">${loading()}</div>
    <form id="i-form" class="card"></form>
    <section class="card"><h2>${esc(t('set.maintenance'))}</h2><div class="jobs">
      <div><b>${esc(t('set.library'))}</b><p class="muted" id="i-lib"></p><button class="btn" id="i-sync">${esc(t('set.resyncLocal'))}</button></div>
      <div id="i-moods-row" hidden><b>${esc(t('set.moods'))}</b><p class="muted">${esc(t('set.moodsDesc'))}</p><button class="btn" id="i-moods">${esc(t('set.fetchMoods'))}</button></div>
      <div><b>${esc(t('set.calTitle'))}</b><p class="muted" id="i-cal"></p><button class="btn" id="i-calibrate">${esc(t('set.calBtn'))}</button></div></div></section>
    <details class="card" id="i-tech"><summary>${esc(t('set.techAlerts'))}</summary><div></div></details>`;
  $('#i-sync').onclick = (e) => busy(e.target, async () => { await apiPost('/api/library/sync'); toast(t('set.syncStarted')); setTimeout(status, 1500); });
  $('#i-moods').onclick = (e) => busy(e.target, async () => { const r = await apiPost('/api/moods/sync'); toast(t('set.moodsFetched', { n: num(r.moods) })); });
  $('#i-calibrate').onclick = (e) => busy(e.target, async () => { await apiPost('/api/analyzer/calibrate'); toast(t('set.calDone')); status(); });
  $('#i-form').onsubmit = (e) => { e.preventDefault(); busy($('#i-form .primary'), save); };
}

export async function loadSettings() {
  status();
  try {
    [config, models] = await Promise.all([apiGet('/api/config'), apiGet('/api/models').then(d => d.providers || {})]);
    form();
  } catch (e) { $('#i-form').innerHTML = problem(e); }
}

const tile = (ok, name, text) => `<div class="${ok ? 'ok' : 'wrong'}"><b>${ok ? '✓' : '!'} ${esc(name)}</b><span>${esc(text)}</span></div>`;

async function status() {
  clearTimeout(poll);
  const get = (p) => apiGet(p).catch(() => null);
  const [lib, an, roon, cfg, diag] = await Promise.all(['/api/library/status', '/api/analyzer/status', '/api/roon', '/api/config', '/api/analyzer/diagnostics'].map(get));
  const a = an?.analyzer || {}, cal = an?.calibration || {};
  const usesPlex = (cfg?.library_mode || (lib?.plex_connected ? 'plex_roon' : 'roon')) === 'plex_roon';
  const libTile = usesPlex
    ? tile(lib?.plex_connected, 'Plex', lib?.plex_connected ? t('set.tracks', { n: num(lib.track_count) }) : t('set.unreachable'))
    : tile((lib?.track_count || 0) > 0, t('set.library'), t('set.tracks', { n: num(lib?.track_count || 0) }));
  $('#i-status').innerHTML = [
    libTile,
    tile(roon?.status === 'connected', 'Roon', roon?.status === 'connected' ? t('set.zones', { n: num(roon.zones.length) }) : t('set.notConnected')),
    tile(cfg?.llm_configured, 'AI', cfg?.llm_configured ? cfg.llm_model : t('set.notConfigured')),
    tile(a.status === 'ok' && a.clap_ready, t('set.sound'), a.total ? t('set.soundEmbedded', { a: num(a.embedded), b: num(a.total) }) : t('set.unavailable')),
  ].join('');
  $('#i-sync').textContent = usesPlex ? t('set.resyncPlex') : t('set.resyncLocal');
  $('#i-moods-row').hidden = !usesPlex;
  $('#i-lib').textContent = lib?.is_syncing ? t('set.syncing') : lib?.error || (lib?.synced_at ? t('set.lastSync', { when: when(lib.synced_at) }) : '');
  $('#i-cal').textContent = cal.calibrated ? t('set.calStatus', { n: num(cal.labelled_count), when: when(cal.updated_at) }) : t('set.calNone');
  const alerts = diag?.activeAlerts || [];
  $('#i-tech div').innerHTML = `<p class="muted">RoonSage ${esc(cfg?.version || '')}</p>${alerts.length ? `<ul class="lines">${alerts.map(x => `<li><b>${esc(x.title)}</b> ${esc(x.detail)}</li>`).join('')}</ul>` : `<p>${esc(t('set.noAlerts'))}</p>`}`;
  if (lib?.is_syncing) poll = setTimeout(status, 5000);
}

function form() {
  const c = config, opt = (v, text, now) => `<option value="${esc(v)}" ${String(v).toLowerCase() === String(now).toLowerCase() ? 'selected' : ''}>${esc(text)}</option>`;
  const mode = c.library_mode || (c.plex_connected ? 'plex_roon' : 'roon');
  const zeroCoords = !c.weather_lat && !c.weather_lon;
  $('#i-form').innerHTML = `<h2>${esc(t('set.sectionMixes'))}</h2><div class="fields">
    <label class="field">${esc(t('set.uiLang'))}<select id="i-ui-lang">${opt('en', 'English', lang())}${opt('nl', 'Nederlands', lang())}</select></label>
    <label class="field">${esc(t('set.libraryMode'))}<select name="library_mode">${opt('roon', t('set.modeRoon'), mode)}${opt('plex_roon', t('set.modePlexRoon'), mode)}</select></label>
    <label class="field">${esc(t('set.playlistLang'))}<select name="playlist_language">${opt('english', t('set.english'), c.playlist_language)}${opt('dutch', t('set.dutch'), c.playlist_language)}</select></label>
    <label class="field">${esc(t('set.lbUser'))}<input name="listenbrainz_user" value="${esc(c.listenbrainz_user)}" autocapitalize="off" autocomplete="off"></label>
    <label class="field wide">${esc(t('set.roonDir'))}<input name="roon_playlist_dir" value="${esc(c.roon_playlist_dir)}" placeholder="${esc(t('set.roonDirHint'))}" autocapitalize="off"></label></div>
    <h2>${esc(t('set.sectionWeather'))}</h2><div class="fields"><label class="check wide"><input type="checkbox" name="weather_enabled" ${c.weather_enabled ? 'checked' : ''}> ${esc(t('set.weatherOn'))}</label>
    <label class="field">${esc(t('set.lat'))}<input name="weather_lat" inputmode="decimal" placeholder="52.37" value="${zeroCoords ? '' : coord(c.weather_lat)}"></label>
    <label class="field">${esc(t('set.lon'))}<input name="weather_lon" inputmode="decimal" placeholder="4.90" value="${zeroCoords ? '' : coord(c.weather_lon)}"></label></div>
    <h2>AI</h2><div class="fields"><label class="field">${esc(t('set.provider'))}<select name="llm_provider">${(c.llm_providers || []).map(p => opt(p, p === 'Custom' ? t('set.custom') : p, c.llm_provider)).join('')}</select></label>
    <label class="field">${esc(t('set.model'))}<input name="llm_model" value="${esc(c.llm_model)}" list="i-models" autocapitalize="off" autocomplete="off"><datalist id="i-models"></datalist></label>
    <label class="field wide" id="i-url">${esc(t('set.baseUrl'))}<input name="llm_base_url" value="${esc(c.llm_base_url)}" inputmode="url" autocapitalize="off"></label>
    <label class="field wide">${esc(t('set.apiKey'))}<input name="llm_api_key" type="password" autocomplete="new-password" placeholder="${esc(c.has_api_key ? t('set.keySet') : t('set.keyEmpty'))}"></label></div>
    <button class="btn primary">${esc(t('common.save'))}</button>`;
  $('#i-ui-lang', root).onchange = (e) => { setLang(e.target.value); location.reload(); };
  const provider = $('[name=llm_provider]', root);
  const suit = () => {
    const custom = provider.value === 'Custom', key = custom && /mistral/.test(c.llm_base_url) ? 'mistral' : provider.value.toLowerCase();
    $('#i-url').hidden = !custom && provider.value !== 'Ollama';
    $('#i-models').innerHTML = (models[key] || []).filter(m => !m.legacy).map(m => `<option value="${esc(m.id)}">${esc(m.label)}</option>`).join('');
  };
  provider.onchange = () => { $('[name=llm_model]', root).value = ''; suit(); };
  suit();
}

const coord = (v) => {
  if (typeof v !== 'number') return '';
  const s = String(Math.round(v * 100) / 100);
  return lang() === 'nl' ? s.replace('.', ',') : s;
};

async function save() {
  const f = new FormData($('#i-form')), body = Object.fromEntries(f);
  body.weather_enabled = f.has('weather_enabled');
  for (const [k, max] of [['weather_lat', 90], ['weather_lon', 180]]) {
    const raw = String(body[k] ?? '').trim();
    if (raw === '') { delete body[k]; continue; }
    const v = Number(raw.replace(',', '.'));
    if (!Number.isFinite(v) || Math.abs(v) > max) throw new Error(t('set.badCoords'));
    body[k] = v;
  }
  if (!body.llm_api_key) delete body.llm_api_key;
  await apiPost('/api/config', body);
  toast(t('common.saved'));
  loadSettings();
}
