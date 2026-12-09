const CACHE = 'meshdesk-pwa-v6';
const SHELL = [
  '/',
  '/index.html',
  '/manifest.json',
  '/icon.png',
  '/css/app.css?v=6',
  '/js/x25519.js',
  '/js/crypto.js',
  '/js/store.js?v=6',
  '/js/api.js?v=6',
  '/js/markdown.js',
  '/js/icons.js?v=6',
  '/js/views.js?v=6',
  '/js/jsqr.min.js?v=6',
  '/js/app.js?v=6',
];

self.addEventListener('install', (e) => {
  e.waitUntil(caches.open(CACHE).then((c) => c.addAll(SHELL)).then(() => self.skipWaiting()));
});

self.addEventListener('activate', (e) => {
  e.waitUntil(
    caches.keys().then((ks) => Promise.all(ks.filter((k) => k !== CACHE).map((k) => caches.delete(k))))
      .then(() => self.clients.claim()),
  );
});

self.addEventListener('fetch', (e) => {
  const url = new URL(e.request.url);
  if (e.request.method !== 'GET' || url.origin !== self.location.origin) return;
  e.respondWith(
    fetch(e.request)
      .then((res) => {
        if (res.ok) {
          const clone = res.clone();
          caches.open(CACHE).then((c) => c.put(e.request, clone));
        }
        return res;
      })
      .catch(() => caches.match(e.request)),
  );
});
