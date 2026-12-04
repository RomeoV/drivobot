@kwdef mutable struct LDLFactorizationsOptions <: AbstractOptions
end
const LDLF = LDLFactorizations

# the factorization's type in full (LDLFactorization{T, Int32} leaves two parameters open: calls on it
# would dispatch at run time, which `juliac --trim` rejects)
mutable struct LDLSolver{T, F <: LDLF.LDLFactorization{T, Int32}} <: AbstractLinearSolver{T}
    inner::F
    tril::SparseMatrixCSC{T,Int32}
    full::SparseMatrixCSC{T,Int32}
    tril_to_full_view::SubVector{T,Vector{T},Vector{Int}}
    opt::LDLFactorizationsOptions
    logger::MadNLPLogger
end

function LDLSolver(
    tril::SparseMatrixCSC{T};
    opt=LDLFactorizationsOptions(), logger=MadNLPLogger(),
) where T
    # TODO: convert tril to triu, not full
    full, tril_to_full_view = get_tril_to_full(T,tril)

    return LDLSolver(
        # ordered by CliqueTrees (pure Julia, AMF) rather than AMD (SuiteSparse, C): runs anywhere, also in Wasm
        LDLF.ldl(full, T; P = first(CliqueTrees.permutation(full))),   # (with T: no copy of `full`)
        tril, full, tril_to_full_view, opt, logger
    )
end

function factorize!(M::LDLSolver)
    M.full.nzval .= M.tril_to_full_view
    LDLF.ldl_factorize!(M.full, M.inner)
    return M
end

function solve_linear_system!(M::LDLSolver{T},rhs::Vector{T}) where T
    # If the factorization failed, we return the same
    # rhs to enter into a primal-dual regularization phase.
    LDLF.factorized(M.inner) && ldiv!(M.inner, rhs)   # (ldiv! throws on a failed factorization)
    return rhs
end

is_inertia(::LDLSolver) = true
function inertia(M::LDLSolver)
    (m, n) = size(M.tril)
    # a zero pivot stops the factorization: report the matrix as singular, so MadNLP regularizes
    LDLF.factorized(M.inner) || return (0, n, 0)
    (pos, zero, neg) = (0, 0, 0)
    D = getfield(M.inner, :d)   # the pivots; `.D` (a Diagonal) goes through getproperty, not inferred
    for i=1:n
        d = D[i]
        if d > 0
            pos += 1
        elseif d == 0
            zero += 1
        else
            neg += 1
        end
    end
    return pos, zero, neg
end
input_type(::Type{LDLSolver}) = :csc
default_options(::Type{LDLSolver}) = LDLFactorizationsOptions()

function improve!(M::LDLSolver)
    return false
end
const LDLF_VERSION = pkgversion(LDLF)   # at load time
introduce(::LDLSolver) = "LDLFactorizations v$LDLF_VERSION"
is_supported(::Type{LDLSolver},::Type{T}) where T <: AbstractFloat = true
