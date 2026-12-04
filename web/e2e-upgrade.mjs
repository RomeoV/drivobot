// Usage: node web/e2e-upgrade.mjs SITE_DIR — a deploy while a visitor has the old service worker:
// visit, deploy (a new sw.js and main.js), reload once; the page must boot under the new worker
// (a stale one would serve the disk image its old way) and run the new main.js. Served with
// GitHub Pages' Cache-Control: max-age=600, so the browser's HTTP cache is in play too.
import http from "node:http"; import fs from "node:fs"; import path from "node:path"; import { chromium } from "playwright";
const root = process.argv[2]; let swText = fs.readFileSync(path.join(root, "sw.js"), "utf8");
const tag = (v) => swText + `\nself.addEventListener("message", (e) => e.ports[0]?.postMessage("${v}"));`;
let current = tag("old"), version = "old";
const server = http.createServer((q, s) => {
  const p = new URL(q.url, "http://x").pathname.replace(/\/$/, "/index.html");
  const pages = { "Cache-Control": "max-age=600" };
  if (p === "/sw.js") { s.writeHead(200, { ...pages, "Content-Type": "text/javascript" }); return s.end(current); }
  if (p === "/main.js") { s.writeHead(200, { ...pages, "Content-Type": "text/javascript" }); return s.end(fs.readFileSync(path.join(root, p), "utf8") + `\nwindow.deployed = "${version}";`); }
  const f = path.join(root, p); if (!fs.existsSync(f)) { s.writeHead(404); return s.end(); }
  const size = fs.statSync(f).size, m = /bytes=(\d+)-(\d*)/.exec(q.headers.range ?? "");
  const [a, b] = m ? [+m[1], m[2] ? +m[2] : size - 1] : [0, size - 1];
  s.writeHead(m ? 206 : 200, { ...pages, "Content-Type": f.endsWith("js") ? "text/javascript" : f.endsWith("wasm") ? "application/wasm" : f.endsWith("html") ? "text/html" : f.endsWith("css") ? "text/css" : "application/octet-stream", "Content-Length": b - a + 1, ETag: '"x"', ...(m && { "Content-Range": `bytes ${a}-${b}/${size}` }), ...(f.endsWith(".gz") && { "Content-Encoding": "gzip" }) });
  fs.createReadStream(f, { start: a, end: b }).pipe(s);
}).listen(0);
const b = await chromium.launch(), page = await b.newPage();
const url = `http://localhost:${server.address().port}/`;
const ready = () => page.waitForFunction(() => /Running|exited|Error/.test(document.getElementById("status").textContent), null, { timeout: 120000 });
await page.goto(url); await ready();
current = tag("new"); version = "new";   // deploy
await page.reload(); await ready();
// the controller's script as installed: compare against the old text via the registration's active worker
const marker = await page.evaluate(() => new Promise((r) => { const c = new MessageChannel(); c.port1.onmessage = (e) => r(e.data); navigator.serviceWorker.controller.postMessage({ ping: 1 }, [c.port2]); setTimeout(() => r("no reply"), 2000); }));
const status = await page.textContent("#status"), js = await page.evaluate(() => window.deployed);
console.log("after a deploy and one reload: booted under the", marker, "service worker, with the", js, "main.js;", status);
await b.close(); server.close();
process.exit(marker === "new" && js === "new" && /Running/.test(status) ? 0 : 1);
