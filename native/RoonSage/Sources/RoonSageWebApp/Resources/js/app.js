import { apiGet, apiPost } from './api.js';
import { initNativeBridge } from './native-bridge.js';
import { initErrorCapture } from './errors.js';
import { initUpdates } from './update.js';
import { openWhatsNew, maybeShowUpgradeToast } from './whatsnew.js';
import { openBugReport } from './bugreport.js';
import { openOnboardingModal, aiSkipped } from './onboarding.js';
import { t, applyStatic } from './i18n.js';
import { initTheme, applyTabVisibility } from './theme.js';
import { initMotion, animatePanel, startViewTurn, isLite, moveCover, staggerIn } from './motion.js';
import { initPalette } from './palette.js';
import { $, $$, esc, num, toast, isPhone, albumKey, setTrackActions, setTrackPlay } from './ui.js';
import { initRoon, play, canPlay, zoneName } from './roon.js';
import { initMixes, startFrom, promptAndRun } from './mixes.js';

// Secondary tab modules are lazy-loaded on first use (and gently warmed when idle) for fast initial load.
const modCache = new Map();
function ensureMod(key, loader, initFn) {
  if (!modCache.has(key)) {
    const p = loader().then((m) => { initFn?.(m); return m; }).catch((err) => {
      modCache.delete(key);
      // A tab from before an update gets a new screen that does not fit its old parts: load the page again, once.
      if (err instanceof SyntaxError && !sessionStorage.getItem('roonsage_reloaded')) {
        sessionStorage.setItem('roonsage_reloaded', '1');
        location.reload();
      }
      throw err;
    });
    modCache.set(key, p);
  }
  return modCache.get(key);
}
const getDiscover = () => ensureMod('discover', () => import('./discover.js'), (m) => m.initDiscover());
const getSchedules = () => ensureMod('schedules', () => import('./schedules.js'), (m) => m.initSchedules());
const getSearch = () => ensureMod('search', () => import('./search.js'), (m) => m.initSearch());
const getTaste = () => ensureMod('taste', () => import('./taste.js'), (m) => m.initTaste());
const getYear = () => ensureMod('year', () => import('./year.js'), (m) => m.initYear());
const getEnrichment = () => ensureMod('enrichment', () => import('./enrichment.js'), (m) => m.initEnrichment());
const getAnalyzer = () => ensureMod('analyzer', () => import('./analyzer.js'), (m) => m.initAnalyzer());
const getSettings = () => ensureMod('settings', () => import('./settings.js'), (m) => m.initSettings({ onConfigChanged: refreshChromeStatus }));
const getArtist = () => ensureMod('artist', () => import('./artist.js'), (m) => m.initActivityDrawer());
const getStage = () => ensureMod('nowplaying', () => import('./nowplaying.js'));

const pages = {
  maken: null,
  ontdekken: () => getDiscover().then((m) => m.loadDiscover()),
  automatisch: () => getSchedules().then((m) => m.loadSchedules()),
  zoeken: () => getSearch().then((m) => m.loadSearch()),
  smaak: () => getTaste().then((m) => m.loadTaste()),
  jaar: () => getYear().then((m) => m.loadYear()),
  verrijking: () => getEnrichment().then((m) => m.loadEnrichment()),
  analyzer: () => getAnalyzer().then((m) => m.loadAnalyzer()),
  instellingen: () => getSettings().then((m) => m.loadSettings()),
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
  if (location.hash === '#speelt') { if ($('#sheet')?.open) $('#sheet').close(); setMoreMenuOpen(false); void getStage().then((m) => moveCover('#roon-bar .np .cover', '.st-art', () => m.openStage())); return; }
  if (modCache.has('nowplaying')) void modCache.get('nowplaying').then((m) => moveCover('.st-art', '#roon-bar .np .cover', () => m.closeStage()));
  const name = location.hash.slice(1) in pages ? location.hash.slice(1) : 'maken';
  const prevTab = currentTab;
  setMoreMenuOpen(false);
  // Out of the listening room, back on the page that was underneath: leave it as it was.
  if (prevTab === name) { if ($('#sheet')?.open) $('#sheet').close(); return; }
  currentTab = name;
  const place = byTab ? places.get(name) || 0 : 0;
  byTab = false;
  if (prevTab) places.set(prevTab, window.scrollY);
  if (name !== 'analyzer' && modCache.has('analyzer')) void modCache.get('analyzer').then((m) => m.stopAnalyzerPoll());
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
    if (activePanel) staggerIn(activePanel);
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

let offline = false, offlineTimer = 0;

/// A slim bar while the server does not answer; the app asks again every 5 seconds and the pages reload when it is back.
function setOffline(on) {
  clearTimeout(offlineTimer);
  let bar = $('#offline-bar');
  if (on) {
    if (!bar) {
      bar = document.createElement('div');
      bar.id = 'offline-bar';
      bar.className = 'offline-bar';
      bar.setAttribute('role', 'status');
      document.body.append(bar);
    }
    bar.textContent = t('err.offlineBar');
    offlineTimer = setTimeout(refreshChromeStatus, 5000);
  } else bar?.remove();
  if (offline && !on) document.dispatchEvent(new Event('roonsage:retry'));
  offline = on;
}

document.addEventListener('roonsage:down', () => { if (!offline) setOffline(true); });
document.addEventListener('roonsage:retry', () => {
  if (pages[currentTab]) void pages[currentTab]();
  else if (currentTab === 'maken' && $('#tab-maken .err-state')) location.reload();
  void refreshChromeStatus();
});

async function refreshChromeStatus() {
  let down = false;
  const get = (p) => apiGet(p).catch((e) => { if (e?.unreachable) down = true; return null; });
  const [cfg, health] = await Promise.all([get('/api/config'), get('/api/health')]);
  setOffline(down && !cfg && !health);
  // Without an answer the AI is not "unset": say nothing rather than send people to the wrong page.
  if (!cfg && !health) {
    const pill = $('#top-ai-pill');
    if (pill) { pill.classList.add('off'); $('#top-ai-text').textContent = t('chrome.offline'); const d = pill.querySelector('.sf-dot'); if (d) d.className = 'sf-dot warn'; }
    return;
  }
  const ok = Boolean(cfg?.llm_configured);
  const chosenNone = !ok && aiSkipped();
  const modelLabel = ok ? (cfg.llm_model || cfg.llm_provider || 'AI') : chosenNone ? t('onb.noAiPill') : t('set.notConfigured');
  const tracks = health?.library_tracks || 0;
  const modeLabel = (cfg?.library_mode || 'roon') === 'plex_roon' ? t('set.modePlexRoon') : t('set.modeRoon');

  const pill = $('#top-ai-pill');
  const pillText = $('#top-ai-text');
  if (pill && pillText) {
    // "Use without AI" is a finished choice, not something that is left to do.
    pill.classList.toggle('off', !ok && !chosenNone);
    pill.dataset.open = !ok && !chosenNone ? 'wizard' : '';
    const dot = pill.querySelector('.sf-dot');
    if (dot) dot.className = `sf-dot ${ok || chosenNone ? 'ok' : 'warn'}`;
    pillText.textContent = ok ? modelLabel : chosenNone ? t('onb.noAiPill') : t('chrome.aiSetup');
    // An AI that is still to set up opens the setup at that step, not the Settings page.
    if (!pill.dataset.wired) {
      pill.dataset.wired = '1';
      pill.addEventListener('click', (e) => {
        if (pill.dataset.open !== 'wizard') return;
        e.preventDefault();
        void openOnboardingModal({ step: 2 });
      });
    }
  }

  const sf = $('#sidebar-ai');
  if (sf) {
    const ver = cfg?.version ? `v${cfg.version}` : '';
    sf.innerHTML = `
      <div class="sf-row">
        <span class="sf-label">${esc(t('chrome.aiEngine'))}</span>
        <span class="sf-status"><span class="sf-dot ${ok || chosenNone ? 'ok' : 'warn'}" aria-hidden="true"></span>${esc(ok ? t('chrome.ready') : chosenNone ? t('onb.noAiPill') : t('chrome.setup'))}</span>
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
    ...(tr.album ? [{ label: t('track.playAlbum'), run: () => { void getSearch().then((m) => m.albumOf(tr)); } }] : []),
  ] : []),
  { label: t('track.mixLike'), run: () => mixLike(tr) },
  { label: t('track.soundLike'), run: () => { void getSearch().then((m) => m.withTrack('mix', tr)); } },
  { label: t('track.whatNext'), run: () => { void getSearch().then((m) => m.withTrack('dj', tr)); } },
  ...(tr.artist ? [{ label: t('artist.profileBtn', { name: tr.artist }), run: () => { void getArtist().then((m) => m.openArtistModal(tr.artist)); } }] : []),
  ...(tr.artist && tr.title ? [{ label: t('enr.trackMenu'), run: () => { void getEnrichment().then((m) => m.openEnrichment({ kind: 'song', artist: tr.artist, title: tr.title, album: tr.album, art_key: albumKey(tr) })); } }] : []),
  ...(tr.rating_key ? [{ label: t('track.excludeTaste'), run: () => apiPost('/api/taste/exclusions', { kind: 'track', value: tr.rating_key, label: `${tr.artist} — ${tr.title}` }).then(() => toast(t('artist.excludedToast', { name: tr.title }))) }] : []),
]);

initNativeBridge();
initErrorCapture();
applyStatic();
initTheme();
initMotion();
initUpdates();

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
initRoon(mixLike);
void getArtist();
applyTabVisibility();
initPalette({
  onNavigate: (tab) => { location.hash = `#${tab}`; },
  onCreateMix: (q) => { location.hash = '#maken'; promptAndRun(q); },
  onSonicSearch: (q) => { void getSearch().then((m) => m.searchSound(q)); },
  onWhatsNew: () => { void openWhatsNew(); },
  onBugReport: () => { void openBugReport(); },
  onSetupAssistant: () => { void openOnboardingModal({ onConfigured: refreshChromeStatus }); },
});
refreshChromeStatus();
window.addEventListener('hashchange', goTo);
goTo();
// Warm secondary modules after initial paint so tab switches feel instantaneous.
const warm = () => { void getSearch(); void getDiscover(); void getSettings(); void getStage(); };
if (typeof requestIdleCallback === 'function') requestIdleCallback(warm, { timeout: 2500 });
else setTimeout(warm, 1500);
