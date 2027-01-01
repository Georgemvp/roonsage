import { t, lang } from './i18n.js';
import { recordApiError } from './errors.js';

const TOKEN_KEY = 'roonsage_token';
const ORIGIN_KEY = 'roonsage_server_origin';

/// Base server origin for API/media calls. Defaults to '' (same-origin) in web browsers;
/// native iOS/Android shells (Capacitor/WebView) can configure `window.ROONSAGE_SERVER_ORIGIN`
/// or `localStorage.roonsage_server_origin`.
export function getServerOrigin() {
  try {
    const raw = (window.ROONSAGE_SERVER_ORIGIN || localStorage.getItem(ORIGIN_KEY) || '').trim();
    return raw ? raw.replace(/\/+$/, '') : '';
  } catch (_) { return ''; }
}

export function apiUrl(path) {
  const origin = getServerOrigin();
  if (!origin || /^https?:\/\//i.test(path)) return path;
  return `${origin}${path.startsWith('/') ? path : `/${path}`}`;
}

export function mediaUrl(path) {
  return apiUrl(path);
}

let sessionSynced = false;

/// Exchanges a valid token header for a signed HttpOnly SameSite=Strict session cookie so
/// <img> (/api/art/*) and <audio> (/api/audio/*) authenticate seamlessly on paired browsers.
export async function syncSessionCookie() {
  const tok = token();
  if (!tok) return;
  try {
    const res = await fetch(apiUrl('/api/auth/session'), {
      method: 'POST',
      credentials: 'include',
      headers: { 'Content-Type': 'application/json', 'X-RoonSage-Token': tok, 'X-RoonSage-Lang': lang() },
      body: '{}',
    });
    if (res.ok) sessionSynced = true;
  } catch (_) { /* ignore when mock server lacks cookie endpoint */ }
}

(function captureTokenFromHash() {
  const h = window.location.hash;
  if (!h.startsWith('#token=')) return;
  const raw = decodeURIComponent(h.slice(7).split('&')[0]);
  try {
    // Only seed token from URL hash when none is stored yet (prevents #token= fixation).
    const existing = localStorage.getItem(TOKEN_KEY) || '';
    if (raw && !existing) {
      localStorage.setItem(TOKEN_KEY, raw);
      sessionSynced = false;
    }
    history.replaceState(null, '', window.location.pathname + window.location.search);
  } catch (_) { /* private browsing: the token then only has to be typed in again */ }
})();

function token() {
  try { return localStorage.getItem(TOKEN_KEY) || ''; } catch (_) { return ''; }
}

if (token()) { void syncSessionCookie(); }

export function authHeaders(extra = {}) {
  const headers = { ...extra, 'X-RoonSage-Lang': lang() };
  return token() ? { ...headers, 'X-RoonSage-Token': token() } : headers;
}

let asked = null, declined = false;

/// Several requests start at once; only one of them may ask. After "not now" only something the listener does asks again.
function askForAccess(byListener) {
  if (declined && !byListener) return Promise.resolve(false);
  asked ??= import('./pair.js').then(m => m.pairDevice()).then(async (key) => {
    declined = !key;
    if (key) {
      try { localStorage.setItem(TOKEN_KEY, key); } catch (_) { return false; }
      sessionSynced = false;
      await syncSessionCookie();
    }
    return Boolean(key);
  }).finally(() => { asked = null; });
  return asked;
}

/// The server answers errors as {"detail": "..."}; show that sentence, not the JSON.
export async function errorText(res) {
  const text = await res.text().catch(() => '');
  try {
    const d = JSON.parse(text);
    if (d.detail || d.error) return String(d.detail || d.error);
  } catch (_) { /* not JSON */ }
  if (res.status === 401) return t('api.unauthorized');
  if (res.status === 429) return t('api.rateLimited');
  return t('api.error', { status: res.status });
}

export async function send(path, options = {}) {
  const method = options.method || 'GET';
  const url = apiUrl(path);
  const attempt = () => fetch(url, { ...options, credentials: 'include', headers: authHeaders(options.headers) }).catch(() => {
    throw new Error(t('api.unreachable'));
  });
  let res = await attempt();
  if (res.status === 401 && await askForAccess(method !== 'GET')) res = await attempt();
  if (!res.ok) {
    const msg = await errorText(res);
    if (res.status !== 401) recordApiError(method, path, res.status, msg);
    throw new Error(msg);
  }
  if (!sessionSynced && token()) void syncSessionCookie();
  return res;
}

const withBody = (method) => async (path, body = {}) => (await send(path, {
  method, headers: { 'Content-Type': 'application/json', Accept: 'application/json' }, body: JSON.stringify(body),
})).json();

export const apiGet = async (path) => (await send(path, { headers: { Accept: 'application/json' } })).json();
export const apiPost = withBody('POST');
export const apiPut = withBody('PUT');
export const apiPatch = withBody('PATCH');
export const apiDelete = async (path) => (await send(path, { method: 'DELETE' })).json();
