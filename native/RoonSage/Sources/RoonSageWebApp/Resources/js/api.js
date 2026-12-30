import { t, lang } from './i18n.js';

const TOKEN_KEY = 'roonsage_token';

(function captureTokenFromHash() {
  const h = window.location.hash;
  if (!h.startsWith('#token=')) return;
  const raw = decodeURIComponent(h.slice(7).split('&')[0]);
  try {
    if (raw) localStorage.setItem(TOKEN_KEY, raw);
    history.replaceState(null, '', window.location.pathname + window.location.search);
  } catch (_) { /* private browsing: the token then only has to be typed in again */ }
})();

function token() {
  try { return localStorage.getItem(TOKEN_KEY) || ''; } catch (_) { return ''; }
}

export function authHeaders(extra = {}) {
  const headers = { ...extra, 'X-RoonSage-Lang': lang() };
  return token() ? { ...headers, 'X-RoonSage-Token': token() } : headers;
}

let asked = null, declined = false;

/// Several requests start at once; only one of them may ask. After "not now" only something the listener does asks again.
function askForAccess(byListener) {
  if (declined && !byListener) return Promise.resolve(false);
  asked ??= import('./pair.js').then(m => m.pairDevice()).then((key) => {
    declined = !key;
    if (key) { try { localStorage.setItem(TOKEN_KEY, key); } catch (_) { return false; } }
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

export async function send(path, options) {
  const attempt = () => fetch(path, { ...options, headers: authHeaders(options.headers) }).catch(() => {
    throw new Error(t('api.unreachable'));
  });
  let res = await attempt();
  if (res.status === 401 && await askForAccess((options.method || 'GET') !== 'GET')) res = await attempt();
  if (!res.ok) throw new Error(await errorText(res));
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
