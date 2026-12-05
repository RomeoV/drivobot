"""
The planner on real racetracks (web/tracks/), compiled straight to WebAssembly and run in a Web
Worker. The page sends a track (`point` per point of its middle line, `racepoint` per point of a line
to start along, then `plan(width)`, in metres)
and the car's limits (`settings`); the worker calls `solve` whenever it is idle. Every iterate (at
most one a frame) goes back through one import, `page.line`: Float32s [done, iterations, lap time,
plan, x₁, y₁, v₁, …, x_N, y_N, v_N] (m, s, m/s; `plan` counts the tracks
planned, so the page can drop the lines of one it has left). A solve stops early on `page.interrupted()`, as in app.jl.
"""
module Tracks
using RaceLine: RaceLine, Track, NLPPlanner, Params, retarget!, positions, speeds, laptime, start_along
using StaticArrays
import RaceLine: MadNLP
MadNLP.compiled_log_level() = MadNLP.ERROR
const V2 = SVector{2,Float64}
# A surveyed centerline is smooth: fitted undamped, 100 harmonics stay within ~2 m of it (more
# harmonics make the line erratic: corners can be cut between samples). A sample per 10 m of track.
const K, SPACING = 100, 10.0

const OUT = UInt8[]
f32!(x) = (u = reinterpret(UInt32, Float32(x)); for s in 0:8:24 push!(OUT, (u >> s) % UInt8) end)
interrupted() = ccall((:interrupted, "page"), Int32, ()) != 0
function send(p, v, T, done)
    f32!(done); f32!(A.iters); f32!(T); f32!(A.plans)
    for k in eachindex(p); f32!(p[k][1]); f32!(p[k][2]); f32!(v[k]); end
    ccall((:line, "page"), Cvoid, (Vector{UInt8},), OUT); empty!(OUT); nothing
end

"The solver's progress callback: sends an iterate at most once a frame; new input stops the solve."
function live(θ, n, s)
    A.iters += 1
    t = time_ns()
    if t - A.sent >= 16_000_000
        p = positions((A.pl::PL).tr, θ, n)
        send(p, speeds(p, sqrt(s)), sqrt(s), false); A.sent = t
    end
    return !interrupted()
end
const PL = typeof(NLPPlanner(Track(V2[(cos(t), sin(t)) .* 500 for t in 0:0.5:6], 10.0), Params(); progress = live))
mutable struct App
    pts::Vector{V2}; race::Vector{V2}; N::Int; lim::NTuple{7,Float64}; pl::Union{Nothing,PL}   # lim: settings' arguments
    iters::Int; sent::UInt64; plans::Int
end
const A = App(V2[], V2[], 100, (16.7, 9.2, 16.7, 0.006, 0.001, 900.0, 2.0), nothing, 0, 0, 0)
params() = ((grip, accel, brake, downforce, drag, power, loglambda) = A.lim;
            Params(; N = A.N, μg = grip, a_drive = accel, a_brake = brake, downforce, drag, power, λ = exp10(loglambda)))

# --- exports ---
point(x::Float64, y::Float64)::Int32 = (push!(A.pts, V2(x, y)); 0)
racepoint(x::Float64, y::Float64)::Int32 = (push!(A.race, V2(x, y)); 0)
"""
The points sent become the track, `w` wide; the planner starts on it, along the race points sent
(if any; else on the centerline). Returns the number of samples.
"""
function plan(w::Float64)::Int32
    tr = Track(A.pts, w; K, M = 4096, damp = false)
    A.N = round(Int, tr.L / SPACING)
    prm = params()
    θ, n = isempty(A.race) ? (RaceLine.speed_profile(tr, prm)[1], zeros(A.N)) : start_along(tr, A.race, prm)
    empty!(A.pts); empty!(A.race); A.plans += 1
    setfield!(A, :pl, NLPPlanner(tr, prm, θ, n; progress = live))   # (setproperty! of this huge type isn't inlined)
    A.iters = 0
    pl = A.pl::PL
    p = positions(pl); send(p, speeds(p, laptime(pl)), laptime(pl), false)
    return Int32(A.N)
end
"Settings: grip μg, traction, braking (m/s²), downforce, drag (1/m), power (W/kg), log₁₀ λ."
function settings(grip::Float64, accel::Float64, brake::Float64, downforce::Float64, drag::Float64, power::Float64,
                  loglambda::Float64)::Int32
    A.lim = (grip, accel, brake, downforce, drag, power, loglambda)
    pl = A.pl
    pl === nothing || (retarget!(pl, params()); A.iters = 0)
    return 0
end
"Solves until done or interrupted. Returns 1 if there is more to do."
function solve()::Int32
    pl = A.pl
    (pl === nothing || pl.done) && return 0
    RaceLine.step!(pl)
    pl.done && send(positions(pl), speeds(pl), laptime(pl), true)
    return Int32(!pl.done)
end
const EXPORTS = [(point, (Float64, Float64)), (racepoint, (Float64, Float64)), (plan, (Float64,)),
                 (settings, (Float64, Float64, Float64, Float64, Float64, Float64, Float64)), (solve, ())]
end
