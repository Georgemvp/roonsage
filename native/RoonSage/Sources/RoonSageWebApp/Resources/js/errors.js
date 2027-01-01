// Frontend error ring buffer (max 20 entries) for the privacy-safe Bug Reporter.
// Strips query tokens and secrets before storing so entries are always safe to share.
const MAX_ERRORS = 20;
const recent = [];

/// Takes out what must not leave this device: names in paths, keys and tokens, addresses of the home network,
/// e-mail addresses. The server has the same job (POST /api/diagnostics/redact); this is the copy that works
/// when the server does not answer, so it covers the same kinds of data.
export function redactLocal(text) {
  return String(text ?? '')
    .replace(/([?&#](?:token|x-plex-token|api[_-]?key|apikey|key|access_token|code|secret|password)=)[^&\s"')]+/gi, '$1<redacted>')
    .replace(/bearer\s+[\w.~+/=-]+/gi, 'Bearer <redacted>')
    .replace(/\b(?:sk|pk|rk|xox[abp]|ghp|gho|ghu|ghs|github_pat|AIza)[-_][A-Za-z0-9_-]{8,}/g, '<key>')
    .replace(/\bAIza[A-Za-z0-9_-]{20,}/g, '<key>')
    .replace(/\b[A-Fa-f0-9]{32,}\b/g, '<hex>')
    .replace(/\b[A-Za-z0-9_-]{40,}\b/g, '<token>')
    .replace(/\/Users\/[^/\s:,)"']+/g, '/Users/<user>')
    .replace(/\/home\/[^/\s:,)"']+/g, '/home/<user>')
    .replace(/\/Volumes\/[^/\s:,)"']+/g, '/Volumes/<vol>')
    .replace(/\b[A-Za-z]:\\Users\\[^\\\s:,)"']+/g, 'C:\\Users\\<user>')
    .replace(/[\w.+-]+@[\w-]+(?:\.[\w-]+)+/g, '<email>')
    .replace(/\b[\w-]+(?:\.[\w-]+)*\.ts\.net\b/gi, '<host>.ts.net')
    .replace(/\b[\w-]+(?:\.[\w-]+)*\.(?:local|lan|home|internal)\b/gi, '<host>.local')
    .replace(/(?<![\w./-])(?:10\.\d{1,3}|192\.168|172\.(?:1[6-9]|2\d|3[01])|169\.254|100\.(?:6[4-9]|[7-9]\d|1[01]\d|12[0-7]))\.\d{1,3}\.\d{1,3}(?![\w.-])/g, '<private-ip>')
    .replace(/(?<![\w./-])(?!127\.|0\.)(?:25[0-5]|2[0-4]\d|1?\d?\d)(?:\.(?:25[0-5]|2[0-4]\d|1?\d?\d)){3}(?![\w.-])/g, '<ip>')
    .replace(/\b(?:[0-9a-f]{1,4}:){4,7}[0-9a-f]{1,4}\b/gi, '<ipv6>');
}

function scrub(text) {
  return redactLocal(text).slice(0, 260);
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
