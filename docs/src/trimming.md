# Trimming and vendored patches

`juliac --trim=safe` compiles only what's reachable from `@main`, and rejects the build if any call
can't be resolved at compile time. Most of the work was making packages statically dispatchable;
`tools/jet.jl` finds the problems before `juliac` does:

```sh
julia --project=tools tools/jet.jl   # package errors, and runtime dispatch reachable from @main and the planner
```

## Patterns that break `--trim`

| pattern | fix |
|---|---|
| `f(T, x)` with a type argument `T` (not specialized) | `f(::Type{T}, x) where {T}` |
| a field typed by a `UnionAll` (`LDLFactorization` without parameters) | a type parameter: `LDLSolver{T, F <: LDLFactorization{T, Int32}}` |
| keyword constructors carrying types | a positional constructor taking the component types |
| a `getproperty` overload (not folded by inference) | `getfield(x, :d)` |
| reassigning a field of a huge type (`setproperty!` converts) | reset its state instead |
| `__init__` doing work (`dlopen`, BLAS forwarding) | do it on first use |
| a `printstyled`/`stdout` logger | `Core.stdout` |

## Vendored packages

Each patch is its own commit on the unmodified source.

| package | patch |
|---|---|
| MadNLP 0.11 | positional typed constructor; typed barrier field; `Core.stdout` logger; re-solves from the callback's x0; `LDLSolver` reports a zero pivot as singular instead of throwing, with a concrete factorization type; no BLAS unless used (`blasfree.jl`: its own `dot`, `norm`, `axpy!`) |
| ExaModels 0.15 | the Hessian sparsity probe takes the generic path for mixed leaves |
| OpenBLAS32_jll | no BLAS forwarding at load with `JLLWRAPPERS_LAZY=1` (it loaded 70 MB) |
| JLLWrappers 1.8 | with `JLLWRAPPERS_LAZY=1`, libraries are `dlopen`ed on first use |
| LazyJLLWrappers 1.2.7 | a `const` lazy library path callback instead of an untyped global |
| Cairo.jl 1.1.1 | the Pango layout created on first use: no Pango, HarfBuzz, GLib without text |
| Luxor 4.6 | a typo fix, a typed pointer check, `julialogo` with concrete vectors; FFMPEG and Rsvg as extensions |
| Clarabel 0.11.1 | cut down for `--trim`: concrete solver type, only zero/nonnegative/second-order cones |
| QDLDL 0.4.1 | concrete `RefValue` fields |

## No BLAS

MadNLP needs BLAS only for MUMPS and dense KKT systems; with LDLFactorizations on sparse ones, it
needs none, but loading it pulled in libblastrampoline and two OpenBLAS builds. The patches defer
all of it to first use, and the image check (`tools/mkimage.py` traces what's loaded) drops them.

