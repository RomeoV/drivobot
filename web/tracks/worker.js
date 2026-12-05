// The planner on real tracks (wasm/tracks.jl as WebAssembly) in a worker: the page's calls arrive as
// messages [export, ...args]; between them the worker solves. Each line goes back to the page as a message.
// `interrupted()`: the page has sent more calls than we've handled (a shared counter, if the page is
// cross-origin isolated; otherwise a solve runs to its end first).
import { instantiate } from "./julia.mjs";
let sent = null, handled = 0, app = null;
const queue = [];
onmessage = ({ data }) => {
  if (data.sent !== undefined) { sent = data.sent; return; }
  queue.push(data);
  if (app && queue.length === 1) setTimeout(work);
};
function work() {
  while (queue.length) { const [f, ...args] = queue.shift(); handled++; app[f](...args); }
  if (app.solve()) setTimeout(work);   // interrupted: take the calls waiting, then go on
}
const { instance } = await instantiate(await (await fetch("tracks.wasm")).arrayBuffer(), {
  imports: (host) => ({ page: {
    line: (p, n) => { const b = host.bytes(p, n).slice().buffer; postMessage({ line: b }, [b]); },
    interrupted: () => (sent && Atomics.load(sent, 0) > handled ? 1 : 0),
  } }),
});
app = instance.exports;
postMessage({ ready: true });
if (queue.length) work();
