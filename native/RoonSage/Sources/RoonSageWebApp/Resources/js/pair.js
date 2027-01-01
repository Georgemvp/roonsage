import { t } from './i18n.js';
import { apiUrl } from './api.js';

// Shown when the server doesn't know this device. It asks for access with a key of its own, which the owner approves
// under Devices, or takes a code that is typed in.

const HTML_ESC = { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' };
const esc = (s) => String(s).replace(/[&<>"]/g, c => HTML_ESC[c]);

function deviceName() {
  const ua = navigator.userAgent;
  const on = /iPhone/.test(ua) ? 'iPhone' : /iPad/.test(ua) ? 'iPad' : /Android/.test(ua) ? 'Android'
    : /Mac/.test(ua) ? 'Mac' : /Windows/.test(ua) ? 'Windows' : /Linux/.test(ua) ? 'Linux' : 'web';
  const browser = /Edg\//.test(ua) ? 'Edge' : /Firefox|FxiOS/.test(ua) ? 'Firefox' : /Chrome|CriOS/.test(ua) ? 'Chrome' : 'Safari';
  return `${browser} (${on})`;
}

const newKey = () => [...crypto.getRandomValues(new Uint8Array(24))].map(b => b.toString(16).padStart(2, '0')).join('');

/// 'ok', 'unknown' (not approved yet) or 'busy' (no answer, or too many attempts).
async function knows(key) {
  try {
    const hdrs = { Accept: 'application/json', 'X-RoonSage-Token': key, 'X-RoonSage-Device': deviceName() };
    let res = await fetch(apiUrl('/api/auth/verify'), { headers: hdrs });
    if (res.status === 404) res = await fetch(apiUrl('/api/config'), { headers: hdrs });
    return res.ok ? 'ok' : res.status === 401 ? 'unknown' : 'busy';
  } catch (_) { return 'busy'; }
}

/// Resolves to the key that works, or null when the listener leaves it.
export function pairDevice() {
  return new Promise((resolve) => {
    const d = document.createElement('dialog');
    d.className = 'pair';
    d.setAttribute('aria-labelledby', 'pair-title');
    d.innerHTML = `
      <img src="/icons/icon-192.png" alt="" width="56" height="56">
      <h2 id="pair-title">${esc(t('pair.title'))}</h2>
      <p class="muted">${esc(t('pair.lead'))}</p>
      <div class="pair-how">
        <b>${esc(t('pair.macTitle'))}</b>
        <ol><li>${esc(t('pair.mac1'))}</li><li>${esc(t('pair.mac2'))}</li><li>${esc(t('pair.mac3'))}</li></ol>
        <b>${esc(t('pair.dockerTitle'))}</b>
        <ol><li>${esc(t('pair.docker1'))}</li><li>${esc(t('pair.docker2'))}</li><li>${esc(t('pair.docker3'))}</li></ol>
      </div>
      <button type="button" class="btn primary" data-ask>${esc(t('pair.ask'))}</button>
      <p class="pair-state" role="status" hidden></p>
      <details><summary>${esc(t('pair.haveCode'))}</summary>
        <p class="muted">${esc(t('pair.codeHint'))}</p>
        <form class="change"><label class="sr" for="pair-code">${esc(t('pair.code'))}</label>
        <input id="pair-code" type="password" autocomplete="off" autocapitalize="off" spellcheck="false" required>
        <button class="btn">${esc(t('pair.use'))}</button></form></details>
      <button type="button" class="btn ghost" data-later>${esc(t('pair.later'))}</button>`;
    document.body.append(d);
    const state = d.querySelector('.pair-state');
    const say = (text, bad = false) => { state.hidden = false; state.textContent = text; state.classList.toggle('bad', bad); };
    let timer = null, over = false;
    const finish = (key) => {
      if (over) return;
      over = true;
      clearTimeout(timer);
      d.close();
      d.remove();
      resolve(key);
    };
    d.querySelector('[data-ask]').onclick = (e) => {
      const key = newKey();
      e.currentTarget.disabled = true;
      say(t('pair.waiting', { name: deviceName() }));
      const check = async () => {
        if (over) return;
        if (!document.hidden && await knows(key) === 'ok') { finish(key); return; }
        // Slow enough to stay under the limit for wrong keys.
        timer = setTimeout(check, 6000);
      };
      check();
    };
    d.querySelector('form').onsubmit = async (e) => {
      e.preventDefault();
      const key = d.querySelector('#pair-code').value.trim();
      if (!key) return;
      const answer = await knows(key);
      if (answer === 'ok') finish(key);
      else say(t(answer === 'unknown' ? 'pair.wrong' : 'pair.busy'), true);
    };
    d.querySelector('[data-later]').onclick = () => finish(null);
    d.addEventListener('cancel', (e) => { e.preventDefault(); finish(null); });
    d.showModal();
  });
}
