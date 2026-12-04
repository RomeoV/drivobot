# Direct-to-wasm (experimental)

The planner compiled straight to WebAssembly (WasmGC) by
[WasmCodegen.jl](https://github.com/JuliaWASM/WasmCodegen.jl): no kernel, no emulator, no Julia runtime.

```sh
julia +1.13 --project=wasm wasm/build.jl out.wasm      # ~5 min
node --experimental-wasm-exnref wasm/smoke.mjs out.wasm path/to/WasmCodegen.jl/js/julia.mjs   # nlplap vs native
```

`app.jl` is the interactive app (served at `/direct/`, `web/direct/`): exports per event, draw
commands to the page's canvas, in a Web Worker, interrupted through a shared counter. `nlplap(width)`
solves a fixed track headlessly: its lap is within 1e-9 of native's (Wasm has no fused multiply-add).
2.4 MB; ready in ~60 ms, a replan in ~60 ms, in Chromium. Browser test: `node web/e2e-direct.mjs SITE`.

What it took (each a small patch of a vendored package):

| | |
|---|---|
| ExaModels | the probe's identity mapping as loops: a closure over an `Any` value has a type computed at run time |
| MadNLP | KKT sub-vectors share memory by `Base.wrap(Array, memoryref(v.ref, i), n)`, not pointers (WasmGC has none); `const LinearSolverException`; versions read at load time, not from Project.toml per solve; the LDLᵀ ordered by CliqueTrees (pure Julia) instead of AMD (SuiteSparse, C) |
| RaceLine | `NLPPlanner`'s `progress` callback specialized (`::F where F`) |

`lbt_set_num_threads` is given as a no-op (`Config(foreign_functions)`), and the one function
that traps is SparseArrays' formatting of an index-overflow message (`build.jl` checks).

Julia 1.14 is not supported by WasmCodegen yet (its new type kinds), so this builds with 1.13.
