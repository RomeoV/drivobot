"""
The racing-line app compiled straight to WebAssembly, run in a Web Worker (`web/direct/worker.js`):
the page forwards pointer events and settings to the exports below, and calls `solve` whenever the
worker is idle. The app draws through one import, `page.draw`, a buffer of draw commands the page
replays on its canvas, and reports with `page.status`. A solve runs to the end, drawing an iterate
at most once a frame, unless `page.interrupted()`: new input is waiting (then the next `solve` continues).
"""
module Direct
using RaceLine: RaceLine, Track, NLPPlanner, Params, retarget!, positions, speeds, laptime, OBJECTIVES
using StaticArrays
import RaceLine: MadNLP
MadNLP.compiled_log_level() = MadNLP.ERROR   # the solver prints nothing here: its log's code stays out of the module
const V2 = SVector{2,Float64}
const MPP, WIDTH, STROKE = 0.5, 12.0, 18.0   # metres per pixel, track width (m), the stroke's width (px)

# --- drawing: commands as Float32s, replayed by the page (op, then its arguments) ---
const BG, PATH = 0, 1   # BG r g b: fill the canvas;  PATH width r g b closed n x1 y1 … xn yn: stroke a path
const CMDS = UInt8[]
f32!(x) = (u = reinterpret(UInt32, Float32(x)); for s in 0:8:24 push!(CMDS, (u >> s) % UInt8) end)
cmd!(xs...) = foreach(f32!, xs)
function path!(ps, width, rgb; closed = false)
    cmd!(PATH, width, rgb..., closed, length(ps))
    foreach(q -> cmd!(q[1], q[2]), ps)
end
draw!() = (ccall((:draw, "page"), Cvoid, (Vector{UInt8},), CMDS); empty!(CMDS); nothing)
say(s::String) = ccall((:status, "page"), Cvoid, (String,), s)
interrupted() = ccall((:interrupted, "page"), Int32, ()) != 0

# --- the app's state: one, a global ---
"The solver's progress callback: draws an iterate at most once a frame; new input stops the solve."
function live(θ, n, s)
    A.iters += 1
    t = time_ns()
    if t - A.drawn >= 16_000_000
        A.p, A.v, A.T, A.drawn = positions(A.tr::Track, θ, n), Float64[], sqrt(s), t
        scene!(); report(false)
    end
    return !interrupted()
end
const PL = typeof(NLPPlanner(Track(V2[(cos(t), sin(t)) .* 50 for t in 0:0.5:6], WIDTH), Params(); progress = live))
mutable struct App
    stroke::Vector{V2}; tr::Union{Nothing,Track}; pl::Union{Nothing,PL}; prm::Params
    p::Vector{V2}; v::Vector{Float64}; T::Float64   # the line drawn: positions (m), speeds (empty: from p), lap
    iters::Int; t0::UInt64; drawn::UInt64
end
const A = App(V2[], nothing, nothing, Params(), V2[], Float64[], 0.0, 0, 0, 0)

px(q::V2) = q / MPP
function scene!()   # the track and the line, coloured by speed (blue slow, red fast)
    cmd!(BG, 0.07, 0.07, 0.1)
    tr = A.tr
    if tr !== nothing
        c = [px(RaceLine.centerline(tr, k / 300)[1]) for k in 0:299]
        path!(c, WIDTH / MPP, (0.25, 0.25, 0.28); closed = true)
        path!(c, 1, (0.5, 0.5, 0.5); closed = true)
    end
    p, v = A.p, isempty(A.v) && !isempty(A.p) ? speeds(A.p, A.T) : A.v
    lo, hi = isempty(v) ? (0.0, 1.0) : extrema(v)
    for k in eachindex(p)
        f = (v[k] - lo) / max(hi - lo, 1e-9)
        path!((px(p[k]), px(p[mod1(k + 1, length(p))])), 4, (f, 0.3, 1 - f))
    end
    draw!()
end
report(done) = say(string("lap ", round(A.T, digits = 2), " s, step ", A.iters, ", ",
                          round(Int, (time_ns() - A.t0) / 1e6), " ms", done ? ", done" : ""))
restart!() = begin A.iters, A.t0, A.drawn = 0, time_ns(), 0 end

# --- exports ---
"Starts on a demo track fitted to the w×h canvas (CSS pixels)."
function init(w::Float64, h::Float64)::Int32
    track!(RaceLine.demo_stroke(w, h)); scene!(); say("draw a closed loop for your own track")
    return 0
end
down(x::Float64, y::Float64)::Int32 = (empty!(A.stroke); push!(A.stroke, V2(x, y)); 0)
function move(x::Float64, y::Float64)::Int32
    isempty(A.stroke) && return 0
    q = V2(x, y); path!((A.stroke[end], q), STROKE, (0.9, 0.5, 0.2)); draw!()
    push!(A.stroke, q); return 0
end
"A stroke is a loop if it is long and ends near where it started; then it becomes the track."
function up()::Int32
    pts = A.stroke
    len = sum(i -> hypot((pts[i+1] - pts[i])...), 1:length(pts)-1; init = 0.0)
    length(pts) > 10 && len > 400 && hypot((pts[end] - pts[1])...) < 0.25len && track!(pts)
    empty!(A.stroke); scene!(); return 0
end
"The stroke `pts` (pixels) becomes the track, and the planner starts on it."
function track!(pts)
    A.tr = tr = Track([MPP * q for q in pts], WIDTH)
    setfield!(A, :pl, NLPPlanner(tr, A.prm; progress = live))   # (setproperty! of this huge type isn't inlined)
    A.p, A.v, A.T = positions(A.pl::PL), Float64[], 0.0
    restart!()
end
function clear()::Int32
    A.tr, A.p, A.v = nothing, V2[], Float64[]; setfield!(A, :pl, nothing)
    scene!(); say("draw a closed loop"); return 0
end
"Settings: the objective (1-based in `OBJECTIVES`), grip, acceleration, braking (m/s²), log₁₀ λ."
function settings(objective::Int32, grip::Float64, accel::Float64, brake::Float64, loglambda::Float64)::Int32
    A.prm = Params(μg = grip, a_drive = accel, a_brake = brake, λ = exp10(loglambda),
                   objective = OBJECTIVES[clamp(objective, 1, length(OBJECTIVES))])
    pl = A.pl
    pl === nothing || (retarget!(pl, A.prm); restart!())
    return 0
end
"Solves until done or interrupted. Returns 1 if there is more to do."
function solve()::Int32
    pl = A.pl
    (pl === nothing || pl.done) && return 0
    RaceLine.step!(pl)
    if pl.done
        A.p, A.v, A.T = positions(pl), speeds(pl), laptime(pl)
        scene!(); report(true)
    end
    return Int32(!pl.done)
end
const EXPORTS = [(init, (Float64, Float64)), (down, (Float64, Float64)), (move, (Float64, Float64)), (up, ()), (clear, ()),
                 (settings, (Int32, Float64, Float64, Float64, Float64)), (solve, ())]
end
