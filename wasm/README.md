# Direct-to-wasm (experimental)

The planner compiled straight to WebAssembly (WasmGC) by
[WasmCodegen.jl](https://github.com/JuliaWASM/WasmCodegen.jl): no kernel, no emulator, no Julia runtime.

```sh
julia +1.13 --project=wasm wasm/build.jl out.wasm      # ~5 min
node --experimental-wasm-exnref wasm/smoke.mjs out.wasm path/to/WasmCodegen.jl/js/julia.mjs
```

Today: `nlplap(width)` builds a track, its ExaModels model and MadNLP solver, solves, and returns
the lap time: a 2.0 MB module, the lap within 1e-9 of native's (Wasm has no fused multiply-add),
~150 ms a solve in Node once warm (the emulator: ~1.4 s).

What it took (each a small patch of a vendored package):

| | |
|---|---|
| ExaModels | the probe's identity mapping as loops: a closure over an `Any` value has a type computed at run time |
| MadNLP | KKT sub-vectors share memory by `Base.wrap(Array, memoryref(v.ref, i), n)`, not pointers (WasmGC has none); `const LinearSolverException`; versions read at load time, not from Project.toml per solve; the LDLᵀ ordered by CliqueTrees (pure Julia) instead of AMD (SuiteSparse, C) |
| RaceLine | `NLPPlanner`'s `progress` callback specialized (`::F where F`) |

`lbt_set_num_threads` is given as a no-op (`Config(foreign_functions)`), and the one function
that traps is SparseArrays' formatting of an index-overflow message (`build.jl` checks).

Julia 1.14 is not supported by WasmCodegen yet (its new type kinds), so this builds with 1.13.
