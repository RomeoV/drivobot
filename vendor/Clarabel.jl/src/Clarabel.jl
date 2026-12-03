module Clarabel
# Clarabel 0.11.1, cut down for `juliac --trim` (see vendor/README.md): zero, nonnegative and
# second-order cones; the KKT solver is a type parameter of `Solver` (QDLDL by default).

    using SparseArrays, LinearAlgebra, StaticArrays
    import QDLDL
    const DefaultFloat = Float64
    const DefaultInt   = Int64

    # Rust-like Option type
    const Option{T} = Union{Nothing,T}

    # internal constraint RHS limit
    get_infinity() = 1e20

    # no TimerOutputs: the sections are not timed, `timers` only times the whole solve
    macro timeit(timers, name, ex) esc(ex) end
    mutable struct Stopwatch; start::UInt64; end
    Stopwatch() = Stopwatch(time_ns())

    include("./utils/mathutils.jl")
    include("./utils/csc_assembly.jl")
    include("./cones/cone_api.jl")
    include("./cones/cone_types.jl")
    include("./cones/cone_dispatch.jl")
    include("./cones/compositecone_type.jl")
    include("./abstract_types.jl")
    include("./settings.jl")
    include("./statuscodes.jl")
    include("./types.jl")
    include("./presolver.jl")
    include("./variables.jl")
    include("./residuals.jl")
    include("./problemdata.jl")
    include("./info.jl")
    include("./solution.jl")
    include("./kktsolvers/direct-ldl/includes.jl")
    include("./kktsolvers/kktsolver_defaults.jl")
    include("./kktsolvers/kktsolver_directldl.jl")
    include("./kktsystem.jl")
    include("./solver.jl")
    include("./cones/coneops_defaults.jl")
    include("./cones/coneops_zerocone.jl")
    include("./cones/coneops_nncone.jl")
    include("./cones/coneops_socone.jl")
    include("./cones/coneops_compositecone.jl")
    include("./cones/coneops_symmetric_common.jl")
    include("./data_updating.jl")
end
