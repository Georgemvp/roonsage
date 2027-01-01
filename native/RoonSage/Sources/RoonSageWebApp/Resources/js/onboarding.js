import { apiGet, apiPost } from './api.js';
import { t } from './i18n.js';
import { $, esc, toast, busy, num, wireDialogDismiss, closeDialog } from './ui.js';

const DONE_KEY = 'roonsage_onboarding_done';
let container = null, activeStep = 0, onConfigured = () => {};

function isDismissed() {
  try { return localStorage.getItem(DONE_KEY) === '1'; } catch (_) { return false; }
}
function setDismissed(val) {
  try {
    if (val) localStorage.setItem(DONE_KEY, '1');
    else localStorage.removeItem(DONE_KEY);
  } catch (_) { /* ignore */ }
}

function roonBadge(roon) {
  const st = roon?.connection_state || (roon?.status === 'connected' ? 'connected' : 'disconnected');
  if (st === 'connected') return { ok: true, cls: 'ok', text: t('onb.roonConnected', { name: roon.core_name || 'Roon', n: num(roon.zones?.length || 0) }) };
  if (st === 'awaiting_authorization') return { ok: false, cls: 'warn', text: t('onb.roonWaiting') };
  if (st === 'discovering' || st === 'connecting') return { ok: false, cls: 'warn', text: t('onb.roonSearching') };
  return { ok: false, cls: 'warn', text: t('onb.roonOffline') };
}

function buildMarkup(state, inDialog = false) {
  const { cfg, health, roon } = state;
  const rb = roonBadge(roon);
  const tracks = health?.library_tracks || 0;
  const clap = Boolean(health?.analyzer?.clap_ready);
  const aiOk = Boolean(cfg?.llm_configured);
  const appleOk = Boolean(cfg?.apple_intelligence_available);
  const providers = (cfg?.llm_providers || ['Ollama', 'Google', 'Anthropic', 'OpenAI', 'Mistral', 'Custom']).filter(p => p !== 'Apple Intelligence');
  const currentProv = cfg?.llm_provider && cfg.llm_provider !== 'Apple Intelligence' ? cfg.llm_provider : 'Google';
  const stepDone = [rb.ok, tracks > 0, aiOk, rb.ok && aiOk];

  const steps = [
    `<div class="onb-step">
      <div class="onb-status ${rb.cls}"><span class="sf-dot ${rb.cls}" aria-hidden="true"></span><b>${esc(rb.text)}</b></div>
      <p class="muted">${esc(roon?.hint || t('onb.roonIntro'))}</p>
      <ol class="onb-guide">
        <li>${esc(t('onb.roonStep1'))}</li>
        <li>${esc(t('onb.roonStep2'))}</li>
        <li>${esc(t('onb.roonStep3'))}</li>
      </ol>
      <div class="row" style="flex-wrap:wrap;gap:8px">
        <button type="button" class="btn primary sm" data-onb-reconnect>${esc(t('onb.roonRetry'))}</button>
        <button type="button" class="btn sm ghost" data-onb-next>${esc(t('onb.roonLater'))}</button>
      </div>
    </div>`,
    `<div class="onb-step">
      <div class="onb-grid">
        <div class="onb-stat ${tracks > 0 ? 'ok' : 'warn'}"><small>${esc(t('set.library'))}</small><b>${tracks > 0 ? esc(t('set.tracks', { n: num(tracks) })) : esc(t('set.emptyShort'))}</b></div>
        <div class="onb-stat ${clap ? 'ok' : 'warn'}"><small>${esc(t('set.sound'))}</small><b>${clap ? 'CLAP ✓' : esc(t('set.unavailable'))}</b></div>
      </div>
      <p class="muted">${esc(t('onb.libIntro'))}</p>
      <div class="row" style="flex-wrap:wrap;gap:8px">
        <a class="btn sm" href="#analyzer" data-onb-nav>${esc(t('onb.openAnalyzer'))}</a>
        <button type="button" class="btn primary sm" data-onb-next>${esc(t('onb.next'))}</button>
      </div>
    </div>`,
    `<div class="onb-step">
      ${appleOk ? `<button type="button" class="btn primary sm onb-apple-btn" data-onb-apple>✦ ${esc(t('onb.useApple'))}</button>` : ''}
      <div class="fields onb-ai-fields">
        <label class="field">${esc(t('set.provider'))}
          <select id="onb-provider">${providers.map(p => `<option value="${esc(p)}"${p === currentProv ? ' selected' : ''}>${esc(p)}</option>`).join('')}</select>
        </label>
        <label class="field" id="onb-url-wrap" ${currentProv === 'Ollama' || currentProv === 'Custom' ? '' : 'hidden'}>${esc(t('set.baseUrl'))}
          <input id="onb-url" type="url" inputmode="url" placeholder="http://localhost:11434" value="${esc(cfg?.llm_base_url || '')}">
        </label>
        <label class="field wide" id="onb-key-wrap" ${currentProv === 'Ollama' ? 'hidden' : ''}>${esc(t('set.apiKey'))}
          <input id="onb-key" type="password" autocomplete="new-password" placeholder="${esc(cfg?.has_api_key ? t('set.keySet') : t('set.keyEmpty'))}">
        </label>
      </div>
      <p class="onb-test-msg muted" id="onb-test-msg" role="status" hidden></p>
      <div class="row" style="flex-wrap:wrap;gap:8px">
        <button type="button" class="btn primary sm" data-onb-ai-save>${esc(t('onb.testAndSave'))}</button>
        <button type="button" class="btn sm ghost" data-onb-next>${esc(t('onb.next'))}</button>
      </div>
    </div>`,
    `<div class="onb-step">
      <div class="onb-summary">
        <span class="pill ${rb.ok ? 'ok' : ''}">${rb.ok ? '✓' : '○'} Roon</span>
        <span class="pill ${tracks > 0 ? 'ok' : ''}">${tracks > 0 ? '✓' : '○'} ${esc(t('set.library'))}</span>
        <span class="pill ${aiOk ? 'ok' : ''}">${aiOk ? '✓' : '○'} AI</span>
      </div>
      <p class="muted">${esc(t('onb.readyBody'))}</p>
      <div class="row" style="flex-wrap:wrap;gap:8px">
        <button type="button" class="btn primary sm" data-onb-done>${esc(t('onb.startMixing'))}</button>
        <a class="btn sm" href="#instellingen" data-onb-nav>${esc(t('onb.importHistory'))}</a>
      </div>
    </div>`,
  ];

  const labels = [t('onb.stepRoon'), t('onb.stepLib'), t('onb.stepAI'), t('onb.stepDone')];
  return `
    <div class="onb-head">
      <div>
        <span class="pill accent">✦ ${esc(t('onb.badge'))}</span>
        <h2>${esc(t('onb.title'))}</h2>
        <p class="muted">${esc(t('onb.subtitle'))}</p>
      </div>
      <button type="button" class="icon-btn" data-onb-dismiss aria-label="${esc(t('common.close'))}">×</button>
    </div>
    <div class="onb-stepper" role="tablist" aria-label="${esc(t('onb.title'))}">
      ${labels.map((lbl, i) => `<button type="button" role="tab" class="onb-tab${stepDone[i] ? ' done' : ''}" aria-selected="${i === activeStep}" data-onb-step="${i}"><span>${stepDone[i] ? '✓' : i + 1}</span><b>${esc(lbl)}</b></button>`).join('')}
    </div>
    ${steps[activeStep]}
    ${inDialog ? '' : `<div class="onb-foot"><button type="button" class="btn sm ghost" data-onb-dismiss>${esc(t('onb.hide'))}</button></div>`}
  `;
}

async function fetchState() {
  const safe = (p) => apiGet(p).catch(() => null);
  const [cfg, health, roon] = await Promise.all([safe('/api/config'), safe('/api/health'), safe('/api/roon')]);
  return { cfg: cfg || {}, health: health || {}, roon: roon || {} };
}

function wire(el, state, { inDialog = false, dialog = null, rerender }) {
  el.querySelectorAll('[data-onb-step]').forEach(b => {
    b.onclick = () => { activeStep = Number(b.dataset.onbStep); rerender(); };
  });
  el.querySelectorAll('[data-onb-next]').forEach(b => {
    b.onclick = () => { activeStep = Math.min(3, activeStep + 1); rerender(); };
  });
  el.querySelectorAll('[data-onb-dismiss]').forEach(b => {
    b.onclick = () => {
      setDismissed(true);
      if (inDialog && dialog) closeDialog(dialog);
      else if (container) container.hidden = true;
    };
  });
  el.querySelectorAll('[data-onb-done]').forEach(b => {
    b.onclick = () => {
      setDismissed(true);
      if (inDialog && dialog) closeDialog(dialog);
      else if (container) container.hidden = true;
      location.hash = '#maken';
      $('#m-prompt')?.focus();
    };
  });
  el.querySelectorAll('[data-onb-nav]').forEach(a => {
    a.addEventListener('click', () => {
      if (inDialog && dialog) closeDialog(dialog);
    });
  });

  const rec = $('[data-onb-reconnect]', el);
  if (rec) rec.onclick = () => busy(rec, async () => {
    await apiPost('/api/roon/reconnect', {});
    toast(t('onb.roonChecking'));
    await new Promise(r => setTimeout(r, 1200));
    const next = await fetchState();
    Object.assign(state, next);
    rerender();
  });

  const apple = $('[data-onb-apple]', el);
  if (apple) apple.onclick = () => busy(apple, async () => {
    await apiPost('/api/config', { llm_provider: 'Apple Intelligence', llm_model: '' });
    toast(t('onb.aiSaved'));
    onConfigured();
    const next = await fetchState();
    Object.assign(state, next);
    activeStep = 3;
    rerender();
  });

  const provSel = $('#onb-provider', el);
  if (provSel) provSel.onchange = () => {
    const p = provSel.value;
    const urlWrap = $('#onb-url-wrap', el);
    const keyWrap = $('#onb-key-wrap', el);
    if (urlWrap) urlWrap.hidden = !(p === 'Ollama' || p === 'Custom');
    if (keyWrap) keyWrap.hidden = p === 'Ollama';
  };

  const saveBtn = $('[data-onb-ai-save]', el);
  if (saveBtn) saveBtn.onclick = () => busy(saveBtn, async () => {
    const msgEl = $('#onb-test-msg', el);
    const payload = {
      llm_provider: provSel?.value || 'Google',
      llm_base_url: $('#onb-url', el)?.value.trim() || undefined,
      llm_api_key: $('#onb-key', el)?.value.trim() || undefined,
    };
    const res = await apiPost('/api/ai/test', payload).catch(e => ({ ok: false, detail: e.message }));
    if (msgEl) {
      msgEl.hidden = false;
      msgEl.classList.toggle('bad', !res?.ok);
      msgEl.textContent = res?.ok ? t('onb.testOk', { model: res.model || payload.llm_provider }) : (res?.detail || t('onb.testFail'));
    }
    if (!res?.ok) return;
    await apiPost('/api/config', payload);
    toast(t('onb.aiSaved'));
    onConfigured();
    const next = await fetchState();
    Object.assign(state, next);
    activeStep = 3;
    rerender();
  });
}

export async function mountOnboardingCard(target, opts = {}) {
  container = target;
  if (opts.onConfigured) onConfigured = opts.onConfigured;
  if (!container || isDismissed()) { if (container) container.hidden = true; return; }
  const state = await fetchState();
  const needsSetup = !state.cfg?.llm_configured
    || (state.roon?.status !== 'connected' && !(state.health?.library_tracks > 0));
  if (!needsSetup) { container.hidden = true; return; }
  if (state.roon?.status === 'connected' && !(state.health?.library_tracks > 0)) activeStep = 1;
  else if (state.roon?.status === 'connected' && !state.cfg?.llm_configured) activeStep = 2;
  else activeStep = 0;

  const rerender = () => {
    container.innerHTML = buildMarkup(state, false);
    wire(container, state, { inDialog: false, rerender });
  };
  container.hidden = false;
  rerender();
}

export async function openOnboardingModal(opts = {}) {
  if (opts.onConfigured) onConfigured = opts.onConfigured;
  setDismissed(false);
  let dialog = $('#onboarding-dialog');
  if (!dialog) {
    dialog = document.createElement('dialog');
    dialog.id = 'onboarding-dialog';
    dialog.className = 'sheet onb-dialog';
    dialog.setAttribute('closedby', 'any');
    document.body.appendChild(dialog);
  }
  wireDialogDismiss(dialog);
  const state = await fetchState();
  activeStep = 0;
  const rerender = () => {
    dialog.innerHTML = `<div class="sheet-body">${buildMarkup(state, true)}</div>`;
    wire(dialog, state, { inDialog: true, dialog, rerender });
  };
  dialog.removeAttribute('data-closing');
  rerender();
  if (!dialog.open) dialog.showModal();
}
