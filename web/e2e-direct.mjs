// Usage: node web/e2e-direct.mjs SITE_DIR [SCREENSHOT]: the direct-wasm page (SITE_DIR/direct/), in Chromium as a
// Pixel 7, cross-origin isolated (as the service worker makes it): solves the demo track, draws a loop, waits for its line, then
// changes the grip and waits for the replan; and interrupts a solve by drawing a new track during it.
import http from "node:http"; import fs from "node:fs"; import path from "node:path";
import * as pw from "playwright";

const [root, shot = "e2e-direct.png"] = process.argv.slice(2);
const types = { ".html": "text/html", ".js": "text/javascript", ".mjs": "text/javascript", ".css": "text/css", ".wasm": "application/wasm" };
const server = http.createServer((q, s) => {
  const f = path.join(root, decodeURIComponent(new URL(q.url, "http://x").pathname).replace(/\/$/, "/index.html"));
  if (!fs.existsSync(f)) { s.writeHead(404); return s.end(); }
  s.writeHead(200, { "Content-Type": types[path.extname(f)] ?? "application/octet-stream",
                     "Cross-Origin-Opener-Policy": "same-origin", "Cross-Origin-Embedder-Policy": "require-corp" });
  fs.createReadStream(f).pipe(s);
}).listen(0);

const browser = await pw.chromium.launch();
const page = await browser.newPage({ ...pw.devices["Pixel 7"] });
const errors = [];
page.on("console", (m) => console.log("[page]", m.text()));
page.on("pageerror", (e) => errors.push(e.message));
const status = () => page.textContent("#status");
const until = async (re, ms = 60000) => { await page.waitForFunction((s) => new RegExp(s).test(document.getElementById("status").textContent), re.source, { timeout: ms }); return status(); };
const done = async (f) => {   // do f, then wait for a new line that's done
  const before = await status(), t = Date.now();
  await f();
  await page.waitForFunction((b) => { const s = document.getElementById("status").textContent; return s !== b && /done/.test(s); }, before, { timeout: 60000 });
  return `${await status()} (${Date.now() - t} ms)`;
};
try {
  await page.goto(`http://localhost:${server.address().port}/direct/`);
  console.log("isolated:", await page.evaluate(() => self.crossOriginIsolated));
  console.log("demo track:", await until(/done/));   // it starts on a demo track, solved at once
  const r = await page.locator("#screen").boundingBox();
  const loop = async (wobble) => {   // a closed stroke around the canvas' centre
    const cx = r.x + r.width / 2, cy = r.y + r.height / 2, R = Math.min(r.width, r.height) * 0.38;
    const at = (t) => [cx + R * Math.cos(t) * (1 + wobble * Math.sin(3 * t)), cy + R * Math.sin(t)];
    await page.mouse.move(...at(0)); await page.mouse.down();
    for (let k = 1; k <= 60; k++) await page.mouse.move(...at(2 * Math.PI * k / 60));
    await page.mouse.up();
  };
  console.log("solved:", await done(() => loop(0.25)));
  console.log("replanned:", await done(() => page.locator("#grip").fill("5")));
  await page.screenshot({ path: shot });
  console.log("energy, interrupted by a new track:", await done(async () => { await page.locator("#objective").selectOption("energy"); await loop(0.1); }));
  if (errors.length) throw new Error(errors.join("\n"));
} finally {
  await browser.close(); server.close();
}
