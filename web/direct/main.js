// The planner as WebAssembly (wasm/app.jl, compiled by WasmCodegen), in a worker: pointer events and the
// form call its exports; it draws by sending buffers of draw commands, replayed here on the canvas.
const status = document.getElementById("status"), canvas = document.getElementById("screen");
const ctx = canvas.getContext("2d");
const say = (s) => { status.textContent = s; };

// The commands (Float32s): 0 r g b: fill the canvas; 1 width r g b closed n x1 y1 … xn yn: stroke a path.
const rgb = (f, i) => `rgb(${f[i] * 255 | 0} ${f[i + 1] * 255 | 0} ${f[i + 2] * 255 | 0})`;
function replay(f) {
  for (let i = 0; i < f.length;) {
    if (f[i++] === 0) { ctx.fillStyle = rgb(f, i); ctx.fillRect(0, 0, canvas.width, canvas.height); i += 3; continue; }
    const [width, closed, n] = [f[i], f[i + 4], f[i + 5]];
    ctx.strokeStyle = rgb(f, i + 1); ctx.lineWidth = width; i += 6;
    ctx.beginPath();
    for (let k = 0; k < n; k++, i += 2) k ? ctx.lineTo(f[i], f[i + 1]) : ctx.moveTo(f[i], f[i + 1]);
    if (closed) ctx.closePath();
    ctx.stroke();
  }
}
const b = canvas.getBoundingClientRect(), dpr = devicePixelRatio;   // CSS pixels, drawn at the device's
canvas.width = b.width * dpr; canvas.height = b.height * dpr;
ctx.setTransform(dpr, 0, 0, dpr, 0, 0); ctx.lineCap = ctx.lineJoin = "round";

// The app runs in a worker (worker.js): calls go there as messages, draws and status lines come back.
const worker = new Worker("worker.js", { type: "module" });
const sent = self.crossOriginIsolated ? new Int32Array(new SharedArrayBuffer(4)) : null;   // calls sent: interrupts a solve
worker.postMessage({ sent });
const app = new Proxy({}, { get: (_, f) => (...args) => { sent && Atomics.add(sent, 0, 1); worker.postMessage([f, ...args]); } });
const t0 = performance.now();
app.init(b.width, b.height);   // starts on a demo track, fitted to the canvas
worker.onmessage = ({ data }) => {
  if (data.draw) replay(new Float32Array(data.draw));
  else if (data.status) say(data.status);
  else if (data.ready) console.log(`ready in ${Math.round(performance.now() - t0)} ms`);
};
worker.onerror = (e) => say(`Error: ${e.message}`);

// Controls: settings(objective, grip, acceleration, braking, log₁₀ λ)
const OBJECTIVES = ["jerk", "acceleration", "curvature", "energy"];
const FIELDS = { grip: ["grip μg, m/s²", 3, 20, 9.81], acceleration: ["acceleration, m/s²", 1, 15, 4],
                 braking: ["braking, m/s²", 2, 15, 8], time_vs_smoothness: ["lap time weight, log₁₀ λ", -1, 3, 0] };
const el = (tag, props, ...kids) => { const e = Object.assign(document.createElement(tag), props); e.append(...kids); return e; };
const form = document.getElementById("controls");
form.replaceChildren(
  el("label", { className: "field" }, el("span", {}, "objective"),
     el("select", { name: "objective", id: "objective" }, ...OBJECTIVES.map((o) => el("option", { value: o }, o)))),
  ...Object.entries(FIELDS).map(([name, [label, min, max, value]]) => el("label", { className: "field" },
    el("span", {}, `${label} `, el("output", { name: `${name}-value`, value: value.toPrecision(3) })),
    el("input", { type: "range", name, id: name, min, max, step: "any", value }))),
  el("button", { id: "clear", type: "button", onclick: () => app.clear() }, "Clear"));
form.oninput = () => {
  const v = (k) => +form.elements[k].value;
  for (const k in FIELDS) form.elements[`${k}-value`].value = v(k).toPrecision(3);
  app.settings(OBJECTIVES.indexOf(form.elements.objective.value) + 1, v("grip"), v("acceleration"), v("braking"), v("time_vs_smoothness"));
};

// Pointer (mouse or finger), in CSS pixels of the canvas
const at = (e, f) => { const r = canvas.getBoundingClientRect(); f(e.clientX - r.left, e.clientY - r.top); };
let drawing = false;   // (moves only while drawing: each call interrupts a solve)
canvas.addEventListener("pointerdown", (e) => { canvas.setPointerCapture(e.pointerId); drawing = true; at(e, app.down); });
canvas.addEventListener("pointermove", (e) => drawing && at(e, app.move));
for (const t of ["pointerup", "pointercancel"]) canvas.addEventListener(t, () => { drawing && app.up(); drawing = false; });
