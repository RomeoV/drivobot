# The SCP

`Planner` (`raceline/src/RaceLine.jl`), the first planner: sequential convex programming. Each
step linearizes the line around the current iterate and solves one **second-order cone program**
with [Clarabel](https://github.com/oxfordcontrol/Clarabel.jl).

## One step

The variables are x = (u₁, n₁, …, u_N, n_N, σ), with uₖ = L Δθₖ (metres of progress). Positions
are affine in n and linearized in θ, p ≈ c̄ + g_u u + g_n n, so jerk is a convex quadratic:

```math
\begin{aligned}
\min_x\quad & \frac{\lVert D_3 p\rVert^2}{N J_0} + \lambda\,\sigma \\
\text{s.t.}\quad & \lVert (D_2 p)_k\rVert \le \mu g\, s_0\sigma && \text{(a second-order cone)} \\
& -a_\text{brake}\, s_0\sigma \le \bar t_k\cdot(D_2 p)_k + \bar w_k \cdot (D_1 p)_k \le a_\text{drive}\, s_0\sigma && \text{(linearized)} \\
& |n_k| \le w/2,\quad \theta_k \le \theta_{k+1},\quad |u - \bar u| \le \delta_u,\ |n - \bar n| \le \delta_n && \text{(trust region)}
\end{aligned}
```

A **ratio test** on the exact objective (with s recomputed as the smallest feasible value for the
new line) accepts or rejects the step and grows or shrinks the trust region. So every accepted
iterate is feasible, and the objective only goes down.

```@example scp
using RaceLine, StaticArrays
const V2 = SVector{2,Float64}
pts = V2[(0, 0), (60, -10), (120, 0), (150, 40), (130, 90), (80, 80), (50, 110), (10, 130), (-40, 110), (-50, 60), (-30, 20)]
tr = Track(pts, 8.0; K = 4)
sc = solve!(Planner(tr, Params(λ = 10.0)))
(lap = round(laptime(sc), digits = 2), steps = sc.iters, accepted = sc.accepted)
```

## The KKT system

Every SOCP iteration factorizes a KKT system. The racing-line subproblem has a structure: the
variables form a periodic chain (the stencils couple neighbours), and only σ couples to all.
`BandedKKT` exploits it: a banded factorization plus one dense "arrow" row, instead of a general
sparse LDLᵀ. The same steps, the same line (lap times in seconds):

```@example scp
banded = solve!(Planner(tr, Params(λ = 10.0); kkt = BandedKKT{Float64}))
laptime(banded) - laptime(sc)
```

## SCP vs NLP

The SCP solves an approximation, many times; the NLP solves the exact problem once. At the same
tolerance (1e-3) both end within 0.2% of each other on the SCP's own objective:

```@example scp
nl = NLPPlanner(tr, Params(λ = 10.0)); RaceLine.step!(nl)
f(pl) = RaceLine.objective(sc, RaceLine.exact(positions(pl), Params(λ = 10.0))...)
(SCP = f(sc), NLP = f(nl), NLP_iterations = nl.iters)
```

The app uses the NLP: it's faster, it handles nonconvex objectives (curvature, energy) directly,
and with parameters, a replan is a warm-started re-solve.
