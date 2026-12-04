# What racing teams use

## Formula 1: minimum-lap-time optimal control

Teams minimize the lap time itself, with a full vehicle model, as an optimal control problem:

```math
\min \int_0^{L} \frac{dt}{ds}\, ds \quad \text{s.t. vehicle dynamics, track, tyres, power unit}
```

- **Spatial domain**: arc length s is the independent variable, so the track sets the grid
  (here: normalized time, with the lap time as one scalar).
- **Vehicle**: a double-track model with load transfer, Pacejka tyres, ride-height-dependent aero
  maps, the power unit and ERS (here: a point mass with a friction circle and drive/brake limits).
- **Solved** by direct collocation and IPOPT, often through CasADi (here: finite differences,
  ExaModels, MadNLP: the same family of interior-point solvers).
- **Smoothing**: small penalties on input rates (steering, throttle and brake rates): regularizers,
  as jerk is here.
- **Budgets**: ERS energy per lap, fuel, tyre energy, as integral constraints.

The published reference is Limebeer, Perantoni and co-authors, e.g. *Optimal control of a Formula
One car on a three-dimensional track* (2015). The older, faster tool, still used for setup sweeps,
is the quasi-steady-state lap simulation on g-g-v envelopes; the [starting line](@ref "The starting line")
here is one.

## Autonomous racing: minimum curvature

Roborace and the Indy Autonomous Challenge teams (e.g. TUM, Heilmeier et al., *Minimum curvature
trajectory planning and control for an autonomous race car*, 2019) solve for the **geometry first**:
minimize ∫κ² ds as a QP in the lateral offsets, then fit a speed profile. It's fast and robust, and
close to minimum-time on most tracks; here it's `objective = :curvature`, solved jointly with the
speeds.

## Where this sits

| | F1 tools | autonomous racing | drivobot |
|---|---|---|---|
| objective | lap time | ∫κ² ds, then speed | λ·T² + a regularizer |
| vehicle | full dynamics | point mass, g-g-v | point mass, friction circle, drive/brake |
| solver | collocation + IPOPT | QP | ExaModels + MadNLP |
| time | seconds to minutes | milliseconds | ~25 ms native, ~1 s in the browser |

Natural next steps, in F1's direction: an **energy budget** (min T s.t. ∫P⁺dt ≤ E, E a slider:
one integral constraint and a parameter), and **power-limited drive** (a ≤ P/v) with drag in the
limits, which turns the friction circle into a g-g-v envelope.
