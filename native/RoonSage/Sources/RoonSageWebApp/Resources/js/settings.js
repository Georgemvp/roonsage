import { apiGet, apiPost, apiDelete } from './api.js';
import { openWhatsNew } from './whatsnew.js';
import { openBugReport } from './bugreport.js';
import { openOnboardingModal } from './onboarding.js';
import { isNativeApp, changeNativeServer } from './native-bridge.js';
import { t, lang, setLang, locale } from './i18n.js';
import { renderThemeGrid, applyTheme, storedTheme, OPTIONAL_TABS, loadHiddenTabs, setTabVisible, getCustomAccent, applyCustomAccent } from './theme.js';
import { $, esc, toast, busy, loading, num, tokens, money, when, problem } from './ui.js';

let root, config = {}, models = {}, poll, selectedDay = '', onConfigChanged = () => {};
let activeSetTab = 'general', usageDays = matchMedia('(max-width: 640px)').matches ? 14 : 30, formDirty = false, lastUsageData = null;

export function initSettings(opts = {}) {
  if (opts.onConfigChanged) onConfigChanged = opts.onConfigChanged;
  root = $('#tab-instellingen');
  root.innerHTML = `
    <div class="page-head"><div><h1>${esc(t('set.heading'))}</h1></div></div>
    <div class="an-tabs-bar" role="tablist" aria-label="${esc(t('set.heading'))}">
      ${['general', 'ai', 'enrichment', 'system'].map(id => `<button type="button" role="tab" id="set-tab-${id}" class="an-tab" data-set-tab="${id}" aria-selected="${id === activeSetTab}" tabindex="${id === activeSetTab ? 0 : -1}">${esc(t(`set.tab${{ general: 'General', ai: 'AI', enrichment: 'Enrich', system: 'System' }[id]}`))}</button>`).join('')}
    </div>
    <form id="i-form" style="display:contents">
      <div role="tabpanel" id="set-panel-general" class="an-tabpanel"${activeSetTab === 'general' ? '' : ' hidden'}>
        <section class="card" id="i-general-card">${loading()}</section>
        <section class="card">
          <div class="row between"><h2>${esc(t('theme.title'))}</h2><button type="button" class="btn sm" id="i-theme-auto">${esc(t('theme.system'))}</button></div>
          <div id="i-themes" class="theme-grid inline" role="radiogroup" aria-label="${esc(t('theme.title'))}"></div>
          <div class="custom-accent-row" style="margin-top:12px">
            <label for="i-custom-accent">${esc(t('set.customAccent'))}</label>
            <div class="row" style="gap:6px">
              <input type="color" id="i-custom-accent" value="${esc(getCustomAccent() || '#7b6cf6')}">
              <button type="button" class="btn sm ghost" id="i-custom-accent-reset">${esc(t('set.resetAccent'))}</button>
            </div>
          </div>
        </section>
        <section class="card" id="i-sidebar-card">
          <h2>${esc(t('set.sidebarTitle'))}</h2>
          <p class="muted" style="font-size:13px">${esc(t('set.sidebarDesc'))}</p>
          <div class="chips" id="i-sidebar-toggles" style="margin-top:8px"></div>
        </section>
        <section class="card">
          <div class="row between" style="flex-wrap:wrap;gap:10px">
            <div><h2>${esc(t('onb.title'))}</h2><p class="muted" style="font-size:13px">${esc(t('onb.subtitle'))}</p></div>
            <button type="button" class="btn sm" id="i-open-onboarding">${esc(t('onb.openBtn'))}</button>
          </div>
        </section>
      </div>
      <div role="tabpanel" id="set-panel-ai" class="an-tabpanel"${activeSetTab === 'ai' ? '' : ' hidden'}>
        <section class="card" id="i-usage-card">
          <div class="row between">
            <h2>${esc(t('usage.title'))}</h2>
            <div class="usage-range-toggle">
              <button type="button" class="chip" data-udays="14" aria-pressed="${usageDays === 14}">${esc(t('usage.days14'))}</button>
              <button type="button" class="chip" data-udays="30" aria-pressed="${usageDays === 30}">${esc(t('usage.days30'))}</button>
            </div>
          </div>
          <div id="i-usage">${loading()}</div>
          <div id="i-budget" class="fields" hidden></div>
        </section>
        <section class="card" id="i-ai-card">${loading()}</section>
      </div>
      <div role="tabpanel" id="set-panel-enrichment" class="an-tabpanel"${activeSetTab === 'enrichment' ? '' : ' hidden'}>
        <section class="card" id="i-enrich-card">${loading()}</section>
        <section class="card">
          <div class="row between"><h2>${esc(t('set.enrichTitle'))}</h2><button type="button" class="btn sm primary" id="i-enrich-run">${esc(t('set.enrichRun'))}</button></div>
          <div class="muted" id="i-enrich-status"></div>
          <a class="btn sm" href="#verrijking" style="justify-self:start">${esc(t('enr.browse'))}</a>
        </section>
      </div>
      <div role="tabpanel" id="set-panel-system" class="an-tabpanel"${activeSetTab === 'system' ? '' : ' hidden'}>
        <div id="i-status" class="kpis">${loading()}</div>
        <section class="card"><h2>${esc(t('set.maintenance'))}</h2><div class="jobs">
          <div><b>${esc(t('set.library'))}</b><p class="muted" id="i-lib"></p><button type="button" class="btn sm" id="i-sync">${esc(t('set.resyncLocal'))}</button></div>
          <div id="i-moods-row" hidden><b>${esc(t('set.moods'))}</b><p class="muted">${esc(t('set.moodsDesc'))}</p><button type="button" class="btn sm" id="i-moods">${esc(t('set.fetchMoods'))}</button></div>
          <div><b>${esc(t('set.calTitle'))}</b><p class="muted" id="i-cal"></p><button type="button" class="btn sm" id="i-calibrate">${esc(t('set.calBtn'))}</button></div>
        </div></section>
        <section class="card" id="i-import-card">
          <h2>${esc(t('set.importTitle'))}</h2>
          <p class="muted" style="font-size:13px">${esc(t('set.importDesc'))}</p>
          <div class="row" style="gap:12px;margin-top:10px;flex-wrap:wrap">
            <label class="btn sm primary" for="i-import-files" style="cursor:pointer">${esc(t('set.importBtn'))}</label>
            <input id="i-import-files" type="file" accept=".json,application/json" multiple hidden>
            <label class="check"><input id="i-import-stats" type="checkbox" checked> ${esc(t('set.importStats'))}</label>
          </div>
          <div id="i-import-list" style="margin-top:10px"></div>
        </section>
        <section class="card">
          <div class="row between" style="flex-wrap:wrap;gap:10px">
            <div><h2>${esc(t('wn.heading'))}</h2><p class="muted" style="font-size:13px">${esc(t('bug.privacyNote'))}</p></div>
            <div class="row" style="gap:8px;flex-wrap:wrap">
              <button type="button" class="btn sm" id="i-whatsnew-btn">${esc(t('wn.openBtn'))}</button>
              <button type="button" class="btn sm" id="i-bugreport-btn">${esc(t('bug.heading'))}</button>
            </div>
          </div>
        </section>
        <details class="card" id="i-tech"><summary>${esc(t('set.techAlerts'))}</summary><div></div></details>
      </div>
    </form>
    <div id="i-save-bar" class="i-save-bar" hidden>
      <span>${esc(t('set.unsaved'))}</span>
      <div class="row">
        <button type="button" class="btn sm ghost" id="i-discard-btn">${esc(t('set.discard'))}</button>
        <button type="button" class="btn sm primary" id="i-save-float">${esc(t('common.save'))}</button>
      </div>
    </div>`;

  const setTab = (id, focus = false) => {
    activeSetTab = id;
    root.querySelectorAll('[data-set-tab]').forEach(b => {
      const on = b.dataset.setTab === id;
      b.setAttribute('aria-selected', on ? 'true' : 'false');
      b.tabIndex = on ? 0 : -1;
      if (on && focus) b.focus();
      if (on) b.scrollIntoView({ inline: 'center', block: 'nearest', behavior: 'smooth' });
    });
    ['general', 'ai', 'enrichment', 'system'].forEach(k => {
      const p = $(`#set-panel-${k}`, root);
      if (p) p.hidden = k !== id;
    });
  };
  const tabBar = $('.an-tabs-bar', root);
  tabBar.addEventListener('click', (e) => { const b = e.target.closest('[data-set-tab]'); if (b) setTab(b.dataset.setTab); });
  tabBar.addEventListener('keydown', (e) => {
    const order = ['general', 'ai', 'enrichment', 'system'];
    const i = order.indexOf(activeSetTab);
    if (e.key === 'ArrowRight') { e.preventDefault(); setTab(order[(i + 1) % order.length], true); }
    if (e.key === 'ArrowLeft') { e.preventDefault(); setTab(order[(i - 1 + order.length) % order.length], true); }
  });
  root.querySelectorAll('[data-udays]').forEach(b => {
    b.onclick = () => {
      usageDays = Number(b.dataset.udays);
      root.querySelectorAll('[data-udays]').forEach(x => x.setAttribute('aria-pressed', String(Number(x.dataset.udays) === usageDays)));
      if (lastUsageData) renderUsage(lastUsageData);
    };
  });

  renderThemeGrid($('#i-themes', root), { inline: true });
  $('#i-theme-auto', root).onclick = () => { applyTheme('auto'); toast(t('theme.switched', { name: t('theme.system') })); };
  $('#i-custom-accent', root).oninput = (e) => applyCustomAccent(e.target.value);
  $('#i-custom-accent-reset', root).onclick = () => { applyCustomAccent(''); $('#i-custom-accent', root).value = '#7b6cf6'; };
  renderSidebarToggles();
  $('#i-open-onboarding', root)?.addEventListener('click', () => { void openOnboardingModal({ onConfigured: () => { onConfigChanged(); loadSettings(); } }); });
  $('#i-whatsnew-btn', root)?.addEventListener('click', () => { void openWhatsNew(); });
  $('#i-bugreport-btn', root)?.addEventListener('click', () => { void openBugReport(); });
  $('#i-import-files', root).onchange = (e) => { if (e.target.files?.length) importHistoryFiles(e.target.files); e.target.value = ''; };
  $('#i-sync').onclick = (e) => busy(e.target, async () => { await apiPost('/api/library/sync'); toast(t('set.syncStarted')); setTimeout(status, 1500); });
  $('#i-moods').onclick = (e) => busy(e.target, async () => { const r = await apiPost('/api/moods/sync'); toast(t('set.moodsFetched', { n: num(r.moods) })); });
  $('#i-enrich-run').onclick = (e) => busy(e.target, async () => { await apiPost('/api/enrichment/run'); toast(t('set.enrichStarted')); setTimeout(status, 800); });
  $('#i-calibrate').onclick = (e) => busy(e.target, async () => { await apiPost('/api/analyzer/calibrate'); toast(t('set.calDone')); status(); });
  const formEl = $('#i-form');
  const markDirty = (dirty) => { formDirty = dirty; $('#i-save-bar').hidden = !dirty; };
  const isLocalPref = (el) => ['i-ui-lang', 'i-custom-accent', 'i-import-files', 'i-import-stats'].includes(el.id) || Boolean(el.dataset?.sidebarTab);
  formEl.addEventListener('input', (e) => { if (!isLocalPref(e.target)) markDirty(true); });
  formEl.addEventListener('change', (e) => { if (!isLocalPref(e.target)) markDirty(true); });
  $('#i-discard-btn').onclick = () => { form(); markDirty(false); };
  $('#i-save-float').onclick = (e) => busy(e.currentTarget, save);
  formEl.onsubmit = (e) => { e.preventDefault(); busy($('#i-save-float'), save); };
}

export async function loadSettings() {
  status();
  loadImports();
  renderSidebarToggles();
  try {
    const [cfg, modelRes, usage, budget] = await Promise.all([
      apiGet('/api/config'),
      apiGet('/api/models').then(d => d.providers || {}),
      apiGet('/api/usage?days=31').catch(() => null),
      apiGet('/api/ai/budget').catch(() => null),
    ]);
    config = cfg;
    models = modelRes;
    lastUsageData = usage;
    formDirty = false;
    $('#i-save-bar').hidden = true;
    form();
    renderUsage(usage);
    renderBudget(budget);
  } catch (e) { $('#i-general-card').innerHTML = problem(e); }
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
    const errLine = enrich.last_error ? `<div style="color:var(--let)">${esc(enrich.last_error)}</div>` : '';
    const trNL = Number(enrich.translations_nl || 0);
    const ltDone = Number(enrich.lyric_themes_enriched || 0);
    const ltTotal = Number(enrich.lyric_themes_total || 0);
    const ltPct = ltTotal > 0 ? Math.min(100, Math.round((ltDone / ltTotal) * 1000) / 10) : 0;
    const aiStrip = (enrich.apple_intelligence_available || trNL > 0 || ltTotal > 0)
      ? `<div class="enrich-ai-strip">
          <div class="row between" style="gap:8px;flex-wrap:wrap;font-size:12px">
            <span class="ai-source-tag">✦ Apple Intelligence${enrich.apple_intelligence_available ? ` · ${esc(t('set.aiLocalReady'))}` : ''}</span>
            <span class="muted">${esc(t('set.enrichAIStats', { tr: num(trNL), a: num(ltDone), b: num(ltTotal) }))}</span>
          </div>
          ${ltTotal > 0 ? `<div class="enrich-ai-bar" role="progressbar" aria-valuenow="${Math.round(ltPct)}" aria-valuemin="0" aria-valuemax="100" aria-label="${esc(t('set.enrichThemesBar'))}"><i style="width:${Math.max(ltDone > 0 ? 1 : 0, ltPct)}%"></i></div>` : ''}
        </div>`
      : '';
    const logItems = (enrich.recent_log || []).slice(0, 6).map(entry =>
      `<li>${esc(entry.target)}${entry.sources?.length ? ` <span class="muted">(${esc(entry.sources.join(', '))})</span>` : ''}</li>`
    ).join('');
    enrichEl.innerHTML = `<div>${stateLine}</div><div>${countsLine}</div><div style="font-size:12px">${esc(srcLine)}</div>${aiStrip}${storageLine}${errLine}${logItems ? `<ul class="lines" style="margin-top:6px;font-size:12px">${logItems}</ul>` : ''}`;
  } else {
    enrichEl.textContent = t('set.enrichCounts', { a: num(cfg?.enrichment_artists_count || 0), b: num(cfg?.enrichment_albums_count || 0) });
  }
  $('#i-cal').textContent = cal.calibrated ? t('set.calStatus', { n: num(cal.labelled_count), when: when(cal.updated_at) }) : t('set.calNone');
  const alerts = diag?.activeAlerts || [];
  $('#i-tech div').innerHTML = `<p class="muted mono" style="font-size:12px">RoonSage ${esc(cfg?.version || '')}</p>${alerts.length ? `<ul class="lines">${alerts.map(x => `<li><b>${esc(x.title)}</b> ${esc(x.detail)}</li>`).join('')}</ul>` : `<p>${esc(t('set.noAlerts'))}</p>`}`;
  if (lib?.is_syncing || enrich?.running) poll = setTimeout(status, 5000);
}

/// The most the AI may cost in a month. Empty or 0 is no limit; above it mixes come from the library.
function renderBudget(budget) {
  const el = $('#i-budget');
  if (!el) return;
  el.hidden = !budget;
  if (!budget) return;
  const limit = Number(budget.monthly_limit ?? 0);
  el.innerHTML = `<label class="field">${esc(t('budget.label'))}<input id="i-budget-limit" type="number" inputmode="decimal" min="0" max="999999" step="0.01" value="${limit > 0 ? limit : ''}" placeholder="${esc(t('budget.none'))}"></label>
    <div class="row"><button type="button" class="btn sm">${esc(t('common.save'))}</button></div>
    <small class="wide ${budget.exhausted ? 'bad' : 'muted'}" role="status">${esc(budget.exhausted ? t('budget.used') : limit > 0 ? t('budget.left', { spent: money(budget.spent), limit: money(limit) }) : t('budget.hint'))}</small>`;
  const keep = () => busy($('button', el), async () => {
    renderBudget(await apiPost('/api/ai/budget', { monthly_limit: Number($('#i-budget-limit').value || 0) }));
    toast(t('budget.saved'));
  });
  $('button', el).onclick = keep;
  // This sits inside the settings form but is saved by itself.
  el.oninput = el.onchange = (e) => e.stopPropagation();
  el.onkeydown = (e) => { if (e.key === 'Enter') { e.preventDefault(); void keep(); } };
}

function renderUsage(data) {
  const el = $('#i-usage');
  if (!el) return;
  const rows = data?.rows || [];
  if (!rows.length) {
    const free = config?.llm_provider === 'Ollama' || config?.llm_provider === 'Apple Intelligence';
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
  for (let i = usageDays - 1; i >= 0; i -= 1) {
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
    <div class="usage-kpis">
      <div class="kpi usage-kpi-month"><span class="kpi-label">${esc(t('usage.month'))}</span><span class="kpi-val">${esc(money(monthCost))}</span><span class="kpi-sub">${esc(tokens(monthTok))} tokens</span></div>
      <div class="kpi"><span class="kpi-label">${esc(t('usage.today'))}</span><span class="kpi-val">${esc(money(todayCost))}</span><span class="kpi-sub">${esc(tokens(todayTok))} tokens</span></div>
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

  $('#i-general-card').innerHTML = `<h2>${esc(t('set.sectionLanguage'))}</h2><div class="fields">
    <label class="field">${esc(t('set.uiLang'))}<select id="i-ui-lang">${opt('en', 'English', lang())}${opt('nl', 'Nederlands', lang())}</select></label>
    <label class="field">${esc(t('set.playlistLang'))}<select name="playlist_language">${opt('english', t('set.english'), c.playlist_language)}${opt('dutch', t('set.dutch'), c.playlist_language)}</select></label></div>
    <h2>${esc(t('set.sectionWeather'))}</h2><div class="fields"><label class="check wide"><input type="checkbox" name="weather_enabled" ${c.weather_enabled ? 'checked' : ''}> ${esc(t('set.weatherOn'))}</label>
    <div class="field wide"><label class="field-lbl" for="i-city-query">${esc(t('set.citySearch'))}</label>
      <div class="row" style="gap:8px;flex-wrap:wrap">
        <input id="i-city-query" type="search" aria-label="${esc(t('set.citySearch'))}" placeholder="${esc(t('set.cityPlaceholder'))}" style="flex:1;min-width:160px">
        <button type="button" class="btn sm" id="i-city-btn">${esc(t('set.citySearchBtn'))}</button>
      </div>
      <div id="i-city-results" class="chips" style="margin-top:6px" hidden></div>
    </div>
    <label class="field">${esc(t('set.lat'))}<input name="weather_lat" inputmode="decimal" placeholder="52.37" value="${zeroCoords ? '' : coord(c.weather_lat)}"></label>
    <label class="field">${esc(t('set.lon'))}<input name="weather_lon" inputmode="decimal" placeholder="4.90" value="${zeroCoords ? '' : coord(c.weather_lon)}"></label></div>
    <details class="set-adv"><summary>${esc(t('set.advanced'))}</summary>
    <p class="muted" style="font-size:13px">${esc(t('set.advancedHint'))}</p>
    <h2>${esc(t('set.sectionMixes'))}</h2><div class="fields">
    <label class="field">${esc(t('set.libraryMode'))}<select name="library_mode">${opt('roon', t('set.modeRoon'), mode)}${opt('plex_roon', t('set.modePlexRoon'), mode)}</select></label>
    <label class="field">${esc(t('set.lbUser'))}<input name="listenbrainz_user" value="${esc(c.listenbrainz_user)}" autocapitalize="off" autocomplete="off"></label>
    <label class="field wide">${esc(t('set.roonDir'))}<input name="roon_playlist_dir" value="${esc(c.roon_playlist_dir)}" placeholder="${esc(t('set.roonDirHint'))}" autocapitalize="off">
      ${c.roon_playlist_dir_is_default ? `<small class="muted">${esc(t('set.roonDirDefault', { dir: c.roon_playlist_dir_in_use }))}</small>` : c.roon_playlist_dir_in_use === '' ? `<small class="muted">${esc(t('set.roonDirNone'))}</small>` : ''}</label></div>
    <h2>${esc(t('set.holidayTitle'))}</h2><div class="fields">
    <label class="check wide"><input type="checkbox" name="holiday_filter_enabled" ${c.holiday_filter_enabled !== false ? 'checked' : ''}> ${esc(t('set.holidayOn'))}</label>
    <label class="field">${esc(t('set.holidayStart'))}<input name="holiday_start_mmdd" maxlength="5" placeholder="11-15" value="${esc(c.holiday_start_mmdd || '11-15')}"></label>
    <label class="field">${esc(t('set.holidayEnd'))}<input name="holiday_end_mmdd" maxlength="5" placeholder="01-06" value="${esc(c.holiday_end_mmdd || '01-06')}"></label>
    <label class="field">${esc(t('set.concertsCity'))}<input name="concerts_city" placeholder="Amsterdam" value="${esc(c.concerts_city || '')}"></label>
    <label class="check"><input type="checkbox" name="news_feeds_enabled" ${c.news_feeds_enabled ? 'checked' : ''}> ${esc(t('set.newsOn'))}</label></div>
    ${isNativeApp() ? `<h2>${esc(t('set.serverTitle'))}</h2><div class="row"><button type="button" class="btn sm" id="i-change-server">${esc(t('err.changeServer'))}</button></div>` : ''}
    </details>`;
  $('#i-change-server')?.addEventListener('click', changeNativeServer);

  $('#i-enrich-card').innerHTML = `<h2>${esc(t('set.sectionEnrich'))}</h2><div class="fields">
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
    <label class="field" data-key-for="enrichment_discogs" ${c.enrichment_discogs ? '' : 'hidden'}>${esc(t('set.discogsToken'))}<input name="discogs_token" type="password" autocomplete="new-password" placeholder="${esc(c.has_discogs_token ? t('set.keySet') : t('set.keyEmpty'))}"></label>
    <label class="field" data-key-for="enrichment_genius" ${c.enrichment_genius ? '' : 'hidden'}>${esc(t('set.geniusToken'))}<input name="genius_token" type="password" autocomplete="new-password" placeholder="${esc(c.has_genius_token ? t('set.keySet') : t('set.keyEmpty'))}"></label>
    <label class="field" data-key-for="enrichment_audiodb" ${c.enrichment_audiodb !== false ? '' : 'hidden'}>${esc(t('set.audiodbKey'))}<input name="audiodb_api_key" type="password" autocomplete="new-password" placeholder="${esc(c.has_audiodb_key ? t('set.keySet') : t('set.audiodbDefault'))}"></label>
    <label class="field" data-key-for="enrichment_lastfm" ${c.enrichment_lastfm ? '' : 'hidden'}>${esc(t('set.lastfmKey'))}<input name="lastfm_api_key" type="password" autocomplete="new-password" placeholder="${esc(c.has_lastfm_api_key ? t('set.keySet') : t('set.keyEmpty'))}"></label>
    <label class="field wide">${esc(t('set.enrichStorage'))}<input name="enrichment_storage_path" value="${esc(c.enrichment_storage_path || '')}" placeholder="${esc(t('set.enrichStorageHint'))}" autocapitalize="off" autocomplete="off"></label>
    <p class="muted" id="i-enrich-size" style="grid-column:1/-1;margin:0;font-size:12px">${esc(t('set.enrichSpaceLine', { size: fmtBytes(c.enrichment_data_bytes ?? 0), a: num(c.enrichment_artists_count || 0), b: num(c.enrichment_albums_count || 0), s: num(c.enrichment_songs_count || 0) }))}</p></div>
    <h2>${esc(t('set.soulsyncTitle'))}</h2><div class="fields">
    <label class="field">${esc(t('set.soulsyncUrl'))}<input name="soulsync_url" value="${esc(c.soulsync_url || '')}" placeholder="http://localhost:8008" inputmode="url" autocapitalize="off" autocomplete="off"></label>
    <label class="field">${esc(t('set.soulsyncKey'))}<input name="soulsync_api_key" type="password" autocomplete="new-password" placeholder="${esc(c.has_soulsync_key ? t('set.keySet') : t('set.keyEmpty'))}"></label></div>`;

  $('#i-ai-card').innerHTML = `<h2>AI</h2><div class="fields"><label class="field">${esc(t('set.provider'))}<select name="llm_provider">${(c.llm_providers || []).map(p => opt(p, p === 'Custom' ? t('set.custom') : p, c.llm_provider)).join('')}</select></label>
    <label class="field">${esc(t('set.model'))}<input name="llm_model" value="${esc(c.llm_model)}" list="i-models" autocapitalize="off" autocomplete="off"><datalist id="i-models"></datalist></label>
    <label class="field wide" id="i-url">${esc(t('set.baseUrl'))}<input name="llm_base_url" value="${esc(c.llm_base_url)}" inputmode="url" autocapitalize="off"></label>
    <label class="field wide" id="i-key">${esc(t('set.apiKey'))}<input name="llm_api_key" type="password" autocomplete="new-password" placeholder="${esc(c.has_api_key ? t('set.keySet') : t('set.keyEmpty'))}"></label>
    <div class="row wide" style="gap:10px;align-items:center;flex-wrap:wrap"><button type="button" class="btn sm" id="i-ai-test">${esc(t('onb.testBtn'))}</button><span id="i-ai-test-msg" class="muted" role="status" hidden></span></div></div>
    <h2>${esc(t('set.aiFeaturesTitle'))}</h2>
    <p class="ai-features-intro">${esc(t('set.aiFeaturesIntro'))}</p>
    ${c.apple_intelligence_available ? `<div class="ai-apple-banner">
      <div>
        <span class="ai-source-tag">✦ Apple Intelligence · €0</span>
        <p>${esc(t('set.aiAppleBannerDesc'))}</p>
      </div>
      <button type="button" class="btn sm primary" id="i-ai-optimize-local">${esc(t('set.aiOptimizeLocal'))}</button>
    </div>` : ''}
    <div class="ai-features" id="i-ai-features"></div>
    <div class="card-sub-fields" style="margin-top:14px;padding-top:14px;border-top:1px solid var(--lijn);display:grid;gap:10px">
      <label class="field wide">${esc(t('set.djPersona'))}<input name="dj_host_persona" maxlength="240" value="${esc(c.dj_host_persona || '')}" placeholder="${esc(t('set.djPersonaHint'))}" autocomplete="off"></label>
      <label class="check"><input type="checkbox" id="i-dj-whisper" ${(localStorage.getItem('roonsage_stage_whisper') ?? 'yes') !== 'no' ? 'checked' : ''}> ${esc(t('set.djWhisper'))}</label>
    </div>`;

  $('#i-enrich-card').onchange = (e) => {
    const name = e.target?.name;
    if (!name) return;
    const keyWrap = $(`[data-key-for="${name}"]`, root);
    if (keyWrap) keyWrap.hidden = !e.target.checked;
  };
  const whisperToggle = $('#i-dj-whisper', root);
  if (whisperToggle) {
    whisperToggle.onchange = () => {
      try { localStorage.setItem('roonsage_stage_whisper', whisperToggle.checked ? 'yes' : 'no'); } catch (_) { /* session only */ }
    };
  }
  $('#i-ui-lang', root).onchange = (e) => { setLang(e.target.value); location.reload(); };
  const cityBtn = $('#i-city-btn', root);
  const cityInput = $('#i-city-query', root);
  const cityBox = $('#i-city-results', root);
  const runCitySearch = async () => {
    const q = (cityInput?.value || '').trim();
    if (q.length < 2 || !cityBox) return;
    cityBox.hidden = false;
    cityBox.innerHTML = `<span class="muted">${esc(t('common.loading'))}</span>`;
    try {
      const res = await apiGet(`/api/geocode?q=${encodeURIComponent(q)}`);
      const items = res?.results || [];
      if (!items.length) { cityBox.innerHTML = `<span class="muted">${esc(t('set.cityNone'))}</span>`; return; }
      cityBox.innerHTML = items.map((it, idx) => {
        const label = [it.name, it.admin1, it.country].filter(Boolean).join(', ');
        return `<button type="button" class="chip" data-city-idx="${idx}">${esc(label)}</button>`;
      }).join('');
      cityBox.onclick = (ev) => {
        const b = ev.target.closest('[data-city-idx]');
        if (!b) return;
        const picked = items[Number(b.dataset.cityIdx)];
        if (!picked) return;
        const latEl = $('[name=weather_lat]', root);
        const lonEl = $('[name=weather_lon]', root);
        if (latEl) latEl.value = coord(Number(picked.lat));
        if (lonEl) lonEl.value = coord(Number(picked.lon));
        const label = [picked.name, picked.country].filter(Boolean).join(', ');
        cityBox.hidden = true;
        formDirty = true;
        $('#i-save-bar').hidden = false;
        toast(t('set.cityPicked', { name: label }));
      };
    } catch (_) {
      cityBox.innerHTML = `<span class="muted">${esc(t('set.cityNone'))}</span>`;
    }
  };
  if (cityBtn) cityBtn.onclick = () => busy(cityBtn, runCitySearch);
  if (cityInput) cityInput.onkeydown = (e) => { if (e.key === 'Enter') { e.preventDefault(); runCitySearch(); } };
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
    const keyField = $('#i-key');
    if (keyField) keyField.hidden = provider.value === 'Apple Intelligence';
    $('#i-models').innerHTML = modelOptions(provider.value);
  };
  provider.onchange = () => { $('[name=llm_model]', root).value = ''; suit(); };
  suit();
  $('#i-ai-test', root)?.addEventListener('click', (e) => busy(e.currentTarget, async () => {
    const msg = $('#i-ai-test-msg', root);
    const payload = {
      llm_provider: provider.value,
      llm_model: $('[name=llm_model]', root)?.value.trim() || '',
      llm_base_url: $('[name=llm_base_url]', root)?.value.trim() || '',
      llm_api_key: $('[name=llm_api_key]', root)?.value.trim() || undefined,
    };
    const res = await apiPost('/api/ai/test', payload).catch(err => ({ ok: false, detail: err.message }));
    if (msg) {
      msg.hidden = false;
      msg.classList.toggle('bad', !res?.ok);
      msg.textContent = res?.ok ? t('onb.testOk', { model: res.model || payload.llm_provider }) : (res?.detail || t('onb.testFail'));
    }
  }));

  const featuresBox = $('#i-ai-features', root);
  const featureOrder = ['mix', 'host', 'prompt', 'album', 'discovery', 'chat'];
  const savedFeatures = c.llm_features || {};
  const provKeys = c.llm_provider_keys || {};
  const allProvs = c.llm_providers || [];
  featuresBox.innerHTML = featureOrder.map((fid) => {
    const f = savedFeatures[fid] || { enabled: true, provider: '', model: '', base_url: '' };
    const effectiveProv = f.provider || c.llm_provider || 'Ollama';
    const altCloud = f.provider && f.provider !== c.llm_provider && f.provider !== 'Ollama' && f.provider !== 'Apple Intelligence';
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
      const isAltCloud = Boolean(p && p !== provider.value && p !== 'Ollama' && p !== 'Apple Intelligence');
      keyWrap.hidden = !isAltCloud;
      if (isAltCloud) {
        keyWrap.firstChild.textContent = t('set.aiAltKey', { p });
        $('[data-f-key]', keyWrap).placeholder = provKeys[p] ? t('set.keySet') : t('set.keyEmpty');
      }
      $('[data-f-model]', row).value = '';
    }
  };

  $('#i-ai-optimize-local', root)?.addEventListener('click', () => {
    ['host', 'prompt', 'album', 'discovery'].forEach((fid) => {
      const row = $(`[data-ai-feature="${fid}"]`, featuresBox);
      if (!row) return;
      const sel = $('[data-f-provider]', row);
      if (!sel || ![...sel.options].some(o => o.value === 'Apple Intelligence')) return;
      sel.value = 'Apple Intelligence';
      sel.dispatchEvent(new Event('change', { bubbles: true }));
    });
    toast(t('set.aiOptimizedToast'));
  });
}

const coord = (v) => {
  if (typeof v !== 'number') return '';
  const s = String(Math.round(v * 100) / 100);
  return lang() === 'nl' ? s.replace('.', ',') : s;
};

async function save() {
  const f = new FormData($('#i-form')), body = Object.fromEntries(f);
  body.weather_enabled = f.has('weather_enabled');
  body.holiday_filter_enabled = f.has('holiday_filter_enabled');
  body.news_feeds_enabled = f.has('news_feeds_enabled');
  body.enrichment_wikipedia = f.has('enrichment_wikipedia');
  body.enrichment_musicbrainz = f.has('enrichment_musicbrainz');
  body.enrichment_discogs = f.has('enrichment_discogs');
  body.enrichment_lastfm = f.has('enrichment_lastfm');
  body.enrichment_deezer = f.has('enrichment_deezer');
  body.enrichment_audiodb = f.has('enrichment_audiodb');
  body.enrichment_genius = f.has('enrichment_genius');
  body.enrichment_ttl_days = Number(body.enrichment_ttl_days ?? 0);
  body.enrichment_storage_path = String(body.enrichment_storage_path ?? '').trim();
  body.dj_host_persona = String(body.dj_host_persona ?? '').trim().slice(0, 240);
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
  if (!body.soulsync_api_key) delete body.soulsync_api_key;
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

const TAB_LABELS = {
  ontdekken: 'nav.discover',
  automatisch: 'nav.auto',
  zoeken: 'nav.search',
  smaak: 'nav.taste',
  jaar: 'nav.year',
  verrijking: 'nav.enrich',
  analyzer: 'nav.analyzer',
};

function renderSidebarToggles() {
  const box = $('#i-sidebar-toggles', root);
  if (!box) return;
  const hidden = loadHiddenTabs();
  box.innerHTML = OPTIONAL_TABS.map(id => `
    <label class="chip" style="display:inline-flex;align-items:center;gap:6px;cursor:pointer">
      <input type="checkbox" data-sidebar-tab="${id}" ${hidden.has(id) ? '' : 'checked'}>
      <span>${esc(t(TAB_LABELS[id] || id))}</span>
    </label>`).join('');
  box.onchange = (e) => {
    const id = e.target?.dataset?.sidebarTab;
    if (id) setTabVisible(id, e.target.checked);
  };
}

async function loadImports() {
  const el = $('#i-import-list', root);
  if (!el) return;
  try {
    const { imports } = await apiGet('/api/history/imports');
    if (!imports?.length) { el.innerHTML = `<p class="muted" style="font-size:12.5px">${esc(t('set.importEmpty'))}</p>`; return; }
    el.innerHTML = imports.map(r => `<div class="row between" style="padding:6px 0;border-top:1px solid var(--lijn)">
      <span><b style="text-transform:capitalize">${esc(r.source)}</b> <small class="mono muted">${num(r.count)} plays</small></span>
      <button type="button" class="btn sm danger" data-del-import="${esc(r.source)}">${esc(t('set.importRemove'))}</button>
    </div>`).join('');
    el.onclick = (e) => {
      const b = e.target.closest('[data-del-import]');
      if (!b) return;
      busy(b, async () => { await apiDelete(`/api/history/import/${encodeURIComponent(b.dataset.delImport)}`); loadImports(); });
    };
  } catch (_) { el.innerHTML = ''; }
}

async function importHistoryFiles(files) {
  const includeInStats = Boolean($('#i-import-stats', root)?.checked ?? true);
  const bySource = { spotify: [], youtube: [] };
  for (const file of files) {
    try {
      const parsed = JSON.parse(await file.text());
      if (!Array.isArray(parsed)) continue;
      for (const row of parsed) {
        // Spotify Extended Streaming History
        if (row.master_metadata_track_name && row.master_metadata_album_artist_name && Number(row.ms_played) >= 30000 && row.ts) {
          bySource.spotify.push({ title: row.master_metadata_track_name, artist: row.master_metadata_album_artist_name, album: row.master_metadata_album_album_name || null, played_at: row.ts });
        // Spotify Basic Streaming History
        } else if (row.trackName && row.artistName && Number(row.msPlayed) >= 30000 && row.endTime) {
          bySource.spotify.push({ title: row.trackName, artist: row.artistName, album: null, played_at: row.endTime.replace(' ', 'T') + ':00Z' });
        // YouTube Music Takeout watch-history.json
        } else if (row.header === 'YouTube Music' && row.title && row.subtitles?.[0]?.name && row.time) {
          const cleanTitle = String(row.title).replace(/^Watched\s+/i, '').trim();
          const cleanArtist = String(row.subtitles[0].name).replace(/\s*-\s*Topic$/i, '').trim();
          if (cleanTitle && cleanArtist) bySource.youtube.push({ title: cleanTitle, artist: cleanArtist, album: null, played_at: row.time });
        }
      }
    } catch (_) { /* skip invalid json file */ }
  }
  let importedAny = false;
  for (const [source, list] of Object.entries(bySource)) {
    if (!list.length) continue;
    importedAny = true;
    let totalNew = 0;
    for (let i = 0; i < list.length; i += 2000) {
      const res = await apiPost('/api/history/import', { source, include_in_stats: includeInStats, plays: list.slice(i, i + 2000) });
      totalNew += Number(res.inserted || 0);
    }
    toast(t('set.importDone', { n: num(totalNew), src: source }));
  }
  if (!importedAny) toast(t('common.nothingFound'), { bad: true });
  loadImports();
}
