# Tech stack

```
 Julia (app/, raceline/)
   │  JuliaC: juliac --trim=safe        one ELF binary + the shared libraries it loads
   ▼
 aarch64 Linux binary                   JET checked it would trim before juliac tried
   │  tools/mkimage.py                  ext4 image: unused libraries dropped, the rest stripped, glibc added
   ▼
 51 MiB disk image (15 MiB gzipped on the wire)
   │  unkernel                          a real Linux kernel in WebAssembly, an aarch64 CPU emulator
   ▼
 your browser: <canvas> ⇄ /dev/fb0,  pointer events ⇄ evdev,  <form> ⇄ stdin/stdout
```

## The three that made it possible

- **[JuliaC](https://github.com/JuliaLang/JuliaC.jl)** and `--trim`: compiles only what `@main`
  can reach, into a standalone binary, no JIT, no sysimage of all of Base. Without it, Julia in
  this setting would be hundreds of MB and minutes of compilation in an emulator.
- **[JET](https://github.com/aviatesk/JET.jl)**: `report_opt` finds every runtime dispatch
  reachable from an entry point, which is exactly what `--trim` rejects, in seconds, with a call
  stack, instead of a failed 5-minute build. `tools/jet.jl` runs it on `@main` and on the
  planner thread in CI before `juliac`.
- **[unkernel](https://github.com/pithings/unkernel)**: a Linux kernel compiled to WebAssembly,
  with a framebuffer, evdev input, block devices over HTTP Range requests, SMP on Web Workers, and
  pipes to JavaScript. The app is an ordinary Linux program; nothing in it knows about the browser.

## Wiring: pixels, touch, controls

**Pixels.** The app owns one `Matrix{UInt32}` laid out like the framebuffer, and Cairo draws into
it in place, a `CairoImageSurface` over the same memory. Only changed rows are written out:

```julia
frame = zeros(UInt32, w, h)                      # column-major (w, h) = row-major rows of w pixels
ctx = CairoContext(CairoImageSurface(frame, Cairo.FORMAT_RGB24; flipxy = false))
# … draw with Cairo / Luxor into ctx …
@ccall pwrite(fb.fd::Cint, pointer(frame, (y0 - 1) * w + 1)::Ptr{UInt32}, (4w * nrows)::Csize_t, ((y0 - 1) * stride)::Int64)::Cssize_t
```

On the page, each animation frame copies the guest's framebuffer into one reused `ImageData`, only
if the guest produced a new frame:

```js
const img = new ImageData(size.width, size.height);
for (;;) { await new Promise(requestAnimationFrame); if (await vm.readFrame(img.data)) ctx.putImageData(img, 0, 0); }
```

**Touch.** Pointer events become an absolute tablet in the guest; the app reads `/dev/input/event*`:

```js
const point = (e) => { const b = canvas.getBoundingClientRect(); vm.evdev.moveTo((e.clientX - b.left) / b.width, (e.clientY - b.top) / b.height); };
canvas.addEventListener("pointerdown", (e) => { canvas.setPointerCapture(e.pointerId); point(e); vm.evdev.tabletButton(BTN_LEFT, true); });
```

```julia
while read(fd, ev, sizeof(InputEvent)) == sizeof(InputEvent)   # non-blocking, once per frame
    e.type == EV_ABS && e.code == 0 && (p.x = e.value / ABS_MAX * w)
    …
end
```

**Controls.** Plain HTML, described by the app. On startup it prints one line:

```
ui {"params":{"objective":"jerk","grip":9.81,"acceleration":4.0,"braking":8.0,"time_vs_smoothness":0.0},
    "ui":{"objective":{"label":"objective","options":["jerk","acceleration","curvature","energy"]},
          "grip":{"label":"grip μg, m/s²","min":3,"max":20}, …}}
```

`main.js` makes a `<form>`: a `<select>` per `options`, an `<input type=range>` per `min`/`max`,
an `<output>` for its value. One `input` listener sends the form's `FormData` as one JSON line on
the app's stdin; the Clear button sends `clear`:

```
{"objective":"curvature","grip":5,"acceleration":4,"braking":8,"time_vs_smoothness":0}
clear
```

On the Julia side that's `JSON.parse(line, Params)` into an immutable struct: no parsing code. The
app reports on stdout (raw `write(1, …)`), and the page shows it:

```
frame 1 ms, 48 fps
lap 18.53 s, step 28, 2779 ms, 2779 ms in all, done
```

**Threads.** `JULIA_NUM_THREADS=1,1`: the UI on the interactive thread, the planner on the default
one, two channels between them. Two CPUs need `SharedArrayBuffer`, so a cross-origin isolated page;
GitHub Pages can't send the headers, so the service worker adds them to every response.

## Getting rid of BLAS

MadNLP depends on BLAS (for MUMPS and dense KKT systems); with LDLFactorizations on sparse KKT
systems, it uses none. But loading MadNLP loaded libblastrampoline and two OpenBLAS builds (70 MB):

| what loaded BLAS | fix |
|---|---|
| OpenBLAS32_jll's `__init__` (forwards to LBT) | vendored: skipped with `JLLWRAPPERS_LAZY=1` |
| MadNLP's `__init__` (LP64 forward for MUMPS) | moved to `MumpsSolver` construction |
| `set_blas_num_threads` | `blas_num_threads = 0`: leave BLAS alone |
| `dot`, `norm`, `axpy!` from LinearAlgebra | MadNLP's own: loops on dense float vectors (`blasfree.jl`) |

`mkimage.py`'s trace then saw no BLAS loaded, and left it out. The trace is the ground truth: if
any of these regresses, BLAS is traced as loaded, kept, and the image grows again.

## Slimming the image

| step | measured |
|---|---|
| FFMPEG and Rsvg as Luxor extensions (weak deps): no codecs, no librsvg | 132 → 62 MiB (x86) |
| lazy JLLs (`JLLWRAPPERS_LAZY=1`, `dlopen` on first use) and Pango only when text is drawn | 89 → 44 libraries loaded |
| the NLP with MUMPS and BLAS, then LDLFactorizations and no BLAS | 73 → **51 MiB** (aarch64) |

`tools/mkimage.py`:

1. runs the binary once, rendering a PNG, with `LD_DEBUG=libs`: the libraries it really loads;
2. copies only those (and the binary, glibc, locales), stripped;
3. builds the ext4 image, and checks the slimmed image renders the **same PNG**.

On the wire: gzipped (15 MiB), streamed through the service worker, which decompresses as bytes
arrive and answers the kernel's Range requests as soon as their bytes are in; then it's cached
whole, content-addressed (`jlpaint-<hash>.img`), and a repeat visit starts offline.

## The next tier

What would simplify or speed this up the most, by layer (the gains are estimates, not measurements):

| layer | change | unlocks |
|---|---|---|
| unkernel | native floating point (wasm `f64` ops instead of an interpreted FPU) | the solver several× faster: most of its time is FP |
| unkernel | a JIT of hot aarch64 blocks to wasm (with NEON → wasm SIMD) | everything faster, by a large constant factor |
| unkernel | a shared framebuffer (`SharedArrayBuffer` → `ImageData` without a copy) | one less copy a frame |
| Julia | `juliac` targeting wasm32/wasm64 directly (a wasm runtime: GC, tasks, threads) | no kernel, no emulator: native wasm speed, KBs instead of MBs of boot |
| Julia | `--trim` dropping more of the runtime (codegen, unused stdlibs) | a smaller binary and `libjulia-internal` |
| Julia | static linking of JLL libraries into the binary | no `dlopen`, no lazy-JLL patches, one file |
| LLVM | the wasm backend with exceptions and stack switching for Julia's tasks | Julia's `try`/`catch` and `@spawn` in wasm, without the kernel |
| wasm | stack switching (beyond JSPI), memory64, relaxed SIMD | tasks without a Linux scheduler, >4 GB, faster linear algebra |
| browser | WebGPU compute | batched model evaluation (many replans, or many tracks) on the GPU |

The biggest single step is direct-to-wasm Julia: the whole Linux layer (kernel, glibc, ELF loader,
the 15 MiB download, the 3-5 s boot) goes, leaving the trimmed program, compiled to wasm. That
already works, with WasmCodegen: [Direct to WebAssembly](@ref). The cheapest step for the Linux
version is native FP in unkernel: no change to this repository at all.

## CI

Every push, on an arm64 runner: JET, `juliac --trim`, the PNG smoke test (every objective, a replan),
the image, Playwright end to end in Chromium (as a Pixel 7, with and without a worker, with a flaky
network) and Firefox, then these docs, with their images drawn from the code and the browser test's
screenshot. `main` deploys the app to GitHub Pages, and the docs under `/docs/`.
