const CACHE = 'meshdesk-pwa-v33';
const SHELL = [
  '/',
  '/index.html',
  '/manifest.json?v=md',
  '/icon.png?v=md',
  '/assets/brand-go.svg?v=md',
  '/css/app.css?v=17',
  '/js/route.js?v=9',
  '/js/x25519.js',
  '/js/crypto.js?v=7',
  '/js/store.js?v=8',
  '/js/api.js?v=15',
  '/js/account.js?v=12',
  '/js/account_ui.js?v=16',
  '/js/markdown.js',
  '/js/icons.js?v=7',
  '/js/views.js?v=14',
  '/js/jsqr.min.js?v=7',
  '/js/app.js?v=31',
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
  if (url.pathname.startsWith('/account-api/') || url.pathname.startsWith('/r/')) return;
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
