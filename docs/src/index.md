# drivobot

Draw a closed loop on your phone; it becomes a racetrack, and its racing line is planned live, by
a nonlinear program solved in Julia, compiled with `juliac --trim`, running on Linux, running in
WebAssembly, in your browser.

**[Try it →](https://romeov.github.io/drivobot/)** (Chrome/Edge 137+, Firefox 153+, Safari 27+)
Or **[directly as WebAssembly →](https://romeov.github.io/drivobot/direct/)**: the planner compiled to
WasmGC, without Linux ([Direct to WebAssembly](@ref)).
Or **[on real tracks →](https://romeov.github.io/drivobot/tracks/)**: eleven Formula 1 circuits,
against Max Verstappen's 2025 qualifying laps ([Real tracks](@ref)).

| On a phone (the CI browser test) | One frame, as Julia draws it |
|:--:|:--:|
| ![](assets/phone.png) | ![](assets/app.png) |

The line is coloured by speed (blue slow, red fast). While the solver runs, each iterate is drawn:

![The solver's iterates, from the starting line (blue) to the optimum (yellow)](assets/iterates.png)

## In five lines

```@example overview
using RaceLine, StaticArrays
pts = SVector{2,Float64}[(0, 0), (140, 0), (170, 20), (160, 50), (100, 60), (80, 90), (110, 120), (60, 140), (-20, 130), (-40, 70), (-30, 20)]
tr = Track(pts, 10.0; K = 10)                  # a 10 m wide track through these points (m)
pl = NLPPlanner(tr, Params(μg = 9.81, λ = 1.0))  # grip 1 g; λ weighs lap time against smoothness
RaceLine.step!(pl)                             # one MadNLP solve
(lap = round(laptime(pl), digits = 2), iterations = pl.iters, top_speed = round(maximum(speeds(pl)), digits = 1))
```

## The pieces

| | |
|---|---|
| [Tech stack](@ref) | Julia → `juliac --trim` → a Linux binary in a disk image → [unkernel](https://github.com/pithings/unkernel) in the browser |
| [Track model](@ref) | A Fourier centerline, progress θ and lateral offset n on a uniform time grid |
| [The NLP](@ref) | The planner: the exact problem in ExaModels, solved by MadNLP |
| [The SCP](@ref) | The earlier planner: one convex SOCP per step, in Clarabel |
| [Objectives](@ref) | Lap time against jerk, acceleration, curvature or energy |
| [What racing teams use](@ref) | Minimum-lap-time optimal control, and how this compares |
| [Convex vs NLP](@ref) | Clarabel's SCP against MadNLP's NLP |
| [Performance](@ref) | The non-trivial optimizations, measured |
| [Trimming and vendored patches](@ref) | What it took to compile all of it with `--trim` |
| [Direct to WebAssembly](@ref) | The planner compiled to WasmGC by WasmCodegen.jl: no Linux, no emulator |

Built on **[JuliaC](https://github.com/JuliaLang/JuliaC.jl)** (`--trim`), checked by
**[JET](https://github.com/aviatesk/JET.jl)**, and run by **[unkernel](https://github.com/pithings/unkernel)**;
solved by [ExaModels](https://github.com/exanauts/ExaModels.jl), [MadNLP](https://github.com/MadNLP/MadNLP.jl)
and [Clarabel](https://github.com/oxfordcontrol/Clarabel.jl); drawn by [Cairo](https://github.com/JuliaGraphics/Cairo.jl)
and [Luxor](https://github.com/JuliaGraphics/Luxor.jl). Every image in these docs is drawn by `docs/figures.jl` when
they're built.
