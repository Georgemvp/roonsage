// Frontend error ring buffer (max 20 entries) for the privacy-safe Bug Reporter.
// Strips query tokens and secrets before storing so entries are always safe to share.
const MAX_ERRORS = 20;
const recent = [];

function scrub(text) {
  return String(text ?? '')
    .replace(/([?&](?:token|x-plex-token|api_key|apikey|key)=)[^&\s]+/gi, '$1<redacted>')
    .replace(/bearer\s+\S+/gi, 'Bearer <redacted>')
    .replace(/\bsk-[A-Za-z0-9_-]{8,}\b/g, 'sk-<redacted>')
    .replace(/\/Users\/[^/\s:,)]+/g, '/Users/<user>')
    .replace(/\/Volumes\/[^/\s:,)]+/g, '/Volumes/<vol>')
    .slice(0, 260);
}

function push(entry) {
  recent.push({ ts: new Date().toISOString(), ...entry });
  if (recent.length > MAX_ERRORS) recent.splice(0, recent.length - MAX_ERRORS);
}

export function recordApiError(method, path, status, message) {
  const cleanPath = scrub(String(path || '').split('?')[0]);
  push({ kind: 'api', method: String(method || 'GET').toUpperCase(), path: cleanPath, status: Number(status) || 0, message: scrub(message) });
}

export function getRecentErrors() {
  return recent.slice();
}

export function initErrorCapture() {
  window.addEventListener('error', (e) => {
    push({ kind: 'js', message: scrub(e.message || 'Unknown error'), where: scrub(`${(e.filename || '').split('/').pop()}:${e.lineno || 0}`) });
  });
  window.addEventListener('unhandledrejection', (e) => {
    const msg = e.reason?.message || String(e.reason || 'Unhandled promise rejection');
    push({ kind: 'promise', message: scrub(msg) });
  });
}
