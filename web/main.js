// Boots unkernel's base system (no distro), attaches jlpaint.img (a juliac --trim bundle plus
// glibc, read lazily over HTTP Range requests), runs the Julia app on it, and bridges the
// guest's /dev/fb0 and evdev to the canvas.
import { checkSupport, createKernel, openHttpDisk, BTN_LEFT } from "./unkernel/web.mjs";

const status = document.getElementById("status");
const canvas = document.getElementById("screen");
const ctx = canvas.getContext("2d");
const log = (s) => { status.textContent = s; console.log(s); };

const support = await checkSupport();
if (!support.ok) throw log("Unsupported browser:\n" + support.problems.join("\n"));

const r = canvas.getBoundingClientRect();   // guest screen = visible area, in CSS pixels
const size = { width: Math.floor(r.width / 8) * 8, height: Math.floor(r.height / 8) * 8 };
canvas.width = size.width; canvas.height = size.height;

log("Booting Linux…");
const disk = await openHttpDisk(new URL("jlpaint.img", location.href).href, { persist: false });
const vm = await createKernel({
  display: size,
  memoryMiB: 512,
  disks: [disk],   // /dev/wda, label jlpaint
  onProgress: (p) => log(`Booting Linux… (${p.stage})`),
  onDisplay: (mode) => mode && log("Running — tap or drag to paint, tap the red bar to clear."),
});

log("Starting Julia…");
const run = [
  "mkdir -p /mnt/jl /lib",
  "mount -o ro LABEL=jlpaint /mnt/jl",
  "ln -sf /mnt/jl/glibc/ld-linux-aarch64.so.1 /lib/",   // the binary's ELF interpreter path
  "LD_LIBRARY_PATH=/mnt/jl/glibc exec /mnt/jl/bin/jlpaint",
].join(" && ");
vm.exec("sh", ["-c", run], { user: "root" })
  .then((r) => log(`App exited (${r.exitCode}): ${r.stderr || r.stdout}`), (e) => log(`App failed: ${e.message}`));

(function draw() {
  const f = vm.frame();
  if (f) ctx.putImageData(new ImageData(f.data, f.width, f.height), 0, 0);
  requestAnimationFrame(draw);
})();

// Pointer (mouse or finger) -> absolute tablet events, normalised to [0, 1].
const point = (e) => {
  const b = canvas.getBoundingClientRect();
  vm.evdev.moveTo((e.clientX - b.left) / b.width, (e.clientY - b.top) / b.height);
};
canvas.addEventListener("pointerdown", (e) => { canvas.setPointerCapture(e.pointerId); point(e); vm.evdev.tabletButton(BTN_LEFT, true); });
canvas.addEventListener("pointermove", point);
for (const t of ["pointerup", "pointercancel"]) canvas.addEventListener(t, (e) => { point(e); vm.evdev.tabletButton(BTN_LEFT, false); });
