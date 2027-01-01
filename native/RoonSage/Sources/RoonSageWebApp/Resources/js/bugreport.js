import { apiGet, apiPost } from './api.js';
import { t, lang } from './i18n.js';
import { getRecentErrors, redactLocal } from './errors.js';
import { openExternal } from './native-bridge.js';
import { $, esc, safeHttpUrl, toast, wireDialogDismiss, closeDialog } from './ui.js';

// The issue form is .github/ISSUE_TEMPLATE/bug_report.yml; its field ids are what the address can fill in.
const ISSUES_NEW = 'https://github.com/Georgemvp/roonsage/issues/new';
const AREAS = {
  maken: 'AI Studio', ontdekken: 'Discover', automatisch: 'Scheduled', zoeken: 'Sonic AI', smaak: 'AI Taste',
  jaar: 'Your Year', verrijking: 'Enrichment', analyzer: 'Analyzer', instellingen: 'Settings', speelt: 'Now playing',
};
const URL_LIMIT = 7000;

const SUSPECT_FILES = {
  maken: 'native/RoonSage/Sources/RoonSageWebApp/Resources/js/mixes.js, native/RoonSage/Sources/RoonSageCore/Curator/SmartMixGenerator.swift',
  ontdekken: 'native/RoonSage/Sources/RoonSageWebApp/Resources/js/discover.js, native/RoonSage/Sources/RoonSageCore/Curator/DiscoveryCornerEngine.swift',
  automatisch: 'native/RoonSage/Sources/RoonSageWebApp/Resources/js/schedules.js, native/RoonSage/Sources/RoonSageCore/Server/Routes+Schedules.swift',
  zoeken: 'native/RoonSage/Sources/RoonSageWebApp/Resources/js/search.js, native/RoonSage/Sources/RoonSageCore/Server/Routes+SonicAndDJ.swift',
  smaak: 'native/RoonSage/Sources/RoonSageWebApp/Resources/js/taste.js, native/RoonSage/Sources/RoonSageCore/Taste/TasteModelV2.swift',
  jaar: 'native/RoonSage/Sources/RoonSageWebApp/Resources/js/year.js, native/RoonSage/Sources/RoonSageCore/Database/DatabaseManager+SoulSyncFeatures.swift',
  verrijking: 'native/RoonSage/Sources/RoonSageWebApp/Resources/js/enrichment.js, native/RoonSage/Sources/RoonSageCore/Editorial/EnrichmentBrowser.swift',
  analyzer: 'native/RoonSage/Sources/RoonSageWebApp/Resources/js/analyzer.js, native/RoonSage/Sources/RoonSageCore/Server/Routes+Analyzer.swift',
  instellingen: 'native/RoonSage/Sources/RoonSageWebApp/Resources/js/settings.js, native/RoonSage/Sources/RoonSageCore/Server/UnifiedAPIRouter.swift',
  speelt: 'native/RoonSage/Sources/RoonSageWebApp/Resources/js/nowplaying.js, native/RoonSage/Sources/RoonSageCore/DJ/DJHost.swift',
};

function browserMeta() {
  const standalone = matchMedia('(display-mode: standalone)').matches || Boolean(window.navigator.standalone);
  return {
    tab: location.hash || '#maken',
    viewport: `${innerWidth}x${innerHeight}`,
    pwa: standalone ? 'standalone' : 'browser',
    lang: lang(),
    platform: navigator.platform || 'unknown',
    ua: navigator.userAgent.slice(0, 120),
  };
}

const H_WHAT = '## What happened?', H_STEPS = '## Steps to reproduce', H_ENV = '## Environment';

function buildMarkdown(bundle, note, steps) {
  const bm = browserMeta();
  const errs = getRecentErrors();
  const alerts = (bundle?.active_alerts || []).map(a => `- [${a.severity}] ${a.title}: ${a.detail}`).join('\n');
  const clusters = (bundle?.top_errors || []).map(e => `- (${e.count}x) \`${e.category}/${e.kind}\`: ${e.sample}`).join('\n');
  const clientErrs = errs.map(e => `- ${e.ts} [${e.kind}${e.status ? ` ${e.status}` : ''}] ${e.method || ''} ${e.path || e.where || ''}: ${e.message}`).join('\n');

  return [
    H_WHAT,
    note.trim() || '_Describe what went wrong_',
    '',
    H_STEPS,
    steps.trim() || '1. ...',
    '',
    H_ENV,
    `- RoonSage version: \`${bundle?.version || 'unknown'}\``,
    `- Runtime: \`${bundle?.os || 'unknown'} (${bundle?.arch || 'unknown'})\``,
    `- Library mode: \`${bundle?.library_mode || 'unknown'}\` · tracks: ${bundle?.library_tracks ?? 'unknown'}`,
    `- Roon: \`${bundle?.roon_state || 'unknown'}\` (${bundle?.roon_zones_count ?? 0} zones)`,
    `- AI: \`${bundle?.ai_provider || 'none'}\` / \`${bundle?.ai_model || '-'}\` (configured: ${Boolean(bundle?.llm_configured)})`,
    `- Sound AI (CLAP): ${bundle?.clap_ready ? 'ready' : 'not ready'}`,
    `- Browser: \`${bm.pwa}\` · viewport \`${bm.viewport}\` · tab \`${bm.tab}\` · lang \`${bm.lang}\``,
    `- UA: \`${bm.ua}\``,
    alerts ? `\n## Active alerts (redacted)\n${alerts}` : '',
    clusters ? `\n## Server error clusters (redacted)\n${clusters}` : '',
    clientErrs ? `\n## Recent browser/API errors (redacted)\n${clientErrs}` : '',
  ].filter(Boolean).join('\n');
}

function buildAIPrompt(md) {
  const tab = (location.hash.slice(1) || 'maken');
  const suspect = SUSPECT_FILES[tab] || SUSPECT_FILES.maken;
  return [
    'Read `ARCHITECTURE.md`, `GEMINI.md` / `CLAUDE.md`, and `docs/BUG_TRIAGE_AI.md` first.',
    `Suspect files for \`#${tab}\`: ${suspect}.`,
    'Reproduce the bug with a test before fixing, keep EN/NL localization parity (`check-localization.sh --strict` and `i18n.js`), and run `swift test` + `native/webtests` after the fix.',
    '',
    '---',
    md,
  ].join('\n');
}

/// Copies text to the clipboard and says whether it worked. The clipboard API only exists on https and localhost;
/// on plain http (the usual address of a home server) a hidden text field and the old copy command do it.
export async function copyText(text) {
  try {
    if (navigator.clipboard?.writeText) { await navigator.clipboard.writeText(text); return true; }
  } catch (_) { /* fall through */ }
  const ta = document.createElement('textarea');
  ta.value = text;
  ta.setAttribute('readonly', '');
  ta.style.cssText = 'position:fixed;top:0;left:0;opacity:0;pointer-events:none';
  const host = document.querySelector('dialog[open]') || document.body;
  host.append(ta);
  const keep = document.activeElement;
  try {
    ta.select();
    ta.setSelectionRange(0, text.length);
    return document.execCommand('copy') === true;
  } catch (_) {
    return false;
  } finally {
    ta.remove();
    keep?.focus?.({ preventScroll: true });
  }
}

/// Everything that will be shared goes through the server's redactor first and then through the local one,
/// which also carries the report when the server does not answer.
export async function redact(text) {
  let out = text;
  try {
    const res = await apiPost('/api/diagnostics/redact', { text });
    if (typeof res?.text === 'string') out = res.text;
  } catch (_) { /* the local redactor below still runs */ }
  return redactLocal(out);
}

/// The address of the issue form with the fields filled in, short enough for a link.
export function issueUrl(base, fields) {
  const root = safeHttpUrl(base) ? new URL(safeHttpUrl(base)) : new URL(ISSUES_NEW);
  const url = new URL(`${root.origin}${root.pathname.replace(/\/issues.*$/, '')}/issues/new`);
  const build = (report) => {
    const u = new URL(url);
    u.searchParams.set('template', 'bug_report.yml');
    u.searchParams.set('version', fields.version || '');
    u.searchParams.set('area', fields.area || '');
    u.searchParams.set('what', fields.what.slice(0, 1500));
    u.searchParams.set('steps', fields.steps.slice(0, 1500));
    u.searchParams.set('report', report);
    return u.href;
  };
  let report = fields.report;
  let href = build(report);
  while (href.length > URL_LIMIT && report.length > 200) {
    report = `${report.slice(0, Math.max(200, Math.floor(report.length * 0.8)))}\n[trimmed]`;
    href = build(report);
  }
  return href;
}

function splitReport(text) {
  const [head, envPart = ''] = text.split(`\n${H_ENV}\n`);
  const [whatPart, stepsPart = ''] = head.split(`\n${H_STEPS}\n`);
  return {
    what: whatPart.replace(H_WHAT, '').trim(),
    steps: stepsPart.trim(),
    report: `${H_ENV}\n${envPart}`.trim(),
  };
}

const saveAsFile = (text) => {
  const url = URL.createObjectURL(new Blob([text], { type: 'text/markdown' }));
  const a = document.createElement('a');
  a.href = url;
  a.download = `roonsage-bug-report-${new Date().toISOString().slice(0, 10)}.md`;
  document.body.append(a);
  a.click();
  a.remove();
  setTimeout(() => URL.revokeObjectURL(url), 2000);
};

export async function openBugReport() {
  let dialog = $('#bugreport-dialog');
  if (!dialog) {
    dialog = document.createElement('dialog');
    dialog.id = 'bugreport-dialog';
    dialog.className = 'sheet bug-dialog';
    dialog.setAttribute('closedby', 'any');
    document.body.appendChild(dialog);
  }
  wireDialogDismiss(dialog);
  dialog.removeAttribute('data-closing');
  dialog.innerHTML = `<div class="sheet-body"><p class="empty">${esc(t('common.loading'))}</p></div>`;
  if (!dialog.open) dialog.showModal();

  const bundle = await apiGet('/api/diagnostics/bundle').catch(() => null);
  const canShare = typeof navigator.share === 'function';

  dialog.innerHTML = `<div class="sheet-body">
    <div class="row between">
      <div><h2>${esc(t('bug.heading'))}</h2><small class="muted">${esc(t('bug.privacyNote'))}</small></div>
      <button type="button" class="icon-btn" data-bug-close aria-label="${esc(t('common.close'))}">×</button>
    </div>
    <label class="field wide">${esc(t('bug.whatLabel'))}
      <textarea id="bug-what" rows="3" placeholder="${esc(t('bug.whatPlaceholder'))}"></textarea>
    </label>
    <label class="field wide">${esc(t('bug.stepsLabel'))}
      <textarea id="bug-steps" rows="2" placeholder="${esc(t('bug.stepsPlaceholder'))}"></textarea>
    </label>
    <div class="field wide"><b id="bug-preview-label">${esc(t('bug.preview'))}</b>
      <pre id="bug-preview" class="bug-pre mono" tabindex="0" aria-labelledby="bug-preview-label"></pre>
    </div>
    <details><summary>${esc(t('bug.removedTitle'))}</summary><p class="muted">${esc(t('bug.removedBody'))}</p></details>
    <p class="muted bug-note" id="bug-note" role="status" hidden></p>
    <div class="row bug-actions" style="flex-wrap:wrap;gap:8px">
      <button type="button" class="btn primary sm" id="bug-github" disabled>${esc(t('bug.openGitHub'))} ↗</button>
      <button type="button" class="btn sm" id="bug-copy" disabled>${esc(t('bug.copyText'))}</button>
      ${canShare ? `<button type="button" class="btn sm" id="bug-share" disabled>${esc(t('bug.share'))}</button>` : ''}
      <button type="button" class="btn sm" id="bug-save" disabled>${esc(t('bug.save'))}</button>
      <button type="button" class="btn sm ghost" id="bug-ai" disabled>${esc(t('bug.copyAI'))}</button>
    </div>
    <small class="muted">${esc(t('bug.noAccount'))}</small>
  </div>`;

  const what = $('#bug-what', dialog);
  const steps = $('#bug-steps', dialog);
  const preview = $('#bug-preview', dialog);
  const note = $('#bug-note', dialog);
  const buttons = [...dialog.querySelectorAll('.bug-actions button')];
  let shown = '', turn = 0, timer = 0;
  const say = (text, bad = false) => { note.hidden = !text; note.textContent = text || ''; note.classList.toggle('bad', bad); };

  // What is on screen is what gets shared: the buttons wait until the redacted text is in the box.
  const refresh = () => {
    const mine = ++turn;
    buttons.forEach(b => { b.disabled = true; });
    clearTimeout(timer);
    timer = setTimeout(async () => {
      const text = await redact(buildMarkdown(bundle, what.value, steps.value));
      if (mine !== turn || !dialog.isConnected) return;
      shown = text;
      preview.textContent = text;
      buttons.forEach(b => { b.disabled = false; });
    }, 350);
  };
  what.addEventListener('input', refresh);
  steps.addEventListener('input', refresh);
  refresh();

  const copied = async (text, okKey) => {
    if (await copyText(text)) { say(t(okKey)); toast(t(okKey)); }
    else { say(t('bug.copyFailed'), true); toast(t('bug.copyFailed'), { bad: true }); preview.focus(); }
  };

  dialog.querySelector('[data-bug-close]').onclick = () => closeDialog(dialog);
  $('#bug-github', dialog).onclick = async () => {
    const p = splitReport(shown);
    const tab = location.hash.slice(1) || 'maken';
    const href = issueUrl(bundle?.issues_url, { version: bundle?.version || '', area: AREAS[tab] || '', ...p });
    // Also put the whole text on the clipboard when that works, for anything the address could not carry.
    const ok = await copyText(shown);
    say(t(ok ? 'bug.githubCopied' : 'bug.githubOpened'));
    openExternal(href);
  };
  $('#bug-copy', dialog).onclick = () => copied(shown, 'bug.copiedText');
  $('#bug-ai', dialog).onclick = () => copied(buildAIPrompt(shown), 'bug.copiedAI');
  $('#bug-save', dialog).onclick = () => { saveAsFile(shown); say(t('bug.saved')); };
  const share = $('#bug-share', dialog);
  if (share) share.onclick = async () => {
    try { await navigator.share({ title: 'RoonSage bug report', text: shown }); }
    catch (e) { if (e?.name !== 'AbortError') say(t('bug.shareFailed'), true); }
  };
}
