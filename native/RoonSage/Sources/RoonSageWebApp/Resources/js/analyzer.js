import { apiGet, apiPost } from './api.js';
import { t, locale } from './i18n.js';
import { $, $$, esc, num, timeLeft, toast, failed, busy, ask, loading, problem, when, foldClass, foldMore } from './ui.js';

let root;
let activeSubTab = 'pipeline';
let pollTimer = null;
let inTab = false;
let overview = null;
let unreadable = [];
let healthInbox = null;
let healthFocusIdx = 0;
let devices = null;
let diag = null;
let problemFilter = '';
let check = null, checkTimer = null;
let eventFilter = 'all';
let tuningOpen = false;
let tuningDirty = false;
let doneStagesOpen = false;
let pendingFolderEdit = null;
let ringObserverReady = false;
let prevSpeedSample = null;

const fmtBytes = (bytes) => {
  const b = Number(bytes || 0);
  if (b < 1024) return `${b} B`;
  if (b < 1024 ** 2) return `${(b / 1024).toFixed(1)} KB`;
  if (b < 1024 ** 3) return `${(b / (1024 ** 2)).toFixed(1)} MB`;
  return `${(b / (1024 ** 3)).toFixed(2)} GB`;
};

const fmtUptime = (secs) => {
  const s = Math.max(0, Math.round(Number(secs || 0)));
  const d = Math.floor(s / 86400);
  const h = Math.floor((s % 86400) / 3600);
  const m = Math.floor((s % 3600) / 60);
  if (d > 0) return `${d}d ${h}h`;
  if (h > 0) return `${h}h ${m}m`;
  if (m > 0) return `${m}m`;
  return `${s}s`;
};

const basename = (p) => {
  const parts = String(p || '').split(/[\\/]/);
  return parts[parts.length - 1] || String(p || '');
};

const pct = (done, total) => {
  const tot = Number(total || 0);
  if (tot <= 0) return 0;
  return Math.max(0, Math.min(100, (Number(done || 0) / tot) * 100));
};

export function initAnalyzer() {
  root = $('#tab-analyzer');
  if (!root) return;
  root.innerHTML = `
    <div class="an-hero-head">
      <div class="page-head">
        <div>
          <div class="an-title-row">
            <h1>${esc(t('an.heading'))}</h1>
            <span id="an-state-pill" class="pill">—</span>
          </div>
          <p class="lead" id="an-lead">${esc(t('an.lead'))}</p>
        </div>
        <div class="row" id="an-top-actions">
          <button type="button" class="btn primary sm" id="an-btn-primary">${esc(t('an.startPipeline'))}</button>
          <button type="button" class="btn sm" id="an-btn-calibrate">${esc(t('an.calibrate'))}</button>
          <button type="button" class="btn sm ghost" id="an-btn-refresh">${esc(t('an.refresh'))}</button>
        </div>
      </div>
      <p id="an-status-line" class="an-status-line" role="status" aria-live="polite"></p>
    </div>

    <div class="an-tabs-bar" role="tablist" aria-label="${esc(t('an.tabsAria'))}">
      <button type="button" role="tab" id="an-tab-pipeline" class="an-tab" data-sub="pipeline" aria-selected="true">${esc(t('an.tabPipeline'))}</button>
      <button type="button" role="tab" id="an-tab-problems" class="an-tab" data-sub="problems" aria-selected="false" tabindex="-1">${esc(t('an.tabProblems'))}<span class="an-badge" id="an-badge-problems" hidden>0</span></button>
      <button type="button" role="tab" id="an-tab-health" class="an-tab" data-sub="health" aria-selected="false" tabindex="-1">${esc(t('an.tabHealth'))}<span class="an-badge warn" id="an-badge-health" hidden>0</span></button>
      <button type="button" role="tab" id="an-tab-devices" class="an-tab" data-sub="devices" aria-selected="false" tabindex="-1">${esc(t('an.tabDevices'))}<span class="an-badge warn" id="an-badge-devices" hidden>0</span></button>
      <button type="button" role="tab" id="an-tab-diagnostics" class="an-tab" data-sub="diagnostics" aria-selected="false" tabindex="-1">${esc(t('an.tabDiagnostics'))}<span class="an-badge bad" id="an-badge-diag" hidden>0</span></button>
    </div>

    <div role="tabpanel" id="an-panel-pipeline" class="an-tabpanel" aria-labelledby="an-tab-pipeline">${loading()}</div>
    <div role="tabpanel" id="an-panel-problems" class="an-tabpanel" aria-labelledby="an-tab-problems" hidden>${loading()}</div>
    <div role="tabpanel" id="an-panel-health" class="an-tabpanel" aria-labelledby="an-tab-health" hidden>${loading()}</div>
    <div role="tabpanel" id="an-panel-devices" class="an-tabpanel" aria-labelledby="an-tab-devices" hidden>${loading()}</div>
    <div role="tabpanel" id="an-panel-diagnostics" class="an-tabpanel" aria-labelledby="an-tab-diagnostics" hidden>${loading()}</div>
  `;

  const tablist = $('.an-tabs-bar', root);
  tablist.addEventListener('click', (e) => {
    const btn = e.target.closest('.an-tab');
    if (btn) selectSubTab(btn.dataset.sub, { focus: false });
  });
  tablist.addEventListener('keydown', (e) => {
    const tabs = $$('.an-tab', tablist);
    const idx = tabs.findIndex(el => el.dataset.sub === activeSubTab);
    if (idx < 0) return;
    let next = -1;
    if (e.key === 'ArrowRight') next = (idx + 1) % tabs.length;
    else if (e.key === 'ArrowLeft') next = (idx - 1 + tabs.length) % tabs.length;
    else if (e.key === 'Home') next = 0;
    else if (e.key === 'End') next = tabs.length - 1;
    if (next >= 0) {
      e.preventDefault();
      selectSubTab(tabs[next].dataset.sub, { focus: true });
    }
  });

  $('#an-btn-primary', root).onclick = (e) => busy(e.currentTarget, async () => {
    const running = Boolean(overview?.is_any_worker_active && !overview?.is_paused);
    const action = running ? 'pause_all' : (overview?.stats?.total > 0 ? 'resume_all' : 'start_pipeline');
    await apiPost('/api/analyzer/action', { action });
    toast(running ? t('an.toastPaused') : t('an.toastStarted'));
    await fetchAll();
  });

  $('#an-btn-calibrate', root).onclick = (e) => busy(e.currentTarget, async () => {
    await apiPost('/api/analyzer/calibrate');
    toast(t('set.calDone'));
    await fetchAll();
  });

  $('#an-btn-refresh', root).onclick = (e) => busy(e.currentTarget, async () => {
    await apiPost('/api/analyzer/action', { action: 'refresh' }).catch(() => {});
    await fetchAll();
  });

  document.addEventListener('visibilitychange', () => {
    if (document.hidden) clearTimeout(pollTimer);
    else if (inTab) scheduleNextPoll();
  });
  root.addEventListener('keydown', (e) => {
    if (activeSubTab !== 'health' || e.target.matches('input, select, textarea')) return;
    const rows = $$('.health-finding', $('#an-panel-health', root));
    if (!rows.length) return;
    if (e.key === 'j' || e.key === 'ArrowDown') {
      e.preventDefault();
      healthFocusIdx = Math.min(rows.length - 1, healthFocusIdx + 1);
      rows[healthFocusIdx].focus();
    } else if (e.key === 'k' || e.key === 'ArrowUp') {
      e.preventDefault();
      healthFocusIdx = Math.max(0, healthFocusIdx - 1);
      rows[healthFocusIdx].focus();
    }
  });
}

function selectSubTab(sub, { focus = false } = {}) {
  activeSubTab = sub;
  $$('.an-tab', root).forEach((btn) => {
    const on = btn.dataset.sub === sub;
    btn.setAttribute('aria-selected', on ? 'true' : 'false');
    btn.tabIndex = on ? 0 : -1;
    if (on && focus) btn.focus();
  });
  $$('.an-tabpanel', root).forEach((p) => {
    p.hidden = p.id !== `an-panel-${sub}`;
  });
  const activeTabBtn = $(`#an-tab-${sub}`, root);
  activeTabBtn?.scrollIntoView({ block: 'nearest', inline: 'center' });
  renderActiveSubTab();
  if (inTab) fetchSubTabData(sub);
}

export function loadAnalyzer() {
  inTab = true;
  selectSubTab(activeSubTab);
  fetchAll();
}

export function stopAnalyzerPoll() {
  inTab = false;
  clearTimeout(pollTimer);
  pollTimer = null;
}

function scheduleNextPoll() {
  clearTimeout(pollTimer);
  if (!inTab || document.hidden) return;
  const active = Boolean(overview?.is_any_worker_active || overview?.clap?.state === 'downloading' || overview?.clap?.state === 'loading');
  pollTimer = setTimeout(fetchAll, active ? 2500 : 12000);
}

async function fetchAll() {
  if (!inTab) return;
  const get = (p) => apiGet(p).catch((e) => ({ __error: e }));
  const [ov, dev, dg] = await Promise.all([
    get('/api/analyzer/overview'),
    get('/api/analyzer/devices'),
    get('/api/analyzer/diagnostics'),
  ]);
  if (ov && !ov.__error) overview = ov;
  if (dev && !dev.__error) devices = dev;
  if (dg && !dg.__error) diag = dg;
  tabError.devices = dev?.__error;
  tabError.diagnostics = dg?.__error;
  if (activeSubTab === 'problems') {
    const un = await get('/api/analyzer/unreadable');
    if (un && !un.__error) unreadable = un.files || [];
    tabError.problems = un?.__error;
  }
  if (ov?.__error && !overview) {
    $('#an-panel-pipeline', root).innerHTML = problem(ov.__error);
  }
  updateHeaderAndBadges();
  renderActiveSubTab();
  scheduleNextPoll();
}

/// Why a tab has nothing to show, per tab. What was loaded before stays.
const tabError = {};
const waiting = (sub) => (tabError[sub] ? problem(tabError[sub]) : loading());

async function fetchSubTabData(sub) {
  if (sub === 'problems') {
    try {
      const res = await apiGet('/api/analyzer/unreadable');
      unreadable = res.files || [];
      tabError.problems = null;
    } catch (e) { tabError.problems = e; }
    renderProblems();
  } else if (sub === 'health') {
    try { healthInbox = await apiGet('/api/analyzer/health-inbox'); tabError.health = null; } catch (e) { tabError.health = e; }
    renderHealth();
  } else if (sub === 'devices') {
    try { devices = await apiGet('/api/analyzer/devices'); tabError.devices = null; } catch (e) { tabError.devices = e; }
    renderDevices();
  } else if (sub === 'diagnostics') {
    try { diag = await apiGet('/api/analyzer/diagnostics'); tabError.diagnostics = null; } catch (e) { tabError.diagnostics = e; }
    renderDiagnostics();
  }
}

function updateHeaderAndBadges() {
  const pill = $('#an-state-pill', root);
  const btn = $('#an-btn-primary', root);
  const statusLine = $('#an-status-line', root);
  if (!overview || overview.available === false) {
    if (pill) { pill.className = 'pill warn'; pill.textContent = t('set.unavailable'); }
    if (btn) btn.disabled = true;
    return;
  }
  if (btn) btn.disabled = false;

  const running = Boolean(overview.is_any_worker_active && !overview.is_paused);
  if (overview.volume_missing) {
    pill.className = 'pill bad';
    pill.textContent = t('an.stateVolumeMissing');
  } else if (overview.is_paused) {
    pill.className = 'pill warn';
    pill.textContent = t('an.statePaused');
  } else if (running) {
    pill.className = 'pill ok';
    pill.textContent = t('an.stateActive');
  } else {
    pill.className = 'pill';
    pill.textContent = t('an.stateIdle');
  }

  btn.textContent = running
    ? t('an.pauseAll')
    : (overview.stats?.total > 0 ? t('an.resumePipeline') : t('an.startPipeline'));
  btn.classList.toggle('primary', !running);

  const parts = [];
  // The server's own line is in the language of the Mac, so the steps are named here; standing still says nothing.
  const steps = (overview.stages || []).filter(st => st.active).map(st => t(`an.stage.${st.id}`));
  if (steps.length) parts.push(...steps);
  else if (running && overview.status) parts.push(overview.status);
  if (overview.maintenance_status) parts.push(overview.maintenance_status);
  statusLine.textContent = parts.join(' · ');

  const probCount = overview.stats?.unreadable_count || 0;
  const probBadge = $('#an-badge-problems', root);
  probBadge.hidden = probCount <= 0;
  probBadge.textContent = num(probCount);

  const healthCount = healthInbox?.findings?.length || 0;
  const healthBadge = $('#an-badge-health', root);
  if (healthBadge) {
    healthBadge.hidden = healthCount <= 0;
    healthBadge.textContent = num(healthCount);
  }

  const pendCount = devices?.pending?.length || 0;
  const devBadge = $('#an-badge-devices', root);
  devBadge.hidden = pendCount <= 0;
  devBadge.textContent = num(pendCount);

  const alertCount = diag?.activeAlerts?.length || 0;
  const diagBadge = $('#an-badge-diag', root);
  diagBadge.hidden = alertCount <= 0;
  diagBadge.textContent = num(alertCount);
}

function renderActiveSubTab() {
  // A poll replaces the panel: give a text field that is being typed in its focus and caret back.
  const el = document.activeElement;
  const typing = el?.id && root.contains(el) && el.matches('input[type="text"], input[type="search"]')
    ? { id: el.id, start: el.selectionStart, end: el.selectionEnd } : null;
  if (activeSubTab === 'pipeline') renderPipeline();
  else if (activeSubTab === 'problems') renderProblems();
  else if (activeSubTab === 'health') renderHealth();
  else if (activeSubTab === 'devices') renderDevices();
  else if (activeSubTab === 'diagnostics') renderDiagnostics();
  const again = typing && $(`#${typing.id}`, root);
  if (again && again !== document.activeElement) {
    again.focus({ preventScroll: true });
    again.setSelectionRange(typing.start, typing.end);
  }
}

function syncProgressRingAttrFallback(container) {
  if (ringObserverReady) return;
  const supportsAttr = window.CSS?.supports?.('width: attr(value type(<number>))');
  if (supportsAttr) { ringObserverReady = true; return; }
  container.querySelectorAll('progress.progress-ring').forEach((p) => {
    p.style.setProperty('--value', p.getAttribute('value') || '0');
  });
}

function renderPipeline() {
  const panel = $('#an-panel-pipeline', root);
  if (!overview) { panel.innerHTML = loading(); return; }
  if (overview.available === false) {
    panel.innerHTML = `<div class="card"><p class="empty">${esc(t('an.unavailable'))}</p></div>`;
    return;
  }

  const s = overview.stats || {};
  const clap = overview.clap || {};
  const cfg = overview.settings || {};
  const embedded = s.embedded || 0;
  const round = (overview.stages || []).find(st => st.id === 'audio' && st.active);
  // The totals only know songs that were analysed; during a round the songs that are left count as well.
  const total = Math.max(s.total || 0, round ? embedded + Math.max(0, round.total - round.done) : 0);
  const overallPct = Math.round(pct(clap.ready ? embedded : s.loudness, total));
  const ringText = t('an.ringLabel', { pct: overallPct });
  const folderVal = pendingFolderEdit !== null ? pendingFolderEdit : (overview.music_path || '');

  const clapBadge = (() => {
    if (clap.state === 'ready') return `<span class="pill ok">${esc(t('an.clapReady'))}</span>`;
    if (clap.state === 'downloading') return `<span class="pill warn">${esc(t('an.clapDownloading'))}</span>`;
    if (clap.state === 'loading') return `<span class="pill warn">${esc(t('an.clapLoading'))}</span>`;
    if (clap.state === 'failed') return `<span class="pill bad">${esc(t('an.clapFailed'))}</span>`;
    return `<span class="pill warn">${esc(t('an.clapMissing'))}</span>`;
  })();

  const clapBody = (() => {
    if (clap.state === 'ready') {
      return `
        <p class="mono" style="font-size:12.5px;color:var(--tekst-2)">${esc(clap.version || 'CLAP')}</p>
        <p class="muted" style="font-size:13px">${esc(clap.can_embed_text ? t('an.clapTextReady') : t('an.clapTextOff'))}</p>
        <div class="row"><button type="button" class="btn sm" data-action="reload_clap">${esc(t('an.clapReload'))}</button></div>`;
    }
    if (clap.state === 'downloading') {
      const p = Math.round((clap.download_progress || 0) * 100);
      return `
        <label class="muted" for="an-clap-dl" style="font-size:13px">${esc(t('an.clapDlProgress', { pct: p }))}</label>
        <progress id="an-clap-dl" class="an-bar" value="${p}" max="100"></progress>
        <p class="muted" style="font-size:13px">${esc(t('sound.busy'))}</p>`;
    }
    if (clap.state === 'loading') {
      return `<p class="muted"><span class="spin"></span>${esc(t('an.clapLoading'))}</p>`;
    }
    return `
      <p class="muted" style="font-size:13px">${esc(clap.error || t(clap.downloadable === false ? 'an.clapManual' : 'sound.body'))}</p>
      <div class="row">
        ${clap.downloadable === false ? '' : `<button type="button" class="btn primary sm" data-action="download_clap">${esc(t('sound.button'))}</button>`}
        <button type="button" class="btn sm" data-action="reload_clap">${esc(t('an.clapReload'))}</button>
      </div>`;
  })();

  const clapCard = `
      <section class="card">
        <div class="row between">
          <h2>${esc(t('an.clapTitle'))}</h2>
          ${clapBadge}
        </div>
        ${clapBody}
      </section>`;
  // A model that has to be downloaded is the first thing to do, so then its card stands at the top.
  const clapFirst = clap.downloadable !== false && ['missing', 'failed', 'downloading'].includes(clap.state);

  const allStages = overview.stages || [];
  const renderStageCard = (st) => {
    const p = pct(st.done, st.total);
    const title = t(`an.stage.${st.id}`);
    const desc = st.id === 'audio' && st.detail
      ? st.detail
      : (st.id === 'lyrics'
        ? t('an.stageDesc.lyrics', { n: num(st.found || 0) })
        : t(`an.stageDesc.${st.id}`) + (st.newest && st.newest < st.done ? ` ${t('an.newestModel', { n: num(st.newest) })}` : ''));
    const autoControl = st.auto_key
      ? `<label class="an-stage-auto"><input type="checkbox" data-setting="${esc(st.auto_key)}" ${st.auto_enabled ? 'checked' : ''}><span>${esc(t('an.auto'))}</span></label>`
      : '';
    const actionBtn = st.runnable
      ? `<button type="button" class="btn sm${st.active ? '' : ' ghost'}" data-stage="${esc(st.id)}" data-stage-act="${st.active ? 'stage_cancel' : 'stage_run'}" ${st.disabled && !st.active ? 'disabled' : ''}>${esc(st.active ? t('an.pause') : t('an.run'))}</button>`
      : '';
    return `
      <article class="an-stage${st.active ? ' active' : ''}">
        <div class="an-stage-head">
          <div class="an-stage-title">
            <span class="an-stage-dot${st.active ? ' active' : (p >= 99.9 && st.total > 0 ? ' done' : '')}" aria-hidden="true"></span>
            <div>
              <h3>${esc(title)}</h3>
              <p>${esc(desc)}</p>
            </div>
          </div>
          <div class="an-stage-controls">
            <span class="an-stage-count mono">${esc(num(st.done))} / ${esc(num(st.total))} <small>(${Math.round(p)}%)</small></span>
            ${autoControl}
            ${actionBtn}
          </div>
        </div>
        <progress class="an-bar" value="${st.total > 0 ? Math.min(st.done, st.total) : 0}" max="${st.total > 0 ? st.total : 100}" aria-label="${esc(title)}"></progress>
      </article>`;
  };
  const isStageDone = (st) => !st.active && st.total > 0 && st.done >= st.total;
  const openStages = allStages.filter(st => !isStageDone(st));
  const doneStages = allStages.filter(isStageDone);
  const doneGroupHtml = doneStages.length >= 2
    ? `<details class="an-done-group" id="an-done-group"${doneStagesOpen ? ' open' : ''}>
        <summary>${esc(openStages.length === 0 ? t('an.allStagesDone', { total: allStages.length }) : t('an.doneStages', { done: doneStages.length, total: allStages.length }))}</summary>
        <div class="an-stages">${doneStages.map(renderStageCard).join('')}</div>
      </details>`
    : doneStages.map(renderStageCard).join('');
  const stagesHtml = `${openStages.map(renderStageCard).join('')}${doneGroupHtml}`;

  const curDone = Number(s.clap_v3 || embedded || s.loudness || 0);
  const nowMs = Date.now();
  let speedPill = '';
  if (round?.rate > 0) {
    prevSpeedSample = null;
    speedPill = `<span class="pill accent an-speed-pill">${esc(t('an.speedTracksMin', { n: Math.round(round.rate * 60) }))}${round.eta_seconds > 0 ? ` · ${esc(t('an.etaLeft', { time: timeLeft(round.eta_seconds) }))}` : ''}</span>`;
  } else if (overview.is_any_worker_active && !overview.is_paused && total > curDone) {
    if (prevSpeedSample && nowMs - prevSpeedSample.at > 1500 && curDone > prevSpeedSample.done) {
      const rate = ((curDone - prevSpeedSample.done) / (nowMs - prevSpeedSample.at)) * 60000;
      const eta = rate > 0.5 ? Math.max(1, Math.round((total - curDone) / rate)) : null;
      speedPill = `<span class="pill accent an-speed-pill">${esc(t('an.speedTracksMin', { n: Math.round(rate) }))}${eta ? ` · ${esc(t('an.etaLeft', { time: timeLeft(eta * 60) }))}` : ''}</span>`;
    }
    if (!prevSpeedSample || nowMs - prevSpeedSample.at > 10000) prevSpeedSample = { done: curDone, at: nowMs };
  } else {
    prevSpeedSample = null;
  }

  const liveHtml = `${clapFirst ? clapCard : ''}
    <section class="card an-summary-card">
      <div style="display:grid;justify-items:center">
        <div class="progress-ring-wrapper">
          <progress class="progress-ring" value="${overallPct}" max="100" aria-label="${esc(t('an.coverageAria'))}" aria-valuetext="${esc(ringText)}" style="--value:${overallPct}"></progress>
          <div class="progress-ring-content" aria-hidden="true">
            <b>${overallPct}%</b>
            <small>${esc(clap.ready ? 'CLAP' : 'Audio')}</small>
          </div>
        </div>
        ${speedPill}
      </div>
      <div class="kpis an-kpis">
        <div class="kpi"><span class="kpi-label">${esc(t('an.kpiTotal'))}</span><span class="kpi-val">${esc(num(total))}</span><span class="kpi-sub">${esc(fmtBytes(s.database_size_bytes))}</span></div>
        <div class="kpi ${clap.ready ? 'ok' : 'warn'}"><span class="kpi-label">${esc(t('an.kpiEmbeddings'))}</span><span class="kpi-val">${esc(num(embedded))}</span><span class="kpi-sub">${esc(t('an.kpiOfTotal', { n: num(total) }))}</span></div>
        <div class="kpi"><span class="kpi-label">${esc(t('an.kpiTags'))}</span><span class="kpi-val">${esc(num(s.clap_tagged || s.tagged || 0))}</span><span class="kpi-sub">${esc(t('an.kpiLoudness', { n: num(s.loudness || 0) }))}</span></div>
        <div class="kpi ${(s.unreadable_count || 0) > 0 ? 'warn' : 'ok'}"><span class="kpi-label">${esc(t('an.kpiProblems'))}</span><span class="kpi-val">${esc(num(s.unreadable_count || 0))}</span><span class="kpi-sub">${esc(num(overview.memory_mb || 0))} MB RAM</span></div>
      </div>
    </section>

    <div class="${clapFirst ? '' : 'an-grid-2'}">
      <section class="card">
        <div class="row between">
          <h2>${esc(t('an.folderTitle'))}</h2>
          ${overview.volume_missing
            ? `<span class="pill bad">${esc(t('an.stateVolumeMissing'))}</span>`
            : (overview.is_watching_folder ? `<span class="pill ok">${esc(t('an.liveWatch'))}</span>` : '')}
        </div>
        <form id="an-folder-form" class="an-inline-form">
          <label class="sr" for="an-music-path">${esc(t('an.folderTitle'))}</label>
          <input id="an-music-path" type="text" value="${esc(folderVal)}" placeholder="/path/to/music" autocapitalize="off" autocomplete="off">
          <button type="submit" class="btn sm primary">${esc(t('common.save'))}</button>
        </form>
        <div class="row">
          <label class="check"><input type="checkbox" data-setting="watch_music_folder" ${cfg.watch_music_folder ? 'checked' : ''}><span>${esc(t('an.watchFolder'))}</span></label>
          <label class="check"><input type="checkbox" data-setting="auto_start" ${cfg.auto_start ? 'checked' : ''}><span>${esc(t('an.autoStart'))}</span></label>
        </div>
        <div class="row between" style="padding-top:6px;border-top:1px solid var(--lijn)">
          <span class="muted" style="font-size:12.5px">${esc(t('an.reanalyzeHint'))}</span>
          <button type="button" class="btn sm danger" id="an-reanalyze" ${!overview.music_path || total === 0 ? 'disabled' : ''}>${esc(t('an.reanalyzeBtn'))}</button>
        </div>
      </section>

      ${clapFirst ? '' : clapCard}
    </div>

    <section class="card">
      <div class="row between">
        <h2>${esc(t('an.pipelineTitle'))}</h2>
        <span class="muted mono" style="font-size:12px">${esc(t('an.stageCount', { n: (overview.stages || []).length }))}</span>
      </div>
      <div class="an-stages">${stagesHtml}</div>
    </section>`;

  // Unsaved tuning values, or a field in use, survive a poll: then only the part above the form is replaced.
  const openForm = $('#an-tuning', panel);
  const keepTuning = Boolean(openForm && (tuningDirty
    || (openForm.contains(document.activeElement) && document.activeElement.matches('input, select'))));
  if (keepTuning) $('#an-live', panel).innerHTML = liveHtml;
  else {
    tuningDirty = false;
    panel.innerHTML = `
    <div id="an-live" style="display:contents">${liveHtml}</div>
    <details class="card" id="an-tuning"${tuningOpen ? ' open' : ''}>
      <summary>${esc(t('an.tuningTitle'))}</summary>
      <form id="an-tuning-form" class="fields" style="margin-top:14px">
        <label class="field">${esc(t('an.concurrency'))}<input name="walker_concurrency" type="number" min="1" max="12" value="${esc(cfg.walker_concurrency ?? 3)}"></label>
        <label class="field">${esc(t('an.excerpt'))}<select name="excerpt_seconds">
          <option value="0" ${Number(cfg.excerpt_seconds) === 0 ? 'selected' : ''}>${esc(t('an.fullTrack'))}</option>
          <option value="30" ${Number(cfg.excerpt_seconds) === 30 ? 'selected' : ''}>30 s</option>
          <option value="60" ${Number(cfg.excerpt_seconds) === 60 ? 'selected' : ''}>60 s</option>
          <option value="120" ${Number(cfg.excerpt_seconds) === 120 ? 'selected' : ''}>120 s</option>
        </select></label>
        <label class="field">${esc(t('an.sampleRate'))}<select name="analysis_sample_rate">
          <option value="22050" ${Number(cfg.analysis_sample_rate) === 22050 ? 'selected' : ''}>22.05 kHz</option>
          <option value="44100" ${Number(cfg.analysis_sample_rate) === 44100 ? 'selected' : ''}>44.1 kHz</option>
        </select></label>
        <label class="field">${esc(t('an.bpmMin'))}<input name="bpm_min" type="number" min="20" max="300" value="${esc(cfg.bpm_min ?? 60)}"></label>
        <label class="field">${esc(t('an.bpmMax'))}<input name="bpm_max" type="number" min="40" max="400" value="${esc(cfg.bpm_max ?? 200)}"></label>
        <label class="field">${esc(t('an.bpmPrior'))}<input name="bpm_prior" type="number" min="40" max="220" value="${esc(cfg.bpm_prior ?? 120)}"></label>
        <div class="wide"><button type="submit" class="btn primary sm">${esc(t('common.save'))}</button></div>
      </form>
    </details>
  `;
  }

  syncProgressRingAttrFallback(panel);

  const pathInput = $('#an-music-path', panel);
  pathInput?.addEventListener('input', () => { pendingFolderEdit = pathInput.value; });
  $('#an-folder-form', panel)?.addEventListener('submit', (e) => {
    e.preventDefault();
    const val = pathInput.value.trim();
    busy(e.submitter, async () => {
      await apiPost('/api/analyzer/action', { action: 'update_settings', music_path: val });
      pendingFolderEdit = null;
      toast(t('common.saved'));
      await fetchAll();
    });
  });

  $('#an-reanalyze', panel)?.addEventListener('click', async () => {
    const ok = await ask(t('an.reanalyzeConfirmTitle'), t('an.reanalyzeConfirmBtn', { n: num(total) }), t('an.reanalyzeConfirmBody'));
    if (!ok) return;
    try {
      await apiPost('/api/analyzer/action', { action: 'reanalyze_all' });
      toast(t('an.toastStarted'));
      await fetchAll();
    } catch (e) { failed(e); }
  });

  panel.querySelectorAll('[data-setting]').forEach((input) => {
    input.addEventListener('change', async () => {
      try {
        await apiPost('/api/analyzer/action', { action: 'update_settings', [input.dataset.setting]: input.checked });
        toast(t('common.saved'));
        await fetchAll();
      } catch (e) { failed(e); }
    });
  });

  panel.querySelectorAll('[data-action]').forEach((b) => {
    b.addEventListener('click', () => busy(b, async () => {
      await apiPost('/api/analyzer/action', { action: b.dataset.action });
      await fetchAll();
    }));
  });

  panel.querySelectorAll('[data-stage-act]').forEach((b) => {
    b.addEventListener('click', () => busy(b, async () => {
      await apiPost('/api/analyzer/action', { action: b.dataset.stageAct, stage: b.dataset.stage });
      await fetchAll();
    }));
  });

  const doneDet = $('#an-done-group', panel);
  doneDet?.addEventListener('toggle', () => { doneStagesOpen = doneDet.open; });

  if (keepTuning) return;   // the form is still there, with its listeners
  const det = $('#an-tuning', panel);
  det?.addEventListener('toggle', () => { tuningOpen = det.open; });

  const tuningForm = $('#an-tuning-form', panel);
  tuningForm?.addEventListener('input', () => { tuningDirty = true; });
  tuningForm?.addEventListener('submit', (e) => {
    e.preventDefault();
    const f = new FormData(e.target);
    const body = {
      action: 'update_settings',
      walker_concurrency: Number(f.get('walker_concurrency')),
      excerpt_seconds: Number(f.get('excerpt_seconds')),
      analysis_sample_rate: Number(f.get('analysis_sample_rate')),
      bpm_min: Number(f.get('bpm_min')),
      bpm_max: Number(f.get('bpm_max')),
      bpm_prior: Number(f.get('bpm_prior')),
    };
    busy(e.submitter, async () => {
      await apiPost('/api/analyzer/action', body);
      tuningDirty = false;
      toast(t('common.saved'));
      await fetchAll();
    });
  });
}

/// The server stores the reason as an English sentence; one it doesn't know (an error of the system) is shown as it is.
function reasonOf(f) {
  const e = f.last_error || '';
  const cut = e.match(/^Damaged after (\d+)%$/);
  if (cut) return t('an.reasonDamaged', { n: cut[1] });
  if (e === 'Empty file') return t('an.reasonEmpty');
  if (e === 'Not a readable audio file') return t('an.reasonNotAudio');
  return e || t('an.reasonUnknown');
}

/// Runs on the server; the page only asks how far it is, also after it was opened again.
async function followCheck(answer) {
  clearTimeout(checkTimer);
  const before = check;
  check = answer;
  if (check.running) {
    checkTimer = setTimeout(() => {
      apiPost('/api/analyzer/action', { action: 'check_unreadable', status: true }).then(followCheck)
        .catch((e) => { check = null; renderProblems(); failed(e); });
    }, 2500);
    const line = $('#an-check-state', root);
    if (before?.running && line) { line.textContent = checkText(); return; }
  } else if (before?.running) {
    toast(t('an.checkDone', { good: check.healthy, bad: check.done - check.healthy }));
    await fetchSubTabData('problems');
    return;
  }
  renderProblems();
}

const checkText = () => t('an.checkBusy', { done: check.done, total: check.total });

/// One row per file, for finding new copies. The folders are normally artist and album.
function downloadReplacements() {
  const cell = (v) => `"${String(v).replace(/^([=+\-@])/, "'$1").replaceAll('"', '""')}"`;
  const rows = unreadable.map((f) => {
    const parts = (f.path || '').split('/');
    return [parts.at(-3) || '', parts.at(-2) || '', parts.at(-1) || '', reasonOf(f), f.path];
  }).sort((a, b) => `${a[0]} ${a[1]} ${a[2]}`.localeCompare(`${b[0]} ${b[1]} ${b[2]}`));
  const head = [t('an.listArtist'), t('an.listAlbum'), t('an.colFile'), t('an.colError'), t('an.listPath')];
  const a = document.createElement('a');
  a.href = URL.createObjectURL(new Blob([`\ufeff${[head, ...rows].map(r => r.map(cell).join(';')).join('\r\n')}\r\n`], { type: 'text/csv' }));
  a.download = 'roonsage-replace.csv';
  a.click();
  setTimeout(() => URL.revokeObjectURL(a.href), 10_000);
}

function renderProblems() {
  const panel = $('#an-panel-problems', root);
  if (!unreadable.length && tabError.problems) { panel.innerHTML = waiting('problems'); return; }
  const q = problemFilter.trim().toLowerCase();
  const list = q
    ? unreadable.filter(f => `${f.path || ''} ${reasonOf(f)}`.toLowerCase().includes(q))
    : unreadable;

  const tableRows = list.map((f, i) => `
    <tr>
      <th scope="row">
        <div class="an-file-name">${esc(basename(f.path))}</div>
        <div class="an-file-path mono">${esc(f.path)}</div>
      </th>
      <td class="an-err-cell">${esc(reasonOf(f))}</td>
      <td class="mono">${esc(num(f.attempts || 1))}</td>
      <td class="mono">${esc(when(f.last_at) || f.last_at || '—')}</td>
      <td><button type="button" class="btn sm" data-retry-idx="${i}">${esc(t('an.retry'))}</button></td>
    </tr>`).join('');

  panel.innerHTML = `
    <section class="card">
      <div class="row between">
        <div class="an-inline-form" style="flex:1;max-width:420px">
          <label class="sr" for="an-prob-search">${esc(t('an.probSearch'))}</label>
          <input id="an-prob-search" type="search" value="${esc(problemFilter)}" placeholder="${esc(t('an.probSearch'))}">
        </div>
        <div class="row">
          <button type="button" class="btn sm primary" id="an-check" ${unreadable.length === 0 || check?.running ? 'disabled' : ''}>${esc(t('an.check'))}</button>
          <button type="button" class="btn sm" id="an-replace-list" ${unreadable.length === 0 ? 'disabled' : ''}>${esc(t('an.replaceList'))}</button>
          <button type="button" class="btn sm danger" id="an-retry-all" ${unreadable.length === 0 ? 'disabled' : ''}>${esc(t('an.retryAll'))}</button>
        </div>
      </div>
      <p class="muted" id="an-check-state" role="status">${esc(check?.running ? checkText() : t('an.checkHint'))}</p>
      ${list.length === 0
        ? `<p class="empty">${esc(t('an.probEmpty'))}</p>`
        : `<div tabindex="0" role="region" aria-labelledby="an-prob-caption" class="table-wrapper">
            <table class="an-table an-prob-table" style="--label-2:'${esc(t('an.colError'))}';--label-3:'${esc(t('an.colAttempts'))}';--label-4:'${esc(t('an.colLastSeen'))}';--label-5:'${esc(t('an.colAction'))}'">
              <caption id="an-prob-caption" class="sr">${esc(t('an.tabProblems'))}</caption>
              <thead><tr>
                <th scope="col">${esc(t('an.colFile'))}</th>
                <th scope="col">${esc(t('an.colError'))}</th>
                <th scope="col">${esc(t('an.colAttempts'))}</th>
                <th scope="col">${esc(t('an.colLastSeen'))}</th>
                <th scope="col">${esc(t('an.colAction'))}</th>
              </tr></thead>
              <tbody class="${foldClass('problems', list.length, 6)}">${tableRows}</tbody>
            </table>
          </div>${foldMore('problems', list.length, 6)}`}
    </section>`;

  const sInput = $('#an-prob-search', panel);
  sInput?.addEventListener('input', () => {
    problemFilter = sInput.value;
    renderProblems();
    const again = $('#an-prob-search', panel);
    if (again) { again.focus(); again.setSelectionRange(problemFilter.length, problemFilter.length); }
  });

  $('#an-replace-list', panel)?.addEventListener('click', downloadReplacements);
  $('#an-check', panel)?.addEventListener('click', (e) => busy(e.currentTarget, async () => {
    await followCheck(await apiPost('/api/analyzer/action', { action: 'check_unreadable' }));
  }));

  $('#an-retry-all', panel)?.addEventListener('click', (e) => busy(e.currentTarget, async () => {
    await apiPost('/api/analyzer/action', { action: 'retry_unreadable' });
    toast(t('an.toastRetriedAll'));
    await fetchSubTabData('problems');
    await fetchAll();
  }));

  panel.querySelectorAll('[data-retry-idx]').forEach((b) => {
    b.addEventListener('click', () => busy(b, async () => {
      const f = list[Number(b.dataset.retryIdx)];
      if (!f) return;
      await apiPost('/api/analyzer/action', { action: 'retry_unreadable', path: f.path });
      toast(t('an.toastRetried'));
      await fetchSubTabData('problems');
      await fetchAll();
    }));
  });
}

function renderHealth() {
  const panel = $('#an-panel-health', root);
  if (!panel) return;
  if (!healthInbox) { panel.innerHTML = waiting('health'); return; }
  const score = Number(healthInbox.score ?? 100);
  const findings = healthInbox.findings || [];
  const safeActions = [...new Set(findings.filter(f => f.safe && f.fix_action).map(f => f.fix_action))];
  const sevClass = (s) => s === 'warning' ? 'warn' : (s === 'review' ? 'accent' : '');
  const listHtml = findings.length === 0
    ? `<p class="empty">${esc(t('an.healthEmpty'))}</p>`
    : findings.map((f, i) => `
      <article class="card health-finding" tabindex="${i === healthFocusIdx ? 0 : -1}" data-hidx="${i}">
        <div class="row between" style="gap:12px;flex-wrap:wrap">
          <div class="row" style="gap:10px">
            <span class="pill ${sevClass(f.severity)}">${esc(num(f.count))}</span>
            <b>${esc(t(`an.health.${f.id}`))}</b>
          </div>
          ${f.fix_action ? `<button type="button" class="btn sm${f.safe ? ' primary' : ''}" data-hfix="${esc(f.fix_action)}">${esc(t('an.run'))}</button>` : ''}
        </div>
        ${(f.samples || []).length ? `<ul class="lines muted" style="font-size:12px;margin-top:8px">${f.samples.slice(0, 5).map(s => `<li>${esc(s.artist)} — ${esc(s.title || s.album || '')}${s.count ? ` (×${s.count})` : ''}</li>`).join('')}</ul>` : ''}
      </article>`).join('');

  panel.innerHTML = `
    <section class="card an-summary-card">
      <div style="display:grid;justify-items:center">
        <div class="progress-ring-wrapper">
          <progress class="progress-ring" value="${score}" max="100" aria-label="${esc(t('an.healthScore'))}" style="--value:${score}"></progress>
          <div class="progress-ring-content" aria-hidden="true"><b>${score}</b><small>/ 100</small></div>
        </div>
      </div>
      <div class="row between" style="flex:1;align-items:center;gap:12px;flex-wrap:wrap">
        <div>
          <h2>${esc(t('an.healthScore'))}</h2>
          <p class="muted mono" style="font-size:12.5px">${esc(num(healthInbox.total_tracks || 0))} tracks</p>
        </div>
        ${safeActions.length ? `<button type="button" class="btn primary sm" id="an-health-fix-all">${esc(t('an.healthFixAll'))}</button>` : ''}
      </div>
    </section>
    <div style="display:grid;gap:10px">${listHtml}</div>`;
  syncProgressRingAttrFallback(panel);

  $('#an-health-fix-all', panel)?.addEventListener('click', (e) => busy(e.currentTarget, async () => {
    for (const act of safeActions) await apiPost('/api/analyzer/health-fix', { action: act });
    toast(t('an.healthFixStarted'));
  }));
  panel.querySelectorAll('[data-hfix]').forEach(b => {
    b.addEventListener('click', () => busy(b, async () => {
      await apiPost('/api/analyzer/health-fix', { action: b.dataset.hfix });
      toast(t('an.healthFixStarted'));
    }));
  });
}

function renderDevices() {
  const panel = $('#an-panel-devices', root);
  if (!devices) { panel.innerHTML = waiting('devices'); return; }
  const addrs = devices.local_addresses?.length ? devices.local_addresses : [location.hostname || '127.0.0.1'];
  const fPort = devices.feature_port || 5766;
  const sPort = devices.share_port || 5767;

  const endpoints = addrs.map((ip) => `
    <div class="an-endpoint-group">
      <div class="an-endpoint-row">
        <span><small>${esc(t('an.unifiedWeb'))}</small><code class="mono">http://${esc(ip)}:${esc(sPort)}</code></span>
        <button type="button" class="btn sm ghost" data-copy="http://${esc(ip)}:${esc(sPort)}">${esc(t('an.copy'))}</button>
      </div>
      <div class="an-endpoint-row">
        <span><small>${esc(t('an.featureAPI'))}</small><code class="mono">http://${esc(ip)}:${esc(fPort)}</code></span>
        <button type="button" class="btn sm ghost" data-copy="http://${esc(ip)}:${esc(fPort)}">${esc(t('an.copy'))}</button>
      </div>
    </div>`).join('');

  const pendHtml = (devices.pending || []).length === 0
    ? `<p class="empty">${esc(t('an.pendingEmpty'))}</p>`
    : (devices.pending || []).map(d => `
      <div class="an-device-row">
        <div>
          <b>${esc(d.name)}</b>${d.code ? ` <span class="pair-code-chip mono" title="${esc(t('an.pendingCodeHint'))}">${esc(d.code)}</span>` : ''}
          <small class="mono">${esc(d.ip)}${['direct', 'tailscale', 'proxy'].includes(d.via) ? ` · ${esc(t(`an.via.${d.via}`))}` : ''} · ${esc(d.token_preview)} · ${esc(when(d.first_seen))}</small>
        </div>
        <div class="row">
          <button type="button" class="btn sm" data-dev-reject="${esc(d.token_hash)}">${esc(t('an.reject'))}</button>
          <button type="button" class="btn sm primary" data-dev-approve="${esc(d.token_hash)}">${esc(t('an.approve'))}</button>
        </div>
      </div>`).join('');

  const apprHtml = (devices.approved || []).length === 0
    ? `<p class="empty">${esc(t('an.approvedEmpty'))}</p>`
    : (devices.approved || []).map(d => `
      <div class="an-device-row">
        <div>
          <b>${esc(d.name)}</b>
          <small class="mono">${esc(when(d.approved_at))}</small>
        </div>
        <button type="button" class="btn sm danger" data-dev-revoke="${esc(d.token_hash)}" data-dev-name="${esc(d.name)}">${esc(t('an.revoke'))}</button>
      </div>`).join('');

  panel.innerHTML = `
    <div class="an-grid-2">
      <section class="card">
        <div class="row between">
          <h2>${esc(t('an.endpointsTitle'))}</h2>
          <span class="pill ${devices.is_serving ? 'ok' : ''}">${esc(devices.is_serving ? t('an.stateActive') : t('an.stateStopped'))}</span>
        </div>
        <div class="an-endpoints">${endpoints}</div>
      </section>

      <section class="card">
        <h2>${esc(t('an.securityTitle'))}</h2>
        <label class="check"><input type="checkbox" id="an-sec-trust" ${devices.trust_home_network ? 'checked' : ''}><span>${esc(t('an.trustHome'))}</span></label>
        <p class="muted" style="font-size:12.5px">${esc(t('an.trustHomeDesc'))}</p>
        <label class="check"><input type="checkbox" id="an-sec-enforce" ${devices.enforce_token ? 'checked' : ''}><span>${esc(t('an.enforceToken'))}</span></label>
        <p class="muted" style="font-size:12.5px">${esc(t('an.enforceTokenDesc'))}</p>
      </section>
    </div>

    <section class="card">
      <div class="row between">
        <h2>${esc(t('an.pendingTitle'))}</h2>
        ${(devices.pending || []).length ? `<span class="pill warn">${num(devices.pending.length)}</span>` : ''}
      </div>
      ${pendHtml}
    </section>

    <section class="card">
      <h2>${esc(t('an.approvedTitle'))}</h2>
      ${apprHtml}
    </section>`;

  panel.querySelectorAll('[data-copy]').forEach((b) => {
    b.addEventListener('click', async () => {
      try {
        await navigator.clipboard.writeText(b.dataset.copy);
        toast(t('an.copied'));
      } catch (_) {
        toast(b.dataset.copy);
      }
    });
  });

  panel.querySelectorAll('[data-dev-approve]').forEach((b) => {
    b.addEventListener('click', () => busy(b, async () => {
      devices = await apiPost('/api/analyzer/devices/approve', { token_hash: b.dataset.devApprove });
      toast(t('an.deviceApproved'));
      updateHeaderAndBadges();
      renderDevices();
    }));
  });

  panel.querySelectorAll('[data-dev-reject]').forEach((b) => {
    b.addEventListener('click', () => busy(b, async () => {
      devices = await apiPost('/api/analyzer/devices/reject', { token_hash: b.dataset.devReject });
      updateHeaderAndBadges();
      renderDevices();
    }));
  });

  panel.querySelectorAll('[data-dev-revoke]').forEach((b) => {
    b.addEventListener('click', async () => {
      const ok = await ask(t('an.revokeConfirm', { name: b.dataset.devName }), t('an.revoke'));
      if (!ok) return;
      try {
        devices = await apiPost('/api/analyzer/devices/revoke', { token_hash: b.dataset.devRevoke });
        toast(t('an.deviceRevoked'));
        updateHeaderAndBadges();
        renderDevices();
      } catch (e) { failed(e); }
    });
  });

  const saveSecurity = async () => {
    try {
      await apiPost('/api/analyzer/devices/security', {
        trust_home_network: $('#an-sec-trust', panel).checked,
        enforce_token: $('#an-sec-enforce', panel).checked,
      });
      toast(t('common.saved'));
    } catch (e) { failed(e); }
  };
  $('#an-sec-trust', panel)?.addEventListener('change', saveSecurity);
  $('#an-sec-enforce', panel)?.addEventListener('change', saveSecurity);
}

function renderDiagnostics() {
  const panel = $('#an-panel-diagnostics', root);
  if (!diag) { panel.innerHTML = waiting('diagnostics'); return; }
  if (diag.status === 'unavailable') {
    panel.innerHTML = `<div class="card"><p class="empty">${esc(t('an.unavailable'))}</p></div>`;
    return;
  }

  const m = diag.metrics || {};
  const health = diag.overallStatus || 'healthy';
  const healthCls = health === 'critical' ? 'bad' : (health === 'degraded' ? 'warn' : 'ok');
  const healthLabel = health === 'critical' ? t('an.diagCritical') : (health === 'degraded' ? t('an.diagDegraded') : t('an.diagHealthy'));
  const alerts = diag.activeAlerts || [];
  const ops = (diag.slowestOperations || []).slice(0, 12);
  const clusters = (diag.errorClusters || []).slice(0, 10);
  const allEvents = diag.recentEvents || [];
  const events = allEvents.filter(ev => {
    if (eventFilter === 'warnings') return ['warning', 'error', 'critical'].includes(ev.severity);
    if (eventFilter === 'errors') return ['error', 'critical'].includes(ev.severity);
    return true;
  }).slice(0, 60);

  panel.innerHTML = `
    <section class="card">
      <div class="row between">
        <div class="an-title-row">
          <h2>${esc(t('an.diagTitle'))}</h2>
          <span class="pill ${healthCls}">${esc(healthLabel)}</span>
          <span class="muted mono" style="font-size:12px">${esc(t('an.uptime', { t: fmtUptime(diag.uptimeSeconds) }))}</span>
        </div>
        <div class="row">
          <button type="button" class="btn sm" data-diag-act="backup_db">${esc(t('an.backupDb'))}</button>
          <button type="button" class="btn sm" data-diag-act="vacuum_db">${esc(t('an.vacuumDb'))}</button>
          <button type="button" class="btn sm" id="an-export-diag">${esc(t('an.exportJson'))}</button>
          <button type="button" class="btn sm danger" id="an-reset-diag">${esc(t('an.resetDiag'))}</button>
        </div>
      </div>
      <div class="kpis an-kpis-5">
        <div class="kpi"><span class="kpi-label">${esc(t('an.kpiMem'))}</span><span class="kpi-val">${esc(num(m.memoryMB || 0))} MB</span><span class="kpi-sub">${esc(t('an.kpiPeak', { n: num(m.peakMemoryMB || 0) }))}</span></div>
        <div class="kpi"><span class="kpi-label">${esc(t('an.kpiWal'))}</span><span class="kpi-val">${esc(fmtBytes(m.walSizeBytes))}</span><span class="kpi-sub">${esc(t('an.kpiDb', { s: fmtBytes(m.databaseSizeBytes) }))}</span></div>
        <div class="kpi"><span class="kpi-label">${esc(t('an.kpiCache'))}</span><span class="kpi-val">${Math.round(Number(m.httpCacheHitRate || 0))}%</span><span class="kpi-sub">${esc(num(m.httpCacheEntries || 0))} · ${esc(fmtBytes(m.httpCacheBytes))}</span></div>
        <div class="kpi"><span class="kpi-label">${esc(t('an.kpiHitches'))}</span><span class="kpi-val">${esc(num(m.uiHitchCount || 0))}</span><span class="kpi-sub">${esc(t('an.kpiMax', { n: Math.round(Number(m.maxUiHitchMs || 0)) }))}</span></div>
        <div class="kpi"><span class="kpi-label">${esc(t('an.kpiHttp'))}</span><span class="kpi-val">${esc(num(m.totalHttpRequests || 0))}</span><span class="kpi-sub">${esc(t('an.kpiErrors', { n: num(m.httpErrorCount || 0) }))}</span></div>
      </div>
    </section>

    <section class="card">
      <h2>${esc(t('an.alertsTitle'))}</h2>
      ${alerts.length === 0
        ? `<p class="muted" style="color:var(--ok)">${esc(t('an.noAlerts'))}</p>`
        : alerts.map(a => `
          <div class="an-alert-row ${esc(a.severity || 'warning')}">
            <div class="row between">
              <div class="row">
                <span class="pill ${a.severity === 'critical' || a.severity === 'error' ? 'bad' : 'warn'}">${esc(String(a.severity || 'warning').toUpperCase())}</span>
                <b>${esc(a.title)}</b>
              </div>
              <span class="mono muted">×${esc(num(a.count || 1))}</span>
            </div>
            <p class="mono" style="font-size:12.5px;color:var(--tekst-2)">${esc(a.detail)}</p>
            ${a.suggestion ? `<small class="muted">${esc(a.suggestion)}</small>` : ''}
          </div>`).join('')}
    </section>

    <section class="card">
      <h2>${esc(t('an.slowOpsTitle'))}</h2>
      ${ops.length === 0
        ? `<p class="empty">${esc(t('an.noData'))}</p>`
        : `<div tabindex="0" role="region" aria-labelledby="an-ops-caption" class="table-wrapper">
            <table class="an-table an-ops-table" style="--label-2:'${esc(t('an.colCalls'))}';--label-3:'p50';--label-4:'p95';--label-5:'max';--label-6:'${esc(t('an.colSlow'))}'">
              <caption id="an-ops-caption" class="sr">${esc(t('an.slowOpsTitle'))}</caption>
              <thead><tr>
                <th scope="col">${esc(t('an.colOp'))}</th>
                <th scope="col">${esc(t('an.colCalls'))}</th>
                <th scope="col">p50</th>
                <th scope="col">p95</th>
                <th scope="col">max</th>
                <th scope="col">${esc(t('an.colSlow'))}</th>
              </tr></thead>
              <tbody>${ops.map(op => `
                <tr>
                  <th scope="row" class="mono">${esc(op.key)}</th>
                  <td class="mono">${esc(num(op.count))}</td>
                  <td class="mono">${Math.round(op.p50Ms)} ms</td>
                  <td class="mono">${Math.round(op.p95Ms)} ms</td>
                  <td class="mono">${Math.round(op.maxMs)} ms</td>
                  <td>${op.slowCount > 0 ? `<span class="pill warn">${num(op.slowCount)}</span>` : '0'}</td>
                </tr>`).join('')}</tbody>
            </table>
          </div>`}
    </section>

    ${clusters.length > 0 ? `
      <section class="card">
        <h2>${esc(t('an.errorClustersTitle'))}</h2>
        ${clusters.map(c => `
          <div class="an-alert-row warning">
            <div class="row between">
              <span class="pill bad">${esc(c.category)}</span>
              <span class="mono muted">×${esc(num(c.count))} · ${esc(when(c.lastSeen) || c.lastSeen)}</span>
            </div>
            <p class="mono" style="font-size:12px;color:var(--tekst-2)">${esc(c.sampleMessage)}</p>
          </div>`).join('')}
      </section>` : ''}

    <section class="card">
      <div class="row between">
        <h2>${esc(t('an.eventsTitle'))}</h2>
        <div class="segments" role="group">
          ${['all', 'warnings', 'errors'].map(f => `<button type="button" data-ev-filter="${f}" aria-pressed="${eventFilter === f}">${esc(t(`an.evFilter.${f}`))}</button>`).join('')}
        </div>
      </div>
      ${events.length === 0
        ? `<p class="empty">${esc(t('an.noEvents'))}</p>`
        : `<ul class="an-events">${events.map(ev => `
          <li>
            <span class="an-ev-dot ${esc(ev.severity || 'info')}" aria-hidden="true"></span>
            <span class="an-ev-meta-mob"><span class="mono muted an-ev-time">${esc(ev.timestamp)}</span><span class="an-ev-cat">${esc(ev.category)}</span></span>
            <span class="mono an-ev-msg">${esc(ev.message)}</span>
            ${ev.durationMs != null ? `<span class="mono muted">${Math.round(ev.durationMs)} ms</span>` : ''}
          </li>`).join('')}</ul>`}
    </section>
  `;

  panel.querySelectorAll('[data-diag-act]').forEach((b) => {
    b.addEventListener('click', () => busy(b, async () => {
      await apiPost('/api/analyzer/action', { action: b.dataset.diagAct });
      toast(t('an.maintenanceStarted'));
      setTimeout(fetchAll, 1500);
    }));
  });

  $('#an-export-diag', panel)?.addEventListener('click', () => {
    const blob = new Blob([JSON.stringify(diag, null, 2)], { type: 'application/json' });
    const url = URL.createObjectURL(blob);
    const a = document.createElement('a');
    a.href = url;
    a.download = `roonsage-diagnostics-${new Date().toISOString().slice(0, 10)}.json`;
    a.click();
    URL.revokeObjectURL(url);
  });

  $('#an-reset-diag', panel)?.addEventListener('click', async () => {
    const ok = await ask(t('an.resetConfirmTitle'), t('an.resetDiag'));
    if (!ok) return;
    try {
      await apiPost('/api/analyzer/action', { action: 'reset_diagnostics' });
      toast(t('an.resetDone'));
      await fetchSubTabData('diagnostics');
      updateHeaderAndBadges();
    } catch (e) { failed(e); }
  });

  panel.querySelectorAll('[data-ev-filter]').forEach((b) => {
    b.addEventListener('click', () => {
      eventFilter = b.dataset.evFilter;
      renderDiagnostics();
    });
  });
}
