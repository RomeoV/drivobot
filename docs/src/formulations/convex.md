# Convex vs NLP

Clarabel is a conic interior-point solver: give it a convex problem (linear, quadratic,
second-order cones, ...) and it returns the **global** optimum, with a certificate, or a proof of
infeasibility. MadNLP is a nonlinear interior-point solver: any smooth problem, but only a **local**
optimum, and no certificate.

The racing line isn't convex: p = c(θ) + n N̂(θ) is nonlinear in θ, and the drive/brake limit
divides by ‖v‖. So a convex solver needs **sequential convex programming**: linearize, solve,
check, repeat ([The SCP](@ref)).

| | Clarabel (SCP) | MadNLP (NLP) |
|---|---|---|
| problem | convex SOCP per step, approximating the real one | the real one |
| optimum | global, of each approximation | local, of the real problem |
| nonconvex objectives (curvature, energy) | each needs its own convexification | written as they are |
| feasibility | every accepted step is feasible (ratio test) | only at convergence; iterates can violate limits |
| robustness | very: cones, certificates, no tuning | depends on the start, scaling and smoothing |
| warm start | hard for interior points: each SOCP starts cold | primal-dual, with a small barrier parameter |
| cost | SCP steps × IPM iterations each | one IPM run |

![](../assets/convergence.png)

Per *step*, the SCP converges faster, but each of its steps is a whole SOCP solve (its own
interior-point iterations), and the NLP's are single Newton steps. In time:

```@example convex
using RaceLine, StaticArrays
const V2 = SVector{2,Float64}
pts = V2[(0, 0), (60, -10), (120, 0), (150, 40), (130, 90), (80, 80), (50, 110), (10, 130), (-40, 110), (-50, 60), (-30, 20)]
tr, prm = Track(pts, 8.0; K = 4), Params(λ = 10.0)
solve!(Planner(tr, prm)); (nl = NLPPlanner(tr, prm); RaceLine.step!(nl))   # compile both
sc_t = @elapsed sc = solve!(Planner(tr, prm))
nl_t = @elapsed (nl = NLPPlanner(tr, prm); RaceLine.step!(nl))
(SCP = (ms = round(1000sc_t, digits = 1), steps = sc.iters, lap = round(laptime(sc), digits = 2)),
 NLP = (ms = round(1000nl_t, digits = 1), iterations = nl.iters, lap = round(laptime(nl), digits = 2)))
```

## When convex is the right choice

- **Certifiable** answers: safety-critical planning, where "no feasible line" must be proven.
- **Convex subproblems by construction**: minimum curvature in the lateral offsets (with a fixed
  path parametrization) is a QP; autonomous racing stacks solve exactly that, then a speed profile.
- **Embedded, fixed-time** control: MPC with a convex model, where the solve time must be bounded.

Here, the nonconvexity is the point (the line *and* the speed are optimized jointly), the answer is
redrawn every frame, and a good local optimum near the last one is what a replan should find.
