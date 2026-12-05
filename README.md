# drivobot

A Julia app with an `@main` entry point, compiled with `juliac --trim`, running on your phone
in a static web page: [unkernel](https://github.com/pithings/unkernel) boots a real Linux
kernel compiled to WebAssembly in the browser, and the app draws with Cairo into `/dev/fb0`
and reads touch input from evdev.

- `app/`: `JlPaint`, the app: strokes with Cairo.jl, the Julia logo with Luxor drawing into the same
  Cairo context. Drag to paint; the page's Clear button clears.
  A stroke that closes on itself becomes a 12 m wide racetrack (0.5 m per pixel), and its racing line is
  planned live on a thread of its own (`JULIA_NUM_THREADS=1,1`: the UI on the interactive thread), so
  drawing never waits for a solve: the solver's iterates are drawn as it goes (at most one a frame),
  coloured by speed, the lap time and planning time printed for the page; a new track or setting
  interrupts the solve. The page boots the kernel on 2 CPUs; that needs a cross-origin isolated
  page, which the service worker provides (its responses carry COOP/COEP; a first visit reloads once). The page's controls (the
  objective: what to trade against lap time, jerk, acceleration, curvature (∫κ² ds, the minimum-curvature
  line of autonomous racing) or energy (∫max(0, traction power) dt, with drag); grip μg, acceleration,
  braking, and the lap time weight log₁₀ λ) replan it live, warm-started from the current line: all of
  them are parameters of the one model (`RaceLine.retarget!`).
  `jlpaint --png out.png` paints a scripted track, plans it and replans it with less grip, without a framebuffer.
- `wasm/`: the same planner compiled straight to WebAssembly (WasmGC) by
  [WasmCodegen.jl](https://github.com/JuliaWASM/WasmCodegen.jl), on Julia 1.13: no Linux, no emulator.
  `wasm/app.jl` is the app (draw commands to a canvas, in a Web Worker), served at
  https://romeov.github.io/drivobot/direct/: 2.2 MB, ready in ~60 ms, a replan in ~60 ms.
  `wasm/tracks.jl` plans real Formula 1 circuits (TUM racetrack database) against Max Verstappen's 2025
  qualifying laps (OpenF1), with downforce and a top speed: https://romeov.github.io/drivobot/tracks/.
  `tools/realtracks.py` makes its data (`web/tracks/data/`).
- `raceline/`: `RaceLine`, the racing-line planner: a periodic trajectory on a uniform time grid (progress
  along a Fourier-fitted centerline, lateral offset, s = T²). The app's planner, `NLPPlanner`
  (`src/nlp.jl`), writes it down as one nonconvex NLP, as is (ExaModels), solved by MadNLP with
  LDLFactorizations (pure Julia; no BLAS is loaded): ~30 iterations and ~25 ms native, a replan
  1-13 iterations from the last primal-dual point. Tolerance 1e-3, the SCP's own stopping rule; the
  two end within 0.2% of each other on the SCP's objective (the tests check). Each regularizer is
  scaled to start at 1, as the SCP's jerk term. Docs: https://romeov.github.io/drivobot/docs/ `Planner`, the earlier one, solves it by sequential convex programming, one SOCP per
  step (Clarabel), with a ratio-test trust region on the exact objective; the tests compare the two.
- `tools/jet.jl`: JET checks: package errors (JlPaint, RaceLine), and runtime dispatch reachable from `@main` and from the planner
  (what `--trim` rejects).
- `tools/mkimage.py`: turns the `juliac --bundle` output into a small ext4 image: unused
  shared libraries and docs dropped, the rest stripped, glibc added, checked to render the
  same PNG. unkernel reads it with HTTP Range requests; `web/build.sh` also ships it gzipped.
- `web/e2e.mjs`: CI browser test: serves the site, opens it as a phone in Chromium, checks a
  stroke gets painted and a closed loop's racing line converges, and logs startup time, frame rate
  and planning time.
- `web/e2e-upgrade.mjs`: CI test of a deploy under a visitor who has the old service worker: one
  reload must boot under the new one.
- `web/sw.js`: service worker caching everything: the page and unkernel's files (pre-cached), and
  the content-addressed disk image. The app reads nearly all of the image at startup, so the
  worker downloads it once as `.img.gz` (a third of the size), decompresses it as it arrives, and
  answers unkernel's Range requests from it as soon as their bytes are in. Once complete it is
  cached, and the page then starts offline.
- `web/`: the page; `main.js` boots unkernel, mounts the image, runs the app, and bridges
  the canvas to the framebuffer and touch input.
- Settings: `JlPaint.Params` is an immutable struct; JSON.jl maps it to and from JSON, so there is
  no parsing code. The app prints `ui {"params":…,"ui":…}` on startup (`JlPaint.UI`: each field's
  label, and its options for a dropdown or range for a slider); `main.js` renders the controls and a
  Clear button, and on each edit sends all params as a JSON line to the app's stdin
  (`JSON.parse(line, Params)`); the button sends `clear`. Trim-safe and JET-clean.
- `vendor/Luxor.jl`: Luxor 4.6.0 patched for `--trim`: fixes a typo (`Cairo.stroke_preserve_transformed`
  -> `stroke_transformed_preserve`, which threw with stroke scaling on), asserts the `ptr` type in the
  current-drawing check, `grestore` checks for an empty color stack instead of printing the caught
  exception, and `julialogo` uses `PathElement` vectors (built with `collect`) and `foreach`.
  FFMPEG and Rsvg are weak dependencies with extensions (`ext/LuxorExtFFMPEG.jl`,
  `ext/LuxorExtRsvg.jl`): `animate()` GIFs/movies need `using FFMPEG`, `readsvg()` needs
  `using Rsvg`. Without them the app doesn't load FFMPEG's codecs or librsvg (image: 132 -> 62 MiB on x86).
- `vendor/JLLWrappers.jl`: JLLWrappers 1.8.0; with `JLLWRAPPERS_LAZY=1` (set by the page) binary-wrapper
  libraries are not `dlopen`ed in `__init__` but on first use, found through `LD_LIBRARY_PATH`.
- `vendor/Cairo.jl`: Cairo.jl 1.1.1 creating each context's Pango layout on first use, so drawing
  without text never loads Pango, HarfBuzz and GLib. With both, the app loads 44 libraries instead of 89.
- `vendor/Clarabel.jl`: Clarabel 0.11.1 cut down for `--trim` (and to load on Julia 1.14 at all, which
  GenericLinearAlgebra prevented): `Solver{T,K}` is built by its constructor with concrete fields, `K` being
  the KKT solver type; only zero, nonnegative and second-order cones, held as `Union`s so calls on them are
  union-split; no MOI wrapper, JSON, chordal decomposition, PSD/exponential/power cones, printing or
  TimerOutputs. `vendor/QDLDL.jl`: QDLDL 0.4.1 with concrete `RefValue` fields.
- `vendor/LazyJLLWrappers.jl`: LazyJLLWrappers 1.2.7 patched for `--trim`: lazy library
  paths are a `const` `ArtifactLibPath <: Libdl.LazyLibraryCallback` (the pattern of
  `SuiteSparseLibPath` in SparseArrays 1.14, accepted by JuliaC since 7255a7f) instead of an
  untyped global holding a `LazyLibraryPath` with a `LazyArtifactDir` piece.
- `vendor/MadNLP.jl`: MadNLP 0.11.0 patched for `--trim`, additively (each patch is its own commit on
  the unmodified source): a constructor taking the solver's component types as positional `Type`
  arguments (keyword arguments lose them), next to the keyword one, which now forwards to it; the
  barrier update as a typed field; the logger printing to `Core.stdout`, without `printstyled`. And:
  re-solves start from the callback's x0 (they failed with fixed variables); `LDLSolver` reports a
  zero pivot as singular (MadNLP regularizes) instead of throwing, with a concrete factorization
  type; no BLAS unless used: the LP64 forward for MUMPS happens when a `MumpsSolver` is made, not in
  `__init__`, `blas_num_threads = 0` leaves BLAS alone, and `dot`/`norm`/`axpy!` are MadNLP's own
  (`src/blasfree.jl`: loops on dense float vectors, LinearAlgebra's methods otherwise).
- `vendor/OpenBLAS32_jll.jl`: OpenBLAS32_jll 0.3.34+2 not forwarding BLAS at load with
  `JLLWRAPPERS_LAZY=1` (that loaded libblastrampoline and both OpenBLAS builds, 70 MB).
- `vendor/ExaModels.jl`: ExaModels 0.15.0; the Hessian sparsity probe takes its generic path for mixed
  leaves (a special case built a loop over `Val(true)` that `--trim` rejects).
- `vendor/JLLWrappers.jl` also `dlopen`s libblastrampoline for JLLs that depend on it, instead of calling
  its `eager_mode`, a dynamic loop over modules (not with `JLLWRAPPERS_LAZY=1`).

CI (`.github/workflows/pages.yml`) builds natively on `ubuntu-24.04-arm` with Julia
1.14.0-beta2 and `JULIA_CPU_TARGET=generic`, then deploys to GitHub Pages.

Local build (aarch64 Linux):

    juliac --output-exe jlpaint --bundle build --trim=safe --experimental app
    python3 tools/mkimage.py build jlpaint.img && web/build.sh jlpaint.img site

Needs a browser with JSPI: Chrome/Edge 137+ (incl. Android), Firefox 153+, Safari/iOS 27+.
