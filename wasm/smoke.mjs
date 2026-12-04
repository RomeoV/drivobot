// node --experimental-wasm-exnref wasm/smoke.mjs out.wasm julia.mjs: the wasm planner's lap, against native's
import fs from 'node:fs';
const [file, host] = process.argv.slice(2);
const { instantiate } = await import(host);
const { instance } = await instantiate(fs.readFileSync(file));
const t0 = performance.now(), lap = instance.exports.nlplap(10);
console.log(`wasm lap ${lap} in ${(performance.now() - t0).toFixed(0)} ms`);
if (Math.abs(lap - 24.5684851) > 1e-6) process.exit(1);
