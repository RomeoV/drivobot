// Service worker: keeps the app usable offline and fast on repeat visits.
//  - The disk image (content-addressed, jlpaint-<hash>.img) is downloaded once, gzipped (a third of
//    the size), and decompressed as it arrives; unkernel's Range requests are answered as soon as
//    their bytes are in. Once complete it is cached whole and Range requests are sliced from that.
//  - Other immutable files (unkernel-<version>/*) are served cache-first.
//  - Everything else (index.html, main.js) is network-first, falling back to the cache.
//  - Every answer gets the headers that make the page cross-origin isolated (GitHub Pages cannot
//    send them), so the kernel can run on several CPUs (SharedArrayBuffer).
const CACHE = "drivobot-v1";
const PRECACHE = [];   // the page and unkernel's files, filled in by web/build.sh
const immutable = (url) => /\/jlpaint-[0-9a-f]+\.img$|\/unkernel-[^/]+\//.test(url.pathname);
const isImage = (url) => /\/jlpaint-[0-9a-f]+\.img$/.test(url.pathname);

self.addEventListener("install", (e) => e.waitUntil((async () => {
  await (await caches.open(CACHE)).addAll(PRECACHE.map((u) => new Request(u, { cache: "no-cache" })));   // a first visit loads these before the worker runs
  await self.skipWaiting();
})()));
self.addEventListener("activate", (e) => e.waitUntil(self.clients.claim()));

self.addEventListener("fetch", (e) => {
  const url = new URL(e.request.url);
  if (e.request.method !== "GET" || url.origin !== location.origin || /\/docs\//.test(url.pathname)) return;   // the docs: plain pages (their CDN assets would fail cross-origin isolation)
  e.respondWith((isImage(url) ? image(e.request) : immutable(url) ? cacheFirst(e.request) : networkFirst(e.request)).then(isolated));
});

function isolated(res) {
  const headers = new Headers(res.headers);
  headers.set("Cross-Origin-Opener-Policy", "same-origin");
  headers.set("Cross-Origin-Embedder-Policy", "require-corp");
  return new Response(res.body, { status: res.status, statusText: res.statusText, headers });
}

async function cacheFirst(req) {
  const cache = await caches.open(CACHE);
  const hit = await cache.match(req);
  if (hit) return hit;
  const res = await fetch(req);
  if (res.status === 200) await cache.put(req, res.clone());
  return res;
}

// Revalidated with the server (a 304 when unchanged): GitHub Pages sends max-age=600, and the HTTP
// cache could pair a new index.html with an old main.js for ten minutes after a deploy.
async function networkFirst(req) {
  const cache = await caches.open(CACHE);
  try {
    const res = await fetch(req, { cache: "no-cache" });
    if (res.status === 200) await cache.put(req, res.clone());
    return res;
  } catch (err) {
    return (await cache.match(req, { ignoreSearch: true })) ?? Promise.reject(err);
  }
}

// The disk image: Range requests are answered from the cached whole image, else from its download.
async function image(req) {
  const range = /bytes=(\d+)-(\d*)/.exec(req.headers.get("Range") ?? "");
  const hit = await cached(req.url);
  if (!range) return hit ? new Response(hit.blob, { headers: hit.headers }) : fetch(req);
  const l = hit ? null : download(req.url);
  const head = hit ? hit.headers : await l.head.catch(() => null);
  if (head === null) return retried(req);
  const size = +head.get("Content-Length");
  const a = +range[1], b = range[2] ? Math.min(+range[2], size - 1) : size - 1;
  let body;
  if (hit) body = hit.blob.slice(a, b + 1);
  else {
    while (l.have <= b && !l.failed) await l.tick;
    if (l.failed) return retried(req);   // e.g. no .gz next to the image: plain Range requests
    body = l.read(a, b + 1);
  }
  return new Response(body, { status: 206, headers: {
    "Content-Type": "application/octet-stream", "Content-Length": String(b - a + 1),
    "Content-Range": `bytes ${a}-${b}/${size}`, "Accept-Ranges": "bytes", ETag: head.get("ETag") ?? "",
  } });
}

// The cached whole image as {blob, headers}, looked up once per worker: a cache lookup per Range
// request (a hundred at startup) made an offline start several times slower, in Firefox above all.
const blobs = new Map();
function cached(url) {
  if (!blobs.has(url)) blobs.set(url, caches.open(CACHE).then((c) => c.match(url)).then(async (r) => r && { blob: await r.blob(), headers: r.headers }));
  return blobs.get(url).then((hit) => hit ?? (blobs.delete(url), null));   // not cached yet: look again next time
}

// One download per image: <image>.gz, decompressed into chunks; restarted (skipping what we have)
// if the connection drops. Range requests wait on `tick` until their bytes are in.
const downloads = new Map();
function download(url) {
  if (downloads.has(url)) return downloads.get(url);
  const l = { chunks: [], have: 0, failed: false };
  let wake; const sleep = () => { l.tick = new Promise((r) => (wake = r)); };
  sleep();
  // The image's size and ETag, from a one-byte Range request: GitHub Pages gzips whole responses
  // (a HEAD's Content-Length is the compressed size), never Range ones. Every answer carries this
  // ETag: unkernel treats a changed one as a modified disk and fails its reads.
  l.head = retried(new Request(url, { headers: { Range: "bytes=0-0" } })).then((r) => {
    const m = /\/(\d+)$/.exec(r.headers.get("Content-Range") ?? "");
    if (r.status !== 206 || !m) return Promise.reject(new Error("no Range support"));
    return new Headers({ "Content-Length": m[1], ETag: r.headers.get("ETag") ?? "" });
  });
  l.read = (a, b) => {   // bytes [a, b) from the chunks so far
    const out = new Uint8Array(b - a);
    let off = 0;
    for (const c of l.chunks) {
      if (off + c.length > a && off < b) out.set(c.subarray(Math.max(0, a - off), Math.min(c.length, b - off)), Math.max(0, off - a));
      if ((off += c.length) >= b) break;
    }
    return out;
  };
  downloads.set(url, l);
  (async () => {
    for (let attempt = 0; ; attempt++) {
      try {
        const res = await fetch(url + ".gz", { cache: "no-store" });
        if (!res.ok) throw new Error(`HTTP ${res.status}`);
        const r = (await gunzip(res.body)).getReader();
        for (let pos = 0; ;) {
          const { done, value } = await r.read();
          if (done) break;
          const skip = Math.min(value.length, Math.max(0, l.have - pos));   // already have these
          pos += value.length;
          if (skip < value.length) { l.chunks.push(value.subarray(skip)); l.have = pos; wake(); sleep(); }
        }
        const head = await l.head;
        if (l.have !== +head.get("Content-Length")) throw new Error("short download");
        const cache = await caches.open(CACHE);
        for (const k of await cache.keys()) if (isImage(new URL(k.url))) await cache.delete(k);   // older builds
        await cache.put(url, new Response(new Blob(l.chunks), { headers: { "Content-Length": String(l.have), ETag: head.get("ETag") ?? "" } }));
        downloads.delete(url);
        return;
      } catch (err) {
        if (attempt === 5) { l.failed = true; wake(); return console.warn("image download failed:", err); }
        await new Promise((r) => setTimeout(r, 200 * 2 ** attempt));
      }
    }
  })();
  return l;
}

// Gunzip a stream, unless the browser already has: GitHub Pages serves .gz files with
// Content-Encoding: gzip. (The image itself starts with zeros, never the gzip magic 1f 8b.)
async function gunzip(body) {
  const r = body.getReader(), first = await r.read();
  const stream = new ReadableStream({
    start(c) { if (!first.done) c.enqueue(first.value); },
    async pull(c) { const { done, value } = await r.read(); done ? c.close() : c.enqueue(value); },
    cancel(e) { return r.cancel(e); },
  });
  return !first.done && first.value[0] === 0x1f && first.value[1] === 0x8b ? stream.pipeThrough(new DecompressionStream("gzip")) : stream;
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
