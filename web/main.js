// Boots unkernel's base system (no distro), attaches jlpaint.img (a juliac --trim bundle plus
// glibc, read lazily over HTTP Range requests), runs the Julia app on it, and bridges the
// guest's /dev/fb0 and evdev to the canvas. The kernel runs in a Web Worker (`?worker=0`: on
// this thread), so the guest and the page's drawing don't take turns.
import { checkSupport, createKernel, BTN_LEFT } from "./unkernel/web.mjs";   // web/build.sh versions this path

// Cache everything we can (sw.js): after one full visit the page loads without the network. The
// service worker also serves the disk image, so boot only once the current one controls the page:
// on a first visit, or after a deploy (a stale worker would serve the disk its old way), wait for
// it to take over, at most 5 s. Offline, the update check fails and the cached worker stays.
// The worker also makes the page cross-origin isolated (its headers), which a second CPU needs:
// a page it did not serve (a first visit) reloads once.
await (async () => {
  const sw = navigator.serviceWorker;
  if (!sw) return;
  const reg = await sw.register("sw.js").catch((e) => console.warn("no service worker:", e));
  await reg?.update().catch(() => {});
  if (!sw.controller || reg?.installing || reg?.waiting)
    await Promise.race([new Promise((r) => sw.addEventListener("controllerchange", r, { once: true })), new Promise((r) => setTimeout(r, 5000))]);
  console.info(`service worker ready after ${Math.round(performance.now())} ms`);
  if (sw.controller && !crossOriginIsolated && !sessionStorage.isolating) { sessionStorage.isolating = 1; location.reload(); await new Promise(() => {}); }
  delete sessionStorage.isolating;
})();

const status = document.getElementById("status");
const canvas = document.getElementById("screen");
const ctx = canvas.getContext("2d");
const log = (s) => { status.textContent = s; console.log(s); };
const t0 = performance.now(), secs = () => Math.round((performance.now() - t0) / 1000);
const fail = (e) => { failed = true; log(`Error after ${secs()} s: ${e?.name ?? ""}: ${e?.message ?? e}${e?.stage ? ` (stage ${e.stage})` : ""}\n${e?.stack ?? ""}`); };
let failed = false;
addEventListener("error", (e) => fail(e.error ?? e.message));
addEventListener("unhandledrejection", (e) => fail(e.reason));

const support = await checkSupport();
if (!support.ok) throw log("Unsupported browser:\n" + support.problems.join("\n"));

const r = canvas.getBoundingClientRect();   // guest screen = visible area, in CSS pixels
const size = { width: Math.floor(r.width / 8) * 8, height: Math.floor(r.height / 8) * 8 };
canvas.width = size.width; canvas.height = size.height;

log("Booting Linux…");
const vm_image = new URL("jlpaint.img", location.href).href;
const worker = new URLSearchParams(location.search).get("worker") !== "0";
const vm = await createKernel({
  worker,
  display: size,
  memoryMiB: 512,
  cpus: 2,   // the app's UI and its planner thread (one, if the page is not cross-origin isolated)
  // web/build.sh renames the image to jlpaint-<content hash>.img, so caches never mix two builds;
  // sw.js downloads it as jlpaint-<hash>.img.gz.
  disks: [{ kind: "http", url: vm_image, readOnly: true }],  // /dev/wda, label jlpaint
  onProgress: (p) => log(`Booting Linux… (${p.stage}, ${secs()} s)`),
});
let consoleTail = "";   // the kernel console's last line, shown while starting
vm.onOutput((b) => { consoleTail = (consoleTail + new TextDecoder().decode(b)).split(/\r?\n/).filter(Boolean).slice(-1)[0] ?? ""; });

log("Starting Julia…");
const run = [
  "mkdir -p /mnt/jl /lib",
  "mount -o ro LABEL=jlpaint /mnt/jl",
  "ln -sf /mnt/jl/glibc/ld-linux-aarch64.so.1 /lib/",   // the binary's ELF interpreter path
  // stderr to a file, printed after the app exits: Julia's stderr on a pipe is buffered by libuv and
  // lost in a crash. Kernel I/O errors (a failed disk read) are printed too.
  // JLLWRAPPERS_LAZY=1 (vendor/JLLWrappers.jl): libraries load on first use, found through LD_LIBRARY_PATH.
  "JULIA_NUM_THREADS=1,1 JLLWRAPPERS_LAZY=1 LC_ALL=C.UTF-8 LOCPATH=/mnt/jl/locale LD_LIBRARY_PATH=/mnt/jl/glibc:$(printf '%s:' /mnt/jl/share/julia/artifacts/*/lib) /mnt/jl/bin/jlpaint 2>/tmp/jlpaint.err; s=$?; cat /tmp/jlpaint.err >&2; dmesg | grep -iE 'I/O error|EXT4-fs error|wda' | tail -5 >&2; exit $s",
].join(" && ");
const app = await vm.spawn("sh", ["-c", run], { pty: false, user: "root" }).catch((e) => { fail(e); throw e; });

// Until the first frame: elapsed time, kernel console, app stderr. Then what the app prints
// once a second: its frame time and frame rate.
const NOPLAN = ["Racing line: draw a closed loop.", "\u00a0"];
let report = "…", plan = NOPLAN, frames = 0, exited = false, errors = "";
const cpus = (await vm.stats?.())?.cpus ?? 1;
const mode = `${worker ? `worker, ${vm.transport}` : "inline"}, ${cpus} CPU${cpus > 1 ? "s" : ""}`;
console.info(`kernel: ${mode}`);
setInterval(() => {
  if (failed || exited) return;
  if (!frames) log(`Starting Julia… ${secs()} s [${mode}]\nkernel: ${consoleTail}${errors ? "\napp: " + errors : ""}`);
  else status.replaceChildren(   // fixed height: a static line (wraps the same way every time), then one row per changing line
    ...[["Running — drag to paint, draw a closed loop for a racetrack."], [`Julia: ${report}.`, "row"],
        [plan[0], "row"], [plan[1], "row"]].map(([t, cls = ""]) => Object.assign(document.createElement("div"), { className: cls, textContent: t + "\n" })));
}, 1000);
(async () => {   // stdout lines: `frame …` (the frame report), `lap …` (planning) and `ui {…}` (settings to render)
  let rest = "";
  for await (const chunk of app.stdout.pipeThrough(new TextDecoderStream())) {
    const lines = (rest + chunk).split("\n");
    rest = lines.pop();
    for (const l of lines) {
      const m = /^frame (\d+) ms, (\d+) fps|^lap ([\d.]+) s, step (\d+)( rejected)?, (\d+) ms, (\d+) ms in all(, done)?/.exec(l);
      if (m?.[1]) report = `${m[1]} ms per frame, ${m[2]} fps`;
      else if (m) plan = [`Racing line: ${m[3]} s lap${m[8] ? ", converged" : "…"}`, `${m[4]} iterations · ${m[7]} ms planning · ${m[6]} ms last step`];
      else if (l.startsWith("ui ")) controls(JSON.parse(l.slice(3)));
      else if (l) console.warn(`app: ${l}`);
    }
  }
})().catch(fail);

// The app's settings as HTML controls: a dropdown (options) or a slider (min, max) per field, as
// JlPaint.UI says, and a clear button. On each edit all the params go to the app's stdin as one JSON
// line (JSON.parse(line, Params) on the other end); the button sends the line `clear`.
const stdin = app.stdin.getWriter();
const send = (line) => stdin.write(line + "\n").catch(fail);
function controls({ params, ui }) {   // one <form>: its FormData are the params
  const el = (tag, props, ...kids) => { const e = Object.assign(document.createElement(tag), props); e.append(...kids); return e; };
  const form = document.getElementById("controls");
  form.replaceChildren(...Object.entries(ui).map(([name, { label, options, min, max }]) => el("label", { className: "field" },
    ...(options ? [el("span", {}, label), el("select", { name, id: name }, ...options.map((o) => el("option", { value: o, selected: o === params[name] }, o)))]
                : [el("span", {}, `${label} `, el("output", { name: `${name}-value`, value: (+params[name]).toPrecision(3) })),
                   el("input", { type: "range", name, id: name, min, max, step: "any", value: params[name] })]))),
    el("button", { id: "clear", type: "button", onclick: () => { plan = NOPLAN; send("clear"); } }, "Clear"));
  form.oninput = () => {   // (a select fires input too)
    for (const [k, v] of new FormData(form)) if (k in params) params[k] = typeof params[k] === "number" ? +v : v;
    for (const k in params) if (form.elements[`${k}-value`]) form.elements[`${k}-value`].value = (+params[k]).toPrecision(3);
    send(JSON.stringify(params));
  };
}
(async () => { for await (const chunk of app.stderr.pipeThrough(new TextDecoderStream())) errors += chunk; })().catch(fail);
app.ended.then((e) => { exited = true; log(`App exited after ${secs()} s (${JSON.stringify(e)}): ${errors}`); }, fail);

// Draw only frames the guest produced, into one reused ImageData.
const img = new ImageData(size.width, size.height);
(async () => {
  for (;;) {
    await new Promise(requestAnimationFrame);
    const f = await vm.readFrame(img.data);
    if (!f) continue;
    ctx.putImageData(f.data === img.data ? img : new ImageData(f.data, f.width, f.height), 0, 0);
    frames++;
  }
})().catch(fail);

// Pointer (mouse or finger) -> absolute tablet events, normalised to [0, 1].
const point = (e) => {
  const b = canvas.getBoundingClientRect();
  vm.evdev.moveTo((e.clientX - b.left) / b.width, (e.clientY - b.top) / b.height);
};
canvas.addEventListener("pointerdown", (e) => { canvas.setPointerCapture(e.pointerId); point(e); vm.evdev.tabletButton(BTN_LEFT, true); });
canvas.addEventListener("pointermove", point);
for (const t of ["pointerup", "pointercancel"]) canvas.addEventListener(t, (e) => { point(e); vm.evdev.tabletButton(BTN_LEFT, false); });
