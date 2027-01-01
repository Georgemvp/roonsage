// RoonSage app-shell service worker.
// The page registers it as /sw.js?v=<version>. That version is stamped into index.html by native/scripts/sync-version.sh,
// so each release gets its own cache and nothing has to be bumped by hand.
//  - Code (HTML, JS, and CSS without ?v=) is fetched from the network first, so the first load after an upgrade
//    runs the new code and never old modules under a new page. The cache is only the offline fallback.
//  - CSS with ?v=, fonts and icons never change under the same address: cache first.
// NEVER caches /api/*, /settings, /events or /diagnostics.
const VERSION = new URL(self.location.href).searchParams.get('v') || 'dev';
const CACHE_NAME = `roonsage-shell-${VERSION}`;
const STATIC = [
  '/icons/icon.svg',
  '/icons/icon-192.png',
  '/icons/manifest.webmanifest',
  '/fonts/InstrumentSans-11aa49.woff2',
  '/fonts/Jost-80724b.woff2',
  '/fonts/SplineSansMono-850940.woff2',
];

const fresh = (url) => fetch(new Request(url, { cache: 'reload', credentials: 'same-origin' }));

/// Every file of this version, for the offline shell: the page, its stylesheets and the whole module graph.
async function precache(cache) {
  const page = await fresh('/');
  if (!page.ok) return;
  await cache.put('/', page.clone());
  const html = await page.text();
  const urls = new Set(STATIC);
  for (const m of html.matchAll(/(?:href|src)="(\/(?:css\/|js\/|themes\.css)[^"]*)"/g)) urls.add(m[1]);
  // Walk the modules: static and dynamic imports both name their file as './x.js' (or './lang/x.js': both languages are kept, so the language can be switched offline).
  const queue = [...urls].filter((u) => u.startsWith('/js/'));
  const seen = new Set(queue);
  while (queue.length) {
    const url = queue.shift();
    const res = await fresh(url).catch(() => null);
    if (!res || !res.ok) continue;
    await cache.put(url, res.clone());
    urls.delete(url);
    const code = await res.text();
    for (const m of code.matchAll(/(?:from\s*|import\s*\(\s*)['"]\.\/([\w./-]+\.js)['"]/g)) {
      const next = `/js/${m[1]}`;
      if (!seen.has(next)) { seen.add(next); queue.push(next); }
    }
  }
  await Promise.all([...urls].map((u) => fresh(u).then((r) => (r.ok ? cache.put(u, r) : null)).catch(() => {})));
}

self.addEventListener('install', (event) => {
  event.waitUntil(
    caches.open(CACHE_NAME)
      .then((cache) => precache(cache).catch(() => {}))
      .then(() => self.skipWaiting())
  );
});

self.addEventListener('activate', (event) => {
  event.waitUntil(
    caches.keys()
      .then((keys) => Promise.all(keys.filter((k) => k !== CACHE_NAME).map((k) => caches.delete(k))))
      .then(() => self.clients.claim())
  );
});

async function networkFirst(req, key) {
  try {
    const res = await fetch(req);
    if (res.ok) {
      const copy = res.clone();
      caches.open(CACHE_NAME).then((c) => c.put(key || req, copy));
    }
    return res;
  } catch (err) {
    const cached = await caches.match(key || req, { ignoreSearch: false });
    if (cached) return cached;
    throw err;
  }
}

async function cacheFirst(req) {
  const cached = await caches.match(req);
  if (cached) return cached;
  const res = await fetch(req);
  if (res.ok) {
    const copy = res.clone();
    caches.open(CACHE_NAME).then((c) => c.put(req, copy));
  }
  return res;
}

self.addEventListener('fetch', (event) => {
  const req = event.request;
  if (req.method !== 'GET') return;
  const url = new URL(req.url);
  if (url.origin !== self.location.origin) return;
  if (url.pathname.startsWith('/api/') || url.pathname.startsWith('/settings')
      || url.pathname.startsWith('/events') || url.pathname.startsWith('/diagnostics')
      || url.pathname === '/sw.js') {
    return;
  }

  // The page: network first; offline, the page of the last visit.
  if (req.mode === 'navigate' || url.pathname === '/' || url.pathname.endsWith('.html')) {
    event.respondWith(networkFirst(req, '/'));
    return;
  }

  // Addresses that hold their version or hash never change: cache first.
  if (url.pathname.startsWith('/fonts/') || url.pathname.startsWith('/icons/')
      || (url.searchParams.has('v') && /\.css$/.test(url.pathname))) {
    event.respondWith(cacheFirst(req));
    return;
  }

  // Modules and everything else of the shell: network first, so a new version is never mixed with old code.
  if (url.pathname.startsWith('/js/') || url.pathname.startsWith('/css/') || url.pathname === '/themes.css'
      || url.pathname === '/release-notes.json') {
    event.respondWith(networkFirst(req));
  }
});
