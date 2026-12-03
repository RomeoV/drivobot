// Service worker: keeps the app usable offline and fast on repeat visits.
//  - Immutable files (the content-addressed disk image, unkernel-<version>/*) are served cache-first.
//    The image is cached whole (the Cache API cannot store 206 responses) once the page asks for it,
//    after the app's first frame; until then its Range requests go to the network. Range requests are
//    answered from the cached copy by slicing it.
//  - Everything else (index.html, main.js) is network-first, falling back to the cache.
const CACHE = "drivobot-v1";
const PRECACHE = [];   // the page and unkernel's files, filled in by web/build.sh
const immutable = (url) => /\/jlpaint-[0-9a-f]+\.img$|\/unkernel-[^/]+\//.test(url.pathname);
const isImage = (url) => /\/jlpaint-[0-9a-f]+\.img$/.test(url.pathname);

self.addEventListener("install", (e) => e.waitUntil((async () => {
  await (await caches.open(CACHE)).addAll(PRECACHE);   // a first visit loads these before the worker runs
  await self.skipWaiting();
})()));
self.addEventListener("activate", (e) => e.waitUntil(self.clients.claim()));

self.addEventListener("fetch", (e) => {
  const url = new URL(e.request.url);
  if (e.request.method !== "GET" || url.origin !== location.origin) return;
  e.respondWith(isImage(url) ? image(e.request) : immutable(url) ? cacheFirst(e.request) : networkFirst(e.request));
});

async function cacheFirst(req) {
  const cache = await caches.open(CACHE);
  const hit = await cache.match(req);
  if (hit) return hit;
  const res = await fetch(req);
  if (res.status === 200) await cache.put(req, res.clone());
  return res;
}

async function networkFirst(req) {
  const cache = await caches.open(CACHE);
  try {
    const res = await fetch(req);
    if (res.status === 200) await cache.put(req, res.clone());
    return res;
  } catch (err) {
    return (await cache.match(req, { ignoreSearch: true })) ?? Promise.reject(err);
  }
}

// The disk image: a Range request is sliced from the cached whole image, else passed through.
async function image(req) {
  const cache = await caches.open(CACHE);
  const hit = await cache.match(req.url);
  const range = /bytes=(\d+)-(\d*)/.exec(req.headers.get("Range") ?? "");
  if (!hit) return range ? retried(req) : fetch(req);
  if (!range) return hit;
  const blob = await hit.blob();
  const a = +range[1], b = range[2] ? Math.min(+range[2], blob.size - 1) : blob.size - 1;
  return new Response(blob.slice(a, b + 1), {
    status: 206,
    headers: {
      "Content-Type": "application/octet-stream",
      "Content-Length": String(b - a + 1),
      "Content-Range": `bytes ${a}-${b}/${blob.size}`,
      "Accept-Ranges": "bytes",
      ETag: hit.headers.get("ETag") ?? "",
    },
  });
}

// A Range request to the network, retried: unkernel's HTTP disk does not retry, and one failed read
// reaches the guest as an I/O error (a library fails to load and the app crashes). The body is read
// whole (a range is at most a few MiB) so that a response cut off mid-stream is retried too.
async function retried(req) {
  for (let attempt = 0; ; attempt++) {
    try {
      const res = await fetch(req, { cache: "no-store" });
      if (res.status !== 206 && res.status !== 200) throw new Error(`HTTP ${res.status}`);
      const body = await res.arrayBuffer();
      const len = res.headers.get("Content-Length");
      if (len !== null && +len !== body.byteLength) throw new Error("short read");
      return new Response(body, { status: res.status, statusText: res.statusText, headers: res.headers });
    } catch (err) {
      if (attempt === 5) throw err;
      await new Promise((r) => setTimeout(r, 200 * 2 ** attempt));   // 0.2, 0.4, 0.8, 1.6, 3.2 s
    }
  }
}

// The page posts {cacheImage: url} after the app's first frame: download the image whole, once,
// and drop images of older builds.
self.addEventListener("message", (e) => {
  const url = e.data?.cacheImage;
  if (!url) return;
  e.waitUntil((async () => {
    const cache = await caches.open(CACHE);
    for (const k of await cache.keys()) if (isImage(new URL(k.url)) && k.url !== url) await cache.delete(k);
    if (await cache.match(url)) return;
    const res = await fetch(url);
    if (res.status === 200) await cache.put(url, res);
  })());
});
