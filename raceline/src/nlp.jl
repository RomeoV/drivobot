# The racing line as one nonlinear program, modeled in ExaModels and solved by MadNLP (LDLFactorizations).
# Unlike the SCP (RaceLine.jl), the centerline, the normal offset, the finite differences and
# the nonconvex limits are written down as they are; the solver sees the exact problem.

"""
    raceline_model(tr, prm, θ0, n0, s0)

The fastest line, regularized, started from the line (θ0, n0): the objective is λ s/s0 (s = T²) plus
one regularizer R/R₀, R₀ its value on the starting line (so it starts at 1), chosen by
`prm.objective` (see `OBJECTIVES`):
- `:jerk`: Σ‖D₃p‖² (the SCP's objective); `:acceleration`: Σ‖D₂p‖²
- `:curvature`: ∫κ² ds, the autonomous racers' minimum-curvature line (TUM, Heilmeier et al. 2019)
- `:energy`: ∫ max(0, traction power) dt, the work the motor does against inertia and drag.
The objective, the limits and λ are parameters: `retarget!` changes any of them.
"""
function raceline_model(tr::Track, prm::Params, θ0, n0, s0)
    N, K = prm.N, length(tr.a)
    p0 = positions(tr, θ0, n0)
    σ0 = exact(p0, prm)[2] / s0
    ε = SMOOTHING * sum(k -> abs(traction(d1(p0, k)..., d2(p0, k)...)), 1:N) / N   # of max(0, power)
    R0 = mapreduce(.+, 1:N) do k   # the regularizers on the starting line: each starts at 1 (the SCP's J/(N J₀))
        v, a = d1(p0, k), d2(p0, k)
        (sum(abs2, d3(p0, k)), sum(abs2, a), curvature2(v..., a...), positive(traction(v..., a...), ε) / σ0)
    end
    cd = [centerline(tr, θ) for θ in θ0]
    c = ExaCore(concrete = Val(true))
    c, θ = add_var(c, N; start = θ0, lvar = [k == 1 ? 0.0 : -Inf for k in 1:N], uvar = [k == 1 ? 0.0 : Inf for k in 1:N])
    c, n = add_var(c, N; start = n0, lvar = -tr.w / 2, uvar = tr.w / 2)
    c, σ = add_var(c, 1; start = [σ0], lvar = 1e-3)           # s = T² = s0 σ
    c, P = add_par(c, limits(prm))                            # replanning sets these, see retarget!
    c, cx = add_var(c, N; start = [d[1][1] for d in cd]); c, cy = add_var(c, N; start = [d[1][2] for d in cd])
    c, tx = add_var(c, N; start = [d[2][1] for d in cd]); c, ty = add_var(c, N; start = [d[2][2] for d in cd])
    c, px = add_var(c, N; start = [q[1] for q in p0]);    c, py = add_var(c, N; start = [q[2] for q in p0])
    # the centerline c(θ) and its tangent c'(θ): Fourier sums, one harmonic per term, each in phase
    # form (a cos ωθ + b sin ωθ = R cos(ωθ - φ)): one sin or cos per term instead of two; fast ones (trig.jl)
    h = [(k, ω, hypot(tr.a[j][1], tr.b[j][1]), atan(tr.b[j][1], tr.a[j][1]), hypot(tr.a[j][2], tr.b[j][2]), atan(tr.b[j][2], tr.a[j][2]))
         for k in 1:N for j in 1:K for ω in (2π * j,)]
    c, ccx = add_con(c, cx[k] - tr.a0[1] for k in 1:N); c, ccy = add_con(c, cy[k] - tr.a0[2] for k in 1:N)
    c, ctx = add_con(c, tx[k] for k in 1:N);             c, cty = add_con(c, ty[k] for k in 1:N)
    c, _ = add_con!(c, ccx, k => -Rx * fcos(ω * θ[k] - φx) for (k, ω, Rx, φx, Ry, φy) in h)
    c, _ = add_con!(c, ccy, k => -Ry * fcos(ω * θ[k] - φy) for (k, ω, Rx, φx, Ry, φy) in h)
    c, _ = add_con!(c, ctx, k => ω * Rx * fsin(ω * θ[k] - φx) for (k, ω, Rx, φx, Ry, φy) in h)
    c, _ = add_con!(c, cty, k => ω * Ry * fsin(ω * θ[k] - φy) for (k, ω, Rx, φx, Ry, φy) in h)
    # positions p = c + n N, N the unit normal
    c, _ = add_con(c, px[k] - cx[k] + n[k] * ty[k] / sqrt(tx[k]^2 + ty[k]^2) for k in 1:N)
    c, _ = add_con(c, py[k] - cy[k] - n[k] * tx[k] / sqrt(tx[k]^2 + ty[k]^2) for k in 1:N)
    # periodic central differences: velocity, acceleration, jerk (per unit normalized time)
    nb = [(k, mod1(k - 2, N), mod1(k - 1, N), mod1(k + 1, N), mod1(k + 2, N)) for k in 1:N]
    vx(m, p) = N / 2 * (px[p] - px[m]); vy(m, p) = N / 2 * (py[p] - py[m])
    ax(m, k, p) = N^2 * (px[m] - 2px[k] + px[p]); ay(m, k, p) = N^2 * (py[m] - 2py[k] + py[p])
    s = s0 * σ[1]
    # The tyres' force f = a + kd‖v‖v (per unit mass): the acceleration plus drag (kd = drag, P[12]).
    # grip: ‖f‖ ≤ μg s + k‖v‖²;  drive/brake: -(a_brake s + k‖v‖²) ≤ f·v/‖v‖ ≤ a_drive s  (k = downforce, P[10]);
    # power: f·v ≤ (P/m) s^{3/2}  (P[11] = m/P, 0 for none)
    v2(m, p) = vx(m, p)^2 + vy(m, p)^2
    df(m, p) = P[10] * v2(m, p) / s0
    fx(m, k, p) = ax(m, k, p) + P[12] * sqrt(v2(m, p)) * vx(m, p); fy(m, k, p) = ay(m, k, p) + P[12] * sqrt(v2(m, p)) * vy(m, p)
    c, _ = add_con(c, (fx(m, k, p)^2 + fy(m, k, p)^2) / (P[1] * s0)^2 - (σ[1] + df(m, p) / P[1])^2 for (k, m2, m, p, p2) in nb; lcon = -Inf, ucon = 0.0)
    fv(k, m, p) = vx(m, p) * ax(m, k, p) + vy(m, p) * ay(m, k, p) + P[12] * v2(m, p)^1.5   # f·v
    g(k, m, p) = fv(k, m, p) / sqrt(v2(m, p))
    c, _ = add_con(c, g(k, m, p) / s0 - P[2] * σ[1] for (k, m2, m, p, p2) in nb; lcon = -Inf, ucon = 0.0)
    c, _ = add_con(c, -g(k, m, p) / s0 - P[3] * σ[1] - df(m, p) for (k, m2, m, p, p2) in nb; lcon = -Inf, ucon = 0.0)
    c, _ = add_con(c, P[11] * fv(k, m, p) / s0^1.5 - σ[1]^1.5 for (k, m2, m, p, p2) in nb; lcon = -Inf, ucon = 0.0)
    # top speed: ‖v‖ ≤ vmax T, i.e. ‖v‖² ≤ vmax² s (P[9] = 1/vmax², 0 for none)
    c, _ = add_con(c, P[9] * (vx(m, p)^2 + vy(m, p)^2) / s0 - σ[1] for (k, m2, m, p, p2) in nb; lcon = -Inf, ucon = 0.0)
    # progress only forward, around once
    c, _ = add_con(c, θ[q] - θ[k] + w for (k, q, w) in [(k, mod1(k + 1, N), Float64(k == N)) for k in 1:N]; lcon = 0.0, ucon = Inf)
    # the regularizers, weighted by P[5:8] (one-hot: the objective), each R/R₀, + λ σ
    j3(q, m2, m, p, p2) = N^3 * (-0.5q[m2] + q[m] - q[p] + 0.5q[p2])
    c, _ = add_obj(c, P[5] * (j3(px, m2, m, p, p2)^2 + j3(py, m2, m, p, p2)^2) / R0[1] for (k, m2, m, p, p2) in nb)
    c, _ = add_obj(c, P[6] * (ax(m, k, p)^2 + ay(m, k, p)^2) / R0[2] for (k, m2, m, p, p2) in nb)
    c, _ = add_obj(c, P[7] * curvature2(vx(m, p), vy(m, p), ax(m, k, p), ay(m, k, p)) / R0[3] for (k, m2, m, p, p2) in nb)
    c, _ = add_obj(c, P[8] * positive(traction(vx(m, p), vy(m, p), ax(m, k, p), ay(m, k, p)), ε) / (R0[4] * σ[1]) for (k, m2, m, p, p2) in nb)
    c, _ = add_obj(c, P[4] * σ[1] for _ in 1:1)
    return ExaModel(c), (; θ, n, σ, P)
end

"The regularizers an objective can weigh against lap time (`Params.objective`), one at a time."
const OBJECTIVES = (:jerk, :acceleration, :curvature, :energy)

# Per sample, in normalized time (τ = t/T: v/T and a/T² are the physical ones), written once for the
# model's expressions and for numbers (R₀):
"κ² |v|: summed, ∫κ² ds (times N); independent of T."
curvature2(vx, vy, ax, ay) = (vx * ay - vy * ax)^2 / (vx^2 + vy^2)^2.5
"""
Traction power per unit mass, v·a + c_d|v|³ (c_d = ρC_dA/2m), times T³; `positive` of it, summed
and divided by s = T², is ∫max(0, power) dt (times N): the work the motor does, braking is free.
"""
traction(vx, vy, ax, ay) = vx * ax + vy * ay + DRAG * (vx^2 + vy^2)^1.5
const DRAG = 1e-3   # 1/m: a racing car's ρC_dA/2m (≈ 1.2 · 1.5 m² / (2 · 800 kg)); ~1/4 of the work
"max(0, x), smooth: (x + √(x² + ε²))/2 (algebraic, unlike softplus)."
positive(x, ε) = (x + sqrt(x^2 + ε^2)) / 2
const SMOOTHING = 0.1   # ε, relative to the starting line's mean |power|
limits(prm::Params) = [prm.μg, prm.a_drive, prm.a_brake, prm.λ, (Float64(prm.objective === o) for o in OBJECTIVES)..., 1 / prm.vmax^2, prm.downforce, 1 / prm.power, prm.drag]

# The SCP stops when its predicted decrease is below 1e-3 of the objective; at the same tolerance
# the NLP ends within 0.2% of the optimal objective, in ~20% fewer iterations than at 1e-6.
# (1e-2 is too loose: it can stop far from the optimum.)
const TOL = 1e-3
# A solve still going after this many iterations has failed (the page's must end).
const MAX_ITER = 300

slice(x, v) = view(x, v.offset+1:v.offset+v.length)   # an ExaModels variable's entries in x

"""
    Progress(f, v, s0)

MadNLP's callback at each iterate: `f(θ, n, s)` with the iterate's line; returning `false` stops
the solve (an interruption: `step!` continues from there).
"""
struct Progress{F,V} <: MadNLP.AbstractUserCallback
    f::F; v::V; s0::Float64
    x::Vector{Float64}   # the iterate, all of the model's variables
end
function (p::Progress)(solver, _)
    MadNLP.unpack_x!(p.x, MadNLP.get_cb(solver), MadNLP.variable(MadNLP.get_x(solver)))
    return p.f(slice(p.x, p.v.θ), slice(p.x, p.v.n), p.s0 * p.x[p.v.σ.offset+1])::Bool
end

"MadNLP with sparse callbacks and KKT system, LDLFactorizations (pure Julia), every type fixed at compile time (for --trim)."
function nlp_solver(m, callback = MadNLP.NoUserCallback(); tol = TOL, max_iter = MAX_ITER, print_level = MadNLP.ERROR)
    M = MadNLP
    barrier = M.MonotoneUpdate(tol, 10.0)
    opt = M.MadNLPOptions{Float64}(; tol, max_iter, callback = M.SparseCallback, kkt_system = M.SparseKKTSystem,
                                   linear_solver = M.LDLSolver, print_level = print_level, barrier = barrier,
                                   blas_num_threads = 0)   # no BLAS: none is used
    options = (interior_point = opt, linear_solver = M.LDLFactorizationsOptions(),
               iterative_refinement = M.default_options(M.RichardsonIterator, tol),
               logger = M.MadNLPLogger(print_level = print_level, file_print_level = print_level),
               intermediate_callback = callback)
    return M.MadNLPSolver(m, options, M.SparseCallback, M.SparseKKTSystem, M.LDLSolver, M.RichardsonIterator,
                          M.InertiaAuto, M.ExactHessian, M.MakeParameter, M.EnforceEquality; barrier)
end


"""
    NLPPlanner(tr, prm)

The planner interface of `Planner`, on the NLP: one `step!` is one full MadNLP solve. The model and
the solver are kept: `retarget!` sets the model's parameters, and the next solve starts from the
last one's primal and dual point with a small barrier parameter, so replanning after a small change
takes a few iterations.
"""
mutable struct NLPPlanner{M,V,S} <: AbstractPlanner
    tr::Track; prm::Params
    θ::Vector{Float64}; n::Vector{Float64}; s::Float64
    J0::Float64; s0::Float64
    iters::Int; done::Bool
    m::M; v::V; solver::S
end

const MU_WARM = 1e-4   # the barrier parameter a warm-started solve starts from

NLPPlanner(tr::Track, prm::Params = Params(); progress::F = (θ, n, s) -> true) where {F} =
    NLPPlanner(tr, prm, speed_profile(tr, prm)[1], zeros(prm.N); progress)
"Started from the line (θ, n) instead (see `start_along`)."
function NLPPlanner(tr::Track, prm::Params, θ::Vector{Float64}, n::Vector{Float64}; progress::F = (θ, n, s) -> true) where {F}   # F: specialize on it
    p = positions(tr, θ, n)
    J, s = exact(p, prm)
    m, v = raceline_model(tr, prm, θ, n, s)
    solver = nlp_solver(m, Progress(progress, v, s, zeros(m.meta.nvar)))
    return NLPPlanner(tr, prm, θ, n, s, J / prm.N, s, 0, false, m, v, solver)
end

"""
One solve. Returns true if it converged. Interrupted (`progress` returned false), it keeps the
iterate, and the next `step!` continues from it; failed, it keeps the last good line, and the
next starts cold from there.
"""
function step!(pl::NLPPlanner)
    pl.done && return false
    sv = pl.solver
    k0 = sv.cnt.k                     # MadNLP counts on across re-solves
    sv.opt.max_iter = k0 + MAX_ITER   # (so the cap is per solve)
    r = MadNLP.solve!(sv)
    pl.iters += r.iter - k0
    interrupted = r.status == MadNLP.USER_REQUESTED_STOP
    if !interrupted && !(r.status in (MadNLP.SOLVE_SUCCEEDED, MadNLP.SOLVED_TO_ACCEPTABLE_LEVEL))
        sv.status = MadNLP.INITIAL    # cold: from the model's start, the last good line
        sv.barrier.mu_init = 0.1
        pl.done = true
        return false
    end
    pl.θ, pl.n = solution(r, pl.v.θ), solution(r, pl.v.n)
    pl.s = pl.s0 * solution(r, pl.v.σ)[1]
    copyto!(pl.m.meta.x0, r.solution) # the next solve starts here
    sv.barrier.mu_init = interrupted ? max(MU_WARM, MadNLP.get_mu(sv)) : MU_WARM
    pl.done = !interrupted
    return !interrupted
end

function retarget!(pl::NLPPlanner, prm::Params)
    prm.N == pl.prm.N || throw(ArgumentError("retarget!: N must not change"))
    pl.prm = prm
    set_value!(pl.m, pl.v.P, limits(prm))
    pl.s = exact(positions(pl.tr, pl.θ, pl.n), prm)[2]
    pl.iters, pl.done = 0, false
    return pl
end
