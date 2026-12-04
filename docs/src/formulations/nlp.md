# The NLP

`NLPPlanner` (`raceline/src/nlp.jl`) writes the problem down as it is, one nonconvex NLP, in
[ExaModels](https://github.com/exanauts/ExaModels.jl), and solves it with
[MadNLP](https://github.com/MadNLP/MadNLP.jl), an interior-point method, factorizing with
LDLFactorizations (pure Julia).

## The problem

Variables θ, n ∈ ℝᴺ, and σ = s/s₀ (s₀: the starting line's s), plus auxiliary centerline
points, tangents and positions, so every expression stays small and sparse:

```math
\begin{aligned}
\min_{\theta, n, \sigma}\quad & \lambda\,\sigma + R(p)/R_0 \\
\text{s.t.}\quad & p_k = c(\theta_k) + n_k \hat N(\theta_k), \quad |n_k| \le w/2 \\
& \lVert D_2 p_k \rVert^2 \le (\mu g\, s_0 \sigma)^2 \\
& -a_\text{brake}\, s_0\sigma \le D_1p_k\cdot D_2p_k / \lVert D_1 p_k\rVert \le a_\text{drive}\, s_0\sigma \\
& \theta_1 = 0,\quad \theta_{k+1} \ge \theta_k,\quad \theta_1 + 1 \ge \theta_N
\end{aligned}
```

R is the chosen regularizer, scaled to start at 1 ([Objectives](@ref)). Each Fourier term is
written in phase form, a cos ωθ + b sin ωθ = R cos(ωθ − φ): one trig call per term, not two.

```@example nlp
using RaceLine, StaticArrays
const V2 = SVector{2,Float64}
pts = V2[(0, 0), (140, 0), (170, 20), (160, 50), (100, 60), (80, 90), (110, 120), (60, 140), (-20, 130), (-40, 70), (-30, 20)]
tr = Track(pts, 10.0; K = 10)
pl = NLPPlanner(tr, Params(λ = 1.0))
(variables = pl.m.meta.nvar, constraints = pl.m.meta.ncon)
```

```@example nlp
t = @elapsed RaceLine.step!(pl)
(lap = round(laptime(pl), digits = 2), iterations = pl.iters, seconds = round(t, digits = 2))   # the first call includes compilation
```

## Fast sin and cos

Most of the evaluation time was `sin` and `cos`. They're replaced by an odd degree-11 polynomial
on [−π/2, π/2] after range reduction (`trig.jl`), registered with ExaModels with its derivatives:

```@example nlp
x = range(-20, 20, length = 100_001)
maximum(abs, RaceLine.fsin.(x) .- sin.(x))
```

## Settings

| | |
|---|---|
| linear solver | LDLFactorizations: no BLAS, no MUMPS; the image is 22 MiB smaller |
| tolerance | 1e-3, matched to the SCP's stopping rule: within 0.2% of the optimal objective |
| types | every solver component type fixed at compile time, for `--trim` |

## Replanning: parameters and warm starts

The limits, λ and the objective's weights are ExaModels **parameters**: `retarget!` changes their
values, the model and the solver are kept, and the next solve starts from the last primal-dual
point with a small barrier parameter (μ₀ = 1e-4). A small change takes a few iterations:

```@example nlp
retarget!(pl, Params(λ = 1.0, μg = 5.0))      # less grip
RaceLine.step!(pl)
(lap = round(laptime(pl), digits = 2), iterations = pl.iters)
```

![](../assets/replan.png)

## Live progress, and interrupting

`progress(θ, n, s)` is called at every iterate; returning `false` stops the solve, and the next
`step!` continues from that iterate. This is how the app draws the solve as it goes, and drops it
when you draw a new track:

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
