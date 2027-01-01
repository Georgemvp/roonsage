import { apiGet, apiPost } from './api.js';
import { initErrorCapture } from './errors.js';
import { openWhatsNew, maybeShowUpgradeToast } from './whatsnew.js';
import { openBugReport } from './bugreport.js';
import { openOnboardingModal } from './onboarding.js';
import { t, applyStatic } from './i18n.js';
import { initTheme, applyTabVisibility } from './theme.js';
import { initMotion, animatePanel, startViewTurn, isLite } from './motion.js';
import { initPalette } from './palette.js';
import { $, $$, esc, num, toast, isPhone, albumKey, setTrackActions, setTrackPlay } from './ui.js';
import { initRoon, play, canPlay, zoneName } from './roon.js';
import { initMixes, startFrom, promptAndRun } from './mixes.js';
import { initDiscover, loadDiscover } from './discover.js';
import { initSchedules, loadSchedules } from './schedules.js';
import { initSearch, loadSearch, withTrack, albumOf, searchSound } from './search.js';
import { initTaste, loadTaste } from './taste.js';
import { initYear, loadYear } from './year.js';
import { initEnrichment, loadEnrichment, openEnrichment } from './enrichment.js';
import { initAnalyzer, loadAnalyzer, stopAnalyzerPoll } from './analyzer.js';
import { initSettings, loadSettings } from './settings.js';
import { openArtistModal, initActivityDrawer } from './artist.js';
import { openStage, closeStage } from './nowplaying.js';

const pages = {
  maken: null,
  ontdekken: loadDiscover,
  automatisch: loadSchedules,
  zoeken: loadSearch,
  smaak: loadTaste,
  jaar: loadYear,
  verrijking: loadEnrichment,
  analyzer: loadAnalyzer,
  instellingen: loadSettings,
};

const TITLES = {
  maken: 'nav.make',
  ontdekken: 'nav.discover',
  automatisch: 'nav.auto',
  zoeken: 'nav.search',
  smaak: 'nav.taste',
  jaar: 'nav.year',
  verrijking: 'nav.enrich',
  analyzer: 'nav.analyzer',
  instellingen: 'nav.settings',
};

const MORE_TABS = new Set(['automatisch', 'jaar', 'verrijking', 'analyzer', 'instellingen']);
const TAB_ORDER = Object.keys(pages);
let currentTab = null;
/// How far down each page was. On a phone a tap on its tab goes back there; any other way in starts at the top.
const places = new Map();
let byTab = false;

function setMoreMenuOpen(open) {
  const menu = $('#mob-more-menu');
  const btn = $('#mob-more-btn');
  if (!menu || !btn) return;
  menu.hidden = !open;
  btn.setAttribute('aria-expanded', open ? 'true' : 'false');
}

function goTo() {
  // A page of its own, so a tablet on the wall can open straight into it.
  if (location.hash === '#speelt') { if ($('#sheet')?.open) $('#sheet').close(); setMoreMenuOpen(false); openStage(); return; }
  closeStage();
  const name = location.hash.slice(1) in pages ? location.hash.slice(1) : 'maken';
  const prevTab = currentTab;
  setMoreMenuOpen(false);
  // Out of the listening room, back on the page that was underneath: leave it as it was.
  if (prevTab === name) { if ($('#sheet')?.open) $('#sheet').close(); return; }
  currentTab = name;
  const place = byTab ? places.get(name) || 0 : 0;
  byTab = false;
  if (prevTab) places.set(prevTab, window.scrollY);
  if (name !== 'analyzer') stopAnalyzerPoll();
  const commit = () => {
    $$('.tab').forEach((a) => {
      if (a.id === 'mob-more-btn') {
        if (MORE_TABS.has(name)) a.setAttribute('aria-current', 'page');
        else a.removeAttribute('aria-current');
      } else if (a.dataset.tab === name) {
        a.setAttribute('aria-current', 'page');
      } else {
        a.removeAttribute('aria-current');
      }
    });
    let activePanel = null;
    $$('.panel').forEach(p => {
      const on = p.id === `tab-${name}`;
      p.classList.toggle('active', on);
      if (on) activePanel = p;
    });
    const topTitle = $('#top-title');
    if (topTitle) topTitle.textContent = t(TITLES[name]);
    if ($('#sheet')?.open) $('#sheet').close();
    window.scrollTo(0, place);
    return activePanel;
  };
  let activePanel = null;
  const usedVT = startViewTurn(prevTab, name, TAB_ORDER, () => { activePanel = commit(); });
  if (!usedVT && activePanel) animatePanel(activePanel);
  pages[name]?.();
}

async function refreshChromeStatus() {
  const get = (p) => apiGet(p).catch(() => null);
  const [cfg, health] = await Promise.all([get('/api/config'), get('/api/health')]);
  const ok = Boolean(cfg?.llm_configured);
  const modelLabel = ok ? (cfg.llm_model || cfg.llm_provider || 'AI') : t('set.notConfigured');
  const tracks = health?.library_tracks || 0;
  const modeLabel = (cfg?.library_mode || 'roon') === 'plex_roon' ? t('set.modePlexRoon') : t('set.modeRoon');

  const pill = $('#top-ai-pill');
  const pillText = $('#top-ai-text');
  if (pill && pillText) {
    pill.classList.toggle('off', !ok);
    const dot = pill.querySelector('.sf-dot');
    if (dot) dot.className = `sf-dot ${ok ? 'ok' : 'warn'}`;
    pillText.textContent = ok ? modelLabel : t('chrome.aiSetup');
  }

  const sf = $('#sidebar-ai');
  if (sf) {
    const ver = cfg?.version ? `v${cfg.version}` : '';
    sf.innerHTML = `
      <div class="sf-row">
        <span class="sf-label">${esc(t('chrome.aiEngine'))}</span>
        <span class="sf-status"><span class="sf-dot ${ok ? 'ok' : 'warn'}" aria-hidden="true"></span>${esc(ok ? t('chrome.ready') : t('chrome.setup'))}</span>
      </div>
      <div class="sf-model" title="${esc(modelLabel)}">${esc(modelLabel)}</div>
      <div class="sf-meta">
        <span>${tracks ? esc(t('set.tracks', { n: num(tracks) })) : 'RoonSage'}</span>
        <span class="sf-mode">${esc(modeLabel)}</span>
      </div>
      <div class="sf-links">
        <button type="button" class="sf-link-btn mono" data-sf-whatsnew>${esc(ver || t('wn.openBtn'))}</button>
        <button type="button" class="sf-link-btn" data-sf-bug>${esc(t('bug.shortBtn'))}</button>
      </div>`;
    sf.querySelector('[data-sf-whatsnew]')?.addEventListener('click', () => { void openWhatsNew(); });
    sf.querySelector('[data-sf-bug]')?.addEventListener('click', () => { void openBugReport(); });
  }
  if (cfg?.version) { void maybeShowUpgradeToast(cfg.version); }
}

const mixLike = (tr) => { location.hash = '#maken'; startFrom(tr); };

setTrackPlay(tr => play({ title: tr.title, track_keys: [tr.rating_key] }));

setTrackActions(tr => [
  ...(canPlay() ? [
    { label: t('track.playIn', { zone: zoneName() }), run: () => play({ title: tr.title, track_keys: [tr.rating_key] }) },
    ...(tr.album ? [{ label: t('track.playAlbum'), run: () => albumOf(tr) }] : []),
  ] : []),
  { label: t('track.mixLike'), run: () => mixLike(tr) },
  { label: t('track.soundLike'), run: () => withTrack('mix', tr) },
  { label: t('track.whatNext'), run: () => withTrack('dj', tr) },
  ...(tr.artist ? [{ label: t('artist.profileBtn', { name: tr.artist }), run: () => openArtistModal(tr.artist) }] : []),
  ...(tr.artist && tr.title ? [{ label: t('enr.trackMenu'), run: () => openEnrichment({ kind: 'song', artist: tr.artist, title: tr.title, album: tr.album, art_key: albumKey(tr) }) }] : []),
  ...(tr.rating_key ? [{ label: t('track.excludeTaste'), run: () => apiPost('/api/taste/exclusions', { kind: 'track', value: tr.rating_key, label: `${tr.artist} — ${tr.title}` }).then(() => toast(t('artist.excludedToast', { name: tr.title }))) }] : []),
]);

initErrorCapture();
applyStatic();
initTheme();
initMotion();
if ('serviceWorker' in navigator && location.protocol !== 'file:') {
  navigator.serviceWorker.register('/sw.js').catch(() => {});
}

const SB_KEY = 'roonsage_sidebar_collapsed';
const sbToggle = $('#sidebar-toggle');
const applySidebarCollapsed = (on) => {
  document.body.classList.toggle('sidebar-collapsed', on);
  if (sbToggle) {
    sbToggle.setAttribute('aria-expanded', on ? 'false' : 'true');
    sbToggle.setAttribute('aria-label', t(on ? 'nav.expand' : 'nav.collapse'));
    sbToggle.title = t(on ? 'nav.expand' : 'nav.collapse');
  }
};
try { applySidebarCollapsed(localStorage.getItem(SB_KEY) === '1'); } catch (_) { /* ignore */ }
sbToggle?.addEventListener('click', () => {
  const next = !document.body.classList.contains('sidebar-collapsed');
  applySidebarCollapsed(next);
  try { localStorage.setItem(SB_KEY, next ? '1' : '0'); } catch (_) { /* ignore */ }
});

initMixes();
initDiscover();
initSchedules();

$('#mob-more-btn')?.addEventListener('click', (e) => {
  e.stopPropagation();
  const menu = $('#mob-more-menu');
  setMoreMenuOpen(Boolean(menu?.hidden));
});
document.addEventListener('click', (e) => {
  const menu = $('#mob-more-menu');
  if (menu && !menu.hidden && !menu.contains(e.target) && e.target !== $('#mob-more-btn')) {
    setMoreMenuOpen(false);
  }
});
document.addEventListener('keydown', (e) => {
  if (e.key === 'Escape') setMoreMenuOpen(false);
});
$('#mob-theme-btn')?.addEventListener('click', (e) => {
  e.stopPropagation();
  setMoreMenuOpen(false);
  $('#theme-btn').click();
});
document.addEventListener('click', (e) => {
  const tab = e.target.closest('a.tab');
  if (!tab || !isPhone() || e.metaKey || e.ctrlKey || e.shiftKey) return;
  byTab = tab.dataset.tab !== currentTab;
  if (byTab) return;
  // The page is already open: its tab takes you to the top.
  e.preventDefault();
  setMoreMenuOpen(false);
  window.scrollTo({ top: 0, behavior: isLite() ? 'auto' : 'smooth' });
});
initSearch();
initTaste();
initYear();
initEnrichment();
initAnalyzer();
initSettings({ onConfigChanged: refreshChromeStatus });
initRoon(mixLike);
initActivityDrawer();
applyTabVisibility();
initPalette({
  onNavigate: (tab) => { location.hash = `#${tab}`; },
  onCreateMix: (q) => { location.hash = '#maken'; promptAndRun(q); },
  onSonicSearch: (q) => searchSound(q),
  onWhatsNew: () => { void openWhatsNew(); },
  onBugReport: () => { void openBugReport(); },
  onSetupAssistant: () => { void openOnboardingModal({ onConfigured: refreshChromeStatus }); },
});
refreshChromeStatus();
window.addEventListener('hashchange', goTo);
goTo();
