// Usage: node web/bench.mjs IMAGE [ARGS…] — runs the app (`jlpaint ARGS`, default `--png /tmp/x.png`) under
// unkernel in Node, as the page does, and prints its output: the planner's per-step timings under emulation.
// UK_CPUS=N boots N CPUs; UK_RUN="cmd" runs that instead, with
// the host file UK_STDIN on its stdin. Needs Node 24+ (JSPI).
// UK_MODULE=path/to/unkernel/js/node.ts: an unkernel source build instead of the npm package.
const { createKernel } = await import(process.env.UK_MODULE ?? "unkernel/node");
import fs from "node:fs";
const [img, ...args] = process.argv.slice(2);
const vm = await createKernel({ cpus: +(process.env.UK_CPUS ?? 1), memoryMiB: 512, disks: [{ kind: "file", path: img }] });
const run = [
  "mkdir -p /mnt/jl /lib", "mount -o ro LABEL=jlpaint /mnt/jl", "ln -sf /mnt/jl/glibc/ld-linux-aarch64.so.1 /lib/",
  `JULIA_NUM_THREADS=1,1 JLLWRAPPERS_LAZY=1 LC_ALL=C.UTF-8 LOCPATH=/mnt/jl/locale LD_LIBRARY_PATH=/mnt/jl/glibc:$(printf '%s:' /mnt/jl/share/julia/artifacts/*/lib) /mnt/jl/bin/jlpaint ${(args.length ? args : ["--png", "/tmp/x.png"]).join(" ")}`,
].join(" && ");
const t0 = Date.now();
const p = await vm.spawn("sh", ["-c", process.env.UK_RUN ?? run], { pty: false, user: "root" });
if (process.env.UK_STDIN) { const w = p.stdin.getWriter(); await w.write(fs.readFileSync(process.env.UK_STDIN)); await w.close(); }
const pump = async (s, out) => { for await (const c of s.pipeThrough(new TextDecoderStream())) out.write(c.replace(/^(?=.)/gm, () => `[${((Date.now() - t0) / 1000).toFixed(1)} s] `)); };
await Promise.all([pump(p.stdout, process.stdout), pump(p.stderr, process.stderr)]);
console.log(`exit ${JSON.stringify(await p.ended)} after ${((Date.now() - t0) / 1000).toFixed(1)} s`);
process.exit(0);
