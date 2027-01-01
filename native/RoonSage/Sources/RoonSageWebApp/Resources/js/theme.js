import { t } from './i18n.js';
import { $, $$, esc } from './ui.js';

const THEME_KEY = 'roonsage_theme';
const LITE_KEY = 'roonsage_lite';
const ACCENT_KEY = 'roonsage_custom_accent';
const HIDDEN_TABS_KEY = 'roonsage_hidden_tabs';
export const OPTIONAL_TABS = ['ontdekken', 'automatisch', 'zoeken', 'smaak', 'jaar', 'verrijking', 'analyzer'];

export function getCustomAccent() {
  try { return localStorage.getItem(ACCENT_KEY) || ''; } catch (_) { return ''; }
}

export function applyCustomAccent(hex) {
  const root = document.documentElement;
  const clean = /^#[0-9a-fA-F]{6}$/.test(hex || '') ? hex : '';
  try {
    if (clean) localStorage.setItem(ACCENT_KEY, clean);
    else localStorage.removeItem(ACCENT_KEY);
  } catch (_) { /* ignore */ }
  if (!clean) {
    ['--acc', '--acc-licht', '--acc-tekst', '--acc-zacht', '--acc-rand'].forEach(k => root.style.removeProperty(k));
    return;
  }
  root.style.setProperty('--acc', clean);
  root.style.setProperty('--acc-licht', `color-mix(in oklab, ${clean} 82%, #ffffff)`);
  root.style.setProperty('--acc-tekst', root.getAttribute('data-modus') === 'licht'
    ? `color-mix(in oklab, ${clean} 85%, #000000)`
    : `color-mix(in oklab, ${clean} 72%, #ffffff)`);
  root.style.setProperty('--acc-zacht', `color-mix(in oklab, ${clean} 15%, transparent)`);
  root.style.setProperty('--acc-rand', `color-mix(in oklab, ${clean} 34%, transparent)`);
}

export function loadHiddenTabs() {
  try {
    const arr = JSON.parse(localStorage.getItem(HIDDEN_TABS_KEY) || '[]');
    return new Set(Array.isArray(arr) ? arr.filter(x => OPTIONAL_TABS.includes(x)) : []);
  } catch (_) { return new Set(); }
}

export function setTabVisible(tab, visible) {
  if (!OPTIONAL_TABS.includes(tab)) return;
  const hidden = loadHiddenTabs();
  if (visible) hidden.delete(tab); else hidden.add(tab);
  try { localStorage.setItem(HIDDEN_TABS_KEY, JSON.stringify([...hidden])); } catch (_) { /* ignore */ }
  applyTabVisibility();
}

export function applyTabVisibility() {
  const hidden = loadHiddenTabs();
  $$('[data-tab]').forEach(el => {
    el.hidden = hidden.has(el.dataset.tab);
  });
}

export function isLiteMode() {
  try { return localStorage.getItem(LITE_KEY) === '1'; } catch (_) { return false; }
}

export function setLiteMode(on, { notify = true } = {}) {
  const active = Boolean(on);
  try { localStorage.setItem(LITE_KEY, active ? '1' : '0'); } catch (_) { /* ignore */ }
  document.documentElement.classList.toggle('lite', active);
  $$('[data-toggle-lite]').forEach(b => {
    b.classList.toggle('active', active);
    b.setAttribute('aria-pressed', String(active));
  });
  if (notify) window.dispatchEvent(new CustomEvent('roonsage:lite', { detail: { lite: active } }));
}

export const THEMES = [
  { id: 'donker', nameKey: 'theme.donker', descKey: 'theme.donkerDesc', bg: '#13121a', card: '#1c1b23', acc: '#7b6cf6', light: false, bar: '#13121a' },
  { id: 'koper', nameKey: 'theme.koper', descKey: 'theme.koperDesc', bg: '#151113', card: '#20191d', acc: '#e58e26', light: false, bar: '#151113' },
  { id: 'aurora', nameKey: 'theme.aurora', descKey: 'theme.auroraDesc', bg: '#0a1117', card: '#111c26', acc: '#14b8a6', light: false, bar: '#0a1117' },
  { id: 'oled', nameKey: 'theme.oled', descKey: 'theme.oledDesc', bg: '#000000', card: '#0d0d11', acc: '#8b7bff', light: false, bar: '#000000' },
  { id: 'licht', nameKey: 'theme.licht', descKey: 'theme.lichtDesc', bg: '#f5f1fc', card: '#ffffff', acc: '#5644cf', light: true, bar: '#f5f1fc' },
  { id: 'zilver', nameKey: 'theme.zilver', descKey: 'theme.zilverDesc', bg: '#eef2f7', card: '#ffffff', acc: '#0071e3', light: true, bar: '#eef2f7' },
];

const validID = (id) => id === 'auto' || THEMES.some(th => th.id === id);

export function storedTheme() {
  try {
    const v = localStorage.getItem(THEME_KEY);
    // No choice yet means "follow the device": a phone in light mode must not open a dark page.
    return validID(v) ? v : 'auto';
  } catch (_) { return 'auto'; }
}

export function currentTheme() {
  const s = storedTheme();
  if (s === 'auto') {
    return matchMedia('(prefers-color-scheme: dark)').matches ? 'donker' : 'licht';
  }
  return s;
}

export function applyTheme(id, { persist = true, notify = true } = {}) {
  const chosen = validID(id) ? id : 'donker';
  if (persist) {
    try {
      // 'auto' is stored too, so the choice survives a reload.
      localStorage.setItem(THEME_KEY, chosen);
    } catch (_) { /* ignore storage errors */ }
  }
  const prefersDark = matchMedia('(prefers-color-scheme: dark)').matches;
  const resolved = chosen === 'auto' ? (prefersDark ? 'donker' : 'licht') : chosen;
  const meta = THEMES.find(th => th.id === resolved) || THEMES[0];
  const root = document.documentElement;
  root.classList.add('theme-switching');
  root.setAttribute('data-thema', resolved);
  root.setAttribute('data-modus', meta.light ? 'licht' : 'donker');
  const csMeta = document.querySelector('meta[name="color-scheme"]');
  if (csMeta) csMeta.content = chosen === 'auto' ? 'light dark' : (meta.light ? 'light' : 'dark');
  const tcMeta = document.querySelector('meta[name="theme-color"]');
  if (tcMeta) tcMeta.content = meta.bar;
  const custom = getCustomAccent();
  if (custom) applyCustomAccent(custom);
  if (btnEl) {
    const svgPath = meta.light
      ? '<circle cx="12" cy="12" r="4"/><path d="M12 2v2m0 16v2M4.93 4.93l1.41 1.41m11.32 11.32 1.41 1.41M2 12h2m16 0h2M4.93 19.07l1.41-1.41m11.32-11.32 1.41-1.41"/>'
      : '<path d="M12 3a6 6 0 0 0 9 9 9 9 0 1 1-9-9z"/>';
    btnEl.innerHTML = `<svg class="ico" viewBox="0 0 24 24" aria-hidden="true">${svgPath}</svg><span class="theme-dot" aria-hidden="true"></span>`;
  }
  requestAnimationFrame(() => requestAnimationFrame(() => root.classList.remove('theme-switching')));
  syncThemeMenus(chosen);
  if (notify) window.dispatchEvent(new CustomEvent('roonsage:theme', { detail: { chosen, resolved } }));
}

export function renderThemeGrid(container, { inline = false } = {}) {
  const chosen = storedTheme();
  container.innerHTML = THEMES.map(th => `
    <button type="button" role="${inline ? 'radio' : 'menuitemradio'}" class="theme-option${chosen === th.id ? ' active' : ''}"
      aria-checked="${chosen === th.id}" data-pick-theme="${th.id}">
      <span class="theme-swatch" style="--sw-bg:${th.bg};--sw-card:${th.card};--sw-acc:${th.acc}"></span>
      <span class="theme-name"><b>${esc(t(th.nameKey))}</b><small>${esc(t(th.descKey))}</small></span>
    </button>`).join('');
  container.classList.toggle('inline', inline);
  container.onclick = (e) => {
    const b = e.target.closest('[data-pick-theme]');
    if (!b) return;
    applyTheme(b.dataset.pickTheme);
    if (!inline) closePopover();
  };
}

function syncThemeMenus(chosen) {
  $$('[data-pick-theme]').forEach(b => {
    const on = b.dataset.pickTheme === chosen;
    b.classList.toggle('active', on);
    b.setAttribute('aria-checked', String(on));
  });
  $$('[data-pick-theme-auto]').forEach(b => b.classList.toggle('active', chosen === 'auto'));
}

let menuEl, btnEl;

function closePopover() {
  if (!menuEl || menuEl.hidden) return;
  menuEl.hidden = true;
  btnEl?.setAttribute('aria-expanded', 'false');
}

function openPopover() {
  if (!menuEl) return;
  const lite = isLiteMode();
  menuEl.innerHTML = `
    <div class="theme-pop-head">
      <span>${esc(t('theme.title'))}</span>
      <button type="button" class="chip${storedTheme() === 'auto' ? ' active' : ''}" data-pick-theme-auto="auto">${esc(t('theme.system'))}</button>
    </div>
    <div class="theme-grid" id="theme-pop-grid"></div>
    <div class="theme-pop-foot">
      <div class="custom-accent-row">
        <label for="theme-pop-accent">${esc(t('set.customAccent'))}</label>
        <div class="row" style="gap:6px">
          <input type="color" id="theme-pop-accent" value="${esc(getCustomAccent() || '#7b6cf6')}">
          <button type="button" class="btn sm ghost" id="theme-pop-accent-reset">${esc(t('set.resetAccent'))}</button>
        </div>
      </div>
      <button type="button" class="theme-lite-btn${lite ? ' active' : ''}" data-toggle-lite aria-pressed="${lite}">
        <span><b>${esc(t('theme.lite'))}</b><small>${esc(t('theme.liteDesc'))}</small></span>
        <span class="theme-lite-pill">${esc(lite ? t('theme.on') : t('theme.off'))}</span>
      </button>
    </div>`;
  renderThemeGrid($('#theme-pop-grid', menuEl));
  $('#theme-pop-accent', menuEl).oninput = (e) => applyCustomAccent(e.target.value);
  $('#theme-pop-accent-reset', menuEl).onclick = () => { applyCustomAccent(''); $('#theme-pop-accent', menuEl).value = '#7b6cf6'; };
  $('[data-pick-theme-auto]', menuEl).onclick = () => { applyTheme('auto'); closePopover(); };
  $('[data-toggle-lite]', menuEl).onclick = () => {
    const next = !isLiteMode();
    setLiteMode(next);
    const pill = $('.theme-lite-pill', menuEl);
    if (pill) pill.textContent = next ? t('theme.on') : t('theme.off');
  };
  menuEl.hidden = false;
  btnEl?.setAttribute('aria-expanded', 'true');
}

export function initTheme() {
  btnEl = $('#theme-btn');
  menuEl = $('#theme-menu');
  setLiteMode(isLiteMode(), { notify: false });
  applyTheme(storedTheme(), { persist: false, notify: false });
  if (btnEl && menuEl) {
    btnEl.onclick = (e) => {
      e.stopPropagation();
      if (menuEl.hidden) openPopover(); else closePopover();
    };
    document.addEventListener('click', (e) => {
      if (!menuEl.hidden && !menuEl.contains(e.target) && !btnEl.contains(e.target)) closePopover();
    });
    document.addEventListener('keydown', (e) => {
      if (e.key === 'Escape' && !menuEl.hidden) { closePopover(); btnEl.focus(); }
    });
  }
  matchMedia('(prefers-color-scheme: dark)').addEventListener('change', () => {
    if (storedTheme() === 'auto') applyTheme('auto', { persist: false });
  });
  window.addEventListener('storage', (e) => {
    if (e.key === THEME_KEY || e.key === null) applyTheme(storedTheme(), { persist: false });
  });
}
