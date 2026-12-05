# The NLP

*The fastest line around a drawn track, as one nonlinear program.*

Given a closed track, we want the line a car should drive: the fastest one, within the track's
width, the tyres' grip and the engine's and brakes' limits, and, as a matter of taste, smooth or
economical. This page states the problem, chooses a representation for it, writes each constraint
in that representation and asks which parts are convex. It ends with the formulation that
`NLPPlanner` (`raceline/src/nlp.jl`) hands to an interior-point solver. [The SCP](@ref) starts
from the same formulation and turns it into a sequence of convex problems.

## 1. The problem

The track is a closed centerline, given as a Fourier series that can be evaluated (with its
derivatives) anywhere, and a width. A line is a closed path around the track with a speed along
it. We look for the line that

1. **stays on the track**: never more than half the width from the centerline;
2. **respects grip**: the tyres transmit at most ``\mu g`` of acceleration in any direction
   (the friction circle), so in particular the lateral acceleration in a corner is bounded;
3. **respects drive and brake**: along the direction of travel, acceleration is at most
   ``a_\text{drive}`` and deceleration at most ``a_\text{brake}``, usually both below ``\mu g``;
4. **is periodic**: one lap ends where and how the next begins;
5. and minimizes the **lap time**, traded off against a **regularizer**: jerk, acceleration,
   curvature, or the energy the motor spends ([Objectives](@ref)).

Bounded forces already make the line smooth: bounded acceleration makes the velocity Lipschitz,
so the path is ``C^1``, and its curvature is bounded at speed, since the lateral acceleration is
``\kappa \lVert v\rVert^2 \le \mu g``. The regularizer chooses *among* fast lines, and makes the
problem better conditioned.

What makes the problem hard is that the path and the speed decide each other. How fast a corner
can be taken depends on its curvature (``\lVert v\rVert \le \sqrt{\mu g / \kappa}``). Which
curvature is best depends on how fast the car arrives and how soon it must brake for the next
corner. And the lap time, the quantity to minimize, is the free final time of the whole problem.
So the first questions are which **representation** of a line to use, and which **modeling
framework** (convex program, nonlinear program, ...) the problem fits in that representation.

## 2. Representation

### The track

The drawn stroke is resampled uniformly in arc length and fit with ``K`` harmonics
([Track model](@ref)). This gives a centerline parametrized by the **progress**
``\theta \in [0, 1)``, once around:

```math
c(\theta) = a_0 + \sum_{j=1}^{K} \sigma_j \left(a_j \cos 2\pi j\theta + b_j \sin 2\pi j\theta\right),
\qquad \hat N(\theta) = \frac{1}{\lVert c'(\theta)\rVert}\begin{pmatrix} -c_2'(\theta) \\ c_1'(\theta)\end{pmatrix}
```

Here ``\sigma_j`` are Lanczos factors and ``\hat N`` is the unit normal to the left. The curve is
periodic, ``c(\theta + 1) = c(\theta)``, and every derivative is in closed form. Since the fit is
uniform in arc length, ``\lVert c'\rVert \approx L``, the track's length.

### The line

A point is placed by its progress and its **lateral offset** ``n`` from the centerline:
``p = c(\theta) + n \hat N(\theta)``. These are the track coordinates, in which the track
itself is the box ``[0, 1) \times [-w/2, w/2]``:

![The track's coordinates: the centerline c(θ), its tangent c′(θ) and unit normal N̂(θ), and a point p at offset n](../assets/geometry.svg)

A line is ``N`` such points, sampled **uniformly in time**: with the lap time ``T`` and the
normalized time ``\tau = t/T \in [0, 1)``, sample ``k`` is at ``\tau_k = (k-1)/N``. The
unknowns are where the car is at those times, ``(\theta_k, n_k)``, and the one number ``T``.
The speed is not a separate variable: it is how far apart consecutive samples are, so samples
crowd where the car is slow.

![Samples uniform in time crowd where the car is slow; central differences of three neighbours give its velocity and acceleration](../assets/sampling.svg)

Derivatives with respect to ``\tau`` are periodic central differences, ``D_1, D_2, D_3``
(indices mod ``N``):

```math
D_1 p_k = \tfrac{N}{2}(p_{k+1} - p_{k-1}), \qquad
D_2 p_k = N^2 (p_{k+1} - 2p_k + p_{k-1}), \qquad
D_3 p_k = \tfrac{N^3}{2}(p_{k+2} - 2p_{k+1} + 2p_{k-1} - p_{k-2})
```

The physical velocity, acceleration and jerk follow from the chain rule, ``d/dt = T^{-1} d/d\tau``:
``v_k = D_1p_k/T``, ``a_k = D_2p_k/T^2`` and ``j_k = D_3p_k/T^3``.

| symbol | meaning | unit |
|---|---|---|
| ``\theta \in [0,1)`` | progress along the centerline, one lap = 1 | — |
| ``c(\theta)``, ``c'(\theta)`` | centerline point, tangent (per unit ``\theta``) | m |
| ``a_0, a_j, b_j``; ``K`` | Fourier coefficients; number of harmonics | m; — |
| ``\hat N(\theta)`` | unit normal, to the left | — |
| ``L``, ``w`` | centerline length, track width | m |
| ``n_k`` | lateral offset of sample ``k`` | m |
| ``p_k`` | position of sample ``k`` | m |
| ``\tau = t/T``, ``N`` | normalized time; number of samples | —; — |
| ``T``, ``s = T^2`` | lap time, its square | s, s² |
| ``D_1p_k, D_2p_k, D_3p_k`` | derivatives in ``\tau`` | m |
| ``v_k, a_k, j_k`` | velocity, acceleration, jerk | m/s, m/s², m/s³ |
| ``\mu g``, ``a_\text{drive}``, ``a_\text{brake}`` | grip, drive and brake limits | m/s² |
| ``\lambda`` | weight of lap time against the regularizer | — |

## 3. The constraints in this representation

**On the track.** In track coordinates this is a bound on each offset:

```math
|n_k| \le w/2
```

**Grip.** ``\lVert a_k\rVert \le \mu g`` is ``\lVert D_2 p_k\rVert \le \mu g\, T^2``. In
``s = T^2``, the bound is linear:

```math
\lVert D_2 p_k\rVert \le \mu g\, s
```

**Drive and brake.** These bound the component of ``a_k`` along the direction of travel
``\hat v_k = D_1p_k / \lVert D_1 p_k\rVert``. The factor ``T`` cancels in ``\hat v``:

```math
-a_\text{brake}\, s \;\le\; \frac{D_1p_k \cdot D_2p_k}{\lVert D_1 p_k\rVert} \;\le\; a_\text{drive}\, s
```

Together, the acceleration must lie in the friction circle cut by two lines, in a frame that
turns with the velocity (the "g-g diagram"):

![The acceleration limits in the velocity's frame: the friction circle of radius μg, cut by a_drive ahead and a_brake behind](../assets/gg.svg)

**A real car: downforce, drag and power.** Three effects matter on a real track, all off by
default. Each is per unit mass, and each is a function of speed, ``\lVert v_k\rVert^2 = \lVert D_1p_k\rVert^2/s``,
so multiplying by ``s`` keeps the constraints polynomial:

- **Downforce.** The wings press the car onto the road harder the faster it goes, so the grip
  (and the braking) available grow by ``k\lVert v\rVert^2``, with ``k = \mu\rho C_LA/2m`` (`downforce`, 1/m).
- **Drag** decelerates the car by ``k_d\lVert v\rVert^2``, ``k_d = \rho C_dA/2m`` (`drag`, 1/m). The
  tyres must carry the acceleration *plus* the drag. Their force is
  ``f_k = D_2p_k + k_d\lVert D_1p_k\rVert\, D_1p_k`` (times ``1/s``).
- **Power.** The engine delivers at most ``P/m`` (`power`, W/kg): ``f\cdot v \le P/m``.

With ``\hat v_k = D_1p_k/\lVert D_1p_k\rVert``, grip, traction, braking and power become:

```math
\lVert f_k\rVert \le \mu g\, s + k\lVert D_1 p_k\rVert^2, \qquad
-\big(a_\text{brake}\, s + k\lVert D_1 p_k\rVert^2\big) \le f_k\cdot\hat v_k \le a_\text{drive}\, s, \qquad
f_k \cdot D_1p_k \le \frac{P}{m}\, s^{3/2}
```

Without drag, ``f_k = D_2p_k`` and these are the limits above. A top speed is then not a
parameter: it is where the power balances the drag, ``v^3 = P/(m k_d)``. A fixed cap
``\lVert D_1p_k\rVert^2 \le v_\max^2 s`` (`vmax`) is there too, for a car without these.

**Periodicity.** Most of it comes with the representation: ``c`` is periodic and the
differences wrap around, so ``p_{N+1} = p_1``, with velocity and acceleration continuous across
the start. What remains is progress. Fix the start at ``\theta_1 = 0``, which removes the
problem's symmetry under shifts in time. Require the car to move only forward,
``\theta_k \le \theta_{k+1}``, and to go around exactly once, ``\theta_N \le \theta_1 + 1``.

**The objective.** It is lap time against a regularizer ``R(p)``, each scaled by its value on
the starting line (``s_0``, ``R_0``) so that both start near 1 and ``\lambda`` means the same on
every track:

```math
\lambda\, \frac{s}{s_0} + \frac{R(p)}{R_0},
\qquad R \in \Big\{ \textstyle\sum_k \lVert D_3p_k\rVert^2,\ \sum_k \lVert D_2p_k\rVert^2,\ \sum_k \kappa_k^2 \lVert D_1p_k\rVert,\ \text{energy} \Big\}
```

The regularizers and their physical meaning are on [Objectives](@ref). Minimizing ``s`` is the
same as minimizing ``T``.

## 4. Is it convex?

A problem is a convex optimization problem when it minimizes a convex function, its inequality
constraints are convex functions ``\le 0``, and its equality constraints are affine
[BoydVandenberghe2004](@cite) (§4.2.1, p. 136). Then every local optimum is global (§4.2.2), and
interior-point methods solve it reliably, with a certificate. Taking each piece in turn, in the
variables ``(p, s)`` and in the track coordinates ``(\theta, n, s)``:

| | in ``(p, s)`` | in ``(\theta, n, s)`` |
|---|---|---|
| on the track | **not convex**: the track surrounds its infield | a box: convex |
| ``p = c(\theta) + n\hat N(\theta)`` | — | **not affine**: a nonlinear equality |
| grip | a second-order cone: convex | convex, *through* ``p`` |
| grip with downforce | **not convex**: a cone minus a convex quadratic | not convex |
| power | **not convex**: a cubic against ``s^{3/2}`` | not convex |
| top speed cap | a rotated second-order cone: convex | convex, through ``p`` |
| drive and brake | **not convex**: a ratio, bilinear over a norm | not convex |
| periodicity, progress | linear | linear |
| lap time ``s`` | linear | linear |
| jerk, acceleration | convex quadratics | convex through ``p`` |
| curvature, energy | **not convex** | not convex |

![Two points on the track and their average: in the plane, the average can leave the track; in track coordinates the track is a box, but positions depend nonlinearly on them](../assets/convexity.svg)

Some things to note:

- **Neither choice of variables makes the track convex.** In ``(p, s)`` the track is a band
  around a closed curve. The average of two lines on it can cut through the infield (a).
  Track coordinates make the bound a box (b), but then positions are a nonlinear function of
  the variables, and every constraint on ``p`` inherits that. The nonconvexity moves, but it
  doesn't go away.
- **``s = T^2`` is what makes grip convex.** The constraint
  ``\lVert D_2 p_k\rVert \le \mu g\, s`` is a second-order cone constraint, the kind an SOCP
  allows (§4.4.2, p. 156). Written in ``T``, ``\lVert D_2 p_k\rVert - \mu g\, T^2 \le 0`` is a
  difference of convex functions, so it is not convex. The substitution ``s = T^2`` is a change
  of variables that gives an equivalent problem (§4.1.3, p. 130), and here it turns a
  nonconvex constraint into a convex one.
- **Drive and brake are not convex in any of these variables.** For a fixed velocity, the
  feasible accelerations form a convex set (the figure above). But the frame turns with
  ``\hat v``, and jointly in ``(v, a)`` the set is not convex.
- **Fixing the path changes this.** For a given path, finding the fastest speed profile under
  such limits is a convex problem [LippBoyd2014](@cite). The nonconvexity comes from choosing
  the path and the speed together, which is exactly what makes the problem interesting.

So the problem is a smooth, nonconvex NLP. There are two ways to solve it:

- **[The SCP](@ref)**: keep the convex parts (the cone, the quadratics, the linear
  constraints), linearize the rest around the current line, and solve a sequence of convex
  problems inside a trust region.
- **This page**: hand the whole problem to a nonlinear interior-point method, which finds a
  local optimum [WachterBiegler2006](@cite).

Either way, the answer is a local optimum. So the starting point matters: both start on the
centerline, with the fastest speed profile it allows ([Track model](@ref "The starting line")).
When the user changes something, the replan starts from the last solution.

## 5. The formulation

With ``\sigma = s/s_0``, so the time variable is near 1, the NLP is:

```math
\begin{aligned}
\min_{\theta,\, n \in \mathbb{R}^N,\ \sigma}\quad & \lambda\,\sigma + R(p)/R_0 \\
\text{s.t.}\quad & p_k = c(\theta_k) + n_k \hat N(\theta_k), \qquad |n_k| \le w/2, \\
& \lVert D_2 p_k \rVert^2 \le (\mu g\, s_0 \sigma)^2, \\
& -a_\text{brake}\, s_0\sigma \le \frac{D_1p_k\cdot D_2p_k}{\lVert D_1 p_k\rVert} \le a_\text{drive}\, s_0\sigma, \qquad k = 1, \dots, N, \\
& \lVert D_1 p_k \rVert^2 \le v_\max^2\, s_0\sigma, \\
& \theta_1 = 0,\quad \theta_k \le \theta_{k+1}\ (k < N),\quad \theta_N \le \theta_1 + 1,\quad \sigma \ge 10^{-3}
\end{aligned}
```

For a real car, ``D_2p_k`` becomes the tyres' force ``f_k`` in grip, drive and brake, downforce
adds ``k\lVert D_1p_k\rVert^2`` to the right-hand sides of grip (inside the square) and braking,
and the power limit is added. Two choices differ from the analysis above, and both are for the solver's sake:

- **Grip is squared.** A norm is not differentiable at 0, and a Newton method needs second
  derivatives. Since ``\sigma > 0``, the squared form is equivalent. In this form the cone is
  no longer written as a convex constraint, but the NLP solver doesn't use convexity anyway.
- **The model is lifted.** The centerline points, the tangents and the positions are extra
  variables, tied to ``\theta`` and ``n`` by equality constraints. Then every expression is
  small and touches only a few variables, so the derivatives are sparse and cheap. Each Fourier
  term is written in phase form, ``a \cos\omega\theta + b \sin\omega\theta = r\cos(\omega\theta - \varphi)``,
  which needs one trigonometric call per term instead of two.

The model is written in [ExaModels](https://github.com/exanauts/ExaModels.jl) and solved by
[MadNLP](https://github.com/MadNLP/MadNLP.jl), a filter line-search interior-point method in
the style of [WachterBiegler2006](@cite), factorizing with LDLFactorizations (pure Julia).

```@example nlp
using RaceLine, StaticArrays
const V2 = SVector{2,Float64}
pts = V2[(0, 0), (140, 0), (170, 20), (160, 50), (100, 60), (80, 90), (110, 120), (60, 140), (-20, 130), (-40, 70), (-30, 20)]
tr = Track(pts, 10.0; K = 10)
pl = NLPPlanner(tr, Params(λ = 1.0))
(variables = pl.m.meta.nvar, constraints = pl.m.meta.ncon)   # 8N + 1: θ, n, σ, and the lifted c, c′, p
```

```@example nlp
t = @elapsed RaceLine.step!(pl)
(lap = round(laptime(pl), digits = 2), iterations = pl.iters, seconds = round(t, digits = 2))   # the first call includes compilation
```

## 6. Solving it fast, and again

### Real tracks

The [real tracks demo](https://romeov.github.io/drivobot/tracks/) plans the line on eleven
Formula 1 circuits, surveyed in the TUM racetrack database (Heilmeier et al.), and compares it
with Max Verstappen's 2025 qualifying laps (OpenF1). The car's figures are published ones, and
none was fitted to his times, so his laps are a validation:

- **The track.** The surveyed centerline is already smooth, so it is fitted with ``K = 100``
  harmonics and no Lanczos damping (`Track(pts, w; damp = false)`): within 0.8–1.8 m of the
  survey. One width per track, its median. One sample per 10 m: ``N`` = 430–700. A sample every 7 m
  changes the lap by under 1%, and the chords between samples stay on the track.
- **The car.** Tyre friction ``\mu = 1.7`` (estimates range over 1.5–2.0); lift and drag areas
  ``C_LA = 5.0`` m², ``C_dA = 1.5`` m² (CFD estimates of the 2022+ cars: 5.0–5.8 and 1.5–1.7);
  745 kW; 810 kg; traction on the rear axle's 55% share of the load; and the air's density
  ``\rho = p/RT`` from the session's weather (all eleven were dry), from 0.91 kg/m³ in Mexico City to
  1.23 at Suzuka.
- **The start.** From the centerline, the solver needed 600–1300 iterations and stopped, at
  tolerance 1e-3, several percent from the optimum. It starts instead along TUM's
  minimum-curvature line (`start_along`): timed by the speed profile along it, projected onto the
  track, smoothed. Then it converges in 40–220 iterations, to within 0.5% of a tight (1e-6) solve.
  The barrier subproblems are slow from a poor start because the time grid couples every
  sample: slowing down in one corner moves every later sample along the track.
- **The weight.** ``\lambda = 100``: lap time, with jerk only as a regularizer. At ``\lambda = 1``
  the trade-off depends on the starting line's jerk, which ``R_0`` normalizes by.

| | ``\rho``, kg/m³ | the planner | Verstappen | | top speed, km/h (his) |
|---|---|---|---|---|---|
| Interlagos | 1.07 | 71.07 s | 70.403 s | +1.0% | 330 (338) |
| Sakhir | 1.17 | 91.90 s | 90.423 s | +1.6% | 314 (321) |
| Silverstone | 1.18 | 86.42 s | 84.892 s | +1.8% | 323 (329) |
| Mexico City | 0.91 | 77.48 s | 76.070 s | +1.9% | 356 (351) |
| Suzuka | 1.23 | 89.11 s | 86.983 s | +2.4% | 315 (325) |
| Monza | 1.16 | 81.56 s | 78.792 s | +3.5% | 328 (348) |
| Austin | 1.12 | 96.36 s | 92.510 s | +4.2% | 319 (326) |
| Spa | 1.14 | 105.29 s | 100.903 s | +4.3% | 331 (338) |
| Hungaroring | 1.14 | 79.14 s | 75.547 s | +4.8% | 307 (319) |
| Montreal | 1.21 | 76.12 s | 71.059 s | +7.1% | 311 (335) |
| Red Bull Ring | 1.09 | 71.61 s | 64.836 s | +10.5% | 297 (325) |

The planner is slower everywhere, 1–5% on nine of the eleven tracks. The largest gaps go with the
largest gaps in top speed, at the circuits with the longest DRS zones: the model has no DRS, no
slipstream, no track-specific wing (Monza's is far smaller), and tyres whose grip doesn't depend
on load or temperature. Mexico City's thin air is a check of the physics: less drag, so the
model's top speed rises above its usual, as Verstappen's does.

The SCP doesn't have downforce, drag, power or the top speed yet.

### Fast sin and cos

Most of the evaluation time went to `sin` and `cos`. They are replaced by an odd degree-11
polynomial on [−π/2, π/2] after range reduction (`trig.jl`), registered with ExaModels together
with its derivatives:

```@example nlp
x = range(-20, 20, length = 100_001)
maximum(abs, RaceLine.fsin.(x) .- sin.(x))
```

### Settings

| | |
|---|---|
| linear solver | LDLFactorizations: no BLAS, no MUMPS; the image is 22 MiB smaller |
| tolerance | 1e-3, matched to the SCP's stopping rule: within 0.2% of the optimal objective |
| iterations | at most 300 per solve: one still going by then has failed (and the browser's must end) |
| types | every solver component type fixed at compile time, for `--trim` |

### Replanning: parameters and warm starts

The limits, ``\lambda`` and the objective's weights are ExaModels **parameters**. `retarget!`
changes their values and keeps the model and the solver. The next solve starts from the last
primal-dual point with a small barrier parameter (μ₀ = 1e-4). A small change takes a few
iterations:

```@example nlp
retarget!(pl, Params(λ = 1.0, μg = 5.0))      # less grip
RaceLine.step!(pl)
(lap = round(laptime(pl), digits = 2), iterations = pl.iters)
```

![](../assets/replan.png)

### Live progress, and interrupting

`progress(θ, n, s)` is called at every iterate. Returning `false` stops the solve, and the next
`step!` continues from that iterate. The app uses this to draw the solve as it goes, and to drop
it when you draw a new track:

```@example nlp
lines = Float64[]
pl = NLPPlanner(tr, Params(λ = 1.0); progress = (θ, n, s) -> (push!(lines, sqrt(s)); length(lines) != 10))
RaceLine.step!(pl), pl.done          # interrupted at the 10th iterate
```

```@example nlp
RaceLine.step!(pl), pl.done, pl.iters   # continued to convergence
```

```@example nlp
round.(lines[1:10:end], digits = 2)   # the lap time at every 10th iterate
```

## References

```@bibliography
Pages = ["nlp.md"]
Canonical = false
```
