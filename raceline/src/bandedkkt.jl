"""
    BandedKKT{T}

A KKT solver for Clarabel (`Solver(…; kkt = BandedKKT{Float64})`) for problems whose variables
1…n-1 form a periodic chain and whose last variable couples to all of them, like the racing-line
subproblem. It eliminates z from

    [P   Aᵀ ] [x]   [rx]
    [A  -Hₛ ] [z] = [rz],      Hₛ block diagonal (one block per cone),

and factors the reduced matrix H = P + AᵀHₛ⁻¹A. Ordering the chain 1, n-1, 2, n-2, … folds its
periodic band into a plain band (twice as wide), so H is a band plus a dense last row: its
Cholesky factor has the same "arrow" shape and costs O(n b²) for half bandwidth b.
Hₛ⁻¹ is formed in closed form, and some of the accuracy lost to the conditioning of H late in
the solve (cond H ≈ cond(full KKT)², 1e13 here) is recovered by iterative refinement; Clarabel
still ends at ALMOST_SOLVED (≈1e-4 relative), which is plenty for an SCP step.

On the racing-line subproblem at N = 100 this updates and factors in ≈0.05 ms, against ≈0.06 ms
for QDLDL on the full quasi-definite KKT system: sparse LDL with a fill-reducing ordering is
already linear in N on this pattern, and Clarabel's own per-iteration work (≈0.1 ms) dominates.
"""
mutable struct BandedKKT{T} <: Clarabel.AbstractKKTSolver{T}
    P::SparseMatrixCSC{T,Int}; A::SparseMatrixCSC{T,Int}   # the solver's own (scaled) data
    cones::Vector{Tuple{UnitRange{Int},UnitRange{Int}}}     # per cone: its rows, its packed Hₛ block
    Hs::Vector{T}; Hi::Vector{T}                            # Hₛ blocks and their inverses, packed
    pos::Vector{Int}; b::Int                                # band order of each variable, half bandwidth
    L::Matrix{T}                                            # L[d+1, i] = L(i, i-d), band rows in band order
    La::Vector{T}                                           # the arrow (last) row of L
    pmap::Vector{Int}                                       # where P.nzval[t] goes in [vec(L); La]
    scatter::Vector{NTuple{4,Int}}                          # (where, Hi index, A.nzval index, A.nzval index)
    ε::T                                                    # static regularization
    rx::Vector{T}; rz::Vector{T}                            # right-hand side
    x::Vector{T}; z::Vector{T}                              # solution
    r::Vector{T}; e::Vector{T}; dx::Vector{T}               # reduced right-hand side, its residual, a correction
    wz::Vector{T}; dz::Vector{T}; y::Vector{T}              # workspace (y: in band order)
end

"Where entry (p, q) of the lower triangle (band order, n variables, half bandwidth b) is in [vec(L); La]."
slot(p, q, n, b) = p < q ? slot(q, p, n, b) : p == n ? (b + 1) * (n - 1) + q : (p - 1) * (b + 1) + p - q + 1

function BandedKKT{T}(P, A, cones::Clarabel.CompositeCone{T}, m::Int, n::Int, settings::Clarabel.Settings{T}) where {T}
    pos = zeros(Int, n)
    for (p, i) in enumerate(i for k in 1:cld(n - 1, 2) for i in (k, n - k) if k <= n - k)
        pos[i] = p                                          # (k = n - k, the middle, only once)
    end
    pos[n] = n
    # every product Hₛ⁻¹[ra, rb] A[ra, i] A[rb, j] that lands in H[i, j]: (i, j, Hi index, A index, A index)
    At = copy(transpose(SparseMatrixCSC(m, n, A.colptr, A.rowval, collect(1:nnz(A)))))
    blk = collect(zip(cones.rng_cones, cones.rng_blocks))
    entries = NTuple{3,Int}[]                               # (row, row, Hi index) of each block entry
    for (rows, hb) in blk
        length(hb) == length(rows) && (append!(entries, zip(rows, rows, hb)); continue)
        for a in 1:3, c in 1:3
            push!(entries, (rows[a], rows[c], hb[max(a, c)*(max(a, c)-1)÷2+min(a, c)]))
        end
    end
    terms = [(At.rowval[t], At.rowval[t2], h, At.nzval[t], At.nzval[t2])
             for (ra, rb, h) in entries for t in nzrange(At, ra) for t2 in nzrange(At, rb)]
    lower = [(pos[i], pos[j]) for j in 1:n for i in view(P.rowval, nzrange(P, j))]
    append!(lower, (pos[i], pos[j]) for (i, j) in terms)
    b = maximum(abs(p - q) for (p, q) in lower if max(p, q) < n)
    pmap = [slot(pos[i], pos[j], n, b) for j in 1:n for i in view(P.rowval, nzrange(P, j))]
    scatter = [(slot(pos[i], pos[j], n, b), h, t, t2) for (i, j, h, t, t2) in terms if pos[i] >= pos[j]]
    nh = last(cones.rng_blocks[end])
    BandedKKT{T}(P, A, blk, zeros(T, nh), zeros(T, nh), pos, b, zeros(T, b + 1, n - 1), zeros(T, n), pmap, scatter,
                 settings.static_regularization_constant, zeros(T, n), zeros(T, m),
                 zeros(T, n), zeros(T, m), zeros(T, n), zeros(T, n), zeros(T, n), zeros(T, m), zeros(T, m), zeros(T, n))
end

Clarabel.kktsolver_linear_solver_info(k::BandedKKT) = Clarabel.LinearSolverInfo(:banded, 1, true, nnz(k.A), length(k.L))
Clarabel.kktsolver_update_P!(::BandedKKT, P) = nothing     # P and A are read at every factorization
Clarabel.kktsolver_update_A!(::BandedKKT, A) = nothing

# a packed Hₛ block: a diagonal (nonnegative cone, one entry per row) or the upper triangle of a 3×3 (SOC)
sym3(h) = SMatrix{3,3}(h[1], h[2], h[4], h[2], h[3], h[5], h[4], h[5], h[6])
pack3(M) = (M[1, 1], M[1, 2], M[2, 2], M[1, 3], M[2, 3], M[3, 3])
"out = H v for the packed block diagonal H (Hₛ or its inverse)."
function blockmul!(out, k::BandedKKT, H, v)
    for (rows, hb) in k.cones
        if length(hb) == length(rows)
            for (r, h) in zip(rows, hb); out[r] = H[h] * v[r]; end
        else
            out[rows] = sym3(view(H, hb)) * SVector{3}(view(v, rows))
        end
    end
    return out
end

"Entry w of [vec(L); La] += v."
@inline addat!(k::BandedKKT, w, v) = w <= length(k.L) ? (k.L[w] += v) : (k.La[w-length(k.L)] += v)

function Clarabel.kktsolver_update!(k::BandedKKT{T}, cones::Clarabel.CompositeCone{T}) where {T}
    (; L, La, Hi) = k
    Clarabel.get_Hs!(cones, k.Hs)
    for (c, (rows, hb)) in zip(cones, k.cones)              # Hₛ⁻¹ in closed form: Hₛ is near singular late on
        if c isa Clarabel.SecondOrderCone                    # Hₛ = η²(2wwᵀ - J), wᵀJw = 1  ⟹  Hₛ⁻¹ = η⁻²(2JwwᵀJ - J)
            Jw, J = SVector(c.w[1], -c.w[2], -c.w[3]), SDiagonal(1.0, -1.0, -1.0)
            Hi[hb] .= pack3((2 * Jw * Jw' - J) / c.η^2)
        else
            Hi[hb] .= inv.(view(k.Hs, hb))
        end
    end
    fill!(L, 0); fill!(La, 0)
    view(L, 1, :) .= k.ε; La[end] = k.ε
    for (w, v) in zip(k.pmap, k.P.nzval); addat!(k, w, v); end
    Av = k.A.nzval
    @inbounds for (w, h, t, t2) in k.scatter; addat!(k, w, Hi[h] * Av[t] * Av[t2]); end
    return factor!(k)
end

"In-place Cholesky of the band-plus-arrow matrix in (L, La)."
function factor!(k::BandedKKT{T}) where {T}
    (; L, La, b) = k
    nb = size(L, 2)
    @inbounds for i in 1:nb
        for j in max(1, i - b):i
            s = L[i-j+1, i]
            @simd for c in max(1, i - b):j-1
                s -= L[i-c+1, i] * L[j-c+1, j]
            end
            if j < i
                L[i-j+1, i] = s / L[1, j]
            else
                s > 0 || return false
                L[1, i] = sqrt(s)
            end
        end
    end
    @inbounds for j in 1:nb
        s = La[j]
        @simd for c in max(1, j - b):j-1
            s -= La[c] * L[j-c+1, j]
        end
        La[j] = s / L[1, j]
    end
    s = La[end] - sum(abs2, view(La, 1:nb))
    s > 0 || return false
    La[end] = sqrt(s)
    return true
end

"x = H⁻¹ r with the factor, r and x in the variables' own order."
function cholsolve!(x, k::BandedKKT, r)
    (; L, La, b, pos, y) = k
    nb = size(L, 2)
    for i in eachindex(r); y[pos[i]] = r[i]; end
    @inbounds for i in 1:nb                                 # L y = r
        s = y[i]
        for c in max(1, i - b):i-1; s -= L[i-c+1, i] * y[c]; end
        y[i] = s / L[1, i]
    end
    y[end] = (y[end] - dot(view(La, 1:nb), view(y, 1:nb))) / La[end]^2   # forward, and the first backward step
    @inbounds for i in nb:-1:1                              # Lᵀ x = y
        s = y[i] - La[i] * y[end]
        for c in i+1:min(nb, i + b); s -= L[c-i+1, c] * y[c]; end
        y[i] = s / L[1, i]
    end
    for i in eachindex(x); x[i] = y[pos[i]]; end
    return x
end

Clarabel.kktsolver_setrhs!(k::BandedKKT, rx, rz) = (k.rx .= rx; k.rz .= rz; nothing)

"Hx for H = P + AᵀHₛ⁻¹A (unregularized)."
function hmul!(out, k::BandedKKT, x)
    mul!(k.wz, k.A, x)
    mul!(out, k.A', blockmul!(k.dz, k, k.Hi, k.wz))
    mul!(out, Symmetric(k.P), x, 1, 1)
end

# x = H⁻¹(rx + AᵀHₛ⁻¹rz), z = Hₛ⁻¹(Ax - rz), refined on the reduced system: the residual of the
# full one is swamped by rounding in Hₛz once Hₛ is ill conditioned.
function Clarabel.kktsolver_solve!(k::BandedKKT{T}, lhsx, lhsz) where {T}
    (; x, z, r, e, dx, wz, rz) = k
    mul!(r, k.A', blockmul!(wz, k, k.Hi, rz)); r .+= k.rx
    cholsolve!(x, k, r)
    for _ in 1:3
        e .= r .- hmul!(e, k, x)
        norm(e, Inf) <= 1e-10 * norm(r, Inf) && break
        x .+= cholsolve!(dx, k, e)
    end
    mul!(wz, k.A, x)
    blockmul!(z, k, k.Hi, wz .-= rz)
    lhsx === nothing || (lhsx .= x)
    lhsz === nothing || (lhsz .= z)
    return all(isfinite, x) && all(isfinite, z)
end
