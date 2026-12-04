# Tech stack

```
 Julia (app/, raceline/)
   │  juliac --trim=safe          one ELF binary + the shared libraries it loads
   ▼
 aarch64 Linux binary
   │  tools/mkimage.py           ext4 image: unused libraries dropped, the rest stripped, glibc added
   ▼
 51 MiB disk image (.img.gz on the wire, 15 MiB)
   │  unkernel                   a real Linux kernel compiled to WebAssembly, an aarch64 CPU emulator
   ▼
 your browser: <canvas> ⇄ /dev/fb0, touch ⇄ evdev, <form> ⇄ stdin/stdout
```

## The app

`JlPaint` (`app/`) is an ordinary Julia program with an `@main`. It opens `/dev/fb0`, draws
with Cairo.jl (strokes, the track, the line) and Luxor (the Julia logo), and reads touch from
`/dev/input/event*`. Nothing in it knows about the browser.

```sh
juliac --output-exe jlpaint --bundle build --trim=safe --experimental app
./build/bin/jlpaint --png out.png   # without a framebuffer: plans a scripted track
```

## Two threads

`JULIA_NUM_THREADS=1,1`: the UI loop runs on the interactive thread at ~60 fps; the planner runs on
the default one. They talk through two channels:

```julia
struct Job    # UI → planner: plan a new track, or (tr === nothing) replan with new params; or stop
    gen::Int; tr::Union{Nothing,Track}; prm::RaceLine.Params; stop::Bool
end
struct Plan   # planner → UI: an iterate of the solve (at most one a frame), and its end
    gen::Int; p::Vector{V2}; v::Vector{Float64}; lap::Float64
    iters::Int; ok::Bool; done::Bool; step_ns::UInt64; total_ns::UInt64
end
```

MadNLP calls a callback at every iterate; it sends the line to the UI (at most one per 16 ms) and
returns `false`, stopping the solve, as soon as a new job is waiting. So drawing never waits for the
solver, and a new track or setting interrupts it.

Two CPUs need `SharedArrayBuffer`, so a cross-origin isolated page. GitHub Pages can't send the
headers; the service worker (`web/sw.js`) adds them to every response (a first visit reloads once).

## The page ⇄ the app

The controls are plain HTML, described by the app. On startup it prints one line:

```
ui {"params":{"objective":"jerk","grip":9.81,"acceleration":4.0,"braking":8.0,"time_vs_smoothness":0.0},
    "ui":{"objective":{"label":"objective","options":["jerk","acceleration","curvature","energy"]},
          "grip":{"label":"grip μg, m/s²","min":3,"max":20}, …}}
```

`web/main.js` renders a `<select>` for `options`, an `<input type=range>` for `min`/`max`, and
sends the whole form back on every edit, one JSON line on stdin:

```
{"objective":"curvature","grip":5,"acceleration":4,"braking":8,"time_vs_smoothness":0}
clear
```

On the Julia side that is `JSON.parse(line, Params)` into an immutable struct: no parsing code.
The app reports on stdout, and the page shows it:

```
frame 1 ms, 48 fps
lap 18.53 s, step 28, 2779 ms, 2779 ms in all, done
```

## A small image

| | libraries loaded | image |
|---|---|---|
| everything `dlopen`ed in `__init__` | 89 | 132 MiB (x86) |
| lazy JLLs (`JLLWRAPPERS_LAZY=1`), Pango on first text | 44 | 62 MiB |
| no BLAS (LDLFactorizations instead of MUMPS) | fewer | **51 MiB** |

`mkimage.py` runs the binary once with `LD_DEBUG=libs`, keeps only the libraries it actually
loads, and checks that the slimmed image renders the same PNG.

The service worker downloads the image once, gzipped, decompresses it as it streams, and answers
the kernel's HTTP Range requests as soon as their bytes are in; a repeat visit starts offline.

## CI

Every push: JET (no runtime dispatch reachable from `@main`), `juliac --trim`, the PNG smoke test,
the image, then Playwright end-to-end in Chromium (as a Pixel 7, with and without a worker, with a
flaky network) and Firefox: paint, clear, draw a loop, wait for the racing line, move a slider,
wait for the replan. `main` deploys to GitHub Pages, these docs under `/docs/`.
