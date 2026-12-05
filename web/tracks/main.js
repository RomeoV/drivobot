// Real racetracks: the planner (wasm/tracks.jl as WebAssembly, in a worker) plans the line on a track of the
// TUM racetrack database, drawn here against Max Verstappen's qualifying laps (OpenF1) and TUM's minimum-curvature
// line. World coordinates in metres, y up; the map's view is a scale and a centre.
const $ = (id) => document.getElementById(id);
const say = (...rows) => $("status").replaceChildren(...rows.map((r) => Object.assign(document.createElement("div"), { className: "row", innerHTML: r })));
const map = $("map"), plot = $("plot"), mc = map.getContext("2d"), pc = plot.getContext("2d");
const COLORS = { ver: "#f39c12", tum: "#2ecc71", band: "#3a3a40", corridor: "#888" };

// --- the planner, in a worker: calls are messages; lines come back ---
const worker = new Worker("worker.js", { type: "module" });
const sent = self.crossOriginIsolated ? new Int32Array(new SharedArrayBuffer(4)) : null;   // calls sent: interrupt a solve
worker.postMessage({ sent });
const app = new Proxy({}, { get: (_, f) => (...args) => { sent && Atomics.add(sent, 0, 1); worker.postMessage([f, ...args]); } });
let line = null, plans = 0;   // our line: { done, iters, T, xy: [[x, y]…], v: [m/s…], s: [distance along the track…] }; tracks sent
worker.onmessage = ({ data }) => {
  if (!data.line) return;
  const f = new Float32Array(data.line), xy = [], v = [];
  if (f[3] !== plans) return;   // a line of the track before
  for (let i = 4; i < f.length; i += 3) { xy.push([f[i], f[i + 1]]); v.push(f[i + 2]); }
  line = { done: !!f[0], iters: f[1], T: f[2], xy, v, s: along(xy) };
  redraw();
};
worker.onerror = (e) => say(`Error: ${e.message}`);

// --- the track ---
let track = null, view = null, started = 0;   // track: the JSON, with its edges, arc length and corridor
const median = (a) => [...a].sort((x, y) => x - y)[a.length >> 1];
function normals(c) {
  return c.map((_, i) => {
    const [a, b] = [c[(i - 1 + c.length) % c.length], c[(i + 1) % c.length]];
    const d = Math.hypot(b[0] - a[0], b[1] - a[1]);
    return [-(b[1] - a[1]) / d, (b[0] - a[0]) / d];   // left
  });
}
async function load(name) {
  const t = await (await fetch(`data/${name}.json`)).json();
  const c = t.centerline, nrm = normals(c);
  t.w = median(t.width);   // the planner's: one width for the track
  t.S = [0];               // arc length along the centerline
  for (let i = 1; i < c.length; i++) t.S.push(t.S[i - 1] + Math.hypot(c[i][0] - c[i - 1][0], c[i][1] - c[i - 1][1]));
  t.L = t.S.at(-1) + Math.hypot(c[0][0] - c.at(-1)[0], c[0][1] - c.at(-1)[1]);
  t.corridor = [1, -1].map((sg) => c.map((q, i) => [q[0] + sg * t.w / 2 * nrm[i][0], q[1] + sg * t.w / 2 * nrm[i][1]]));
  track = t;
  for (const l of t.laps) l.s = along(l.xy);
  fit(); line = null;
  for (const [x, y] of c) app.point(x, y);
  started = performance.now();
  app.plan(t.w); plans++;
  location.hash = name;
}

// Distance along the track of each point: its nearest centerline point's (searched near the last one's)
function along(xy) {
  const c = track.centerline, M = c.length;
  let j = 0;
  return xy.map(([x, y], k) => {
    const d2 = (i) => (c[i][0] - x) ** 2 + (c[i][1] - y) ** 2;
    if (k === 0) { for (let i = 0; i < M; i++) if (d2(i) < d2(j)) j = i; }
    else for (let r = 0; r < 60; r++) {   // walk to the nearest, either way
      const f = (j + 1) % M, b = (j - 1 + M) % M;
      if (d2(f) < d2(j)) j = f; else if (d2(b) < d2(j)) j = b; else break;
    }
    return track.S[j];
  });
}

// --- the map: world (m, y up) to the canvas (CSS px) ---
function size(cv) {
  const r = cv.getBoundingClientRect(), dpr = devicePixelRatio;
  cv.width = r.width * dpr; cv.height = r.height * dpr;
  cv.getContext("2d").setTransform(dpr, 0, 0, dpr, 0, 0);
  return r;
}
let W = 0, H = 0;
function fit() {
  const xs = track.centerline.map((q) => q[0]), ys = track.centerline.map((q) => q[1]);
  const [x0, x1, y0, y1] = [Math.min(...xs), Math.max(...xs), Math.min(...ys), Math.max(...ys)];
  view = { s: 0.92 * Math.min(W / (x1 - x0), H / (y1 - y0)), cx: (x0 + x1) / 2, cy: (y0 + y1) / 2 };
}
const X = (q) => (q[0] - view.cx) * view.s + W / 2, Y = (q) => H / 2 - (q[1] - view.cy) * view.s;
function path(ps, closed) {
  mc.beginPath();
  ps.forEach((q, i) => (i ? mc.lineTo(X(q), Y(q)) : mc.moveTo(X(q), Y(q))));
  if (closed) mc.closePath();
}
const speedColor = (f) => `rgb(${255 * f | 0} ${77} ${255 * (1 - f) | 0})`;   // slow blue, fast red

function redraw() {
  if (!track) return;
  mc.fillStyle = "#111"; mc.fillRect(0, 0, W, H);
  mc.lineCap = mc.lineJoin = "round";
  const c = track.centerline, show = (k) => $("controls").elements[k]?.checked;
  for (let i = 0; i < c.length; i++) {   // the track, its real width
    const j = (i + 1) % c.length;
    mc.strokeStyle = COLORS.band; mc.lineWidth = Math.max(1, track.width[i] * view.s);
    mc.beginPath(); mc.moveTo(X(c[i]), Y(c[i])); mc.lineTo(X(c[j]), Y(c[j])); mc.stroke();
  }
  mc.setLineDash([4, 4]); mc.strokeStyle = COLORS.corridor; mc.lineWidth = 1;   // the planner's corridor
  for (const e of track.corridor) { path(e, true); mc.stroke(); }
  mc.setLineDash([]);
  if (show("tum")) { mc.strokeStyle = COLORS.tum; mc.lineWidth = 1.5; path(track.raceline, true); mc.stroke(); }
  if (show("ver")) {
    mc.strokeStyle = COLORS.ver; mc.lineWidth = 1.5;
    track.laps.forEach((l, i) => { mc.globalAlpha = i ? 0.45 : 1; path(l.xy, false); mc.stroke(); });
    mc.globalAlpha = 1;
  }
  if (line) {   // ours, coloured by speed
    const lo = Math.min(...line.v), hi = Math.max(...line.v), p = line.xy;
    mc.lineWidth = 3;
    for (let k = 0; k < p.length; k++) {
      mc.strokeStyle = speedColor((line.v[k] - lo) / Math.max(hi - lo, 1e-9));
      mc.beginPath(); mc.moveTo(X(p[k]), Y(p[k])); mc.lineTo(X(p[(k + 1) % p.length]), Y(p[(k + 1) % p.length])); mc.stroke();
    }
  }
  drawPlot(); report();
}

// --- speed against distance along the track, km/h ---
function drawPlot() {
  const w = plot.clientWidth, h = plot.clientHeight, m = { l: 34, r: 8, t: 8, b: 16 };
  pc.fillStyle = "#111"; pc.fillRect(0, 0, w, h);
  const vmax = 380, px = (s) => m.l + s / track.L * (w - m.l - m.r), py = (v) => h - m.b - v / vmax * (h - m.t - m.b);
  pc.strokeStyle = "#333"; pc.fillStyle = "#777"; pc.font = "10px system-ui"; pc.lineWidth = 1;
  for (let v = 0; v <= 350; v += 100) { pc.beginPath(); pc.moveTo(m.l, py(v)); pc.lineTo(w - m.r, py(v)); pc.stroke(); pc.fillText(v, 4, py(v) + 3); }
  pc.fillText("km/h", 4, m.t + 2); pc.fillText(`${(track.L / 1000).toFixed(2)} km`, w - m.r - 40, h - 4);
  const trace = (s, v, color, width) => {
    pc.strokeStyle = color; pc.lineWidth = width; pc.beginPath();
    s.forEach((si, k) => (k && si >= s[k - 1] - 50 ? pc.lineTo(px(si), py(3.6 * v[k])) : pc.moveTo(px(si), py(3.6 * v[k]))));
    pc.stroke();
  };
  if ($("controls").elements.ver?.checked) { const l = track.laps[0]; trace(l.s, l.speed.map((x) => x / 3.6), COLORS.ver, 1.5); }
  if (line) trace(line.s, line.v, "#5dade2", 2);
}

function report() {
  const l = track.laps[0], ours = line ? `${line.T.toFixed(2)} s` : "…";
  const state = line ? (line.done ? `done in ${((performance.now() - started) / 1000).toFixed(1)} s` : `${line.iters} iterations…`) : "";
  say(`<b>${track.circuit}</b>, ${(track.L / 1000).toFixed(2)} km: <span class="key" style="background:#5dade2"></span>planner ${ours} <span style="color:#888">(${line?.xy.length ?? "…"} samples, ${state})</span>`,
      `<span class="key" style="background:${COLORS.ver}"></span>${l.driver} ${l.time.toFixed(3)} s <span style="color:#888">(${l.session}, his ${track.laps.length} fastest laps)</span>` +
      `<span class="key" style="background:${COLORS.tum}"></span>TUM minimum curvature`);
}

// --- controls: the track, the car's limits, what to show ---
const FIELDS = { grip: ["grip μg, m/s²", 5, 40, 20], acceleration: ["acceleration, m/s²", 4, 20, 12], braking: ["braking, m/s²", 5, 50, 20],
                 downforce: ["downforce, 1/km", 0, 12, 6], topspeed: ["top speed, km/h", 200, 400, 342],
                 time_vs_smoothness: ["lap time weight, log₁₀ λ", -1, 3, 0] };
const el = (tag, props, ...kids) => { const e = Object.assign(document.createElement(tag), props); e.append(...kids); return e; };
const index = (await (await fetch("data/index.json")).json()).sort((a, b) => a.circuit.localeCompare(b.circuit));
const form = $("controls");
form.replaceChildren(
  el("label", { className: "field" }, el("span", {}, "track"),
     el("select", { name: "track", id: "track" }, ...index.map((t) => el("option", { value: t.name }, t.circuit)))),
  ...Object.entries(FIELDS).map(([name, [label, min, max, value]]) => el("label", { className: "field" },
    el("span", {}, `${label} `, el("output", { name: `${name}-value`, value: value.toPrecision(3) })),
    el("input", { type: "range", name, id: name, min, max, step: "any", value }))),
  el("div", { className: "field toggles" },
     el("label", {}, el("input", { type: "checkbox", name: "ver", checked: true }), " Verstappen"),
     el("label", {}, el("input", { type: "checkbox", name: "tum", checked: false }), " TUM")));
const settings = () => {
  const v = (k) => +form.elements[k].value;
  for (const k in FIELDS) form.elements[`${k}-value`].value = v(k).toPrecision(3);
  app.settings(v("grip"), v("acceleration"), v("braking"), v("downforce") / 1000, v("topspeed") / 3.6, v("time_vs_smoothness"));
  started = performance.now();
};
form.oninput = (e) => {
  if (e.target.name === "track") load(e.target.value);
  else if (e.target.name in FIELDS) settings();
  else redraw();
};

// --- zoom (wheel, pinch) and pan (drag) about the pointer ---
const pointers = new Map();
const zoom = (f, x, y) => {   // keep the world point under (x, y) there
  view.cx += (x - W / 2) / view.s * (1 - 1 / f); view.cy -= (y - H / 2) / view.s * (1 - 1 / f); view.s *= f; redraw();
};
map.addEventListener("wheel", (e) => { e.preventDefault(); zoom(Math.exp(-e.deltaY / 400), e.offsetX, e.offsetY); }, { passive: false });
map.addEventListener("pointerdown", (e) => { map.setPointerCapture(e.pointerId); pointers.set(e.pointerId, [e.offsetX, e.offsetY]); });
map.addEventListener("pointermove", (e) => {
  const p = pointers.get(e.pointerId);
  if (!p) return;
  if (pointers.size === 1) { view.cx -= (e.offsetX - p[0]) / view.s; view.cy += (e.offsetY - p[1]) / view.s; }
  else {   // pinch: the distance between the two pointers
    const [a, b] = [...pointers.values()], o = a === p ? b : a;
    const d0 = Math.hypot(p[0] - o[0], p[1] - o[1]), d1 = Math.hypot(e.offsetX - o[0], e.offsetY - o[1]);
    if (d0 > 0) zoom(d1 / d0, (e.offsetX + o[0]) / 2, (e.offsetY + o[1]) / 2);
  }
  pointers.set(e.pointerId, [e.offsetX, e.offsetY]); redraw();
});
for (const t of ["pointerup", "pointercancel"]) map.addEventListener(t, (e) => pointers.delete(e.pointerId));
map.addEventListener("dblclick", () => { fit(); redraw(); });
addEventListener("resize", () => { ({ width: W, height: H } = size(map)); size(plot); if (track) { fit(); redraw(); } });

({ width: W, height: H } = size(map)); size(plot);
const first = index.find((t) => t.name === location.hash.slice(1)) ?? index.find((t) => t.name === "Monza") ?? index[0];
form.elements.track.value = first.name;
settings();
await load(first.name);
