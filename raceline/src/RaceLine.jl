"""
Racing line on a closed track by sequential convex programming (SCP).

The trajectory is sampled on a uniform grid of normalized lap time, τ_k = (k-1)/N: progress θ_k
along a Fourier centerline and lateral offset n_k, with p_k = c(θ_k) + n_k N(θ_k); the lap time
enters only through s = T². Each SCP step linearizes p in θ (it is affine in n) and the
longitudinal acceleration, and solves one SOCP in x = (u_1, n_1, …, u_N, n_N, σ), u_k = L Δθ_k
(metres), σ = s / s₀:

    min  ‖D₃p‖² / (N J₀) + λ σ
    s.t. ‖(D₂p)_k‖ ≤ μg s,   -a_brake s ≤ t̄_k·(D₂p)_k + w̄_k·(D₁p)_k ≤ a_drive s,
         |n_k| ≤ w/2,  θ_k ≤ θ_{k+1} (θ_N ≤ θ_1 + 1),  θ_1 = 0,  trust region on (u, n - n̄).

D₁, D₂, D₃ are circulant central differences, so the trajectory is exactly periodic. A ratio
test on the exact objective (s recomputed as the smallest feasible value) accepts or rejects
each step, so every accepted iterate is feasible.
"""
module RaceLine
using LinearAlgebra, SparseArrays, StaticArrays
import Clarabel
using ExaModels: ExaModels, ExaCore, ExaModel, add_var, add_con, add_con!, add_obj, add_par, set_value!, solution
import MadNLP

export Track, Params, Planner, NLPPlanner, BandedKKT, step!, solve!, retarget!, positions, speeds, laptime, start_along

include("bandedkkt.jl")

const V2 = SVector{2,Float64}
rot(v::V2) = V2(-v[2], v[1])
cross2(a::V2, b::V2) = a[1]b[2] - a[2]b[1]

# --- Track: c(θ) = a₀ + Σₖ aₖ cos 2πkθ + bₖ sin 2πkθ, θ ∈ [0, 1) ---

struct Track
    a0::V2; a::Vector{V2}; b::Vector{V2}
    w::Float64    # width
    L::Float64    # centerline length
end

"The centerline and its first two derivatives at θ."
function centerline(tr::Track, θ::Float64)
    c, d1, d2 = tr.a0, zero(V2), zero(V2)
    for k in eachindex(tr.a)
        ω = 2π * k
        sn, cs = sincos(ω * θ)
        c += cs * tr.a[k] + sn * tr.b[k]
        d1 += ω * (cs * tr.b[k] - sn * tr.a[k])
        d2 -= ω^2 * (cs * tr.a[k] + sn * tr.b[k])
    end
    return c, d1, d2
end

"Resample the closed polyline `pts` to `M` points equally spaced in arc length."
function resample(pts::Vector{V2}, M::Int)
    cum = cumsum([norm(pts[mod1(i + 1, end)] - pts[i]) for i in eachindex(pts)])
    out, i = Vector{V2}(undef, M), 1
    for j in 1:M
        t = (j - 1) / M * cum[end]
        while cum[i] < t; i += 1; end
        l0 = i == 1 ? 0.0 : cum[i-1]
        α = (t - l0) / max(cum[i] - l0, eps())
        out[j] = (1 - α) * pts[i] + α * pts[mod1(i + 1, end)]
    end
    return out
end

"""
    Track(pts, w; K = 12, damp = true)

Fit K harmonics to the closed polyline `pts`. Resampled uniformly, the least-squares fit is the
truncated DFT; Lanczos σ-factors damp the ringing at sharp corners (of a drawn stroke: a surveyed,
smooth centerline fits better undamped).
"""
function Track(pts::Vector{V2}, w::Float64; K::Int = 12, M::Int = 256, damp::Bool = true)
    q = resample(pts, M)
    φ = [(j - 1) / M for j in 1:M]
    σ(k) = !damp || k == 0 ? 1.0 : sin(π * k / (K + 1)) / (π * k / (K + 1))
    a = [σ(k) * 2 / M * sum(q[j] * cos(2π * k * φ[j]) for j in 1:M) for k in 1:K]
    b = [σ(k) * 2 / M * sum(q[j] * sin(2π * k * φ[j]) for j in 1:M) for k in 1:K]
    tr = Track(sum(q) / M, a, b, w, 0.0)
    L = sum(norm(centerline(tr, (j - 1) / 1000)[2]) for j in 1:1000) / 1000
    return Track(tr.a0, a, b, w, L)
end

"""
    demo_stroke(w, h; margin = 40)

A racetrack to start with, as a closed stroke in pixels: long straights and a hairpin, fitted
into a w×h canvas (turned upright on a portrait one).
"""
function demo_stroke(w::Real, h::Real; margin::Real = 40)
    pts = V2[(0, 0), (140, 0), (170, 20), (160, 50), (100, 60), (80, 90), (110, 120), (60, 140), (-20, 130), (-40, 70), (-30, 20)]
    h > w && (pts = [V2(q[2], q[1]) for q in pts])
    lo, hi = V2(minimum(first, pts), minimum(last, pts)), V2(maximum(first, pts), maximum(last, pts))
    sc = min((w - 2margin) / (hi[1] - lo[1]), (h - 2margin) / (hi[2] - lo[2]))
    return [V2(w / 2, h / 2) + sc * (q - (lo + hi) / 2) for q in pts]
end

# --- Problem data ---

Base.@kwdef struct Params
    N::Int = 100
    μg::Float64 = 9.81
    a_drive::Float64 = 4.0
    a_brake::Float64 = 8.0
    vmax::Float64 = Inf        # top speed: the NLP's and the initial speed profile's (not the SCP's)
    downforce::Float64 = 0.0   # 1/m: grip and braking grow by downforce·v² (the NLP's, as vmax)
    drag::Float64 = 0.0        # 1/m: drag decelerates by drag·v²; the tyres carry it (the NLP's)
    power::Float64 = Inf       # W/kg: the tyres' force times speed, per unit mass (the NLP's)
    λ::Float64 = 1.0
    objective::Symbol = :jerk  # the NLP's regularizer (OBJECTIVES: jerk, acceleration, curvature, energy); the SCP's is jerk
end

"Positions p_k = c(θ_k) + n_k N(θ_k)."
positions(tr::Track, θ, n) = [(cd = centerline(tr, θ[k]); cd[1] + n[k] * rot(normalize(cd[2]))) for k in eachindex(θ)]

# periodic central differences with spacing 1/N, as stencils (offset, coefficient) times N^order
const S1 = [(-1, -0.5), (1, 0.5)]
const S2 = [(-1, 1.0), (0, -2.0), (1, 1.0)]
const S3 = [(-2, -0.5), (-1, 1.0), (1, -1.0), (2, 0.5)]
dk(p, k, S, r) = length(p)^r * sum(c * p[mod1(k + o, length(p))] for (o, c) in S)
d1(p, k) = dk(p, k, S1, 1)
d2(p, k) = dk(p, k, S2, 2)
d3(p, k) = dk(p, k, S3, 3)

"Longitudinal (along-velocity) acceleration v·a/‖v‖."
glong(v::V2, a::V2) = dot(v, a) / norm(v)

"Normalized jerk Σ‖D₃p‖² and the smallest feasible s = T² for positions p."
function exact(p::Vector{V2}, prm::Params)
    J, s = 0.0, 0.0
    for k in eachindex(p)
        v, a = d1(p, k), d2(p, k)
        g = glong(v, a)
        J += sum(abs2, d3(p, k))
        v2 = sum(abs2, v); df = prm.downforce * v2   # (s scales a and v² alike)
        f, ft = a + prm.drag * sqrt(v2) * v, g + prm.drag * v2   # the tyres' force (per mass, times s): a plus drag; along v
        s = max(s, (norm(f) - df) / prm.μg, ft / prm.a_drive, (-ft - df) / prm.a_brake, v2 / prm.vmax^2,
                cbrt((max(ft, 0.0) * sqrt(v2) / prm.power)^2))
    end
    return J, s
end

"""
Quasi-steady-state speed profile on the centerline, periodic: speed limited by the friction
circle in corners and by drive/brake acceleration. Returns θ on the time grid and the lap time.
"""
function speed_profile(tr::Track, prm::Params; M::Int = 8prm.N)
    θs = [(j - 1) / M for j in 1:M]
    cd = [centerline(tr, θ) for θ in θs]
    ds = [norm(d[2]) / M for d in cd]
    κ = [cross2(d[2], d[3]) / norm(d[2])^3 for d in cd]
    k, kd = prm.downforce, prm.drag   # grip μg + k v²: corners at v²|κ| = μg + k v²; drag kd v²
    v = [min(prm.vmax, sqrt(prm.μg / max(abs(c) - k, 1e-9))) for c in κ]
    avail(j, amax) = min(amax, sqrt(max(0.0, (prm.μg + k * v[j]^2)^2 - (v[j]^2 * κ[j])^2)))
    for _ in 1:2, j in 1:M                     # forward (drive), twice around for periodicity
        i = mod1(j + 1, M)
        v[i] = min(v[i], sqrt(max(0.0, v[j]^2 + 2(avail(j, min(prm.a_drive, prm.power / v[j])) - kd * v[j]^2) * ds[j])))
    end
    for _ in 1:2, j in M:-1:1                  # backward (brake)
        i = mod1(j + 1, M)
        v[j] = min(v[j], sqrt(v[i]^2 + 2(avail(i, prm.a_brake + k * v[i]^2) + kd * v[i]^2) * ds[j]))
    end
    t = cumsum([0.0; [2ds[j] / (v[j] + v[mod1(j + 1, M)]) for j in 1:M]])
    T = t[end]
    θ = map(1:prm.N) do k                      # invert t(θ) on the uniform time grid
        τ = (k - 1) / prm.N * T
        j = clamp(searchsortedlast(t, τ), 1, M)
        (j - 1 + (τ - t[j]) / (t[j+1] - t[j])) / M
    end
    return θ, T
end

"""
    project(tr, q, near, anywhere) -> θ, n

Track coordinates of the point `q`: the centerline's nearest point (searched within ±30 m of
`near`, or all around if `anywhere`), refined by Newton's method on (c(θ) - q)·c′(θ) = 0.
"""
function project(tr::Track, q::V2, near::Float64, anywhere::Bool; M::Int = round(Int, 4tr.L))
    w = anywhere ? M ÷ 2 : 120
    j = argmin(j -> norm(centerline(tr, mod(near + j / M, 1.0))[1] - q), -w:w)
    θ = mod(near + j / M, 1.0)
    for _ in 1:4
        c, d1, d2 = centerline(tr, θ)
        θ -= dot(c - q, d1) / (dot(d1, d1) + dot(c - q, d2))
    end
    c, d1, _ = centerline(tr, θ)
    return mod(θ, 1.0), dot(q - c, rot(normalize(d1)))
end

"""
    start_along(tr, pts, prm; smooth = 8) -> θ, n

A starting line along the closed path `pts` (say, a minimum-curvature line), for
`NLPPlanner(tr, prm, θ, n)`: timed by the speed profile along the path, its points projected onto
the track, the offsets scaled to fit the track's width, then smoothed (θ's steps and n, a binomial
filter `smooth` times). Unsmoothed, the projection's noise in D₂p would set the start's lap time;
smoothed, a real track's solve takes about half the iterations.
"""
function start_along(tr::Track, pts::Vector{V2}, prm::Params; smooth::Int = 8)
    tp = Track(pts, tr.w; K = length(tr.a), M = 4096, damp = false)
    p = positions(tp, speed_profile(tp, prm)[1], zeros(prm.N))
    c0 = centerline(tr, 0.0)[1]
    q = circshift(p, 1 - argmin(k -> norm(p[k] - c0), eachindex(p)))   # start at the track's θ = 0
    θ, n = zeros(prm.N), zeros(prm.N)
    for k in eachindex(q)
        θ[k], n[k] = project(tr, q[k], k == 1 ? 0.0 : θ[k-1], k == 1)
    end
    n .*= min(1.0, (tr.w / 2 - 0.05) / maximum(abs, n))
    dθ = [mod(θ[mod1(k + 1, end)] - θ[k] + 0.5, 1.0) - 0.5 for k in eachindex(θ)]
    for _ in 1:smooth
        dθ = binomial5(dθ); n = binomial5(n)
    end
    dθ ./= sum(dθ)
    return [0.0; cumsum(dθ)[1:end-1]], n
end
"The periodic binomial filter (1, 4, 6, 4, 1)/16."
binomial5(x::Vector{Float64}) = [(x[mod1(k - 2, end)] + 4x[mod1(k - 1, end)] + 6x[k] + 4x[mod1(k + 1, end)] + x[mod1(k + 2, end)]) / 16 for k in eachindex(x)]

# --- The SCP subproblem, assembled in place on a fixed sparsity pattern ---

"""
A sparse matrix filled from triplets (i, j, v) emitted in the same order every time: the first
time they define the pattern (duplicates add up), later only their values are scattered into it.
"""
mutable struct Assembly
    I::Vector{Int}; J::Vector{Int}; V::Vector{Float64}; t::Int
    M::SparseMatrixCSC{Float64,Int}; map::Vector{Int}
end
Assembly(m, n) = Assembly(Int[], Int[], Float64[], 0, spzeros(m, n), Int[])
function put!(a::Assembly, i::Int, j::Int, v::Float64)
    a.t += 1
    a.t > length(a.V) ? (push!(a.I, i); push!(a.J, j); push!(a.V, v)) : (a.V[a.t] = v)
    return nothing
end
function finish!(a::Assembly)
    if isempty(a.map)
        M = a.M = sparse(a.I, a.J, a.V, size(a.M)...)
        a.map = [M.colptr[j] - 1 + searchsortedfirst(view(M.rowval, M.colptr[j]:M.colptr[j+1]-1), i) for (i, j) in zip(a.I, a.J)]
    else
        nz = fill!(a.M.nzval, 0.0)
        for t in eachindex(a.V); nz[a.map[t]] += a.V[t]; end
    end
    a.t = 0
    return a.M
end

const SETTINGS = Clarabel.Settings(iterative_refinement_enable = false, presolve_enable = false)
const QDLDLKKT = Clarabel.DirectLDLKKTSolver{Float64,Clarabel.QDLDLDirectLDLSolver{Float64}}

"A planner: anything with a track `tr`, a line `θ`, `n`, the squared lap time `s` and `step!`."
abstract type AbstractPlanner end

mutable struct Planner{K} <: AbstractPlanner
    tr::Track; prm::Params
    θ::Vector{Float64}; n::Vector{Float64}; s::Float64
    J0::Float64; s0::Float64
    f::Float64                   # objective of the current iterate
    δu::Float64; δn::Float64     # trust region
    iters::Int; accepted::Int; done::Bool
    # the linearization p_k = c̄_k + gu_k u_k + gn_k n_k, and the subproblem built from it
    c̄::Vector{V2}; gu::Vector{V2}; gn::Vector{V2}
    P::Assembly; A::Assembly; q::Vector{Float64}; b::Vector{Float64}
    solver::Union{Nothing,Clarabel.Solver{Float64,K}}
end

objective(pl::Planner, J, s) = J / (pl.prm.N * pl.J0) + pl.prm.λ * s / pl.s0

function Planner(tr::Track, prm::Params = Params(); kkt::Type{K} = QDLDLKKT) where {K}
    θ, T = speed_profile(tr, prm)
    N = prm.N
    n = zeros(N)
    J, s = exact(positions(tr, θ, n), prm)
    pl = Planner{K}(tr, prm, θ, n, s, J / N, s, 0.0, 0.05tr.L, tr.w / 4, 0, 0, false,
                    zeros(V2, N), zeros(V2, N), zeros(V2, N),
                    Assembly(2N + 1, 2N + 1), Assembly(12N, 2N + 1), zeros(2N + 1), zeros(12N), nothing)
    pl.f = objective(pl, J, s)
    return pl
end

laptime(pl::AbstractPlanner) = sqrt(pl.s)
positions(pl::AbstractPlanner) = positions(pl.tr, pl.θ, pl.n)
"Physical speed at each grid point."
speeds(pl::AbstractPlanner) = speeds(positions(pl), laptime(pl))
speeds(p::AbstractVector{V2}, T) = [norm(d1(p, k)) / T for k in eachindex(p)]   # p on a uniform grid over lap time T

iu(k) = 2k - 1   # x = (u_1, n_1, …, u_N, n_N, σ)
in_(k) = 2k

"""
Assemble the SCP subproblem around the current iterate in Clarabel's form,
min ½x'Px + q'x s.t. b - Ax ∈ ℝ₊^9N × SOC(3)^N. Rows of A, N each: drive, brake, n ≤ w/2, -n ≤ w/2,
θ_k ≤ θ_{k+1}, trust region ±u and ±(n - n̄); then one cone (μg s, (D₂p)_k) per k. θ₁ = 0 is kept
by leaving u₁ out of every row, with cost ½u₁², rather than by an equality.
"""
function assemble!(pl::Planner)
    (; tr, prm, θ, n, s0, c̄, gu, gn, P, A, q, b) = pl
    N, L, iσ = prm.N, tr.L, 2prm.N + 1
    for k in 1:N
        c, dc, ddc = centerline(tr, θ[k])
        t = normalize(dc)
        c̄[k], gn[k] = c, rot(t)
        gu[k] = k == 1 ? zero(V2) : (dc + n[k] * rot((ddc - dot(t, ddc) * t) / norm(dc))) / L
    end
    p̄ = [c̄[k] + n[k] * gn[k] for k in 1:N]
    # row `row` += γ·(D p)_k for the stencil S scaled by sc (γ = sgn sc α c per point); returns its value at x = 0
    function form!(row, k, S, sc, α::V2, sgn)
        val = 0.0
        for (o, c) in S
            j = mod1(k + o, N)
            γ = (sgn * sc * c) * α
            put!(A, row, iu(j), dot(γ, gu[j])); put!(A, row, in_(j), dot(γ, gn[j]))
            val += dot(γ, c̄[j])
        end
        return val
    end
    for k in 1:N, (r, sgn, amax) in ((k, 1.0, prm.a_drive), (N + k, -1.0, prm.a_brake))
        v, a = d1(p̄, k), d2(p̄, k)                      # longitudinal acceleration, linearized: t̄·a + w̄·v
        t = normalize(v)
        b[r] = -(form!(r, k, S2, N^2, t, sgn) + form!(r, k, S1, N, (a - dot(a, t) * t) / norm(v), sgn))
        put!(A, r, iσ, -amax * s0)
    end
    for k in 1:N
        j = mod1(k + 1, N)
        for (r, i, v, bk) in ((2N + k, in_(k), 1.0, tr.w / 2), (3N + k, in_(k), -1.0, tr.w / 2),
                              (5N + k, iu(k), 1.0, pl.δu), (6N + k, iu(k), -1.0, pl.δu),
                              (7N + k, in_(k), 1.0, pl.δn + n[k]), (8N + k, in_(k), -1.0, pl.δn - n[k]))
            put!(A, r, i, i == 1 ? 0.0 : v); b[r] = bk
        end
        put!(A, 4N + k, iu(k), k == 1 ? 0.0 : 1 / L); put!(A, 4N + k, iu(j), j == 1 ? 0.0 : -1 / L)
        b[4N+k] = θ[j] - θ[k] + (k == N)
        r = 9N + 3(k - 1)
        put!(A, r + 1, iσ, -prm.μg * s0); b[r+1] = 0.0
        b[r+2] = -form!(r + 2, k, S2, N^2, V2(1, 0), -1.0)
        b[r+3] = -form!(r + 3, k, S2, N^2, V2(0, 1), -1.0)
    end
    # jerk ‖D₃p‖² / (N J₀): P = w Σ_k J_k'J_k and q = w Σ_k J_k'(D₃c̄)_k, upper triangle of P
    w = 2 / (N * pl.J0)
    fill!(q, 0.0); q[iσ] = prm.λ
    put!(P, 1, 1, 1.0)
    for k in 1:N
        r0 = d3(c̄, k)
        for (o, c) in S3
            j = mod1(k + o, N)
            q[iu(j)] += w * N^3 * c * dot(gu[j], r0); q[in_(j)] += w * N^3 * c * dot(gn[j], r0)
            for (o2, c2) in S3
                j2 = mod1(k + o2, N)
                for (ia, ga) in ((iu(j), gu[j]), (in_(j), gn[j])), (ib, gb) in ((iu(j2), gu[j2]), (in_(j2), gn[j2]))
                    ia <= ib && put!(P, ia, ib, w * N^6 * c * c2 * dot(ga, gb))
                end
            end
        end
    end
    return finish!(P), finish!(A)
end

"Solve the subproblem, reusing the solver (and its KKT pattern and ordering) after the first time."
function solve_subproblem!(pl::Planner{K}) where {K}
    P, A = assemble!(pl)
    s = pl.solver
    if s === nothing
        cones = Clarabel.SupportedCone[Clarabel.NonnegativeConeT(9pl.prm.N); fill(Clarabel.SecondOrderConeT(3), pl.prm.N)]
        s = pl.solver = Clarabel.Solver(P, pl.q, A, pl.b, cones, SETTINGS, K)
    else
        Clarabel.update_P!(s, P.nzval); Clarabel.update_A!(s, A.nzval)
        Clarabel.update_q!(s, pl.q); Clarabel.update_b!(s, pl.b)
    end
    return Clarabel.solve!(s).x
end

"One SCP step: solve the subproblem, then accept or reject it by the ratio test. Returns true if accepted."
function step!(pl::Planner)
    pl.done && return false
    (; prm, tr, c̄, gu, gn) = pl
    N = prm.N
    x = solve_subproblem!(pl)
    plin = [c̄[k] + x[iu(k)] * gu[k] + x[in_(k)] * gn[k] for k in 1:N]
    model = sum(k -> sum(abs2, d3(plin, k)), 1:N) / (N * pl.J0) + prm.λ * x[end]
    pred = pl.f - model
    θ = [pl.θ[k] + x[iu(k)] / tr.L for k in 1:N]
    n = x[2:2:2N]
    J, s = exact(positions(tr, θ, n), prm)
    f = objective(pl, J, s)
    ρ = (pl.f - f) / pred
    pl.iters += 1
    accept = ρ > 0.1 && issorted(θ) && θ[N] <= 1
    if accept
        pl.θ, pl.n, pl.s, pl.f = θ, n, s, f
        pl.accepted += 1
    end
    scale = ρ > 0.75 ? 2.0 : ρ < 0.25 ? 0.5 : 1.0
    pl.δu = min(scale * pl.δu, 0.2tr.L); pl.δn = min(scale * pl.δn, tr.w)
    pl.done = pred < 1e-3 * pl.f || pl.iters >= 50 || pl.δn < 1e-4 * tr.w
    return accept
end

"""
    retarget!(pl, prm)

New parameters (same `N`), replanned from the current line: it stays feasible, since the limits
only rescale time and `s` is recomputed as the smallest feasible value. The objective's
normalization (J0, s0) is kept, so λ means the same before and after.
"""
function retarget!(pl::Planner, prm::Params)
    prm.N == pl.prm.N || throw(ArgumentError("retarget!: N must not change"))
    pl.prm = prm
    J, s = exact(positions(pl.tr, pl.θ, pl.n), prm)
    pl.s, pl.f = s, objective(pl, J, s)
    pl.δu, pl.δn = 0.05pl.tr.L, pl.tr.w / 4
    pl.iters, pl.done = 0, false
    return pl
end

solve!(pl::AbstractPlanner) = (while !pl.done; step!(pl); end; pl)

include("trig.jl")
include("nlp.jl")

end # module
