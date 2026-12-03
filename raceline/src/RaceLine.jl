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

export Track, Params, Planner, step!, solve!, positions, speeds, laptime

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
    Track(pts, w; K = 12)

Fit K harmonics to the closed polyline `pts`. Resampled uniformly, the least-squares fit is the
truncated DFT; Lanczos σ-factors damp the ringing at sharp corners.
"""
function Track(pts::Vector{V2}, w::Float64; K::Int = 12, M::Int = 256)
    q = resample(pts, M)
    φ = [(j - 1) / M for j in 1:M]
    σ(k) = k == 0 ? 1.0 : sin(π * k / (K + 1)) / (π * k / (K + 1))
    a = [σ(k) * 2 / M * sum(q[j] * cos(2π * k * φ[j]) for j in 1:M) for k in 1:K]
    b = [σ(k) * 2 / M * sum(q[j] * sin(2π * k * φ[j]) for j in 1:M) for k in 1:K]
    tr = Track(sum(q) / M, a, b, w, 0.0)
    L = sum(norm(centerline(tr, (j - 1) / 1000)[2]) for j in 1:1000) / 1000
    return Track(tr.a0, a, b, w, L)
end

# --- Problem data ---

Base.@kwdef struct Params
    N::Int = 100
    μg::Float64 = 9.81
    a_drive::Float64 = 4.0
    a_brake::Float64 = 8.0
    vmax::Float64 = Inf        # only used by the initial speed profile
    λ::Float64 = 1.0
end

"Positions p_k = c(θ_k) + n_k N(θ_k)."
positions(tr::Track, θ, n) = [(cd = centerline(tr, θ[k]); cd[1] + n[k] * rot(normalize(cd[2]))) for k in eachindex(θ)]

# periodic central differences with spacing 1/N
d1(p, k) = (p[mod1(k + 1, end)] - p[mod1(k - 1, end)]) * (length(p) / 2)
d2(p, k) = (p[mod1(k + 1, end)] - 2p[k] + p[mod1(k - 1, end)]) * length(p)^2
d3(p, k) = (p[mod1(k + 2, end)] - 2p[mod1(k + 1, end)] + 2p[mod1(k - 1, end)] - p[mod1(k - 2, end)]) * (length(p)^3 / 2)
"The same differences as sparse matrices acting on stacked 2D points."
function dmats(N)
    circ(st) = sparse([mod1(k, N) for k in 1:N for _ in st], [mod1(k + o, N) for k in 1:N for (o, _) in st],
                      Float64[c for _ in 1:N for (_, c) in st], N, N)
    I2 = sparse(1.0I, 2, 2)
    (kron(circ(((-1, -N / 2), (1, N / 2))), I2), kron(circ(((-1, 1.0N^2), (0, -2.0N^2), (1, 1.0N^2))), I2),
     kron(circ(((-2, -N^3 / 2), (-1, 1.0N^3), (1, -1.0N^3), (2, N^3 / 2))), I2))
end

"Longitudinal (along-velocity) acceleration v·a/‖v‖."
glong(v::V2, a::V2) = dot(v, a) / norm(v)

"Normalized jerk Σ‖D₃p‖² and the smallest feasible s = T² for positions p."
function exact(p::Vector{V2}, prm::Params)
    J, s = 0.0, 0.0
    for k in eachindex(p)
        v, a = d1(p, k), d2(p, k)
        g = glong(v, a)
        J += sum(abs2, d3(p, k))
        s = max(s, norm(a) / prm.μg, g / prm.a_drive, -g / prm.a_brake)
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
    v = [min(prm.vmax, sqrt(prm.μg / max(abs(k), 1e-9))) for k in κ]
    avail(j, amax) = min(amax, sqrt(max(0.0, prm.μg^2 - (v[j]^2 * κ[j])^2)))
    for _ in 1:2, j in 1:M                     # forward (drive), twice around for periodicity
        i = mod1(j + 1, M)
        v[i] = min(v[i], sqrt(v[j]^2 + 2avail(j, prm.a_drive) * ds[j]))
    end
    for _ in 1:2, j in M:-1:1                  # backward (brake)
        i = mod1(j + 1, M)
        v[j] = min(v[j], sqrt(v[i]^2 + 2avail(i, prm.a_brake) * ds[j]))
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

# --- SCP ---

mutable struct Planner
    tr::Track; prm::Params
    θ::Vector{Float64}; n::Vector{Float64}; s::Float64
    J0::Float64; s0::Float64
    f::Float64                   # objective of the current iterate
    δu::Float64; δn::Float64     # trust region
    iters::Int; accepted::Int; done::Bool
    D::NTuple{3,SparseMatrixCSC{Float64,Int}}
end

objective(pl::Planner, J, s) = J / (pl.prm.N * pl.J0) + pl.prm.λ * s / pl.s0

function Planner(tr::Track, prm::Params = Params())
    θ, T = speed_profile(tr, prm)
    n = zeros(prm.N)
    J, s = exact(positions(tr, θ, n), prm)
    pl = Planner(tr, prm, θ, n, s, J / prm.N, s, 0.0, 0.05tr.L, tr.w / 4, 0, 0, false, dmats(prm.N))
    pl.f = objective(pl, J, s)
    return pl
end

laptime(pl::Planner) = sqrt(pl.s)
positions(pl::Planner) = positions(pl.tr, pl.θ, pl.n)
"Physical speed at each grid point."
speeds(pl::Planner) = (p = positions(pl); [norm(d1(p, k)) / laptime(pl) for k in eachindex(p)])

"The SCP subproblem around the current iterate, in Clarabel's form: min ½x'Px + q'x, b - Ax ∈ K."
function subproblem(pl::Planner)
    (; tr, prm, θ, n, s0, J0) = pl
    N, L, nx, iσ = prm.N, tr.L, 2prm.N + 1, 2prm.N + 1
    D1, D2, D3 = pl.D
    cbar, G = zeros(2N), spzeros(2N, nx)          # p = cbar + G x  (stacked 2D points)
    for k in 1:N
        c, dc, ddc = centerline(tr, θ[k])
        t = normalize(dc)
        Nk, dNk = rot(t), rot((ddc - dot(t, ddc) * t) / norm(dc))
        cbar[2k-1:2k] = c
        G[2k-1:2k, 2k-1] = (dc + n[k] * dNk) / L
        G[2k-1:2k, 2k] = Nk
    end
    D1c, D2c, D3c = D1 * cbar, D2 * cbar, D3 * cbar
    D1G, D2G, D3G = D1 * G, D2 * G, D3 * G
    w = 2 / (N * J0)
    P = w * (D3G' * D3G)
    q = w * (D3G' * D3c); q[iσ] += prm.λ
    # linearized longitudinal acceleration t̄·a + (ā⊥/‖v̄‖)·v, at the current iterate
    xbar = zeros(nx); xbar[2:2:2N] = n
    pbar = cbar + G * xbar
    D1p, D2p = D1 * pbar, D2 * pbar
    Tt, Wv = spzeros(N, 2N), spzeros(N, 2N)
    for k in 1:N
        v̄, ā = V2(D1p[2k-1], D1p[2k]), V2(D2p[2k-1], D2p[2k])
        t = normalize(v̄)
        Tt[k, 2k-1:2k] = t
        Wv[k, 2k-1:2k] = (ā - dot(ā, t) * t) / norm(v̄)
    end
    gA, gb = Tt * D2G + Wv * D1G, Tt * D2c + Wv * D1c
    sel(cols, c = 1.0) = sparse(1:N, cols, fill(c, N), N, nx)   # row k: c x[cols[k]]
    Eu, En = sel(1:2:2N), sel(2:2:2N)
    Eu1 = sel([3:2:2N; 1])                            # u_{k+1}
    Σ(c) = sel(fill(iσ, N), c)                        # c σ in every row
    dθ = [θ[mod1(k + 1, N)] - θ[k] + (k == N) for k in 1:N]
    socA = -[Σ(prm.μg * s0); D2G]                     # rows (σ_k; a_k), reordered per cone below
    socb = [zeros(N); D2c]
    perm = vec([r == 0 ? k : N + 2(k - 1) + r for r in 0:2, k in 1:N])
    # (folds over one element type: a long literal vcat dispatches dynamically under --trim)
    A = foldl(vcat, [sparse([1], [1], [1.0], 1, nx), gA - Σ(prm.a_drive * s0), -gA - Σ(prm.a_brake * s0),
                      En, -En, (Eu - Eu1) / L, Eu, -Eu, En, -En, socA[perm, :]])
    b = reduce(vcat, [[0.0], -gb, gb, fill(tr.w / 2, 2N), dθ, fill(pl.δu, 2N), pl.δn .+ n, pl.δn .- n, socb[perm]])
    cones = Clarabel.SupportedCone[Clarabel.ZeroConeT(1); Clarabel.NonnegativeConeT(9N); fill(Clarabel.SecondOrderConeT(3), N)]
    return P, q, A, b, cones, D3G, D3c
end

const SETTINGS = Clarabel.Settings(iterative_refinement_enable = false, presolve_enable = false)

"One SCP step: solve the subproblem, then accept or reject it by the ratio test. Returns true if accepted."
function step!(pl::Planner; settings = SETTINGS)
    pl.done && return false
    (; prm, tr) = pl
    N = prm.N
    P, q, A, b, cones, D3G, D3c = subproblem(pl)
    sol = Clarabel.solve!(Clarabel.Solver(P, q, A, b, cones, settings))
    x = sol.x
    model = sum(abs2, D3G * x + D3c) / (N * pl.J0) + prm.λ * x[end]
    pred = pl.f - model
    θ = pl.θ .+ x[1:2:2N] ./ tr.L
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

solve!(pl::Planner) = (while !pl.done; step!(pl); end; pl)

end # module
