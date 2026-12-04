# Track model

## The centerline: a Fourier series

The drawn stroke is a closed polyline. It's resampled uniformly in arc length and fit with K
harmonics, θ ∈ [0, 1) going once around:

```math
c(\theta) = a_0 + \sum_{k=1}^{K} \sigma_k \left(a_k \cos 2\pi k\theta + b_k \sin 2\pi k\theta\right),
\qquad \sigma_k = \operatorname{sinc}\frac{k}{K+1}
```

On uniform samples the least-squares fit is the truncated DFT; the Lanczos factors σₖ damp the
ringing at sharp corners. The curve is smooth and exactly periodic, with derivatives in closed form.

![](assets/fourier.png)

```@example track
using RaceLine, StaticArrays
const V2 = SVector{2,Float64}
pts = V2[(0, 0), (60, -10), (120, 0), (150, 40), (130, 90), (80, 80), (50, 110), (10, 130), (-40, 110), (-50, 60), (-30, 20)]
tr = Track(pts, 8.0; K = 4)
(length = round(tr.L, digits = 1), width = tr.w)
```

```@example track
c, dc, d2c = RaceLine.centerline(tr, 0.25)   # c(θ), c'(θ), c''(θ) at a quarter of the way
round.(c, digits = 1), round.(dc, digits = 1)
```

## The line: progress and offset

A line is N samples on a uniform grid of **normalized lap time** τₖ = (k−1)/N. Each sample has
a progress θₖ along the centerline and a lateral offset nₖ:

```math
p_k = c(\theta_k) + n_k\, \hat N(\theta_k), \qquad \hat N = \operatorname{rot}_{90°}\frac{c'}{\lVert c'\rVert},
\qquad |n_k| \le \tfrac{w}{2}
```

![](assets/track.png)

Uneven spacing in θ is what makes the line slow down and speed up: the time grid is fixed.

```@example track
pl = NLPPlanner(tr, Params()); RaceLine.step!(pl)
(θ = round.(pl.θ[1:5], digits = 4), n = round.(pl.n[1:5], digits = 2))
```

## Time: one scalar, s = T²

With the lap time T, physical velocity and acceleration are the normalized ones scaled:
v = D₁p / T and a = D₂p / T². The differences D₁, D₂, D₃ are periodic central stencils:

```@example track
RaceLine.S1, RaceLine.S2, RaceLine.S3   # (offset, coefficient); times Nʳ
```

So the vehicle limits are **linear in s = T²**, the only time variable:

```math
\lVert D_2 p_k\rVert \le \mu g\, s, \qquad
-a_\text{brake}\, s \;\le\; \frac{D_1p_k \cdot D_2p_k}{\lVert D_1 p_k\rVert} \;\le\; a_\text{drive}\, s
```

grip (a friction circle), then drive and brake along the direction of travel.

```@example track
p = positions(pl); T = laptime(pl)
v = RaceLine.d1(p, 10) / T; a = RaceLine.d2(p, 10) / T^2      # sample 10, in m/s and m/s²
(speed = round(sqrt(sum(abs2, v)), digits = 1), g = round(sqrt(sum(abs2, a)) / 9.81, digits = 2))
```

## The starting line

The solvers start on the centerline (n = 0) with a speed profile: the fastest speed that respects
grip in the curves, then forward (drive) and backward (brake) passes, as in a quasi-steady-state
lap simulation. Its θ spacing makes the first iterate.

```@example track
θ0, _ = RaceLine.speed_profile(tr, Params())
round.(diff(θ0)[1:5], digits = 5)   # progress per sample: smaller where the car is slower
```
