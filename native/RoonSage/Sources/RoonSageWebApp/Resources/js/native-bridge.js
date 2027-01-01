/// Shared JavaScript bridge for native iOS (WKWebView) and Android (WebView) shells.
/// In regular web browsers every call degrades safely to a no-op / Web Vibration API.

const PROFILES_KEY = 'roonsage_server_profiles';
const ORIGIN_KEY = 'roonsage_server_origin';
const FALLBACK_KEY = 'roonsage_fallback_origin';

const pending = new Map();
let nextReqId = 1;

export function nativePlatform() {
  if (typeof window === 'undefined') return 'web';
  if (window.webkit?.messageHandlers?.roonsage) return 'ios';
  if (window.RoonSageAndroid) return 'android';
  return 'web';
}

export function isNativeApp() {
  return nativePlatform() !== 'web';
}

function sendIOS(action, payload = {}, expectReply = false, waitMs = 8000) {
  const handler = window.webkit?.messageHandlers?.roonsage;
  if (!handler) return expectReply ? Promise.resolve(null) : undefined;
  if (!expectReply) {
    try { handler.postMessage({ action, ...payload }); } catch (_) { /* ignore */ }
    return undefined;
  }
  const reqId = String(nextReqId++);
  return new Promise((resolve) => {
    const timer = setTimeout(() => { pending.delete(reqId); resolve(null); }, waitMs);
    pending.set(reqId, (val) => { clearTimeout(timer); resolve(val); });
    try { handler.postMessage({ action, reqId, ...payload }); } catch (_) {
      clearTimeout(timer); pending.delete(reqId); resolve(null);
    }
  });
}

if (typeof window !== 'undefined') {
  window.__roonsageNativeResolve = (reqId, payload) => {
    const fn = pending.get(String(reqId));
    if (fn) { pending.delete(String(reqId)); fn(payload); }
  };
}

export function haptic(style = 'light') {
  const plat = nativePlatform();
  if (plat === 'ios') { sendIOS('haptic', { style }); return; }
  if (plat === 'android') {
    try { window.RoonSageAndroid.haptic?.(style); } catch (_) { /* ignore */ }
    return;
  }
  try {
    if (navigator.vibrate) navigator.vibrate(style === 'heavy' ? 20 : 8);
  } catch (_) { /* ignore */ }
}

/// Lock screen, widget and headset controls in the shells. The field names are the contract with both shells:
/// {title, artist, zoneId, zoneName, isPlaying, ratingKey}, all text except isPlaying.
export function syncNativeNowPlaying(info) {
  if (!info || !info.title) return;
  const payload = {
    title: String(info.title || ''),
    artist: String(info.artist || ''),
    zoneId: String(info.zoneId || ''),
    zoneName: String(info.zoneName || ''),
    isPlaying: Boolean(info.isPlaying),
    ratingKey: String(info.ratingKey || ''),
  };
  const plat = nativePlatform();
  if (plat === 'ios') { sendIOS('syncNowPlaying', payload); return; }
  if (plat === 'android') {
    try { window.RoonSageAndroid.syncNowPlaying?.(JSON.stringify(payload)); } catch (_) { /* ignore */ }
  }
}

/// Nothing plays in the zone any more: the shells drop the lock screen, the media notification and the widget.
/// The same entry point as syncNativeNowPlaying: `updateNowPlaying(null)` means "clear".
export function clearNativeNowPlaying() {
  const plat = nativePlatform();
  if (plat === 'ios') { sendIOS('clearNowPlaying'); return; }
  if (plat === 'android') {
    try { window.RoonSageAndroid.clearNowPlaying?.(); } catch (_) { /* ignore */ }
  }
}

export function updateNativeNowPlaying(info) {
  if (info === null || info === undefined || !info.title) { clearNativeNowPlaying(); return; }
  syncNativeNowPlaying(info);
}

/// The page calls this whenever a device token is accepted or saved, and with '' when it is removed,
/// so the shell can keep it for the widget and the lock screen.
export function storeNativeToken(token) {
  const value = String(token || '');
  const plat = nativePlatform();
  if (plat === 'ios') { sendIOS('storeToken', { token: value }); return; }
  if (plat === 'android') {
    try { window.RoonSageAndroid.storeToken?.(value); } catch (_) { /* ignore */ }
  }
}

/// Asked once at start when the page has no token itself. Resolves to '' in a browser or when the shell has none.
export async function getNativeToken() {
  const plat = nativePlatform();
  if (plat === 'ios') return String((await sendIOS('getToken', {}, true, 1500)) || '');
  if (plat === 'android') {
    try { return String(window.RoonSageAndroid.getToken?.() || ''); } catch (_) { return ''; }
  }
  return '';
}

const webUrl = (raw) => {
  try {
    const u = new URL(String(raw), location.href);
    return u.protocol === 'http:' || u.protocol === 'https:' ? u.href : '';
  } catch (_) { return ''; }
};

/// A link to another site. In the shells it opens in the system browser (the page itself stays on the server).
export function openExternal(url) {
  const href = webUrl(url);
  if (!href) return false;
  const plat = nativePlatform();
  if (plat === 'ios') { sendIOS('openExternal', { url: href }); return true; }
  if (plat === 'android') {
    try { window.RoonSageAndroid.openExternal?.(href); return true; } catch (_) { return false; }
  }
  window.open(href, '_blank', 'noopener,noreferrer');
  return true;
}

/// Which shell this is, for the bug report: {platform, shell, version}. Empty fields in a browser.
export async function getNativeInfo() {
  const plat = nativePlatform();
  let raw = null;
  if (plat === 'ios') raw = await sendIOS('getPlatformInfo', {}, true, 1500);
  else if (plat === 'android') {
    try { raw = JSON.parse(window.RoonSageAndroid.getPlatformInfo?.() || '{}'); } catch (_) { raw = null; }
  }
  const text = (v) => String(v ?? '').slice(0, 40);
  return { platform: plat, shell: text(raw?.shell), version: text(raw?.version) };
}

/// Saves a file through the shell. A blob download does nothing inside a phone web view, so the shell
/// gets the bytes and opens its own save or share sheet. Resolves to true when the shell took the file.
export async function saveNativeFile(name, mime, blob) {
  const plat = nativePlatform();
  if (plat === 'web' || !blob || blob.size > 8 * 1024 * 1024) return false;
  let data = '';
  try {
    const bytes = new Uint8Array(await blob.arrayBuffer());
    let binary = '';
    for (let i = 0; i < bytes.length; i += 0x8000) binary += String.fromCharCode(...bytes.subarray(i, i + 0x8000));
    data = btoa(binary);
  } catch (_) { return false; }
  if (!data) return false;
  const fileName = String(name || 'roonsage-file').slice(0, 120);
  const type = String(mime || blob.type || 'application/octet-stream').slice(0, 100);
  if (plat === 'ios') return (await sendIOS('saveFile', { name: fileName, mime: type, data }, true, 60000)) === true;
  try { return window.RoonSageAndroid.saveFile?.(fileName, type, data) === true; } catch (_) { return false; }
}

/// `a.download` on a blob address (CSV, calendar file, picture, bug report) works in a browser but not in a
/// phone web view. Every such click is handed to the shell instead, so no page needs its own code for it.
function routeDownloads() {
  const click = HTMLAnchorElement.prototype.click;
  HTMLAnchorElement.prototype.click = function routedClick(...args) {
    if (!isNativeApp() || !this.hasAttribute('download') || !String(this.href).startsWith('blob:')) {
      return click.apply(this, args);
    }
    const name = this.getAttribute('download');
    fetch(this.href).then((res) => res.blob()).then((blob) => saveNativeFile(name, blob.type, blob)).catch(() => false);
    return undefined;
  };
}

/// Opens the server picker of the shell. Nothing happens in a browser.
export function changeNativeServer() {
  const plat = nativePlatform();
  if (plat === 'ios') { sendIOS('changeServer'); return true; }
  if (plat === 'android') {
    try { window.RoonSageAndroid.changeServer?.(); return true; } catch (_) { return false; }
  }
  return false;
}

export async function discoverNativeServers() {
  const plat = nativePlatform();
  if (plat === 'ios') return (await sendIOS('discoverServers', {}, true)) || [];
  if (plat === 'android') {
    try {
      const raw = window.RoonSageAndroid.discoverServers?.();
      return raw ? JSON.parse(raw) : [];
    } catch (_) { return []; }
  }
  return [];
}

export function getServerProfiles() {
  try {
    const raw = localStorage.getItem(PROFILES_KEY);
    return raw ? JSON.parse(raw) : [];
  } catch (_) { return []; }
}

export function saveServerProfile(profile) {
  if (!profile?.origin) return;
  try {
    const cleanOrigin = String(profile.origin).trim().replace(/\/+$/, '');
    const cleanFallback = String(profile.fallbackOrigin || '').trim().replace(/\/+$/, '');
    const list = getServerProfiles().filter((p) => p.origin !== cleanOrigin);
    list.unshift({ name: profile.name || cleanOrigin, origin: cleanOrigin, fallbackOrigin: cleanFallback });
    localStorage.setItem(PROFILES_KEY, JSON.stringify(list.slice(0, 8)));
  } catch (_) { /* ignore */ }
}

export function setActiveServerOrigin(origin, fallbackOrigin = '') {
  try {
    const cleanOrigin = String(origin || '').trim().replace(/\/+$/, '');
    const cleanFallback = String(fallbackOrigin || '').trim().replace(/\/+$/, '');
    if (cleanOrigin) localStorage.setItem(ORIGIN_KEY, cleanOrigin);
    else localStorage.removeItem(ORIGIN_KEY);
    if (cleanFallback) localStorage.setItem(FALLBACK_KEY, cleanFallback);
    else localStorage.removeItem(FALLBACK_KEY);
  } catch (_) { /* ignore */ }
}

/// Inside a shell a link to another site must not replace the page: the shell answers the server only.
function routeExternalLinks() {
  document.addEventListener('click', (e) => {
    if (e.defaultPrevented || !isNativeApp() || e.button > 0) return;
    const a = e.target.closest?.('a[href]');
    if (!a) return;
    const href = webUrl(a.getAttribute('href'));
    if (!href || new URL(href).origin === location.origin) return;
    e.preventDefault();
    openExternal(href);
  });
}

export function initNativeBridge() {
  if (typeof window === 'undefined') return;
  routeExternalLinks();
  routeDownloads();
  window.RoonSageNative = {
    platform: nativePlatform(),
    isNative: isNativeApp(),
    haptic,
    syncNowPlaying: syncNativeNowPlaying,
    updateNowPlaying: updateNativeNowPlaying,
    getInfo: getNativeInfo,
    saveFile: saveNativeFile,
    storeToken: storeNativeToken,
    getToken: getNativeToken,
    openExternal,
    changeServer: changeNativeServer,
    discoverServers: discoverNativeServers,
    getServerProfiles,
    saveServerProfile,
    setActiveServerOrigin,
  };
}
