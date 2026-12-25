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
  return token() ? { ...extra, 'X-RoonSage-Token': token() } : extra;
}

let asked = null;

/// Several requests start at once; only one of them may ask.
export function askForToken() {
  asked ??= Promise.resolve().then(() => {
    const typed = (window.prompt('Toegangscode van RoonSage (in de app op de Mac: Instellingen, Server):') || '').trim();
    if (typed) { try { localStorage.setItem(TOKEN_KEY, typed); } catch (_) { return false; } }
    return Boolean(typed);
  }).finally(() => setTimeout(() => { asked = null; }, 1500));
  return asked;
}

/// The server answers errors as {"detail": "..."}; show that sentence, not the JSON.
export async function errorText(res) {
  const text = await res.text().catch(() => '');
  try {
    const d = JSON.parse(text);
    if (d.detail || d.error) return String(d.detail || d.error);
  } catch (_) { /* not JSON */ }
  if (res.status === 401) return 'Geen toegang. Controleer de toegangscode.';
  if (res.status === 429) return 'Even te veel tegelijk. Probeer het zo nog eens.';
  return `RoonSage gaf een fout (${res.status}).`;
}

export async function send(path, options) {
  const attempt = () => fetch(path, { ...options, headers: authHeaders(options.headers) }).catch(() => {
    throw new Error('RoonSage is niet bereikbaar.');
  });
  let res = await attempt();
  if (res.status === 401 && await askForToken()) res = await attempt();
  if (!res.ok) throw new Error(await errorText(res));
  return res;
}

const withBody = (method) => async (path, body = {}) => (await send(path, {
  method, headers: { 'Content-Type': 'application/json', Accept: 'application/json' }, body: JSON.stringify(body),
})).json();

export const apiGet = async (path) => (await send(path, { headers: { Accept: 'application/json' } })).json();
export const apiPost = withBody('POST');
export const apiPatch = withBody('PATCH');
export const apiDelete = async (path) => (await send(path, { method: 'DELETE' })).json();
