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

function sendIOS(action, payload = {}, expectReply = false) {
  const handler = window.webkit?.messageHandlers?.roonsage;
  if (!handler) return expectReply ? Promise.resolve(null) : undefined;
  if (!expectReply) {
    try { handler.postMessage({ action, ...payload }); } catch (_) { /* ignore */ }
    return undefined;
  }
  const reqId = String(nextReqId++);
  return new Promise((resolve) => {
    const timer = setTimeout(() => { pending.delete(reqId); resolve(null); }, 8000);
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

export function syncNativeNowPlaying(info) {
  if (!info || !info.title) return;
  const payload = {
    title: String(info.title || ''),
    artist: String(info.artist || ''),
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

export function initNativeBridge() {
  if (typeof window === 'undefined') return;
  window.RoonSageNative = {
    platform: nativePlatform(),
    isNative: isNativeApp(),
    haptic,
    syncNowPlaying: syncNativeNowPlaying,
    discoverServers: discoverNativeServers,
    getServerProfiles,
    saveServerProfile,
    setActiveServerOrigin,
  };
}
