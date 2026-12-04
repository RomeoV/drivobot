# A MadNLP linear solver on QDLDL: a pure-Julia, AMD-ordered LDLᵀ without pivoting, in place of
# MUMPS (which brings OpenBLAS32, METIS and gfortran). Without pivoting, a zero pivot means the
# KKT matrix is not quasidefinite: it is reported as singular (a zero in the inertia), and MadNLP's
# inertia correction regularizes (δw, δc) until it is.

struct QDLDLOptions <: MadNLP.AbstractOptions end

mutable struct QDLDLSolver{T} <: MadNLP.AbstractLinearSolver{T}
    tril::SparseMatrixCSC{T,Int32}   # MadNLP's KKT matrix, lower triangle; refreshed before factorize!
    F::QDLDL.QDLDLFactorisation{T,Int}
    to::Vector{Int}                  # tril.nzval[k] goes to F's (permuted, upper) triuA.nzval[to[k]]
    ok::Bool                         # the last factorization had no zero pivot
end

function QDLDLSolver(tril::SparseMatrixCSC{T}; opt = nothing, logger = nothing) where {T}
    # the upper triangle is the transpose; carry each entry's index through to find where it lands
    idx = SparseMatrixCSC(size(tril)..., Vector{Int}(tril.colptr), Vector{Int}(tril.rowval), collect(1.0:nnz(tril)))
    triu = SparseMatrixCSC(transpose(idx))
    F = QDLDL.qdldl(triu; logical = true)    # symbolic only: the values are not there yet
    to = similar(triu.rowval)
    to[Int.(triu.nzval)] = F.workspace.AtoPAPt
    return QDLDLSolver{T}(tril, F, to, false)
end

function MadNLP.factorize!(M::QDLDLSolver)
    w = M.F.workspace
    w.triuA.nzval[M.to] .= M.tril.nzval
    M.F.logical[] = false
    A = w.triuA
    pos = QDLDL.QDLDL_factor!(A.n, A.colptr, A.rowval, A.nzval, w.Lp, w.Li, w.Lx, w.D, w.Dinv, w.Lnz,
                              w.etree, w.bwork, w.iwork, w.fwork, false, w.Dsigns,
                              w.regularize_eps, w.regularize_delta, w.regularize_count)
    M.ok = pos >= 0
    M.ok && (w.positive_inertia[] = pos)
    return M
end

MadNLP.solve_linear_system!(M::QDLDLSolver{T}, rhs::Vector{T}) where {T} = (M.ok && QDLDL.solve!(M.F, rhs); rhs)
MadNLP.is_inertia(::QDLDLSolver) = true
function MadNLP.inertia(M::QDLDLSolver)
    n = size(M.tril, 1)
    M.ok || return (0, n, 0)
    pos = M.F.workspace.positive_inertia[]
    return (pos, 0, n - pos)
end
MadNLP.input_type(::Type{QDLDLSolver}) = :csc
MadNLP.default_options(::Type{QDLDLSolver}) = QDLDLOptions()
MadNLP.improve!(::QDLDLSolver) = false
MadNLP.introduce(::QDLDLSolver) = "QDLDL"
MadNLP.is_supported(::Type{QDLDLSolver}, ::Type{T}) where {T<:AbstractFloat} = true
