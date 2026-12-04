# Direct to WebAssembly

**[Try it →](https://romeov.github.io/drivobot/direct/)** The same planner, compiled straight to
WebAssembly (WasmGC) by [WasmCodegen.jl](https://github.com/JuliaWASM/WasmCodegen.jl): no Linux,
no CPU emulator, no Julia runtime. A 2 MB module instead of a 15 MiB disk image.

| | Linux in wasm (unkernel) | direct (WasmCodegen) |
|---|---|---|
| download | 15 MiB (gzipped image) | 2.1 MB module |
| start | 3-5 s (boot) | ~60 ms |
| first solve | ~1.4 s | ~0.6 s (with the engine's warm-up) |
| replan | ~0.26 s | ~0.06 s |
| Julia | 1.14, `juliac --trim` | 1.13 (WasmCodegen's) |

(Chromium, the browser test's tracks; the direct timings are from `web/e2e-direct.mjs`.)

## How it works

WasmCodegen works like `juliac --trim`: from the entry points it collects the code they can reach
with Julia's own inference, and compiles it to WasmGC. The app (`wasm/app.jl`, ~110 lines) has
one export per event: `down`, `move`, `up`, `clear`, `settings`, `solve`. It runs in a Web Worker:

- **Drawing.** Julia writes draw commands (`fill`, `stroke this path`) as Float32s into a buffer,
  and hands it to the page through one import, `page.draw`; the page replays it on a canvas, at
  the device's resolution.
- **Live iterates.** MadNLP's progress callback draws the iterate, at most once a frame; the worker
  sends it while it keeps solving.
- **Interrupts.** The page counts the calls it sends in a `SharedArrayBuffer`; the progress
  callback asks `page.interrupted()` and stops the solve when calls are waiting. The next `solve`
  continues from the iterate.

## What it took

Small patches, each to a vendored package:

| | |
|---|---|
| ExaModels | the probe's identity mapping as loops: a closure over an `Any` value has a type computed at run time |
| MadNLP | KKT sub-vectors share memory with `Base.wrap(Array, memoryref(v.ref, i), n)`, not pointers (WasmGC has none) |
| | `const LinearSolverException` (was a non-constant global) |
| | versions read at load time, not from `Project.toml` in every solve |
| | the LDLᵀ ordered by [CliqueTrees](https://github.com/AlgebraicJulia/CliqueTrees.jl) (pure Julia) instead of AMD (SuiteSparse, C); natively, as fast, and a little less fill |
| RaceLine | `NLPPlanner`'s `progress` callback specialized (`::F where F`) |

`lbt_set_num_threads` is given as a no-op (`Config(foreign_functions)`). The one function compiled
as a trap is SparseArrays' formatting of an index-overflow error message; `wasm/build.jl` fails
if anything else is.
