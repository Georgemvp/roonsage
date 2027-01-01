import { t, lang } from './i18n.js';
import { recordApiError } from './errors.js';
import { storeNativeToken, getNativeToken } from './native-bridge.js';

const TOKEN_KEY = 'roonsage_token';
const ORIGIN_KEY = 'roonsage_server_origin';
const FALLBACK_KEY = 'roonsage_fallback_origin';

/// Base server origin for API/media calls. Defaults to '' (same-origin) in web browsers;
/// native iOS/Android shells (Capacitor/WebView) can configure `window.ROONSAGE_SERVER_ORIGIN`
/// or `localStorage.roonsage_server_origin`.
export function getServerOrigin() {
  try {
    const raw = (window.ROONSAGE_SERVER_ORIGIN || localStorage.getItem(ORIGIN_KEY) || '').trim();
    return raw ? raw.replace(/\/+$/, '') : '';
  } catch (_) { return ''; }
}

export function getFallbackOrigin() {
  try {
    const raw = (window.ROONSAGE_FALLBACK_ORIGIN || localStorage.getItem(FALLBACK_KEY) || '').trim();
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
let fallbackTried = false;

/// Keeps a device token and tells the native shell (for the widget and lock screen).
function saveToken(value) {
  localStorage.setItem(TOKEN_KEY, value);
  storeNativeToken(value);
}

/// Drops a token the server no longer accepts; the shell forgets it too.
function forgetToken() {
  try { localStorage.removeItem(TOKEN_KEY); } catch (_) { /* ignore */ }
  storeNativeToken('');
}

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

async function redeemPairTicket(ticket) {
  if (!ticket) return false;
  try {
    const deviceName = (navigator.userAgent || 'Browser').includes('iPhone') ? 'iPhone Web'
      : (navigator.userAgent || '').includes('Android') ? 'Android Web' : 'Web Browser';
    const res = await fetch(apiUrl('/api/auth/redeem'), {
      method: 'POST',
      credentials: 'include',
      headers: { 'Content-Type': 'application/json', 'X-RoonSage-Lang': lang() },
      body: JSON.stringify({ ticket, device_name: deviceName }),
    });
    if (!res.ok) return false;
    const data = await res.json().catch(() => null);
    if (data?.token) {
      saveToken(data.token);
      sessionSynced = true;
      return true;
    }
    return false;
  } catch (_) { return false; }
}

(function captureAuthFromHash() {
  const h = window.location.hash;
  if (h.startsWith('#pair=')) {
    const ticket = decodeURIComponent(h.slice(6).split('&')[0]);
    try { history.replaceState(null, '', window.location.pathname + window.location.search); } catch (_) { /* ignore */ }
    if (ticket) { void redeemPairTicket(ticket); }
    return;
  }
  if (!h.startsWith('#token=')) return;
  const raw = decodeURIComponent(h.slice(7).split('&')[0]);
  try {
    // Only seed token from URL hash when none is stored yet (prevents #token= fixation).
    const existing = localStorage.getItem(TOKEN_KEY) || '';
    if (raw && !existing) {
      saveToken(raw);
      sessionSynced = false;
    }
    history.replaceState(null, '', window.location.pathname + window.location.search);
  } catch (_) { /* private browsing: the token then only has to be typed in again */ }
})();

async function trySwitchToFallback() {
  if (fallbackTried) return false;
  const primary = getServerOrigin();
  const fallback = getFallbackOrigin();
  if (!fallback || fallback === primary) return false;
  fallbackTried = true;
  const ctrl = new AbortController();
  const timer = setTimeout(() => ctrl.abort(), 2500);
  try {
    const res = await fetch(`${fallback}/api/livez`, { signal: ctrl.signal });
    if (res.ok) {
      localStorage.setItem(ORIGIN_KEY, fallback);
      if (primary) localStorage.setItem(FALLBACK_KEY, primary);
      window.ROONSAGE_SERVER_ORIGIN = fallback;
      sessionSynced = false;
      fallbackTried = false;
      return true;
    }
  } catch (_) { /* fallback unreachable */ } finally {
    clearTimeout(timer);
  }
  return false;
}

function token() {
  try { return localStorage.getItem(TOKEN_KEY) || ''; } catch (_) { return ''; }
}

/// A shell may hold the token from an earlier visit (the page's storage can be emptied). Asked once, before the
/// first request goes out, so a paired phone does not see the pairing screen for a moment.
const restored = token() ? Promise.resolve() : getNativeToken().then((tok) => {
  if (tok && !token()) {
    try { localStorage.setItem(TOKEN_KEY, tok); } catch (_) { return; }
    void syncSessionCookie();
  }
}).catch(() => {});

if (token()) { storeNativeToken(token()); void syncSessionCookie(); }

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
      try { saveToken(key); } catch (_) { return false; }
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
  // Too many attempts: say how long to wait, in the page's language, when the server says so.
  if (res.status === 429) {
    const wait = Math.ceil(Number(res.headers.get('Retry-After')));
    return Number.isFinite(wait) && wait > 0 ? t('api.rateLimitedWait', { n: wait }) : t('api.rateLimited');
  }
  try {
    const d = JSON.parse(text);
    if (d.detail || d.error) return String(d.detail || d.error);
  } catch (_) { /* not JSON */ }
  if (res.status === 401) return t('api.unauthorized');
  if (res.status === 429) return t('api.rateLimited');
  return t('api.error', { status: res.status });
}

/// No answer at all: the server is off, or this device is not on its network. The page can wait and try again by itself.
const unreachable = () => Object.assign(new Error(t('api.unreachable')), { unreachable: true });

export async function send(path, options = {}) {
  await restored;
  const method = options.method || 'GET';
  const attempt = () => fetch(apiUrl(path), { ...options, credentials: 'include', headers: authHeaders(options.headers) });
  let res;
  try {
    res = await attempt();
  } catch (_) {
    if (await trySwitchToFallback()) {
      res = await attempt().catch(() => { throw unreachable(); });
    } else {
      throw unreachable();
    }
  }
  if (res.status === 401 && token()) forgetToken();
  if (res.status === 401 && await askForAccess(method !== 'GET')) {
    res = await attempt().catch(() => { throw unreachable(); });
  }
  if (!res.ok) {
    const msg = await errorText(res);
    if (res.status !== 401) recordApiError(method, path, res.status, msg);
    throw Object.assign(new Error(msg), { status: res.status });
  }
  if (!sessionSynced && token()) void syncSessionCookie();
  return res;
}

const withBody = (method) => async (path, body = {}) => {
  inFlight.clear();
  try {
    return await (await send(path, { method, headers: { 'Content-Type': 'application/json', Accept: 'application/json' }, body: JSON.stringify(body) })).json();
  } finally { inFlight.clear(); }
};

// Screens ask for the same thing at the same moment (config and health at start-up, for example). Asking twice
// while the first answer is on its way shares that answer; everybody gets a copy, so nobody changes another's data.
const inFlight = new Map();
export const apiGet = (path) => {
  const key = `${getServerOrigin()}|${lang()}|${token()}|${path}`;
  let shared = inFlight.get(key);
  if (!shared) {
    shared = send(path, { headers: { Accept: 'application/json' } }).then(res => res.json());
    inFlight.set(key, shared);
    // Config and health are asked for by several screens in the first second: the answer stays shared for a moment,
    // and any change the page makes itself (a POST, PUT, PATCH or DELETE) throws it away.
    const warm = /^\/api\/(config|health)(\?|$)/.test(path) ? 1000 : 0;
    const drop = () => { if (inFlight.get(key) === shared) inFlight.delete(key); };
    shared.then(() => (warm ? setTimeout(drop, warm) : drop()), drop);
  }
  return shared.then(data => (data !== null && typeof data === 'object' ? structuredClone(data) : data));
};
/// For the few callers that need the server's answer of this moment (is there a new version?).
export const forgetSharedAnswers = () => inFlight.clear();
export const apiPost = withBody('POST');
export const apiPut = withBody('PUT');
export const apiPatch = withBody('PATCH');
export const apiDelete = async (path) => {
  inFlight.clear();
  try { return await (await send(path, { method: 'DELETE' })).json(); } finally { inFlight.clear(); }
};
