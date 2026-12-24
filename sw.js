// guarda o jogo inteiro no aparelho; cada publicação troca a versão
const V = 'souk-5c087f1bcc', A = ['./', 'jogo.html', 'manifest.webmanifest', 'icone-180.png', 'icone-512.png', 'capa.jpg'];
addEventListener('install', e => e.waitUntil(caches.open(V).then(c => c.addAll(A.map(u => new Request(u, { cache: 'reload' })))).then(() => skipWaiting())));
addEventListener('activate', e => e.waitUntil(caches.keys().then(k => Promise.all(k.filter(q => q.startsWith('souk-') && q !== V).map(q => caches.delete(q)))).then(() => clients.claim())));
addEventListener('fetch', e => { const u = new URL(e.request.url); if (e.request.method !== 'GET' || u.origin !== location.origin) return; e.respondWith(caches.open(V).then(c => c.match(e.request, { ignoreSearch: true })).then(r => r || fetch(e.request))); });
