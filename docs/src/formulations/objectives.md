# Objectives

Every objective is **lap time plus a regularizer**, weighed by λ:

```math
\min\ \lambda\,\frac{s}{s_0} + \frac{R(p)}{R_0}
```

R₀ is the regularizer on the starting line, so both terms start near 1 and λ means the same for
every objective and every track. The four regularizers, per sample in normalized time (v = D₁p,
a = D₂p, j = D₃p):

| `objective` | R | what it prefers |
|---|---|---|
| `:jerk` | ``\sum_k \lVert j_k\rVert^2`` | smooth changes of acceleration; the SCP's objective |
| `:acceleration` | ``\sum_k \lVert a_k\rVert^2`` | gentle accelerations overall |
| `:curvature` | ``\sum_k \kappa_k^2 \lVert v_k\rVert`` ``= \int \kappa^2\,ds`` | straight lines: the minimum-curvature line |
| `:energy` | ``\frac{1}{s}\sum_k \max\!\big(0,\ v_k\cdot a_k + c_d \lVert v_k\rVert^3\big)`` | little work from the motor |

with ``\kappa = (v \times a)/\lVert v\rVert^3``. All are on the [hairpin track](@ref "The NLP"), at λ = 1:

![](../assets/objectives.png)

![](../assets/speeds.png)

Curvature keeps the most speed through the corners; energy coasts, braking for free, and drives
less hard out of them.

```@example obj
using RaceLine, StaticArrays
const V2 = SVector{2,Float64}
pts = V2[(0, 0), (140, 0), (170, 20), (160, 50), (100, 60), (80, 90), (110, 120), (60, 140), (-20, 130), (-40, 70), (-30, 20)]
tr = Track(pts, 10.0; K = 10)
[o => (pl = NLPPlanner(tr, Params(λ = 1.0, objective = o)); RaceLine.step!(pl);
       (lap = round(laptime(pl), digits = 2), iterations = pl.iters)) for o in RaceLine.OBJECTIVES]
```

## λ: lap time against the regularizer

![](../assets/lambda.png)

```@example obj
[λ => round(laptime((pl = NLPPlanner(tr, Params(λ = λ)); RaceLine.step!(pl); pl)), digits = 2) for λ in (0.1, 1.0, 10.0, 100.0)]
```

## Energy

Traction power per unit mass is v·a (inertia) plus c_d‖v‖³ (drag, c_d = ρC_dA/2m ≈ 10⁻³ m⁻¹ for a
racing car); braking returns nothing, so only the positive part counts. Physical power is the
normalized one over T³, and dt = T dτ, so the lap's energy is the normalized sum over s = T².

The kink of max(0, x) is smoothed, algebraically:

```math
\max(0, x) \approx \tfrac12\left(x + \sqrt{x^2 + \varepsilon^2}\right)
```

with ε relative to the line's own power scale (10% of the starting line's mean |power|). With a
fixed ε that was too sharp (0.25%), solves took 79-188 iterations; now 28-41, like the others.

## One model, every objective

The objective's weights are a one-hot vector of model parameters, next to the limits and λ: the
model has all four terms, and switching sets the weights and warm-starts from the current line.

```@example obj
RaceLine.limits(Params(objective = :curvature))   # μg, a_drive, a_brake, λ, then jerk, acceleration, curvature, energy
```

```@example obj
pl = NLPPlanner(tr, Params(λ = 1.0)); RaceLine.step!(pl)
[o => (retarget!(pl, Params(λ = 1.0, objective = o)); RaceLine.step!(pl); pl.iters) for o in RaceLine.OBJECTIVES]
```

## Adding one

1. Write R per sample as a plain function of numbers, like `curvature2(vx, vy, ax, ay)`: the
   model's expressions and R₀ use the same code.
2. Add it to `OBJECTIVES` and an `add_obj` with the next weight `P[…]`.
3. The page's dropdown follows: the app sends `OBJECTIVES` as the options.
