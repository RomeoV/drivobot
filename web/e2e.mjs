// Usage: node web/e2e.mjs SITE_DIR|URL [SCREENSHOT] [QUERY]   e.g. QUERY "?worker=0"; a URL tests a deployed site
// E2E_BROWSER=firefox: Firefox (as a phone-sized window) instead of Chromium as a Pixel 7.
// E2E_FLAKY=N: the server cuts the first and then every Nth image response off halfway, like a bad
// mobile connection.
// Serves the site like GitHub Pages (with Range requests), opens it as a phone in Chromium,
// waits for the app's first frame, draws a stroke, and checks the stroke changed the canvas.
import http from "node:http"; import fs from "node:fs"; import path from "node:path";
import * as pw from "playwright";

const [root, shot = "e2e.png", query = ""] = process.argv.slice(2);
const types = { ".html": "text/html", ".js": "text/javascript", ".mjs": "text/javascript", ".wasm": "application/wasm" };
const flaky = +(process.env.E2E_FLAKY ?? 0);
let served = 0, cut = 0;
const server = http.createServer((q, s) => {
  const f = path.join(root, decodeURIComponent(new URL(q.url, "http://x").pathname).replace(/\/$/, "/index.html"));
  if (!fs.existsSync(f)) { s.writeHead(404); return s.end(); }
  if (q.method === "HEAD") { s.writeHead(405); return s.end(); }   // GitHub Pages' HEAD sizes can be gzipped ones: don't rely on HEAD
  const size = fs.statSync(f).size, h = { "Content-Type": types[path.extname(f)] ?? "application/octet-stream", "Accept-Ranges": "bytes", ETag: `"e2e-${size}"`,
    ...(f.endsWith(".gz") && { "Content-Encoding": "gzip" }) };   // as GitHub Pages serves .gz files
  const m = /bytes=(\d+)-(\d*)/.exec(q.headers.range ?? "");
  const [a, b] = m ? [+m[1], m[2] ? +m[2] : size - 1] : [0, size - 1];
  s.writeHead(m ? 206 : 200, { ...h, "Content-Length": b - a + 1, ...(m && { "Content-Range": `bytes ${a}-${b}/${size}` }) });
  if (/\.img(\.gz)?$/.test(f) && flaky && ++served % flaky === 1) {   // send half, then drop the connection
    cut++;
    return fs.createReadStream(f, { start: a, end: a + ((b - a) >> 1) }).on("end", () => s.destroy()).pipe(s, { end: false });
  }
  fs.createReadStream(f, { start: a, end: b }).pipe(s);
}).listen(0);
const url = /^https?:/.test(root) ? root + query : `http://localhost:${server.address().port}/${query}`;

const engine = process.env.E2E_BROWSER ?? "chromium";
const browser = await pw[engine].launch();
const { viewport, deviceScaleFactor } = pw.devices["Pixel 7"];   // Firefox has no mobile emulation
const page = await browser.newPage(engine === "chromium" ? pw.devices["Pixel 7"] : { viewport, deviceScaleFactor });
page.on("console", (m) => { if ((/error|warn/.test(m.type()) || /^service worker ready|^kernel: /.test(m.text())) && !/willReadFrequently/.test(m.text())) console.log(`[console.${m.type()}]`, m.text()); });
let fetched = 0;   // disk image bytes from the network: the page's own requests, or the service worker's
page.context().on("response", (r) => { if (/\.img(\.gz)?$/.test(r.url()) && r.request().method() === "GET" && !r.fromServiceWorker()) fetched += +(r.headers()["content-length"] ?? 0); });
page.on("pageerror", (e) => console.log("[pageerror]", e.message));
const status = () => page.textContent("#status");
const t0 = Date.now(), secs = () => ((Date.now() - t0) / 1000).toFixed(1);
let ok = false;
try {
  await page.goto(url);
  await page.waitForFunction(() => /Running|exited|Error|Unsupported/.test(document.getElementById("status").textContent), null, { timeout: 60_000 });
  console.log(`[${secs()} s] ${await status()}`);
  if (!/Running/.test(await status())) throw new Error("app did not start");
  const isolated = await page.evaluate(() => crossOriginIsolated);   // (sw.js's headers): the kernel gets 2 CPUs
  ok = isolated || /^https?:/.test(root);   // a deployed site may be an older build
  console.log(`[${secs()} s] cross-origin isolated: ${isolated}`);

  // Canvas samples, in canvas pixels, at fractions of its size.
  const sample = (pts) => page.evaluate((pts) => {
    const c = document.getElementById("screen"), g = c.getContext("2d");
    return pts.map(([x, y]) => [...g.getImageData(Math.round(x * c.width), Math.round(y * c.height), 1, 1).data.slice(0, 3)]);
  }, pts);
  const stroke = [[0.3, 0.6], [0.5, 0.6], [0.7, 0.6]];
  await page.waitForTimeout(1000);
  const before = await sample(stroke);

  // Rough frame rate: how often the top bar (which animates) changes.
  const fps = await page.evaluate(() => new Promise((done) => {
    const c = document.getElementById("screen"), g = c.getContext("2d");
    let last = "", n = 0, end = performance.now() + 3000;
    (function tick() {
      const d = g.getImageData(0, 0, c.width, Math.max(1, c.height / 10 | 0)).data;
      let h = 0; for (let i = 0; i < d.length; i += 97) h = (h * 31 + d[i]) | 0;
      if (String(h) !== last) { n++; last = String(h); }
      performance.now() < end ? requestAnimationFrame(tick) : done(n / 3);
    })();
  }));
  console.log(`[${secs()} s] ~${fps.toFixed(1)} frames/s on this runner (top bar changes)`);

  // The settings slider (JlPaint.Params via JSON): the thickest stroke paints well off its centre line.
  const slider = page.locator("#controls input#thickness");
  await slider.waitFor({ timeout: 10_000 });
  await slider.evaluate((el) => { el.value = el.max; el.dispatchEvent(new Event("input")); });
  const off = await page.evaluate(() => 22 / document.getElementById("screen").height);   // 22 px: inside 60, outside 18
  stroke.push([0.5, 0.6 + off]); before.push(...await sample([[0.5, 0.6 + off]]));

  const box = await page.locator("#screen").boundingBox();
  const at = ([fx, fy]) => [box.x + fx * box.width, box.y + fy * box.height];
  await page.mouse.move(...at([0.25, 0.6])); await page.mouse.down();
  for (let i = 0; i <= 30; i++) { await page.mouse.move(...at([0.25 + i * 0.5 / 30, 0.6])); await page.waitForTimeout(50); }
  await page.mouse.up();
  let painted = false;
  for (let i = 0; i < 60 && !painted; i++) {
    await page.waitForTimeout(500);
    const after = await sample(stroke);
    painted = after.every((p, j) => p.some((v, k) => Math.abs(v - before[j][k]) > 40));
  }
  ok &&= painted;
  console.log(`[${secs()} s] stroke ${painted ? "painted" : "NOT painted"}; image bytes fetched: ${(fetched / 2 ** 20).toFixed(1)} MiB${flaky ? `; ${cut} of ${served} image responses cut off` : ""}`);
  await page.waitForFunction(() => /Julia: \d+ ms/.test(document.getElementById("status").textContent), null, { timeout: 10_000 })
    .catch(() => { ok = false; console.log("the app's frame report never arrived"); });
  console.log(`[${secs()} s] ${await status()}`);

  // A closed loop becomes a racetrack; its racing line is planned live, and a slider replans it.
  // Timeouts are ~10× what CI takes (converged in 2-5 s, replanned in < 1.5 s). A page without
  // the planner (an older deploy) says so in its status: skip, instead of waiting for a timeout.
  if (!/closed loop/.test(await status())) console.log(`[${secs()} s] no racing-line planner on this page: skipped`);
  else {
    await page.evaluate(() => {   // the status must not change height (moving everything below it) while planning
      const s = document.getElementById("status"); window.statusHeights = new Set();
      setInterval(() => window.statusHeights.add(s.offsetHeight), 50);
    });
    const loop = (i) => [0.5 + 0.32 * Math.cos(2 * Math.PI * i / 60), 0.58 + 0.28 * Math.sin(2 * Math.PI * i / 60) + 0.05 * Math.cos(6 * Math.PI * i / 60)];
    await page.mouse.move(...at(loop(0))); await page.mouse.down();
    for (let i = 1; i <= 60; i++) { await page.mouse.move(...at(loop(i))); await page.waitForTimeout(30); }
    await page.mouse.up();
    const t2 = Date.now();
    const planned = await page.waitForFunction(() => /converged/.test(document.getElementById("status").textContent), null, { timeout: 60_000 })
      .then(() => true, () => false);
    ok &&= planned;
    console.log(`[${secs()} s] racing line ${planned ? "converged" : "did NOT converge"} after ${((Date.now() - t2) / 1000).toFixed(1)} s: ${(await status()).trim().split("\n").slice(-2).join(" | ")}`);
    await page.screenshot({ path: shot.replace(/\.png$/, "-raceline.png") });

    const lap = async () => +(/Racing line: ([\d.]+) s lap/.exec(await status())?.[1] ?? NaN);
    const lap0 = await lap();
    const replanned = planned && await page.locator("#grip").fill("5").then(() => page.waitForFunction((t) => {
      const m = /Racing line: ([\d.]+) s lap.*converged/.exec(document.getElementById("status").textContent);
      return m && +m[1] > t + 0.5;
    }, lap0, { timeout: 30_000 })).then(() => true, () => false);
    ok &&= replanned;
    console.log(`[${secs()} s] grip 5 m/s²: ${replanned ? "replanned" : "NOT replanned"}, lap ${lap0} s → ${await lap()} s: ${(await status()).trim().split("\n").slice(-2).join(" | ")}`);
    await page.screenshot({ path: shot.replace(/\.png$/, "-replanned.png") });
    const heights = await page.evaluate(() => [...window.statusHeights]);
    ok &&= heights.length === 1;
    console.log(`[${secs()} s] status height while planning: ${heights.join(", ")} px${heights.length === 1 ? "" : " (it JUMPS)"}`);
  }

  // Repeat visit: once the service worker has the whole image, the page must start offline.
  const cached = () => page.evaluate(async () =>   // (in worker mode the page itself never requests the image)
    (await (await caches.open("drivobot-v1")).keys()).some((k) => /jlpaint-[0-9a-f]+\.img$/.test(k.url)));
  for (let i = 0; i < 120 && !(await cached()); i++) await page.waitForTimeout(500);
  if (!(await cached())) { ok = false; console.log("the service worker did not cache the image"); }
  else {
    await page.context().setOffline(true);
    const t1 = Date.now(); fetched = 0;
    await page.reload();
    await page.waitForFunction(() => /Running|exited|Error|Unsupported/.test(document.getElementById("status").textContent), null, { timeout: 60_000 });
    const again = /Running/.test(await status());
    ok &&= again;
    console.log(`[${secs()} s] offline reload: ${again ? "running" : "FAILED"} after ${((Date.now() - t1) / 1000).toFixed(1)} s, image bytes from the network: ${fetched}`);
    await page.context().setOffline(false);
  }
} catch (e) {
  console.log(`[${secs()} s] ${e.message}; status: ${await status().catch(() => "?")}`);
} finally {
  await page.screenshot({ path: shot });
  await browser.close(); server.close();
}
process.exit(ok ? 0 : 1);
