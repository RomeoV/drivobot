// Usage: node web/e2e-tracks.mjs SITE_DIR [SCREENSHOT]: the real-tracks page (SITE_DIR/tracks/), in Chromium on a
// laptop-sized screen: plans Monza (within 10% of Verstappen's lap), magnifies it, replans with less grip (slower), then switches
// to Spa and plans it (the replan before it, still running, must not show as Spa's).
import http from "node:http"; import fs from "node:fs"; import path from "node:path";
import * as pw from "playwright";

const [root, shot = "e2e-tracks.png"] = process.argv.slice(2);
const types = { ".html": "text/html", ".js": "text/javascript", ".mjs": "text/javascript", ".css": "text/css",
                ".wasm": "application/wasm", ".json": "application/json" };
const server = http.createServer((q, s) => {
  const f = path.join(root, decodeURIComponent(new URL(q.url, "http://x").pathname).replace(/\/$/, "/index.html"));
  if (!fs.existsSync(f)) { s.writeHead(404); return s.end(); }
  s.writeHead(200, { "Content-Type": types[path.extname(f)] ?? "application/octet-stream" });   // not isolated, as on GitHub Pages
  fs.createReadStream(f).pipe(s);
}).listen(0);

const browser = await pw.chromium.launch();
const page = await browser.newPage({ viewport: { width: 1280, height: 800 } });
const errors = [];
page.on("console", (m) => console.log("[page]", m.text()));
page.on("pageerror", (e) => errors.push(e.message));
const status = () => page.textContent("#status");
const done = async (f, ms = 120000) => {   // do f, then wait for a new line that's done; its lap time
  const before = await status();
  await f();
  await page.waitForFunction((b) => { const s = document.getElementById("status").textContent; return s !== b && /done in/.test(s); }, before, { timeout: ms });
  const s = await status();
  console.log(s);
  return +s.match(/planner ([\d.]+) s/)[1];
};
try {
  await page.goto(`http://localhost:${server.address().port}/tracks/`);
  const monza = await done(async () => {});
  if (!(monza > 0.9 * 78.792 && monza < 1.1 * 78.792)) throw new Error(`Monza: ${monza} s`);
  await page.screenshot({ path: shot });
  const r = await page.locator("#map").boundingBox();   // the magnifier, pressed on the line (its brightest pixel left of centre)
  const [px, py] = await page.evaluate(() => {
    const c = document.getElementById("map"), d = c.getContext("2d").getImageData(0, 0, c.width, c.height).data, k = devicePixelRatio;
    let best = [0, 0], score = -1;
    for (let y = 0; y < c.height; y += 2) for (let x = 0; x < c.width / 2; x += 2) {
      const i = 4 * (y * c.width + x), s = d[i] + d[i + 2];   // red or blue: the line
      if (s > score) { score = s; best = [x / k, y / k]; }
    }
    return best;
  });
  await page.mouse.move(r.x + px, r.y + py); await page.mouse.down();
  await page.screenshot({ path: shot.replace(/\.png$/, "-loupe.png") }); await page.mouse.up();
  const slow = await done(() => page.locator("#mu").fill("1.2"));
  if (!(slow > monza)) throw new Error(`less grip, but not slower: ${slow} s`);
  await done(() => page.locator("#mu").fill("1.7"));
  const spa = await done(() => page.locator("#track").selectOption("Spa"));
  if (!(spa > 0.9 * 100.903 && spa < 1.15 * 100.903)) throw new Error(`Spa: ${spa} s`);
  await page.screenshot({ path: shot.replace(/\.png$/, "-spa.png") });
  if (errors.length) throw new Error(errors.join("\n"));
} finally {
  await browser.close(); server.close();
}
