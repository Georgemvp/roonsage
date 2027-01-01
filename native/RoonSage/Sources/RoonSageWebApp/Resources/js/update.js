import { apiGet, forgetSharedAnswers } from './api.js';
import { t } from './i18n.js';

// Tells an open tab that a newer version is on the server, and registers the offline shell.
// The version of the page is the ?v= of its entry script, stamped into index.html at release time.

const pageVersion = () => {
  const entry = document.querySelector('script[type=module][src*="/js/app.js"]');
  try { return new URL(entry?.src || '', location.href).searchParams.get('v') || ''; } catch (_) { return ''; }
};
let shown = false;

function showBar() {
  if (shown) return;
  shown = true;
  const bar = document.createElement('div');
  bar.className = 'update-bar';
  bar.id = 'update-bar';
  bar.setAttribute('role', 'status');
  const text = document.createElement('span');
  text.textContent = t('upd.message');
  const go = document.createElement('button');
  go.type = 'button';
  go.className = 'btn sm primary';
  go.textContent = t('upd.reload');
  go.onclick = () => location.reload();
  bar.append(text, go);
  document.body.append(bar);
}

/// Asks the server which version it runs; a different one than this page means an upgrade happened.
async function check() {
  const mine = pageVersion();
  if (!mine || shown) return;
  try {
    forgetSharedAnswers();
    const cfg = await apiGet('/api/config');
    if (cfg?.version && cfg.version !== mine) showBar();
  } catch (_) { /* no answer: the error states say so */ }
}

export function initUpdates() {
  if ('serviceWorker' in navigator && location.protocol !== 'file:') {
    const had = Boolean(navigator.serviceWorker.controller);
    // Another worker taking over an open tab may mean a new version: the server says which one it runs.
    navigator.serviceWorker.addEventListener('controllerchange', () => { if (had) void check(); });
    navigator.serviceWorker.register(`/sw.js?v=${encodeURIComponent(pageVersion())}`).catch(() => {});
  }
  // Without a service worker (plain http on a LAN) the server is asked: when the tab comes back, and now and then.
  document.addEventListener('visibilitychange', () => { if (!document.hidden) void check(); });
  setInterval(() => { if (!document.hidden) void check(); }, 10 * 60 * 1000);
}

export { check as checkForUpdate };
