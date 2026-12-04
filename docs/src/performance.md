# Performance

The browser runs an emulated aarch64 CPU with interpreted floating point: a solve that takes ~30 ms
native takes ~1.4 s in Firefox, ~50× slower. What made the planner interactive anyway, roughly in order of payoff:

| | what | why it helps |
|---|---|---|
| 1 | **the exact NLP, once**, instead of SCP | one interior-point solve, not one per step ([Convex vs NLP](@ref)) |
| 2 | **warm starts with parameters** | a replan reuses the model, the solver and the primal-dual point: 4-10 iterations, not 30+ |
| 3 | **a matched tolerance** (1e-3) | ~20% fewer iterations than 1e-6, within 0.2% of the optimum |
| 4 | **phase-form Fourier terms** | a cos ωθ + b sin ωθ = R cos(ωθ − φ): half the trig calls |
| 5 | **polynomial sin/cos** | range reduction + an odd degree-11 polynomial, 1e-11 accurate |
| 6 | **auxiliary variables** for c(θ), c'(θ), p | small, sparse derivative expressions; ExaModels compiles each once |
| 7 | **LDLFactorizations**, ordered by **CliqueTrees** | pure Julia sparse LDLᵀ and fill-reducing ordering: no BLAS, no MUMPS, no SuiteSparse |
| 8 | **a planner thread + interrupts** | the UI never waits; a new track stops the old solve at the next iterate |
| 9 | **at most one plan per frame** | iterates faster than 16 ms are skipped, not queued |
| 10 | **a cached track image, dirty rows** | a frame redraws the line over a copy of the track, and writes only changed rows to `/dev/fb0` |

## Where a solve's time goes

Measured when these docs were built (MadNLP's own counters):

![](assets/time.png)

```@example perf
using RaceLine, StaticArrays
const V2 = SVector{2,Float64}
pts = V2[(0, 0), (140, 0), (170, 20), (160, 50), (100, 60), (80, 90), (110, 120), (60, 140), (-20, 130), (-40, 70), (-30, 20)]
tr = Track(pts, 10.0; K = 10)
solve(prm) = (pl = NLPPlanner(tr, prm); RaceLine.step!(pl); pl)
solve(Params())                                  # compile
pl = solve(Params()); c = pl.solver.cnt
(iterations = pl.iters, total_ms = round(1000c.total_time, digits = 1),
 evaluations_ms = round(1000c.eval_function_time, digits = 1), linear_solver_ms = round(1000c.linear_solver_time, digits = 1))
```

## Fast trig

`sin` and `cos` were most of the evaluation time. Reduce to [−π, π], fold to [−π/2, π/2],
evaluate one odd polynomial:

```julia
@inline function fsin(x::Float64)
    r = x - 2π * round(x * (1 / 2π))
    r = r > π / 2 ? π - r : r < -π / 2 ? -π - r : r
    return r * evalpoly(r * r, SIN11)
end
```

```@example perf
x = rand(10^6) .* 40 .- 20
t(f) = minimum(@elapsed(sum(f, x)) for _ in 1:5)
(Base_sin_ms = round(1000t(sin), digits = 2), fsin_ms = round(1000t(RaceLine.fsin), digits = 2),
 max_error = maximum(abs, RaceLine.fsin.(x) .- sin.(x)))
```

Native, it's an order of magnitude faster than `Base.sin` over a vector (no branches into libm, so
it vectorizes). In the emulator, where each floating-point instruction is interpreted, what counts
is the instruction count: a dozen multiply-adds instead of libm's reduction and table lookups.

## Warm starts

```@example perf
retarget!(pl, Params(μg = 7.0)); RaceLine.step!(pl)
warm = pl.iters
(cold = solve(Params(μg = 7.0)).iters, warm = warm)
```

MadNLP keeps the duals between solves; the barrier parameter restarts at μ₀ = 1e-4 instead of 0.1,
so the solve doesn't first walk back to the central path.

## In the browser

| | SCP (before) | NLP |
|---|---|---|
| first solve, Firefox | 2.3 s | 1.36 s |
| replan, Firefox | 0.40 s | 0.26 s |
| image | 73 MiB (with MUMPS, BLAS) | 51 MiB |

The SCP's own trick was [`BandedKKT`](@ref "The KKT system"): the subproblem's KKT matrix is a
periodic band plus one dense row and column, factorized in O(N b²) instead of a general sparse LDLᵀ.
