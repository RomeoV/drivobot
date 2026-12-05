// The app (wasm/app.jl as WebAssembly) in a worker: the page's calls arrive as messages [export, ...args];
// between them the worker solves. Draw buffers and status lines go back to the page as messages.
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
const { instance } = await instantiate(await (await fetch("app.wasm")).arrayBuffer(), {
  imports: (host) => ({ page: {
    draw: (p, n) => { const b = host.bytes(p, n).slice().buffer; postMessage({ draw: b }, [b]); },
    status: (p, n) => postMessage({ status: host.string(p, n) }),
    interrupted: () => (sent && Atomics.load(sent, 0) > handled ? 1 : 0),
  } }),
});
app = instance.exports;   // (the page's first call is init(width, height))
postMessage({ ready: true });
if (queue.length) work();
