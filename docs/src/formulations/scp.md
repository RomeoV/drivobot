# The SCP

[The NLP](@ref) ends with a smooth, nonconvex problem. Most of it is convex: the grip cone, the
jerk objective, and the linear progress and track bounds. Three pieces are not: the map from
track coordinates to positions, the drive and brake ratio, and the curvature and energy
regularizers. **Sequential convex programming** keeps the convex pieces exactly and linearizes
the others around the current line. It solves the resulting convex problem inside a trust
region, then repeats from the new line. `Planner`
(`raceline/src/RaceLine.jl`) does this. Each step is one **second-order cone program**, solved
with [Clarabel](https://github.com/oxfordcontrol/Clarabel.jl).

## From the NLP to a convex step

Let ``(\bar\theta, \bar n)`` be the current line, with ``\bar p_k = c(\bar\theta_k) + \bar n_k \hat N(\bar\theta_k)``.

**Variables.** The step uses ``x = (u_1, n_1, \dots, u_N, n_N, \sigma)``. Here
``u_k = L(\theta_k - \bar\theta_k)`` is the change in progress, in metres like ``n``, so the
two are scaled alike. The offsets ``n_k`` are the new ones.

**Positions, linearized.** In ``n``, at fixed ``\theta``, positions are already affine. In
``\theta`` they are linearized:

```math
p_k \approx \bar c_k + g_{u,k}\, u_k + g_{n,k}\, n_k, \qquad
\bar c_k = c(\bar\theta_k),\quad g_{n,k} = \hat N(\bar\theta_k),\quad
g_{u,k} = \frac{1}{L}\,\frac{\partial p}{\partial\theta}\Big|_{\bar\theta_k, \bar n_k}
```

Now every ``D_r p_k`` is affine in ``x``. That makes the remaining pieces fall into place:

- **Grip stays exact.** ``\lVert D_2 p_k\rVert \le \mu g\, s_0 \sigma`` is a second-order cone
  of an affine function of ``x``, so it is still a cone constraint [BoydVandenberghe2004](@cite) (§4.4.2).
- **Jerk stays exact.** ``\sum_k \lVert D_3 p_k\rVert^2`` is a convex quadratic in ``x``. The
  other regularizers are not convex, so the SCP supports jerk only.
- **Drive and brake are linearized.** ``g(v, a) = v\cdot a/\lVert v\rVert`` is homogeneous of
  degree 1 in ``(v, a)``. So its linearization at ``(\bar v, \bar a)`` has no constant term:
  ```math
  g(v, a) \approx \bar t\cdot a + \bar w \cdot v, \qquad
  \bar t = \frac{\bar v}{\lVert \bar v\rVert}, \quad
  \bar w = \frac{\bar a - (\bar a\cdot\bar t)\,\bar t}{\lVert \bar v\rVert}
  ```
  Here ``v = D_1p_k`` and ``a = D_2p_k``, both affine in ``x``.
- **The rest is unchanged.** ``|n_k| \le w/2`` and ``\theta_k \le \theta_{k+1}`` are linear, as
  before. ``\theta_1 = 0`` holds by leaving ``u_1`` out of every constraint.

## One step

```math
\begin{aligned}
\min_x\quad & \frac{\lVert D_3 p\rVert^2}{N J_0} + \lambda\,\sigma \\
\text{s.t.}\quad & \lVert D_2 p_k\rVert \le \mu g\, s_0\sigma && \text{(a second-order cone)} \\
& -a_\text{brake}\, s_0\sigma \le \bar t_k\cdot D_2 p_k + \bar w_k \cdot D_1 p_k \le a_\text{drive}\, s_0\sigma && \text{(linearized)} \\
& |n_k| \le w/2,\quad \theta_k \le \theta_{k+1} && \text{(exact)} \\
& |u_k| \le \delta_u,\quad |n_k - \bar n_k| \le \delta_n && \text{(trust region)}
\end{aligned}
```

The linearization is only good near ``\bar p``, so the step is confined to a trust region.
A **ratio test** then compares the decrease the convex model predicted with the actual decrease
of the exact objective. The actual objective is evaluated on the new line's true positions,
with ``s`` recomputed as the smallest value that satisfies the exact limits. The step is
accepted if ``\rho > 0.1`` and progress stays monotone. The region doubles if
``\rho > 0.75`` and halves if ``\rho < 0.25``. Since ``s`` is recomputed, every accepted
iterate is feasible for the true problem, and the objective only goes down. The SCP stops when
the predicted decrease is below 10⁻³ of the objective.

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

## References

```@bibliography
Pages = ["scp.md"]
Canonical = false
```
