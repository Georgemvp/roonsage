const LANG_KEY = 'roonsage_ui_lang';

// Only the language in use is loaded: the other one never crosses the wire. Both files are named in plain
// import() calls so that the service worker finds them and keeps them for the offline shell.

export function lang() {
  try {
    const saved = localStorage.getItem(LANG_KEY);
    if (saved === 'en' || saved === 'nl') return saved;
  } catch (_) { /* private browsing */ }
  return (navigator.language || '').toLowerCase().startsWith('nl') ? 'nl' : 'en';
}

const DICT = (await (lang() === 'nl' ? import('./lang/nl.js') : import('./lang/en.js'))).default;

export function setLang(code) {
  if (code !== 'en' && code !== 'nl') return;
  try { localStorage.setItem(LANG_KEY, code); } catch (_) { /* private browsing */ }
}

export const locale = () => (lang() === 'nl' ? 'nl-NL' : 'en-US');

export function t(key, vars = {}) {
  let str = DICT[key] ?? key;
  if (str.includes(' | ')) {
    const [one, many] = str.split(' | ');
    str = vars.n === 1 ? one : many;
  }
  return str.replace(/\{(\w+)\}/g, (_, k) => (vars[k] != null ? String(vars[k]) : ''));
}

export function applyStatic() {
  document.documentElement.lang = lang();
  document.querySelectorAll('[data-i18n]').forEach((el) => {
    el.textContent = t(el.dataset.i18n);
  });
  document.querySelectorAll('[data-i18n-aria]').forEach((el) => {
    el.setAttribute('aria-label', t(el.dataset.i18nAria));
  });
  document.querySelectorAll('[data-i18n-placeholder]').forEach((el) => {
    el.setAttribute('placeholder', t(el.dataset.i18nPlaceholder));
  });
}
