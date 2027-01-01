import { t } from './i18n.js';
import { apiUrl } from './api.js';

// Shown when the server does not know this device. It asks for access with a key of its own and shows a short code;
// the owner approves that code under Devices. An access code typed in works as well.

const HTML_ESC = { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' };
const esc = (s) => String(s).replace(/[&<>"]/g, c => HTML_ESC[c]);
/// Every 3 seconds while the page is visible. A waiting key is not counted as a failed login by the server.
const POLL_MS = 3000;

function deviceName() {
  const ua = navigator.userAgent;
  const on = /iPhone/.test(ua) ? 'iPhone' : /iPad/.test(ua) ? 'iPad' : /Android/.test(ua) ? 'Android'
    : /Mac/.test(ua) ? 'Mac' : /Windows/.test(ua) ? 'Windows' : /Linux/.test(ua) ? 'Linux' : 'web';
  const browser = /Edg\//.test(ua) ? 'Edge' : /Firefox|FxiOS/.test(ua) ? 'Firefox' : /Chrome|CriOS/.test(ua) ? 'Chrome' : 'Safari';
  return `${browser} (${on})`;
}

const newKey = () => [...crypto.getRandomValues(new Uint8Array(24))].map(b => b.toString(16).padStart(2, '0')).join('');
/// The owner sees the same six characters in the devices list: the end of the key.
export const codeOf = (key) => String(key).slice(-6).toUpperCase();

/// 'ok', 'pending' (known, not approved yet), 'unknown' (an older server, or a wrong code) or 'busy' (no answer, or too many attempts).
async function knows(key) {
  try {
    const hdrs = { Accept: 'application/json', 'X-RoonSage-Token': key, 'X-RoonSage-Device': deviceName() };
    let res = await fetch(apiUrl('/api/auth/verify'), { headers: hdrs });
    if (res.status === 404) res = await fetch(apiUrl('/api/config'), { headers: hdrs });
    if (res.ok) return 'ok';
    if (res.status === 401) {
      const body = await res.json().catch(() => null);
      return body?.pending === true ? 'pending' : 'unknown';
    }
    return 'busy';
  } catch (_) { return 'busy'; }
}

/// Resolves to the key that works, or null when the listener leaves it.
export function pairDevice() {
  return new Promise((resolve) => {
    const d = document.createElement('dialog');
    d.className = 'pair';
    d.setAttribute('aria-labelledby', 'pair-title');
    d.innerHTML = `
      <img src="/icons/icon-192.png" alt="" width="48" height="48">
      <h2 id="pair-title">${esc(t('pair.title'))}</h2>
      <p class="muted" data-lead>${esc(t('pair.lead'))}</p>
      <div class="pair-wait" data-wait hidden>
        <span class="pair-code-label">${esc(t('pair.codeLabel'))}</span>
        <strong class="pair-code mono" data-code translate="no"></strong>
        <p class="muted">${esc(t('pair.approveHere'))}</p>
        <p class="pair-state" role="status" data-state></p>
        <button type="button" class="btn ghost" data-stop>${esc(t('pair.stop'))}</button>
      </div>
      <button type="button" class="btn primary" data-ask>${esc(t('pair.ask'))}</button>
      <details data-have><summary>${esc(t('pair.haveCode'))}</summary>
        <p class="muted">${esc(t('pair.codeHint'))}</p>
        <form class="change"><label class="sr" for="pair-code">${esc(t('pair.code'))}</label>
        <input id="pair-code" type="password" autocomplete="off" autocapitalize="off" spellcheck="false" required>
        <button class="btn">${esc(t('pair.use'))}</button></form>
        <p class="pair-state bad" role="status" data-typed hidden></p></details>
      <button type="button" class="btn ghost" data-later>${esc(t('pair.later'))}</button>`;
    document.body.append(d);
    const $ = (s) => d.querySelector(s);
    const ask = $('[data-ask]'), wait = $('[data-wait]'), state = $('[data-state]'), typed = $('[data-typed]');
    let timer = null, over = false, key = null, checking = null;

    const finish = (result) => {
      if (over) return;
      over = true;
      clearTimeout(timer);
      document.removeEventListener('visibilitychange', onVisible);
      d.close();
      d.remove();
      resolve(result);
    };

    const stopWaiting = () => {
      clearTimeout(timer);
      key = null;
      wait.hidden = true;
      $('[data-lead]').hidden = false;
      ask.hidden = false;
      ask.disabled = false;
      ask.focus({ preventScroll: true });
    };

    const check = async () => {
      if (over || !key || checking === key) return;
      clearTimeout(timer);
      const mine = key;
      checking = mine;
      const answer = document.hidden ? 'hidden' : await knows(mine);
      if (checking === mine) checking = null;
      if (over || key !== mine) return;
      if (answer === 'ok') { finish(mine); return; }
      state.textContent = t(answer === 'busy' ? 'pair.busy' : 'pair.waiting');
      timer = setTimeout(check, POLL_MS);
    };
    function onVisible() { if (!document.hidden) void check(); }
    document.addEventListener('visibilitychange', onVisible);

    ask.onclick = () => {
      key = newKey();
      ask.hidden = true;
      $('[data-lead]').hidden = true;
      $('[data-code]').textContent = codeOf(key);
      $('[data-code]').setAttribute('aria-label', codeOf(key).split('').join(' '));
      state.textContent = t('pair.waiting');
      wait.hidden = false;
      $('[data-stop]').focus({ preventScroll: true });
      void check();
    };
    $('[data-stop]').onclick = stopWaiting;

    $('form').onsubmit = async (e) => {
      e.preventDefault();
      const typedKey = $('#pair-code').value.trim();
      if (!typedKey) return;
      const answer = await knows(typedKey);
      if (answer === 'ok') { finish(typedKey); return; }
      typed.hidden = false;
      typed.textContent = t(answer === 'busy' ? 'pair.busy' : 'pair.wrong');
    };
    $('[data-later]').onclick = () => finish(null);
    d.addEventListener('cancel', (e) => { e.preventDefault(); finish(null); });
    d.showModal();
    // Focus lands on the first button; a small screen must still start at the title.
    d.scrollTop = 0;
    ask.focus({ preventScroll: true });
  });
}
