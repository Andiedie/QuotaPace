// Keep only public UI files. All API traffic always goes directly to the network.
const version = 'quotapace-ui-23';
const files = ['/', '/app.js', '/dashboard.js', '/style.css', '/dashboard.css',
  '/settings.js', '/settings.css', '/icon-180.png', '/icon-192.png', '/icon-512.png', '/manifest.webmanifest',
  '/claude.png', '/codex.png', '/gemini.png', '/opencode.png'];
self.addEventListener('install', event => {
  event.waitUntil((async () => {
    const cache = await caches.open(version);
    await cache.addAll(files.map(path => new Request(path, {credentials:'omit',cache:'reload'})));
    await self.skipWaiting();
  })());
});
self.addEventListener('activate', event => {
  event.waitUntil((async () => {
    for (const name of await caches.keys()) {
      if (name.startsWith('quotapace-ui-') && name !== version) await caches.delete(name);
    }
    await self.clients.claim();
  })());
});
self.addEventListener('fetch', event => {
  const request = event.request;
  const url = new URL(request.url);
  if (request.method !== 'GET' || url.origin !== self.location.origin || url.search || !files.includes(url.pathname)) return;
  event.respondWith(fetch(request).catch(async () => {
    const cache = await caches.open(version);
    return (await cache.match(url.pathname)) || Response.error();
  }));
});
