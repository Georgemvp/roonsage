import { apiGet, apiPost } from './api.js';
import { t } from './i18n.js';
import { $, esc, toast, busy, num, timeLeft, wireDialogDismiss, closeDialog } from './ui.js';

const LEGACY_DONE_KEY = 'roonsage_onboarding_done';
const HIDE_KEY = 'roonsage_onboarding_hidden';
const NOAI_KEY = 'roonsage_ai_skipped';
const POLL_MS = 4000;
let container = null, activeStep = 0, onConfigured = () => {}, poller = 0, waitingForServer = false;
// What is typed in the AI step stays put when the page refreshes itself.
const ai = { prov: '', key: '', url: '' };

/// "Hide for now" lasts for this visit only. An earlier version hid the wizard for good; that choice is forgotten.
function isHidden() {
  try { return sessionStorage.getItem(HIDE_KEY) === '1'; } catch (_) { return false; }
}
function hideForNow() {
  try { sessionStorage.setItem(HIDE_KEY, '1'); } catch (_) { /* ignore */ }
}

/// "Use without AI" is a finished choice: mixes then come from the library.
export function aiSkipped() {
  try { return localStorage.getItem(NOAI_KEY) === '1'; } catch (_) { return false; }
}
function setAiSkipped(on) {
  try { if (on) localStorage.setItem(NOAI_KEY, '1'); else localStorage.removeItem(NOAI_KEY); } catch (_) { /* ignore */ }
}

// The four services most people use, the best first. Ollama and Custom are for people who know what they are.
const MAIN = [
  { id: 'Google', name: 'Google Gemini', recommended: true, link: 'https://aistudio.google.com/apikey' },
  { id: 'Anthropic', name: 'Anthropic Claude', link: 'https://console.anthropic.com/settings/keys' },
  { id: 'OpenAI', name: 'OpenAI', link: 'https://platform.openai.com/api-keys' },
  { id: 'Mistral', name: 'Mistral', link: 'https://console.mistral.ai/api-keys' },
];
const EXPERT = [{ id: 'Ollama', name: 'Ollama' }, { id: 'Custom', name: '' }];
const needsUrl = (p) => p === 'Ollama' || p === 'Custom';
const needsKey = (p) => p !== 'Ollama';

function roonBadge(roon, reachable) {
  // No answer from the server is not the same as "Roon is not connected".
  if (!reachable) return { ok: false, st: 'unreachable', cls: 'warn', text: t('onb.unreachable') };
  const st = roon?.connection_state || (roon?.status === 'connected' ? 'connected' : 'disconnected');
  if (st === 'connected') return { ok: true, st, cls: 'ok', text: t('onb.roonConnected', { name: roon.core_name || 'Roon', n: num(roon.zones?.length || 0) }) };
  if (st === 'awaiting_authorization') return { ok: false, st, cls: 'warn', text: t('onb.roonWaiting') };
  if (st === 'discovering' || st === 'connecting') return { ok: false, st, cls: 'warn', text: t('onb.roonSearching') };
  return { ok: false, st, cls: 'warn', text: t('onb.roonOffline') };
}

/// Everything the wizard shows comes from one place, so the steps and the final check cannot disagree.
function summarize(state) {
  const { cfg, health, roon, overview, reachable } = state;
  const rb = roonBadge(roon, reachable);
  const tracks = health?.library_tracks || 0;
  const stats = overview?.stats || {};
  const audio = (overview?.stages || []).find(x => x.id === 'audio' && x.active);
  const done = Number(stats.embedded ?? health?.analyzer?.embedded ?? 0);
  // The totals only know songs that were analysed; during a round the songs that are left count as well.
  const total = Math.max(Number(stats.total || health?.analyzer?.total || 0), audio ? done + Math.max(0, audio.total - audio.done) : 0);
  const aiOk = Boolean(cfg?.llm_configured);
  return {
    rb, tracks, total, done, cfg,
    sound: overview?.clap || null,
    eta: Number(audio?.eta_seconds || 0),
    analysed: total > 0 && done >= total,
    aiOk,
    // Working without AI is a choice that counts as done.
    aiDone: aiOk || aiSkipped(),
    folder: overview ? (overview.music_path || overview.default_music_path || '') : null,
    apple: Boolean(cfg?.apple_intelligence_available),
  };
}

function providerCards(s) {
  const offered = new Set(s.cfg?.llm_providers || [...MAIN.map(p => p.id), 'Ollama', 'Custom']);
  const main = MAIN.filter(p => offered.has(p.id));
  const expert = EXPERT.filter(p => offered.has(p.id));
  const card = (p) => `<label class="onb-prov${p.recommended ? ' rec' : ''}">
      <input type="radio" name="onb-provider" value="${esc(p.id)}"${ai.prov === p.id ? ' checked' : ''}>
      <span><b>${esc(p.name || t('set.custom'))}</b>${p.recommended ? ` <span class="pill ok">${esc(t('onb.recommended'))}</span>` : ''}
      <small>${esc(t(`onb.prov.${p.id}`))}</small></span></label>`;
  return `<div class="onb-provs" role="radiogroup" aria-label="${esc(t('set.provider'))}">${main.map(card).join('')}</div>
    ${expert.length ? `<details class="onb-adv"${expert.some(p => p.id === ai.prov) ? ' open' : ''}><summary>${esc(t('onb.advanced'))}</summary>
      <div class="onb-provs">${expert.map(card).join('')}</div></details>` : ''}`;
}

const dot = (cls) => `<span class="sf-dot ${cls}" aria-hidden="true"></span>`;

function roonStep(s, state, stepNames) {
  const { rb } = s;
  // The address is only asked for after Roon was not found by itself.
  const notFound = rb.st === 'disconnected' || rb.st === 'failed';
  return `<div class="onb-step">
      <div class="onb-status ${rb.cls}" role="status">${dot(rb.cls)}<b>${esc(rb.text)}</b></div>
      ${rb.ok ? `<p class="onb-next">${esc(t('onb.roonDone'))}</p>`
    : rb.st === 'unreachable' ? `<p class="muted">${esc(t('onb.unreachableBody'))}</p>`
      : `<p class="onb-one">${esc(t('onb.roonOne'))}</p><p class="muted onb-live">${esc(t('onb.live'))}</p>`}
      ${notFound ? `<form class="onb-folder" data-onb-host>
        <label class="field wide">${esc(t('onb.hostLabel'))}
          <input id="onb-host" type="text" inputmode="url" placeholder="192.168.1.20" autocapitalize="off" autocomplete="off" spellcheck="false">
        </label>
        <button type="submit" class="btn sm">${esc(t('onb.hostBtn'))}</button>
      </form>` : ''}
      <div class="row onb-actions">
        ${rb.ok
    ? `<button type="button" class="btn primary sm" data-onb-next>${esc(t('onb.nextTo', { step: stepNames[1] }))}</button>`
    : `<button type="button" class="btn primary sm" data-onb-reconnect>${esc(t('onb.roonRetry'))}</button>
        <button type="button" class="btn sm ghost" data-onb-next>${esc(t('onb.roonLater'))}</button>`}
      </div>
    </div>`;
}

/// The sound model is a separate download. On Docker it is added by hand, so there is no button there.
function soundModel({ sound }) {
  if (!sound || sound.downloadable === false) return '';
  if (sound.state === 'downloading') {
    const p = Math.round((sound.download_progress || 0) * 100);
    return `<div class="card flat onb-sound"><b>${esc(t('sound.busyTitle', { pct: p }))}</b>
        <progress class="an-bar" value="${p}" max="100" aria-label="${esc(t('sound.busyTitle', { pct: p }))}"></progress>
        <p class="muted">${esc(t('sound.busy'))}</p></div>`;
  }
  if (sound.state !== 'missing' && sound.state !== 'failed') return '';
  return `<div class="card flat onb-sound"><b>${esc(t('sound.title'))}</b>
      <p class="muted">${esc(sound.error || t('sound.body'))}</p>
      <div class="row"><button type="button" class="btn primary sm" data-onb-sound>${esc(t('sound.button'))}</button></div></div>`;
}

function musicStep(s, stepNames) {
  const { tracks } = s;
  return `<div class="onb-step">
      <div class="onb-status ${tracks > 0 ? 'ok' : 'warn'}" role="status">${dot(tracks > 0 ? 'ok' : 'warn')}
        <b>${tracks > 0 ? esc(t('onb.libFound', { n: num(tracks) })) : esc(t('onb.libNone'))}</b></div>
      <p class="muted">${esc(t(tracks > 0 ? 'onb.libFrom' : 'onb.libEmpty'))}</p>
      ${tracks > 0 && s.total > 0 ? `<p class="${s.analysed ? 'onb-next' : 'muted'}">${esc(s.analysed ? t('onb.soundReady') : t('onb.soundBusy', { done: num(s.done), total: num(s.total) }))}${!s.analysed && s.eta ? ` ${esc(t('onb.soundLeft', { time: timeLeft(s.eta) }))}` : ''}</p>` : ''}
      ${soundModel(s)}
      ${s.folder === null ? '' : `<details class="onb-adv"><summary>${esc(t('onb.soundFolder'))}</summary>
        <p class="muted">${esc(t('onb.soundFolderBody'))}</p>
        <form class="onb-folder" data-onb-folder>
          <label class="field wide">${esc(t('onb.folderLabel'))}
            <input id="onb-folder" type="text" value="${esc(s.folder)}" placeholder="/music" autocapitalize="off" autocomplete="off" spellcheck="false">
          </label>
          <button type="submit" class="btn sm">${esc(t('common.save'))}</button>
        </form></details>`}
      <p class="muted onb-live">${esc(t('onb.live'))}</p>
      <div class="row onb-actions">
        ${tracks > 0 ? '' : `<button type="button" class="btn primary sm" data-onb-step="0" data-onb-jump>${esc(t('onb.goTo', { step: stepNames[0] }))}</button>
        <a class="btn sm" href="#instellingen" data-onb-nav>${esc(t('onb.plexLink'))}</a>`}
        <button type="button" class="btn ${tracks > 0 ? 'primary ' : 'ghost '}sm" data-onb-next>${esc(t('onb.nextTo', { step: stepNames[2] }))}</button>
      </div>
    </div>`;
}

function aiStep(s) {
  const { aiOk } = s;
  return `<div class="onb-step">
      ${aiOk ? `<div class="onb-status ok" role="status">${dot('ok')}<b>${esc(t('onb.aiOn', { name: s.cfg.llm_model || s.cfg.llm_provider || 'AI' }))}</b></div>`
    : aiSkipped() ? `<div class="onb-status ok" role="status">${dot('ok')}<b>${esc(t('onb.noAiOn'))}</b></div>`
      : `<p class="muted">${esc(t('onb.aiIntro'))}</p>`}
      ${s.apple ? `<button type="button" class="btn primary sm onb-apple-btn" data-onb-apple>✦ ${esc(t('onb.useApple'))}</button>` : ''}
      ${providerCards(s)}
      <div class="fields onb-ai-fields">
        <label class="field wide" id="onb-url-wrap" ${needsUrl(ai.prov) ? '' : 'hidden'}>${esc(t('set.baseUrl'))}
          <input id="onb-url" type="url" inputmode="url" placeholder="http://localhost:11434" value="${esc(ai.url || s.cfg?.llm_base_url || '')}" autocapitalize="off" spellcheck="false">
        </label>
        <div class="field wide" id="onb-key-wrap" ${needsKey(ai.prov) ? '' : 'hidden'}>
          <label for="onb-key">${esc(t('onb.keyLabel'))}</label>
          <input id="onb-key" type="password" autocomplete="new-password" value="${esc(ai.key)}" placeholder="${esc(s.cfg?.has_api_key && s.cfg.llm_provider === ai.prov ? t('set.keySet') : t('onb.keyPaste'))}">
          <small class="muted" id="onb-key-help"></small>
        </div>
      </div>
      <p class="onb-test-msg muted" id="onb-test-msg" role="status" hidden></p>
      <div class="row onb-actions">
        <button type="button" class="btn primary sm" data-onb-ai-save>${esc(t('onb.testAndSave'))}</button>
        ${aiOk ? `<button type="button" class="btn sm ghost" data-onb-next>${esc(t('onb.next'))}</button>`
    : `<button type="button" class="btn sm" data-onb-noai>${esc(t('onb.noAi'))}</button>`}
      </div>
      ${aiOk ? '' : `<p class="muted onb-live">${esc(t('onb.noAiBody'))}</p>`}
    </div>`;
}

function readyStep(s, stepNames, stepDone, allDone, inDialog) {
  const { rb, tracks, aiDone } = s;
  const left = stepDone.slice(1, 3).map((d, i) => (d ? -1 : i + 1)).filter(i => i >= 0);
  const first = left[0] ?? 0;
  return `<div class="onb-step">
      <div class="onb-summary">
        <span class="pill ${rb.ok ? 'ok' : ''}">${rb.ok ? '✓' : '○'} Roon</span>
        <span class="pill ${tracks > 0 ? 'ok' : ''}">${tracks > 0 ? '✓' : '○'} ${esc(t('set.library'))}</span>
        <span class="pill ${aiDone ? 'ok' : ''}">${aiDone ? '✓' : '○'} ${esc(s.aiOk ? 'AI' : aiSkipped() ? t('onb.noAiPill') : 'AI')}</span>
      </div>
      ${allDone
    ? `<div class="onb-status ok" role="status">${dot('ok')}<b>${esc(t('onb.ready'))}</b></div>
      <p class="muted">${esc(t('onb.readyBody'))}</p>
      <div class="row onb-actions">
        <button type="button" class="btn primary" data-onb-done>${esc(t('onb.startMixing'))}</button>
        <a class="btn sm" href="#instellingen" data-onb-nav>${esc(t('onb.importHistory'))}</a>
      </div>`
    : `<div class="onb-status warn" role="status">${dot('warn')}<b>${esc(left.length === 1 ? t('onb.oneLeft') : t('onb.someLeft', { n: left.length }))}</b></div>
      <p class="muted">${esc(t('onb.leftBody', { step: stepNames[first] }))}</p>
      <div class="row onb-actions">
        <button type="button" class="btn primary sm" data-onb-step="${first}" data-onb-jump>${esc(t('onb.goTo', { step: stepNames[first] }))}</button>
        ${inDialog ? `<button type="button" class="btn sm ghost" data-onb-dismiss>${esc(t('onb.hide'))}</button>` : ''}
      </div>`}
    </div>`;
}

function buildMarkup(state, inDialog = false) {
  const s = summarize(state);
  const { rb, tracks } = s;
  // Roon is a way to get music and to play it; a library from Plex is just as good a start.
  const stepDone = [rb.ok, tracks > 0, s.aiDone];
  const allDone = tracks > 0 && s.aiDone;
  const stepNames = [t('onb.stepRoon'), t('onb.stepLib'), t('onb.stepAI')];
  if (!ai.prov) ai.prov = s.cfg?.llm_provider && s.cfg.llm_provider !== 'Apple Intelligence' ? s.cfg.llm_provider : 'Google';

  const steps = [roonStep(s, state, stepNames), musicStep(s, stepNames), aiStep(s), readyStep(s, stepNames, stepDone, allDone, inDialog)];
  // The last step only calls itself Ready when everything is.
  const labels = [...stepNames, allDone ? t('onb.stepDone') : t('onb.stepFinish')];
  const tabDone = [...stepDone, allDone];
  return `
    <div class="onb-head">
      <div>
        <span class="pill accent">✦ ${esc(t('onb.badge'))}</span>
        <h2>${esc(t('onb.title'))}</h2>
        <p class="muted">${esc(t('onb.subtitle'))}</p>
      </div>
      <button type="button" class="icon-btn" data-onb-dismiss aria-label="${esc(t('common.close'))}">×</button>
    </div>
    <div class="onb-stepper" role="group" aria-label="${esc(t('onb.title'))}">
      ${labels.map((lbl, i) => `<button type="button" class="onb-tab${tabDone[i] ? ' done' : ''}" aria-selected="${i === activeStep}"${i === activeStep ? ' aria-current="step"' : ''} data-onb-step="${i}"><span>${tabDone[i] ? '✓' : i + 1}</span><b>${esc(lbl)}</b></button>`).join('')}
    </div>
    ${steps[activeStep]}
    ${inDialog ? '' : `<div class="onb-foot"><button type="button" class="btn sm ghost" data-onb-dismiss>${esc(t('onb.hide'))}</button></div>`}
  `;
}

/// Redraws without dropping the keyboard or screen-reader position.
function paint(el, html) {
  const a = document.activeElement;
  let again = '';
  if (a && a !== el && el.contains(a)) {
    if (a.id) again = `#${CSS.escape(a.id)}`;
    else if (a.name === 'onb-provider') again = `input[name="onb-provider"][value="${CSS.escape(a.value)}"]`;
    else {
      const attr = [...a.attributes].find(x => x.name.startsWith('data-onb'));
      if (attr) again = `[${attr.name}${attr.value ? `="${CSS.escape(attr.value)}"` : ''}]`;
    }
  }
  el.innerHTML = html;
  if (again) el.querySelector(again)?.focus({ preventScroll: true });
}

async function fetchState() {
  const safe = (p) => apiGet(p).catch(() => null);
  const [cfg, health, roon, overview] = await Promise.all([safe('/api/config'), safe('/api/health'), safe('/api/roon'), safe('/api/analyzer/overview')]);
  // Without any answer the server is off or out of reach; nothing can be said about Roon or the library.
  return { cfg: cfg || {}, health: health || {}, roon: roon || {}, overview, reachable: Boolean(cfg || health) };
}

/// The part of the answers that changes what is on screen; a refresh only redraws when it differs.
const signature = (state) => {
  const s = summarize(state);
  return JSON.stringify([s.rb.text, s.rb.st, s.tracks, s.total, s.done, s.aiOk, s.apple, s.folder, s.sound?.state, Math.round((s.sound?.download_progress || 0) * 100), state.cfg?.llm_provider, state.cfg?.llm_model, state.reachable]);
};

function stopPolling() { clearInterval(poller); poller = 0; }

/// Each step checks itself while the wizard is open: redraw when something the step shows has changed,
/// but never while someone is typing in it.
function startPolling(el, state, rerender, isOpen) {
  stopPolling();
  poller = setInterval(async () => {
    if (!el.isConnected || !isOpen() || document.hidden) { if (!el.isConnected || !isOpen()) stopPolling(); return; }
    const next = await fetchState();
    if (!el.isConnected || !isOpen() || signature(next) === signature(state)) return;
    // Someone is typing: keep what is on screen and look again at the next tick.
    if (el.contains(document.activeElement) && /^(INPUT|TEXTAREA|SELECT)$/.test(document.activeElement.tagName)) return;
    Object.assign(state, next);
    rerender();
  }, POLL_MS);
}

function syncAiFields(el) {
  const sel = el.querySelector('input[name="onb-provider"]:checked');
  if (sel) ai.prov = sel.value;
  const urlWrap = $('#onb-url-wrap', el), keyWrap = $('#onb-key-wrap', el), help = $('#onb-key-help', el);
  if (urlWrap) urlWrap.hidden = !needsUrl(ai.prov);
  if (keyWrap) keyWrap.hidden = !needsKey(ai.prov);
  const main = MAIN.find(p => p.id === ai.prov);
  if (help) {
    help.replaceChildren();
    if (main) {
      const a = document.createElement('a');
      a.href = main.link; a.target = '_blank'; a.rel = 'noopener noreferrer';
      a.textContent = `${t('onb.getKey')} ↗`;
      help.append(a, ' · ', t(main.recommended ? 'onb.cost.Google' : 'onb.cost.paid', { name: main.name }));
    } else if (ai.prov === 'Ollama') help.textContent = t('onb.cost.Ollama');
    else help.textContent = t('onb.cost.Custom');
  }
}

function wire(el, state, { inDialog = false, dialog = null, rerender }) {
  const close = () => {
    hideForNow();
    stopPolling();
    if (inDialog && dialog) closeDialog(dialog);
    else if (container) container.hidden = true;
  };
  el.querySelectorAll('[data-onb-step]').forEach(b => {
    b.onclick = () => { activeStep = Number(b.dataset.onbStep); rerender(); };
  });
  el.querySelectorAll('[data-onb-next]').forEach(b => {
    b.onclick = () => { activeStep = Math.min(3, activeStep + 1); rerender(); };
  });
  el.querySelectorAll('[data-onb-dismiss]').forEach(b => { b.onclick = close; });
  el.querySelectorAll('[data-onb-done]').forEach(b => {
    b.onclick = () => {
      stopPolling();
      if (inDialog && dialog) closeDialog(dialog);
      else if (container) container.hidden = true;
      location.hash = '#maken';
      // The Studio makes the mix; the wizard only says when.
      document.dispatchEvent(new CustomEvent('roonsage:first-mix'));
    };
  });
  el.querySelectorAll('[data-onb-nav]').forEach(a => {
    a.addEventListener('click', () => {
      if (inDialog && dialog) closeDialog(dialog);
    });
  });

  const refresh = async () => { Object.assign(state, await fetchState()); rerender(); };

  const rec = $('[data-onb-reconnect]', el);
  if (rec) rec.onclick = () => busy(rec, async () => {
    await apiPost('/api/roon/reconnect', {});
    toast(t('onb.roonChecking'));
    await new Promise(r => setTimeout(r, 1200));
    await refresh();
  });

  const host = $('[data-onb-host]', el);
  if (host) host.onsubmit = (e) => {
    e.preventDefault();
    const address = $('#onb-host', el).value.trim();
    if (!address) return;
    busy(e.submitter || host.querySelector('button'), async () => {
      await apiPost('/api/roon/reconnect', { host: address });
      toast(t('onb.roonChecking'));
      await new Promise(r => setTimeout(r, 1200));
      await refresh();
    });
  };

  const sound = $('[data-onb-sound]', el);
  if (sound) sound.onclick = () => busy(sound, async () => {
    await apiPost('/api/analyzer/action', { action: 'download_clap' });
    await refresh();
  });

  const folder = $('[data-onb-folder]', el);
  if (folder) folder.onsubmit = (e) => {
    e.preventDefault();
    busy(e.submitter || folder.querySelector('button'), async () => {
      await apiPost('/api/analyzer/action', { action: 'update_settings', music_path: $('#onb-folder', el).value.trim() });
      toast(t('common.saved'));
      await refresh();
    });
  };

  const apple = $('[data-onb-apple]', el);
  if (apple) apple.onclick = () => busy(apple, async () => {
    await apiPost('/api/config', { llm_provider: 'Apple Intelligence', llm_model: '' });
    setAiSkipped(false);
    toast(t('onb.aiSaved'));
    onConfigured();
    Object.assign(state, await fetchState());
    activeStep = 3;
    rerender();
  });

  const noAi = $('[data-onb-noai]', el);
  if (noAi) noAi.onclick = () => {
    setAiSkipped(true);
    toast(t('onb.noAiSaved'));
    onConfigured();
    activeStep = 3;
    rerender();
  };

  if (activeStep === 2) {
    syncAiFields(el);
    el.querySelectorAll('input[name="onb-provider"]').forEach(r => { r.onchange = () => syncAiFields(el); });
    const key = $('#onb-key', el), url = $('#onb-url', el);
    if (key) key.oninput = () => { ai.key = key.value; };
    if (url) url.oninput = () => { ai.url = url.value; };
  }

  const saveBtn = $('[data-onb-ai-save]', el);
  if (saveBtn) saveBtn.onclick = () => busy(saveBtn, async () => {
    const msgEl = $('#onb-test-msg', el);
    const say = (text, bad) => { msgEl.hidden = false; msgEl.classList.toggle('bad', bad); msgEl.textContent = text; };
    const payload = {
      llm_provider: ai.prov,
      llm_base_url: $('#onb-url', el)?.value.trim() || undefined,
      llm_api_key: $('#onb-key', el)?.value.trim() || undefined,
    };
    const haveKey = state.cfg?.has_api_key && state.cfg.llm_provider === ai.prov;
    if (needsKey(ai.prov) && !payload.llm_api_key && !haveKey) { say(t('onb.needKey'), true); return; }
    const res = await apiPost('/api/ai/test', payload).catch(e => ({ ok: false, detail: e.message }));
    say(res?.ok ? t('onb.testOk', { model: res.model || payload.llm_provider }) : (res?.detail || t('onb.testFail')), !res?.ok);
    if (!res?.ok) return;
    await apiPost('/api/config', payload);
    setAiSkipped(false);
    ai.key = '';
    toast(t('onb.aiSaved'));
    onConfigured();
    Object.assign(state, await fetchState());
    activeStep = 3;
    rerender();
  });
}

/// The first step that is not done; 3 (Ready) when all are.
function firstStep(state) {
  const s = summarize(state);
  // Roon that is waiting for the owner comes first, whatever the library says; a library from Plex needs no Roon.
  if (!s.rb.ok && (s.tracks === 0 || ['awaiting_authorization', 'discovering', 'connecting'].includes(s.rb.st))) return 0;
  if (s.tracks === 0) return 1;
  return s.aiDone ? 3 : 2;
}

export async function mountOnboardingCard(target, opts = {}) {
  container = target;
  if (opts.onConfigured) onConfigured = opts.onConfigured;
  try { localStorage.removeItem(LEGACY_DONE_KEY); } catch (_) { /* ignore */ }
  if (!container) return;
  if (isHidden()) { container.hidden = true; return; }
  const state = await fetchState();
  // No answer at all: the page already says the server cannot be reached. Try again when it is back.
  if (!state.reachable) {
    container.hidden = true;
    if (!waitingForServer) {
      waitingForServer = true;
      document.addEventListener('roonsage:retry', () => { waitingForServer = false; void mountOnboardingCard(container); }, { once: true });
    }
    return;
  }
  const s = summarize(state);
  const needsSetup = !s.aiDone || s.tracks === 0;
  if (!needsSetup) { container.hidden = true; return; }
  activeStep = firstStep(state);

  const rerender = () => {
    paint(container, buildMarkup(state, false));
    wire(container, state, { inDialog: false, rerender });
  };
  container.hidden = false;
  rerender();
  startPolling(container, state, rerender, () => !container.hidden);
}

/// `step` opens the wizard at a step (0 Roon, 1 Music, 2 AI); without it at the first one that is not done.
export async function openOnboardingModal(opts = {}) {
  if (opts.onConfigured) onConfigured = opts.onConfigured;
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
  activeStep = opts.step ?? firstStep(state);
  const rerender = () => {
    paint(dialog, `<div class="sheet-body">${buildMarkup(state, true)}</div>`);
    wire(dialog, state, { inDialog: true, dialog, rerender });
  };
  dialog.removeAttribute('data-closing');
  rerender();
  if (!dialog.open) dialog.showModal();
  startPolling(dialog, state, rerender, () => dialog.open);
  dialog.addEventListener('close', stopPolling, { once: true });
}
