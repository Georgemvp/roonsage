// Lightweight RoonSage App-Shell Service Worker.
// Caches fonts (cache-first), versioned CSS/JS/icons (stale-while-revalidate),
// and serves cached HTML if offline. NEVER caches /api/* or /settings.
const CACHE_NAME = 'roonsage-shell-v1';
const SHELL_URLS = [
  '/',
  '/themes.css',
  '/icons/icon.svg',
  '/icons/icon-192.png',
  '/icons/manifest.webmanifest',
  '/fonts/InstrumentSans-11aa49.woff2',
  '/fonts/Jost-80724b.woff2',
  '/fonts/SplineSansMono-850940.woff2',
];

self.addEventListener('install', (event) => {
  event.waitUntil(
    caches.open(CACHE_NAME)
      .then((cache) => cache.addAll(SHELL_URLS).catch(() => {}))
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

self.addEventListener('fetch', (event) => {
  const req = event.request;
  if (req.method !== 'GET') return;
  const url = new URL(req.url);
  if (url.origin !== self.location.origin) return;
  // Never intercept API calls, live SSE streams, settings, or auth routes.
  if (url.pathname.startsWith('/api/') || url.pathname.startsWith('/settings')
      || url.pathname.startsWith('/events') || url.pathname.startsWith('/diagnostics')) {
    return;
  }

  // Fonts are content-hashed: cache-first.
  if (url.pathname.startsWith('/fonts/')) {
    event.respondWith(
      caches.match(req).then((cached) => cached || fetch(req).then((res) => {
        if (res.ok) {
          const copy = res.clone();
          caches.open(CACHE_NAME).then((c) => c.put(req, copy));
        }
        return res;
      }))
    );
    return;
  }

  // HTML navigation: network-first, falling back to cached app shell when offline.
  if (req.mode === 'navigate' || url.pathname === '/' || url.pathname.endsWith('.html')) {
    event.respondWith(
      fetch(req)
        .then((res) => {
          if (res.ok) {
            const copy = res.clone();
            caches.open(CACHE_NAME).then((c) => c.put('/', copy));
          }
          return res;
        })
        .catch(() => caches.match('/'))
    );
    return;
  }

  // CSS/JS/icons: stale-while-revalidate.
  if (url.pathname.startsWith('/css/') || url.pathname.startsWith('/js/')
      || url.pathname.startsWith('/icons/') || url.pathname === '/themes.css') {
    event.respondWith(
      caches.match(req).then((cached) => {
        const fetched = fetch(req).then((res) => {
          if (res.ok) {
            const copy = res.clone();
            caches.open(CACHE_NAME).then((c) => c.put(req, copy));
          }
          return res;
        }).catch(() => cached);
        return cached || fetched;
      })
    );
  }
});
