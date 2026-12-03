# The SCP subproblem written with sparse matrix algebra, as in the problem statement: the
# reference that the in-place, stencil-based assembly in RaceLine.assemble! must reproduce.
using RaceLine, LinearAlgebra, SparseArrays
import Clarabel
import RaceLine: V2, rot, centerline

"The same differences as sparse matrices acting on stacked 2D points."
function dmats(N)
    circ(st) = sparse([k for k in 1:N for _ in st], [mod1(k + o, N) for k in 1:N for (o, _) in st],
                      Float64[c for _ in 1:N for (_, c) in st], N, N)
    I2 = sparse(1.0I, 2, 2)
    kron(circ(RaceLine.S1) * N, I2), kron(circ(RaceLine.S2) * N^2, I2), kron(circ(RaceLine.S3) * N^3, I2)
end

"The SCP subproblem around the current iterate, in Clarabel's form: min ½x'Px + q'x, b - Ax ∈ K."
function subproblem(pl::Planner, D = dmats(pl.prm.N))
    (; tr, prm, θ, n, s0, J0) = pl
    N, L, nx, iσ = prm.N, tr.L, 2prm.N + 1, 2prm.N + 1
    D1, D2, D3 = D
    cbar, G = zeros(2N), spzeros(2N, nx)          # p = cbar + G x  (stacked 2D points)
    for k in 1:N
        c, dc, ddc = centerline(tr, θ[k])
        t = normalize(dc)
        Nk, dNk = rot(t), rot((ddc - dot(t, ddc) * t) / norm(dc))
        cbar[2k-1:2k] = c
        G[2k-1:2k, 2k-1] = (dc + n[k] * dNk) / L
        G[2k-1:2k, 2k] = Nk
    end
    D1c, D2c, D3c = D1 * cbar, D2 * cbar, D3 * cbar
    D1G, D2G, D3G = D1 * G, D2 * G, D3 * G
    w = 2 / (N * J0)
    P = w * (D3G' * D3G)
    q = w * (D3G' * D3c); q[iσ] += prm.λ
    # linearized longitudinal acceleration t̄·a + (ā⊥/‖v̄‖)·v, at the current iterate
    xbar = zeros(nx); xbar[2:2:2N] = n
    pbar = cbar + G * xbar
    D1p, D2p = D1 * pbar, D2 * pbar
    Tt, Wv = spzeros(N, 2N), spzeros(N, 2N)
    for k in 1:N
        v̄, ā = V2(D1p[2k-1], D1p[2k]), V2(D2p[2k-1], D2p[2k])
        t = normalize(v̄)
        Tt[k, 2k-1:2k] = t
        Wv[k, 2k-1:2k] = (ā - dot(ā, t) * t) / norm(v̄)
    end
    gA, gb = Tt * D2G + Wv * D1G, Tt * D2c + Wv * D1c
    sel(cols, c = 1.0) = sparse(1:N, cols, fill(c, N), N, nx)   # row k: c x[cols[k]]
    Eu, En = sel(1:2:2N), sel(2:2:2N)
    Eu1 = sel([3:2:2N; 1])                            # u_{k+1}
    Σ(c) = sel(fill(iσ, N), c)                        # c σ in every row
    dθ = [θ[mod1(k + 1, N)] - θ[k] + (k == N) for k in 1:N]
    socA = -[Σ(prm.μg * s0); D2G]                     # rows (σ_k; a_k), reordered per cone below
    socb = [zeros(N); D2c]
    perm = vec([r == 0 ? k : N + 2(k - 1) + r for r in 0:2, k in 1:N])
    # (folds over one element type: a long literal vcat dispatches dynamically under --trim)
    A = foldl(vcat, [sparse([1], [1], [1.0], 1, nx), gA - Σ(prm.a_drive * s0), -gA - Σ(prm.a_brake * s0),
                      En, -En, (Eu - Eu1) / L, Eu, -Eu, En, -En, socA[perm, :]])
    b = reduce(vcat, [[0.0], -gb, gb, fill(tr.w / 2, 2N), dθ, fill(pl.δu, 2N), pl.δn .+ n, pl.δn .- n, socb[perm]])
    cones = Clarabel.SupportedCone[Clarabel.ZeroConeT(1); Clarabel.NonnegativeConeT(9N); fill(Clarabel.SecondOrderConeT(3), N)]
    return P, q, A, b, cones, D3G, D3c
end
