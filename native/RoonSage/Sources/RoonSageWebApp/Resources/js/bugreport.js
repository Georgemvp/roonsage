import { apiGet, apiPost } from './api.js';
import { t, lang } from './i18n.js';
import { getRecentErrors, redactLocal } from './errors.js';
import { openExternal, getNativeInfo, saveNativeFile } from './native-bridge.js';
import { $, esc, safeHttpUrl, toast, wireDialogDismiss, closeDialog } from './ui.js';

// The issue form is .github/ISSUE_TEMPLATE/bug_report.yml; its field ids are what the address can fill in.
const ISSUES_NEW = 'https://github.com/Georgemvp/roonsage/issues/new';
const AREAS = {
  maken: 'AI Studio', ontdekken: 'Discover', automatisch: 'Scheduled', zoeken: 'Sonic AI', smaak: 'AI Taste',
  jaar: 'Your Year', verrijking: 'Enrichment', analyzer: 'Analyzer', instellingen: 'Settings', speelt: 'Now playing',
};
const URL_LIMIT = 7000;
// The answers of the form's "What are you using?" list.
const PLATFORMS = {
  android: 'Android app', ios: 'iPhone or iPad app', pwa: 'Web page as a home-screen app', browser: 'Web page in a browser',
};
const SHELL_AREAS = { android: 'Android app', ios: 'iOS app' };
const SHELL_FILES = {
  android: 'native/android/app/src/main/java/com/roonsage/android/MainActivity.kt, native/android/app/src/main/java/com/roonsage/android/PlaybackService.kt',
  ios: 'native/iosapp/Sources/WebAppBridgeView.swift, native/iosapp/Sources/WebShellPolicy.swift',
};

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
    // The shell adds its own name at the end of the user agent, so keep room for it.
    ua: navigator.userAgent.slice(0, 220),
  };
}

/// The form's answer for what the person is using: the app shell first, then home-screen page, then browser.
export function platformAnswer(shell, standalone) {
  return PLATFORMS[shell] || (standalone ? PLATFORMS.pwa : PLATFORMS.browser);
}

const fmt = (n) => (Number.isFinite(n) ? Math.round(n * 100) / 100 : 0);

/// The AI state, the last mixes and the warnings of the server, as the bundle gives them. No keys, and the
/// names of mixes only when the person ticked the box: a name can echo what they asked for.
function serverSections(bundle, withTitles) {
  const out = [];
  const ai = bundle?.ai_state;
  if (ai) {
    const on = Object.entries(ai.functions_enabled || {}).filter(([, v]) => v).map(([k]) => k).join(', ') || '-';
    out.push(`\n## AI (no keys)\n- Provider \`${ai.provider || '-'}\` / \`${ai.model || '-'}\` · key saved: ${Boolean(ai.has_key)} · usable: ${Boolean(bundle?.llm_configured)}\n- Functions on: ${on}\n- Budget this month: $${fmt(ai.budget_spent_usd)} of ${ai.budget_limit_usd > 0 ? `$${fmt(ai.budget_limit_usd)}` : 'no limit'}${ai.budget_exhausted ? ' (used up)' : ''}`);
  }
  const runs = (bundle?.recent_runs || []).map((r) => {
    const stage = r.outcome === 'ok' ? '' : ` · stopped after \`${r.last_stage || '?'}\``;
    const name = withTitles && r.title ? ` · "${r.title}"` : '';
    const err = r.error ? ` · ${r.error}` : '';
    return `- ${r.at || '?'} ${r.kind || ''}${r.test ? ' (test)' : ''} ${r.outcome} in ${fmt(r.duration_s)} s · ${r.tracks ?? 0} tracks · AI ${r.ai ? 'yes' : 'no'}${r.run_id ? ` · \`${r.run_id}\`` : ''}${stage}${err}${name}`;
  }).join('\n');
  if (runs) out.push(`\n## Recent mixes (last ${(bundle.recent_runs || []).length})\n${runs}`);
  const live = (bundle?.mix_progress || []).map((m) => `- ${m.state} at \`${m.step}\`${m.message ? `: ${m.message}` : ''}`).join('\n');
  if (live) out.push(`\n## Mixes since the server started\n${live}`);
  const warn = (bundle?.recent_warnings || []).map((l) => `    ${l}`).join('\n');
  if (warn) out.push(`\n## Recent warnings of the server (redacted)\n${warn}`);
  return out.join('');
}

const H_WHAT = '## What happened?', H_STEPS = '## Steps to reproduce', H_ENV = '## Environment';

function buildMarkdown(bundle, note, steps, shell = {}, withTitles = false) {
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
    shell.shell ? `- App: \`${[shell.shell, shell.version].filter(Boolean).join(' ')}\`` : '',
    `- Browser: \`${bm.pwa}\` · viewport \`${bm.viewport}\` · tab \`${bm.tab}\` · lang \`${bm.lang}\``,
    `- UA: \`${bm.ua}\``,
    serverSections(bundle, withTitles),
    alerts ? `\n## Active alerts (redacted)\n${alerts}` : '',
    clusters ? `\n## Server error clusters (redacted)\n${clusters}` : '',
    clientErrs ? `\n## Recent browser/API errors (redacted)\n${clientErrs}` : '',
  ].filter(Boolean).join('\n');
}

function buildAIPrompt(md, shell = {}) {
  const tab = (location.hash.slice(1) || 'maken');
  const suspect = [SUSPECT_FILES[tab] || SUSPECT_FILES.maken, SHELL_FILES[shell.platform]].filter(Boolean).join(', ');
  return [
    'Read `ARCHITECTURE.md`, `GEMINI.md` / `CLAUDE.md`, and `docs/BUG_TRIAGE_AI.md` first. Find the symptom in its table: it names the file to open first, the test and how to reproduce.',
    `Suspect files for \`#${tab}\`: ${suspect}.`,
    'The report lists the last mixes (step reached, time, error); logs and run files are described in `docs/BUG_TRIAGE_AI.md`.',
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
    if (fields.platform) u.searchParams.set('platform', fields.platform);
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

/// Gives the text to the phone app's save sheet, or saves it with a download link in a browser.
/// Resolves to false only when the shell refused, so the page never says "saved" when nothing was.
const saveAsFile = async (text) => {
  const name = `roonsage-bug-report-${new Date().toISOString().slice(0, 10)}.md`;
  if (window.RoonSageNative?.isNative) return saveNativeFile(name, 'text/markdown', new Blob([text], { type: 'text/markdown' }));
  const url = URL.createObjectURL(new Blob([text], { type: 'text/markdown' }));
  const a = document.createElement('a');
  a.href = url;
  a.download = name;
  document.body.append(a);
  a.click();
  a.remove();
  setTimeout(() => URL.revokeObjectURL(url), 2000);
  return true;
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

  const [bundle, shell] = await Promise.all([
    apiGet('/api/diagnostics/bundle').catch(() => null),
    getNativeInfo().catch(() => ({ platform: 'web', shell: '', version: '' })),
  ]);
  const hasRuns = Boolean(bundle?.recent_runs?.some((r) => r.title));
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
    ${hasRuns ? `<label class="row bug-titles"><input type="checkbox" id="bug-titles"> <span>${esc(t('bug.includeTitles'))}</span></label>` : ''}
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
  const titlesBox = $('#bug-titles', dialog);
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
      const text = await redact(buildMarkdown(bundle, what.value, steps.value, shell, Boolean(titlesBox?.checked)));
      if (mine !== turn || !dialog.isConnected) return;
      shown = text;
      preview.textContent = text;
      buttons.forEach(b => { b.disabled = false; });
    }, 350);
  };
  what.addEventListener('input', refresh);
  steps.addEventListener('input', refresh);
  titlesBox?.addEventListener('change', refresh);
  refresh();

  const copied = async (text, okKey) => {
    if (await copyText(text)) { say(t(okKey)); toast(t(okKey)); }
    else { say(t('bug.copyFailed'), true); toast(t('bug.copyFailed'), { bad: true }); preview.focus(); }
  };

  dialog.querySelector('[data-bug-close]').onclick = () => closeDialog(dialog);
  $('#bug-github', dialog).onclick = async () => {
    const p = splitReport(shown);
    const tab = location.hash.slice(1) || 'maken';
    const standalone = matchMedia('(display-mode: standalone)').matches || Boolean(window.navigator.standalone);
    const href = issueUrl(bundle?.issues_url, {
      version: bundle?.version || '', area: AREAS[tab] || SHELL_AREAS[shell.platform] || '',
      platform: platformAnswer(shell.platform, standalone), ...p,
    });
    // Also put the whole text on the clipboard when that works, for anything the address could not carry.
    const ok = await copyText(shown);
    say(t(ok ? 'bug.githubCopied' : 'bug.githubOpened'));
    openExternal(href);
  };
  $('#bug-copy', dialog).onclick = () => copied(shown, 'bug.copiedText');
  $('#bug-ai', dialog).onclick = () => copied(buildAIPrompt(shown, shell), 'bug.copiedAI');
  $('#bug-save', dialog).onclick = async () => {
    const ok = await saveAsFile(shown).catch(() => false);
    say(t(ok ? 'bug.saved' : 'bug.saveFailed'), !ok);
  };
  const share = $('#bug-share', dialog);
  if (share) share.onclick = async () => {
    try { await navigator.share({ title: 'RoonSage bug report', text: shown }); }
    catch (e) { if (e?.name !== 'AbortError') say(t('bug.shareFailed'), true); }
  };
}
