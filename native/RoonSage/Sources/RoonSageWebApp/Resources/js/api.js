const TOKEN_KEY = 'roonsage_token';

(function captureTokenFromHash() {
  if (typeof window === 'undefined' || !window.location.hash) return;
  const h = window.location.hash;
  if (h.startsWith('#token=')) {
    const raw = decodeURIComponent(h.slice(7).split('&')[0]);
    if (raw) {
      try { localStorage.setItem(TOKEN_KEY, raw); } catch (_) {}
    }
    try {
      history.replaceState(null, '', window.location.pathname + window.location.search);
    } catch (_) {}
  }
})();

export function getAuthToken() {
  try { return localStorage.getItem(TOKEN_KEY) || ''; } catch (_) { return ''; }
}

export function authHeaders(extra = {}) {
  const token = getAuthToken();
  return token ? { ...extra, 'X-RoonSage-Token': token } : { ...extra };
}

export function promptForToken() {
  if (typeof window === 'undefined' || typeof window.prompt !== 'function') return '';
  const entered = window.prompt('Voer je RoonSage toegangstoken in (Analyzer → Instellingen → Server):');
  const trimmed = (entered || '').trim();
  if (trimmed) {
    try { localStorage.setItem(TOKEN_KEY, trimmed); } catch (_) {}
  }
  return trimmed;
}

async function fetchWithTokenRetry(path, optionsFactory) {
  let res = await fetch(path, optionsFactory());
  if (res.status === 401 && promptForToken()) {
    res = await fetch(path, optionsFactory());
  }
  return res;
}

export async function apiGet(path) {
  const res = await fetchWithTokenRetry(path, () => ({ headers: authHeaders({ Accept: 'application/json' }) }));
  if (!res.ok) throw new Error(await res.text() || `HTTP ${res.status}`);
  return res.json();
}

export async function apiPost(path, body = {}) {
  const payload = JSON.stringify(body);
  const res = await fetchWithTokenRetry(path, () => ({
    method: 'POST',
    headers: authHeaders({ 'Content-Type': 'application/json', Accept: 'application/json' }),
    body: payload,
  }));
  if (!res.ok) throw new Error(await res.text() || `HTTP ${res.status}`);
  return res.json();
}

export async function apiPatch(path, body = {}) {
  const payload = JSON.stringify(body);
  const res = await fetchWithTokenRetry(path, () => ({
    method: 'PATCH',
    headers: authHeaders({ 'Content-Type': 'application/json', Accept: 'application/json' }),
    body: payload,
  }));
  if (!res.ok) throw new Error(await res.text() || `HTTP ${res.status}`);
  return res.json();
}

export async function apiDelete(path) {
  const res = await fetchWithTokenRetry(path, () => ({ method: 'DELETE', headers: authHeaders() }));
  if (!res.ok) throw new Error(await res.text() || `HTTP ${res.status}`);
  return res.json();
}

export function toast(msg) {
  const el = document.getElementById('toast');
  if (!el) return;
  el.textContent = msg;
  el.classList.remove('hidden');
  clearTimeout(window.__rsToastTimer);
  window.__rsToastTimer = setTimeout(() => el.classList.add('hidden'), 3200);
}
