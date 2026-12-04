# The planner compiled straight to WebAssembly (WasmGC) by WasmCodegen: no kernel, no emulator.
#   julia +1.13 --project=wasm wasm/build.jl out.wasm
using WasmCodegen, RaceLine, StaticArrays
include("app.jl")   # Direct: the interactive app's exports
const V2 = SVector{2,Float64}
track(w) = Track(V2[(0, 0), (140, 0), (170, 20), (160, 50), (100, 60), (80, 90), (110, 120), (60, 140), (-20, 130), (-40, 70), (-30, 20)], w; K = 10)
nlplap(w::Float64) = (pl = NLPPlanner(track(w), Params()); RaceLine.step!(pl); laptime(pl))

blas_threads(::Int32) = nothing   # one thread in Wasm (MadNLP sets BLAS's)
const CONFIG = WasmCodegen.Config(host = :wasi, import_libraries = ["page"], optimize = `-O2`, on_unsupported = :trap, trim = :unsafe,
    foreign_functions = [(:lbt_set_num_threads, "libblastrampoline.so.5") => blas_threads])
# what may trap: only the formatting of SparseArrays' index-overflow error message (throwTi)
const TRAPS_ALLOWED = ["print"]

c = WasmCodegen.compile([(nlplap, (Float64,)); Direct.EXPORTS]; config = CONFIG)
traps = [String(mi.def.name) for (mi, _) in c.cgm.diagnostics]
traps ⊆ TRAPS_ALLOWED || (foreach(d -> println(d.first, "\n  ", sprint(showerror, d.second)), c.cgm.diagnostics); error("unexpected traps: ", join(unique(traps), ", ")))
write(ARGS[1], c.bytes)
println(ARGS[1], ": ", length(c.bytes), " bytes; native lap ", nlplap(10.0))
