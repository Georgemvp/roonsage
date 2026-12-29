import { apiGet, apiPost } from './api.js';
import { t, lang, setLang, locale } from './i18n.js';
import { renderThemeGrid, applyTheme, storedTheme } from './theme.js';
import { $, esc, toast, busy, loading, num, tokens, money, when, problem } from './ui.js';

let root, config = {}, models = {}, poll, selectedDay = '', onConfigChanged = () => {};

export function initSettings(opts = {}) {
  if (opts.onConfigChanged) onConfigChanged = opts.onConfigChanged;
  root = $('#tab-instellingen');
  root.innerHTML = `
    <div class="page-head"><div><h1>${esc(t('set.heading'))}</h1></div></div>
    <div id="i-status" class="kpis">${loading()}</div>
    <section class="card" id="i-usage-card"><h2>${esc(t('usage.title'))}</h2><div id="i-usage">${loading()}</div></section>
    <section class="card">
      <div class="row between"><h2>${esc(t('theme.title'))}</h2><button type="button" class="btn sm" id="i-theme-auto">${esc(t('theme.system'))}</button></div>
      <div id="i-themes" class="theme-grid inline" role="radiogroup" aria-label="${esc(t('theme.title'))}"></div>
    </section>
    <form id="i-form" class="card"></form>
    <section class="card"><h2>${esc(t('set.maintenance'))}</h2><div class="jobs">
      <div><b>${esc(t('set.library'))}</b><p class="muted" id="i-lib"></p><button class="btn sm" id="i-sync">${esc(t('set.resyncLocal'))}</button></div>
      <div id="i-moods-row" hidden><b>${esc(t('set.moods'))}</b><p class="muted">${esc(t('set.moodsDesc'))}</p><button class="btn sm" id="i-moods">${esc(t('set.fetchMoods'))}</button></div>
      <div><b>${esc(t('set.enrichTitle'))}</b><div class="muted" id="i-enrich-status"></div><button class="btn sm" id="i-enrich-run">${esc(t('set.enrichRun'))}</button></div>
      <div><b>${esc(t('set.calTitle'))}</b><p class="muted" id="i-cal"></p><button class="btn sm" id="i-calibrate">${esc(t('set.calBtn'))}</button></div></div></section>
    <details class="card" id="i-tech"><summary>${esc(t('set.techAlerts'))}</summary><div></div></details>`;
  renderThemeGrid($('#i-themes', root), { inline: true });
  $('#i-theme-auto', root).onclick = () => { applyTheme('auto'); toast(t('theme.switched', { name: t('theme.system') })); };
  $('#i-sync').onclick = (e) => busy(e.target, async () => { await apiPost('/api/library/sync'); toast(t('set.syncStarted')); setTimeout(status, 1500); });
  $('#i-moods').onclick = (e) => busy(e.target, async () => { const r = await apiPost('/api/moods/sync'); toast(t('set.moodsFetched', { n: num(r.moods) })); });
  $('#i-enrich-run').onclick = (e) => busy(e.target, async () => { await apiPost('/api/enrichment/run'); toast(t('set.enrichStarted')); setTimeout(status, 800); });
  $('#i-calibrate').onclick = (e) => busy(e.target, async () => { await apiPost('/api/analyzer/calibrate'); toast(t('set.calDone')); status(); });
  $('#i-form').onsubmit = (e) => { e.preventDefault(); busy($('#i-form .primary'), save); };
}

export async function loadSettings() {
  status();
  try {
    const [cfg, modelRes, usage] = await Promise.all([
      apiGet('/api/config'),
      apiGet('/api/models').then(d => d.providers || {}),
      apiGet('/api/usage?days=31').catch(() => null),
    ]);
    config = cfg;
    models = modelRes;
    form();
    renderUsage(usage);
  } catch (e) { $('#i-form').innerHTML = problem(e); }
}

const fmtBytes = (raw) => {
  const bytes = Number(raw || 0);
  if (bytes < 1024) return `${Math.max(0, Math.round(bytes))} B`;
  if (bytes < 1048576) return `${Math.round(bytes / 1024)} KB`;
  if (bytes < 1073741824) return `${(bytes / 1048576).toFixed(1)} MB`;
  return `${(bytes / 1073741824).toFixed(2)} GB`;
};

const kpi = (ok, label, val, sub) => `<div class="kpi status-kpi ${ok ? 'ok' : 'warn'}">
  <span class="kpi-label">${esc(label)}</span>
  <span class="kpi-val"><span class="kpi-dot" aria-hidden="true"></span>${esc(val)}</span>
  <span class="kpi-sub">${esc(sub)}</span>
</div>`;

async function status() {
  clearTimeout(poll);
  const get = (p) => apiGet(p).catch(() => null);
  const [lib, an, roon, cfg, diag, enrich] = await Promise.all(['/api/library/status', '/api/analyzer/status', '/api/roon', '/api/config', '/api/analyzer/diagnostics', '/api/enrichment/status'].map(get));
  const a = an?.analyzer || {}, cal = an?.calibration || {};
  const usesPlex = (cfg?.library_mode || (lib?.plex_connected ? 'plex_roon' : 'roon')) === 'plex_roon';
  const libTile = usesPlex
    ? kpi(lib?.plex_connected, 'Plex', lib?.plex_connected ? t('set.okShort') : t('set.unreachable'), t('set.tracks', { n: num(lib?.track_count || 0) }))
    : kpi((lib?.track_count || 0) > 0, t('set.library'), (lib?.track_count || 0) > 0 ? t('set.okShort') : t('set.emptyShort'), t('set.tracks', { n: num(lib?.track_count || 0) }));
  $('#i-status').innerHTML = [
    libTile,
    kpi(roon?.status === 'connected', 'Roon', roon?.status === 'connected' ? t('set.okShort') : t('set.notConnected'), roon?.status === 'connected' ? t('set.zones', { n: num(roon.zones.length) }) : '—'),
    kpi(cfg?.llm_configured, 'AI', cfg?.llm_configured ? t('set.okShort') : t('set.notConfigured'), cfg?.llm_configured ? (cfg.llm_model || cfg.llm_provider) : '—'),
    kpi(a.status === 'ok' && a.clap_ready, t('set.sound'), a.clap_ready ? 'CLAP' : t('set.unavailable'), a.total ? t('set.soundEmbedded', { a: num(a.embedded), b: num(a.total) }) : '—'),
  ].join('');
  $('#i-sync').textContent = usesPlex ? t('set.resyncPlex') : t('set.resyncLocal');
  $('#i-moods-row').hidden = !usesPlex;
  $('#i-lib').textContent = lib?.is_syncing ? t('set.syncing') : lib?.error || (lib?.synced_at ? t('set.lastSync', { when: when(lib.synced_at) }) : '');
  const enrichEl = $('#i-enrich-status');
  if (enrich) {
    const stateLine = enrich.running
      ? `● ${esc(t('set.enrichRunning', { target: enrich.current_target || '…' }))}`
      : esc(t('set.enrichIdle'));
    const countsLine = esc(t('set.enrichProgress', {
      a: num(enrich.artists_enriched || 0),
      at: num(enrich.artists_total || 0),
      b: num(enrich.albums_enriched || 0),
      bt: num(enrich.albums_total || 0),
    }));
    const srcParts = [
      `MusicBrainz: ${num(enrich.mb_artists || 0)}/${num(enrich.mb_albums || 0)}`,
      `Discogs: ${num(enrich.discogs_albums || 0)}`,
      `Deezer: ${num(enrich.deezer_artists || 0)}`,
      `AudioDB: ${num(enrich.audiodb_artists || 0)}/${num(enrich.audiodb_albums || 0)}`,
      `Wikipedia: ${num(enrich.wiki_entries || 0)}`,
    ];
    if (cfg?.enrichment_genius || enrich.genius_songs) srcParts.push(`Genius: ${num(enrich.genius_songs || 0)}`);
    const srcLine = srcParts.join(' · ');
    const dataBytes = Number(enrich.data_bytes ?? enrich.db_bytes ?? 0);
    const dataSize = fmtBytes(dataBytes);
    const sizeNote = $('#i-enrich-size');
    if (sizeNote) {
      sizeNote.textContent = t('set.enrichSpaceLine', {
        size: dataSize,
        a: num(enrich.artists_enriched || 0),
        b: num(enrich.albums_enriched || 0),
        s: num(enrich.songs_enriched || enrich.genius_songs || 0),
      });
    }
    const isCustom = Boolean(enrich.storage_configured);
    const storageLine = enrich.storage_path
      ? `<div class="muted" style="font-size:11.5px;overflow-wrap:anywhere">${esc(t(isCustom ? 'set.enrichStorageLine' : 'set.enrichStorageDataLine', { path: enrich.storage_path, size: dataSize }))}</div>`
      : '';
    const errLine = enrich.last_error ? `<div style="color:var(--warn)">${esc(enrich.last_error)}</div>` : '';
    const logItems = (enrich.recent_log || []).slice(0, 6).map(entry =>
      `<li>${esc(entry.target)}${entry.sources?.length ? ` <span class="muted">(${esc(entry.sources.join(', '))})</span>` : ''}</li>`
    ).join('');
    enrichEl.innerHTML = `<div>${stateLine}</div><div>${countsLine}</div><div style="font-size:12px">${esc(srcLine)}</div>${storageLine}${errLine}${logItems ? `<ul class="lines" style="margin-top:6px;font-size:12px">${logItems}</ul>` : ''}`;
  } else {
    enrichEl.textContent = t('set.enrichCounts', { a: num(cfg?.enrichment_artists_count || 0), b: num(cfg?.enrichment_albums_count || 0) });
  }
  $('#i-cal').textContent = cal.calibrated ? t('set.calStatus', { n: num(cal.labelled_count), when: when(cal.updated_at) }) : t('set.calNone');
  const alerts = diag?.activeAlerts || [];
  $('#i-tech div').innerHTML = `<p class="muted mono" style="font-size:12px">RoonSage ${esc(cfg?.version || '')}</p>${alerts.length ? `<ul class="lines">${alerts.map(x => `<li><b>${esc(x.title)}</b> ${esc(x.detail)}</li>`).join('')}</ul>` : `<p>${esc(t('set.noAlerts'))}</p>`}`;
  if (lib?.is_syncing || enrich?.running) poll = setTimeout(status, 5000);
}

function renderUsage(data) {
  const el = $('#i-usage');
  if (!el) return;
  const rows = data?.rows || [];
  if (!rows.length) {
    const free = config?.llm_provider === 'Ollama';
    el.innerHTML = `<p class="muted">${esc(free ? t('usage.ollamaFree') : t('usage.empty'))}</p>`;
    return;
  }

  const todayStr = new Date().toISOString().slice(0, 10);
  const monthPrefix = todayStr.slice(0, 7);
  const byDay = new Map();
  const byPurpose = new Map();
  const byModel = new Map();
  const modelNames = {};
  Object.values(models || {}).flat().forEach(m => { modelNames[m.id] = m.label || m.id; });

  let todayCost = 0, todayTok = 0, monthCost = 0, monthTok = 0;
  for (const r of rows) {
    const tok = (r.input_tokens || 0) + (r.output_tokens || 0);
    const cost = Number(r.cost || 0);
    const d = byDay.get(r.day) || { cost: 0, tokens: 0, calls: 0 };
    d.cost += cost; d.tokens += tok; d.calls += r.calls || 0;
    byDay.set(r.day, d);
    if (r.day === todayStr) { todayCost += cost; todayTok += tok; }
    if (String(r.day).startsWith(monthPrefix)) {
      monthCost += cost; monthTok += tok;
      const pk = r.purpose || 'other';
      const p = byPurpose.get(pk) || { cost: 0, tokens: 0 };
      p.cost += cost; p.tokens += tok; byPurpose.set(pk, p);
      const mk = r.model || 'unknown';
      const m = byModel.get(mk) || { cost: 0, tokens: 0 };
      m.cost += cost; m.tokens += tok; byModel.set(mk, m);
    }
  }

  const days = [];
  for (let i = 29; i >= 0; i -= 1) {
    const dt = new Date(Date.now() - i * 86400000);
    const key = dt.toISOString().slice(0, 10);
    days.push({ day: key, ...(byDay.get(key) || { cost: 0, tokens: 0, calls: 0 }) });
  }
  const maxCost = Math.max(...days.map(d => d.cost), 0.0001);
  if (!selectedDay || !days.some(d => d.day === selectedDay)) selectedDay = todayStr;
  const sel = days.find(d => d.day === selectedDay) || days[days.length - 1];
  const dayOfMonth = Math.max(1, new Date().getDate());
  const pace = (monthCost / dayOfMonth) * 30;
  const fmtDay = (k, opts = { month: 'short', day: 'numeric' }) => new Date(`${k}T12:00:00`).toLocaleDateString(locale(), opts);

  const bdList = (heading, entries, mapName) => {
    const sorted = [...entries.entries()].sort((a, b) => b[1].cost - a[1].cost);
    const top = Math.max(...sorted.map(([, v]) => v.cost), 0.0001);
    return `<div><span class="kpi-label">${esc(heading)}</span>${sorted.map(([k, v]) => `
      <div class="usage-bd-row">
        <div><span>${esc(mapName(k))}</span><b>${esc(money(v.cost))}</b></div>
        <div class="usage-bd-track"><i style="width:${Math.max(4, Math.round(v.cost / top * 100))}%"></i></div>
      </div>`).join('')}</div>`;
  };

  el.innerHTML = `
    <div class="kpis" style="grid-template-columns:repeat(3,minmax(0,1fr))">
      <div class="kpi"><span class="kpi-label">${esc(t('usage.today'))}</span><span class="kpi-val">${esc(money(todayCost))}</span><span class="kpi-sub">${esc(tokens(todayTok))} tokens</span></div>
      <div class="kpi"><span class="kpi-label">${esc(t('usage.month'))}</span><span class="kpi-val">${esc(money(monthCost))}</span><span class="kpi-sub">${esc(tokens(monthTok))} tokens</span></div>
      <div class="kpi"><span class="kpi-label">${esc(t('usage.pace'))}</span><span class="kpi-val">${esc(money(pace))}</span><span class="kpi-sub">${esc(t('usage.perMonth'))}</span></div>
    </div>
    <div class="usage-chart" role="group" aria-label="${esc(t('usage.chartAria'))}">
      ${days.map(d => `<button type="button" class="usage-bar-btn${d.day === sel.day ? ' active' : ''}" data-day="${d.day}" title="${esc(fmtDay(d.day))}: ${esc(money(d.cost))}" aria-label="${esc(fmtDay(d.day))}: ${esc(money(d.cost))}"><i style="height:${d.cost ? Math.max(6, Math.round(d.cost / maxCost * 100)) : 2}%"></i></button>`).join('')}
    </div>
    <div class="usage-axis"><span>${esc(fmtDay(days[0].day))}</span><span>${esc(t('usage.today'))}</span></div>
    <p class="usage-detail" id="i-usage-detail"><b>${esc(fmtDay(sel.day, { weekday: 'long', day: 'numeric', month: 'long' }))}</b> · ${sel.tokens ? `${esc(money(sel.cost))} · ${esc(tokens(sel.tokens))} tokens` : esc(t('usage.noneDay'))}</p>
    ${(byPurpose.size || byModel.size) ? `<div class="usage-breakdown">
      ${byPurpose.size ? bdList(t('usage.byPurpose'), byPurpose, k => t(`usage.purpose.${k}`) === `usage.purpose.${k}` ? k : t(`usage.purpose.${k}`)) : ''}
      ${byModel.size ? bdList(t('usage.byModel'), byModel, k => modelNames[k] || k) : ''}
    </div>` : ''}
    <small>${esc(t('usage.note'))}</small>`;

  $('.usage-chart', el).onclick = (e) => {
    const b = e.target.closest('[data-day]');
    if (!b) return;
    selectedDay = b.dataset.day;
    renderUsage(data);
  };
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
    <h2>${esc(t('set.sectionEnrich'))}</h2><div class="fields">
    <label class="field wide">${esc(t('set.enrichMode'))}<select name="enrichment_mode">
      ${opt('off', t('set.enrichOff'), c.enrichment_mode || 'onDemand')}
      ${opt('onDemand', t('set.enrichOnDemand'), c.enrichment_mode || 'onDemand')}
      ${opt('background', t('set.enrichBackground'), c.enrichment_mode || 'onDemand')}
    </select></label>
    <label class="field">${esc(t('set.enrichScope'))}<select name="enrichment_scope">
      ${opt('all', t('set.enrichScopeAll'), c.enrichment_scope || 'all')}
      ${opt('favorites', t('set.enrichScopeFav'), c.enrichment_scope || 'all')}
    </select></label>
    <label class="field">${esc(t('set.enrichTTL'))}<select name="enrichment_ttl_days">
      ${opt('0', t('set.enrichTTLUnlimited'), String(c.enrichment_ttl_days ?? 0))}
      ${opt('90', t('set.enrichTTL90'), String(c.enrichment_ttl_days ?? 0))}
      ${opt('365', t('set.enrichTTL365'), String(c.enrichment_ttl_days ?? 0))}
    </select></label>
    <label class="check"><input type="checkbox" name="enrichment_wikipedia" ${c.enrichment_wikipedia !== false ? 'checked' : ''}> Wikipedia</label>
    <label class="check"><input type="checkbox" name="enrichment_musicbrainz" ${c.enrichment_musicbrainz !== false ? 'checked' : ''}> MusicBrainz</label>
    <label class="check"><input type="checkbox" name="enrichment_deezer" ${c.enrichment_deezer !== false ? 'checked' : ''}> ${esc(t('set.deezerFree'))}</label>
    <label class="check"><input type="checkbox" name="enrichment_audiodb" ${c.enrichment_audiodb !== false ? 'checked' : ''}> ${esc(t('set.audiodbFree'))}</label>
    <label class="check"><input type="checkbox" name="enrichment_discogs" ${c.enrichment_discogs ? 'checked' : ''}> Discogs</label>
    <label class="check"><input type="checkbox" name="enrichment_genius" ${c.enrichment_genius ? 'checked' : ''}> ${esc(t('set.geniusFree'))}</label>
    <label class="check"><input type="checkbox" name="enrichment_lastfm" ${c.enrichment_lastfm ? 'checked' : ''}> ${esc(t('set.lastfmPro'))}</label>
    <label class="field">${esc(t('set.discogsToken'))}<input name="discogs_token" type="password" autocomplete="new-password" placeholder="${esc(c.has_discogs_token ? t('set.keySet') : t('set.keyEmpty'))}"></label>
    <label class="field">${esc(t('set.geniusToken'))}<input name="genius_token" type="password" autocomplete="new-password" placeholder="${esc(c.has_genius_token ? t('set.keySet') : t('set.keyEmpty'))}"></label>
    <label class="field">${esc(t('set.audiodbKey'))}<input name="audiodb_api_key" type="password" autocomplete="new-password" placeholder="${esc(c.has_audiodb_key ? t('set.keySet') : t('set.audiodbDefault'))}"></label>
    <label class="field">${esc(t('set.lastfmKey'))}<input name="lastfm_api_key" type="password" autocomplete="new-password" placeholder="${esc(c.has_lastfm_api_key ? t('set.keySet') : t('set.keyEmpty'))}"></label>
    <label class="field wide">${esc(t('set.enrichStorage'))}<input name="enrichment_storage_path" value="${esc(c.enrichment_storage_path || '')}" placeholder="${esc(t('set.enrichStorageHint'))}" autocapitalize="off" autocomplete="off"></label>
    <p class="muted" id="i-enrich-size" style="grid-column:1/-1;margin:0;font-size:12px">${esc(t('set.enrichSpaceLine', { size: fmtBytes(c.enrichment_data_bytes ?? 0), a: num(c.enrichment_artists_count || 0), b: num(c.enrichment_albums_count || 0), s: num(c.enrichment_songs_count || 0) }))}</p></div>
    <h2>AI</h2><div class="fields"><label class="field">${esc(t('set.provider'))}<select name="llm_provider">${(c.llm_providers || []).map(p => opt(p, p === 'Custom' ? t('set.custom') : p, c.llm_provider)).join('')}</select></label>
    <label class="field">${esc(t('set.model'))}<input name="llm_model" value="${esc(c.llm_model)}" list="i-models" autocapitalize="off" autocomplete="off"><datalist id="i-models"></datalist></label>
    <label class="field wide" id="i-url">${esc(t('set.baseUrl'))}<input name="llm_base_url" value="${esc(c.llm_base_url)}" inputmode="url" autocapitalize="off"></label>
    <label class="field wide">${esc(t('set.apiKey'))}<input name="llm_api_key" type="password" autocomplete="new-password" placeholder="${esc(c.has_api_key ? t('set.keySet') : t('set.keyEmpty'))}"></label></div>
    <h2>${esc(t('set.aiFeaturesTitle'))}</h2>
    <p class="ai-features-intro">${esc(t('set.aiFeaturesIntro'))}</p>
    <div class="ai-features" id="i-ai-features"></div>
    <button class="btn primary" style="justify-self:start">${esc(t('common.save'))}</button>`;
  $('#i-ui-lang', root).onchange = (e) => { setLang(e.target.value); location.reload(); };
  const provider = $('[name=llm_provider]', root);
  const catalogKey = (provName) => {
    const p = provName || provider.value;
    return p === 'Custom' && /mistral/.test(c.llm_base_url) ? 'mistral' : String(p).toLowerCase();
  };
  const modelOptions = (provName) => (models[catalogKey(provName)] || []).filter(m => !m.legacy)
    .map(m => `<option value="${esc(m.id)}">${esc(m.label)}${m.output_cost != null ? ` · $${m.input_cost}/$${m.output_cost}` : ''}</option>`).join('');
  const suit = () => {
    const custom = provider.value === 'Custom';
    $('#i-url').hidden = !custom && provider.value !== 'Ollama';
    $('#i-models').innerHTML = modelOptions(provider.value);
  };
  provider.onchange = () => { $('[name=llm_model]', root).value = ''; suit(); };
  suit();

  const featuresBox = $('#i-ai-features', root);
  const featureOrder = ['mix', 'host', 'prompt', 'album', 'discovery', 'chat'];
  const savedFeatures = c.llm_features || {};
  const provKeys = c.llm_provider_keys || {};
  const allProvs = c.llm_providers || [];
  featuresBox.innerHTML = featureOrder.map((fid) => {
    const f = savedFeatures[fid] || { enabled: true, provider: '', model: '', base_url: '' };
    const effectiveProv = f.provider || c.llm_provider || 'Ollama';
    const altCloud = f.provider && f.provider !== c.llm_provider && f.provider !== 'Ollama';
    const needsURL = f.provider === 'Ollama' || f.provider === 'Custom';
    const hasAltKey = Boolean(provKeys[f.provider]);
    return `<div class="ai-feature-row${f.enabled === false ? ' off' : ''}" data-ai-feature="${fid}">
      <div class="ai-feature-head">
        <label class="ai-feature-toggle"><input type="checkbox" data-f-enabled ${f.enabled !== false ? 'checked' : ''}> ${esc(t(`set.aiF.${fid}.title`))}</label>
        <span class="ai-feature-badge">${esc(t(`set.aiF.${fid}.badge`))}</span>
      </div>
      <div class="ai-feature-desc">
        <div><b>${esc(t('set.aiAsks'))}:</b> ${esc(t(`set.aiF.${fid}.asks`))}</div>
        <div><b>${esc(t('set.aiNeeds'))}:</b> ${esc(t(`set.aiF.${fid}.needs`))}</div>
      </div>
      <div class="ai-feature-controls">
        <label class="field">${esc(t('set.provider'))}<select data-f-provider>
          ${opt('', t('set.aiInherit', { p: c.llm_provider || '—' }), f.provider || '')}
          ${allProvs.map(p => opt(p, p === 'Custom' ? t('set.custom') : p, f.provider || '')).join('')}
        </select></label>
        <label class="field">${esc(t('set.model'))}<input data-f-model value="${esc(f.model || '')}" list="i-fm-${fid}" placeholder="${esc(t('set.aiInheritModel', { m: f.provider ? (f.provider === c.llm_provider ? (c.llm_model || '—') : t('set.aiDefault')) : (c.llm_model || '—') }))}" autocapitalize="off" autocomplete="off"><datalist id="i-fm-${fid}">${modelOptions(effectiveProv)}</datalist></label>
        <label class="field wide" data-f-url-wrap ${needsURL ? '' : 'hidden'}>${esc(t('set.baseUrl'))}<input data-f-url value="${esc(f.base_url || '')}" placeholder="http://localhost:11434" inputmode="url" autocapitalize="off"></label>
        <label class="field wide" data-f-key-wrap ${altCloud ? '' : 'hidden'}>${esc(t('set.aiAltKey', { p: f.provider || '' }))}<input data-f-key type="password" autocomplete="new-password" placeholder="${esc(hasAltKey ? t('set.keySet') : t('set.keyEmpty'))}"></label>
      </div>
    </div>`;
  }).join('');

  featuresBox.onchange = (e) => {
    const row = e.target.closest('[data-ai-feature]');
    if (!row) return;
    if (e.target.matches('[data-f-enabled]')) {
      row.classList.toggle('off', !e.target.checked);
    }
    if (e.target.matches('[data-f-provider]')) {
      const p = e.target.value;
      const fid = row.dataset.aiFeature;
      const list = $(`#i-fm-${fid}`, row);
      if (list) list.innerHTML = modelOptions(p || provider.value);
      $('[data-f-url-wrap]', row).hidden = !(p === 'Ollama' || p === 'Custom');
      const keyWrap = $('[data-f-key-wrap]', row);
      const isAltCloud = Boolean(p && p !== provider.value && p !== 'Ollama');
      keyWrap.hidden = !isAltCloud;
      if (isAltCloud) {
        keyWrap.firstChild.textContent = t('set.aiAltKey', { p });
        $('[data-f-key]', keyWrap).placeholder = provKeys[p] ? t('set.keySet') : t('set.keyEmpty');
      }
      $('[data-f-model]', row).value = '';
    }
  };
}

const coord = (v) => {
  if (typeof v !== 'number') return '';
  const s = String(Math.round(v * 100) / 100);
  return lang() === 'nl' ? s.replace('.', ',') : s;
};

async function save() {
  const f = new FormData($('#i-form')), body = Object.fromEntries(f);
  body.weather_enabled = f.has('weather_enabled');
  body.enrichment_wikipedia = f.has('enrichment_wikipedia');
  body.enrichment_musicbrainz = f.has('enrichment_musicbrainz');
  body.enrichment_discogs = f.has('enrichment_discogs');
  body.enrichment_lastfm = f.has('enrichment_lastfm');
  body.enrichment_deezer = f.has('enrichment_deezer');
  body.enrichment_audiodb = f.has('enrichment_audiodb');
  body.enrichment_genius = f.has('enrichment_genius');
  body.enrichment_ttl_days = Number(body.enrichment_ttl_days ?? 0);
  body.enrichment_storage_path = String(body.enrichment_storage_path ?? '').trim();
  for (const [k, max] of [['weather_lat', 90], ['weather_lon', 180]]) {
    const raw = String(body[k] ?? '').trim();
    if (raw === '') { delete body[k]; continue; }
    const v = Number(raw.replace(',', '.'));
    if (!Number.isFinite(v) || Math.abs(v) > max) throw new Error(t('set.badCoords'));
    body[k] = v;
  }
  if (!body.llm_api_key) delete body.llm_api_key;
  if (!body.discogs_token) delete body.discogs_token;
  if (!body.lastfm_api_key) delete body.lastfm_api_key;
  if (!body.audiodb_api_key) delete body.audiodb_api_key;
  if (!body.genius_token) delete body.genius_token;
  const llmFeatures = {};
  const extraKeys = {};
  root.querySelectorAll('[data-ai-feature]').forEach((row) => {
    const fid = row.dataset.aiFeature;
    const prov = row.querySelector('[data-f-provider]').value;
    llmFeatures[fid] = {
      enabled: row.querySelector('[data-f-enabled]').checked,
      provider: prov,
      model: row.querySelector('[data-f-model]').value.trim(),
      base_url: row.querySelector('[data-f-url]').value.trim(),
    };
    const keyVal = row.querySelector('[data-f-key]')?.value.trim();
    if (prov && keyVal) extraKeys[prov] = keyVal;
  });
  body.llm_features = llmFeatures;
  if (Object.keys(extraKeys).length) body.llm_provider_api_keys = extraKeys;
  await apiPost('/api/config', body).catch((e) => {
    throw /API key again/.test(e.message) ? new Error(t('set.keyAgain')) : e;
  });
  toast(t('common.saved'));
  onConfigChanged();
  loadSettings();
}
