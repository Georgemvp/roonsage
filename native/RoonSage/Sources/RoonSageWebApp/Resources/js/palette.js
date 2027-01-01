import { apiGet, apiPost } from './api.js';
import { t } from './i18n.js';
import { THEMES, applyTheme, isLiteMode, setLiteMode } from './theme.js';
import { play, canPlay, zoneName, zoneList, chooseZone, control } from './roon.js';
import { $, $$, esc, failed, toast, wireDialogDismiss, closeDialog, looksLikeMusicURL } from './ui.js';
const resolveAndShowLink = (url) => import('./artist.js').then(m => m.resolveAndShowLink(url));

let dialog, input, listEl, rows = [], activeIdx = 0, searchTimer, turn = 0;
let handlers = { onCreateMix: () => {}, onSonicSearch: () => {}, onNavigate: () => {}, onWhatsNew: () => {}, onBugReport: () => {}, onSetupAssistant: () => {} };

export function initPalette(opts) {
  handlers = { ...handlers, ...opts };
  dialog = $('#cmd-palette');
  input = $('#palette-input');
  listEl = $('#palette-list');
  if (!dialog || !input || !listEl) return;
  wireDialogDismiss(dialog);

  $('#cmd-btn')?.addEventListener('click', openPalette);
  $('#palette-close')?.addEventListener('click', () => closeDialog(dialog));
  document.addEventListener('keydown', (e) => {
    if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === 'k') {
      e.preventDefault();
      if (dialog.open) closeDialog(dialog); else openPalette();
    }
  });

  input.addEventListener('input', () => {
    render('');
    clearTimeout(searchTimer);
    const q = input.value.trim();
    if (q.length >= 2) {
      const mine = ++turn;
      searchTimer = setTimeout(async () => {
        try {
          const tracks = await apiGet(`/api/library/search?q=${encodeURIComponent(q)}&limit=6`);
          if (mine === turn && dialog.open) render(q, tracks || []);
        } catch (_) { /* keep static commands usable */ }
      }, 220);
    } else {
      turn += 1;
    }
  });

  input.addEventListener('keydown', (e) => {
    if (e.key === 'ArrowDown') {
      e.preventDefault();
      if (rows.length) { activeIdx = (activeIdx + 1) % rows.length; syncActive(); }
    } else if (e.key === 'ArrowUp') {
      e.preventDefault();
      if (rows.length) { activeIdx = (activeIdx - 1 + rows.length) % rows.length; syncActive(); }
    } else if (e.key === 'Enter') {
      e.preventDefault();
      if (e.isComposing || e.keyCode === 229) return;
      run(activeIdx);
    }
  });

  listEl.addEventListener('click', (e) => {
    const b = e.target.closest('[data-idx]');
    if (b) run(Number(b.dataset.idx));
  });
}

export function openPalette() {
  if (!dialog) return;
  dialog.removeAttribute('data-closing');
  input.value = '';
  turn += 1;
  render('');
  if (!dialog.open) dialog.showModal();
  requestAnimationFrame(() => input.focus());
}

function baseItems() {
  const quick = [
    { group: t('cmd.groupQuick'), icon: '⤢', label: t('cmd.openStage'), sub: '#speelt', run: () => { location.hash = '#speelt'; } },
    { group: t('cmd.groupQuick'), icon: '✦', label: t('onb.openBtn'), sub: 'Setup', run: () => handlers.onSetupAssistant() },
    { group: t('cmd.groupQuick'), icon: '★', label: t('wn.openBtn'), sub: 'Changelog', run: () => handlers.onWhatsNew() },
    { group: t('cmd.groupQuick'), icon: '⚑', label: t('bug.heading'), sub: 'GitHub / AI', run: () => handlers.onBugReport() },
    { group: t('cmd.groupQuick'), icon: '☾', label: t('cmd.toggleLite'), sub: isLiteMode() ? t('theme.on') : t('theme.off'), run: () => { const on = !isLiteMode(); setLiteMode(on); toast(t(on ? 'cmd.liteNowOn' : 'cmd.liteNowOff')); } },
  ];
  const nav = [
    { group: t('cmd.groupNav'), icon: '✦', label: t('nav.make'), sub: '#maken', run: () => handlers.onNavigate('maken') },
    { group: t('cmd.groupNav'), icon: '◎', label: t('nav.discover'), sub: '#ontdekken', run: () => handlers.onNavigate('ontdekken') },
    { group: t('cmd.groupNav'), icon: '↻', label: t('nav.auto'), sub: '#automatisch', run: () => handlers.onNavigate('automatisch') },
    { group: t('cmd.groupNav'), icon: '≈', label: t('nav.search'), sub: '#zoeken', run: () => handlers.onNavigate('zoeken') },
    { group: t('cmd.groupNav'), icon: '♥', label: t('nav.taste'), sub: '#smaak', run: () => handlers.onNavigate('smaak') },
    { group: t('cmd.groupNav'), icon: '◫', label: t('nav.year'), sub: '#jaar', run: () => handlers.onNavigate('jaar') },
    { group: t('cmd.groupNav'), icon: '≡', label: t('nav.enrich'), sub: '#verrijking', run: () => handlers.onNavigate('verrijking') },
    { group: t('cmd.groupNav'), icon: '∿', label: t('nav.analyzer'), sub: '#analyzer', run: () => handlers.onNavigate('analyzer') },
    { group: t('cmd.groupNav'), icon: '⚙', label: t('nav.settings'), sub: '#instellingen', run: () => handlers.onNavigate('instellingen') },
    { group: t('nav.analyzer'), icon: '▶', label: t('an.startPipeline'), sub: 'Analyzer', run: () => apiPost('/api/analyzer/action', { action: 'start_pipeline' }).then(() => handlers.onNavigate('analyzer')).catch(failed) },
    { group: t('nav.analyzer'), icon: '❚❚', label: t('an.pauseAll'), sub: 'Analyzer', run: () => apiPost('/api/analyzer/action', { action: 'pause_all' }).then(() => handlers.onNavigate('analyzer')).catch(failed) },
  ];
  const roon = canPlay() ? [
    { group: t('roon.zone'), icon: '⏯', label: t('roon.playPause'), sub: zoneName(), run: () => control('playpause') },
    { group: t('roon.zone'), icon: '⏭', label: t('roon.next'), sub: zoneName(), run: () => control('next') },
    { group: t('roon.zone'), icon: '⏮', label: t('roon.prev'), sub: zoneName(), run: () => control('previous') },
  ] : [];
  const roonAndZones = [
    ...roon,
    ...zoneList().map(z => ({
      group: t('roon.zone'), icon: '◉', label: `${t('cmd.switchZone')}: ${z.name}`, sub: z.name === zoneName() ? '●' : '',
      run: () => { chooseZone(z.id); toast(z.name); },
    })),
  ];
  const themes = THEMES.map(th => ({
    group: t('theme.title'), icon: '◐', label: t(th.nameKey), sub: t(th.descKey),
    run: () => { applyTheme(th.id); toast(t('theme.switched', { name: t(th.nameKey) })); },
  }));
  return [...quick, ...roonAndZones, ...nav, ...themes];
}

function render(query, tracks = []) {
  const q = input.value.trim();
  const ql = q.toLowerCase();
  const ai = q ? [
    ...(looksLikeMusicURL(q) ? [{ group: t('cmd.groupAI'), ai: true, icon: '🔗', label: t('link.resolveBtn', { url: q.slice(0, 42) }), sub: t('link.title'), run: () => resolveAndShowLink(q) }] : []),
    { group: t('cmd.groupAI'), ai: true, icon: '✦', label: t('cmd.createMix', { q }), sub: t('nav.make'), run: () => handlers.onCreateMix(q) },
    { group: t('cmd.groupAI'), ai: true, icon: '≈', label: t('cmd.sonicSearch', { q }), sub: t('nav.search'), run: () => handlers.onSonicSearch(q) },
  ] : [];
  const matched = baseItems().filter(it => !ql || `${it.label} ${it.sub} ${it.group}`.toLowerCase().includes(ql));
  const trackRows = tracks.map(tr => ({
    group: t('cmd.groupTracks'), icon: '♪', label: `${tr.title} — ${tr.artist}`, sub: tr.album || '',
    run: () => canPlay() ? play({ title: tr.title, track_keys: [tr.rating_key] }).catch(failed) : handlers.onSonicSearch(tr.title),
  }));
  rows = [...ai, ...trackRows, ...matched];
  activeIdx = 0;

  let html = '', lastGroup = '';
  rows.forEach((r, i) => {
    if (r.group !== lastGroup) { html += `<div class="palette-group">${esc(r.group)}</div>`; lastGroup = r.group; }
    html += `<button type="button" role="option" aria-selected="${i === activeIdx}" class="palette-item${r.ai ? ' ai' : ''}" data-idx="${i}">
      <span aria-hidden="true">${esc(r.icon)}</span><b>${esc(r.label)}</b><small>${esc(r.sub)}</small>
    </button>`;
  });
  listEl.innerHTML = html || `<p class="empty" style="padding:14px">${esc(t('common.nothingFound'))}</p>`;
}

function syncActive() {
  $$('.palette-item', listEl).forEach((el, i) => {
    const on = i === activeIdx;
    el.setAttribute('aria-selected', String(on));
    if (on) el.scrollIntoView({ block: 'nearest' });
  });
}

async function run(idx) {
  const item = rows[idx];
  if (!item) return;
  await closeDialog(dialog);
  item.run();
}
