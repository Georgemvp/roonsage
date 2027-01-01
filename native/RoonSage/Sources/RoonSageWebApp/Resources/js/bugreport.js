import { apiGet } from './api.js';
import { t, lang } from './i18n.js';
import { getRecentErrors } from './errors.js';
import { $, esc, safeHttpUrl, toast, wireDialogDismiss, closeDialog } from './ui.js';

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

function buildMarkdown(bundle, note, steps) {
  const bm = browserMeta();
  const errs = getRecentErrors();
  const alerts = (bundle?.active_alerts || []).map(a => `- [${a.severity}] ${a.title}: ${a.detail}`).join('\n');
  const clusters = (bundle?.top_errors || []).map(e => `- (${e.count}x) \`${e.category}/${e.kind}\`: ${e.sample}`).join('\n');
  const clientErrs = errs.map(e => `- ${e.ts} [${e.kind}${e.status ? ` ${e.status}` : ''}] ${e.method || ''} ${e.path || e.where || ''}: ${e.message}`).join('\n');

  return [
    '## What happened?',
    note.trim() || '_Describe what went wrong_',
    '',
    '## Steps to reproduce',
    steps.trim() || '1. ...',
    '',
    '## Environment',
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
  const issuesUrl = safeHttpUrl(bundle?.issues_url) || 'https://github.com/Georgemvp/roonsage/issues/new?template=bug_report.md';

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
    <details>
      <summary>${esc(t('bug.preview'))}</summary>
      <pre id="bug-preview" class="bug-pre mono"></pre>
    </details>
    <div class="row" style="flex-wrap:wrap;gap:8px">
      <button type="button" class="btn primary sm" id="bug-github">${esc(t('bug.copyAndGitHub'))} ↗</button>
      <button type="button" class="btn sm" id="bug-ai">${esc(t('bug.copyAI'))}</button>
    </div>
  </div>`;

  const what = $('#bug-what', dialog);
  const steps = $('#bug-steps', dialog);
  const preview = $('#bug-preview', dialog);
  const refresh = () => { preview.textContent = buildMarkdown(bundle, what.value, steps.value); };
  what.addEventListener('input', refresh);
  steps.addEventListener('input', refresh);
  refresh();

  dialog.querySelector('[data-bug-close]').onclick = () => closeDialog(dialog);
  $('#bug-github', dialog).onclick = async () => {
    const md = buildMarkdown(bundle, what.value, steps.value);
    try { await navigator.clipboard.writeText(md); } catch (_) { /* ignore */ }
    toast(t('bug.copiedGitHub'));
    window.open(issuesUrl, '_blank', 'noopener,noreferrer');
  };
  $('#bug-ai', dialog).onclick = async () => {
    const md = buildMarkdown(bundle, what.value, steps.value);
    try { await navigator.clipboard.writeText(buildAIPrompt(md)); toast(t('bug.copiedAI')); }
    catch (_) { toast(t('bug.copyFailed'), { bad: true }); }
  };
}
