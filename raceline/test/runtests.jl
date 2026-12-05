using Test, LinearAlgebra
import Clarabel
include("demo.jl")
include("reference.jl")

@testset "subproblem: in-place assembly matches the sparse-algebra reference" begin
    pl = Planner(demo_track(), Params(λ = 10.0))
    for _ in 1:2; RaceLine.step!(pl); end              # away from n = 0
    P, q, A, b, cones, _ = subproblem(pl)
    xref = Clarabel.solve!(Clarabel.Solver(P, q, A, b, cones, RaceLine.SETTINGS)).x
    x = RaceLine.solve_subproblem!(pl)
    # the same data, except that u₁ (fixed by θ₁ = 0) is out of every row instead of in an equality
    @test norm(pl.A.M[:, 2:end] - A[2:end, 2:end], Inf) < 1e-12 * norm(A, Inf) && pl.b ≈ b[2:end]
    @test norm(pl.P.M[2:end, 2:end] - triu(P)[2:end, 2:end], Inf) < 1e-12 * norm(P, Inf) && pl.q[2:end] ≈ q[2:end]
    @test norm(x - xref, Inf) < 1e-5 * norm(xref, Inf)       # interior-point tolerance
end

@testset "SCP on the demo track" begin
    pl = solve!(Planner(demo_track(), Params(λ = 10.0)))
    @test pl.done && laptime(pl) < 18.2
    @test maximum(abs, pl.n) <= demo_track().w / 2 + 1e-9
    @test issorted(pl.θ) && pl.θ[1] == 0
end

@testset "banded KKT solver: the same steps as QDLDL" begin
    pq, pb = Planner(demo_track()), Planner(demo_track(); kkt = BandedKKT{Float64})
    xq, xb = RaceLine.solve_subproblem!(pq), RaceLine.solve_subproblem!(pb)
    @test norm(xb - xq, Inf) < 1e-3 * norm(xq, Inf)          # it stops at ALMOST_SOLVED: see the docstring
    @test pb.solver.kktsystem.kktsolver.b == 18           # 2 × (2 variables × 4-block stencil reach) + 2
    @test laptime(solve!(pb)) ≈ laptime(solve!(pq)) rtol = 1e-4
end

@testset "retarget!: less grip, replanned from the current line" begin
    pl = solve!(Planner(demo_track(), Params(λ = 10.0)))
    T0, steps = laptime(pl), pl.iters
    retarget!(pl, Params(λ = 10.0, μg = 6.0))
    @test !pl.done && laptime(pl) > T0                 # the same line, rescaled to the new limit
    T1 = laptime(pl)
    solve!(pl)
    @test pl.done && laptime(pl) <= T1 && pl.iters < steps + 10
    @test laptime(pl) ≈ laptime(solve!(Planner(demo_track(), Params(λ = 10.0, μg = 6.0)))) rtol = 0.02
end

@testset "NLP (ExaModels + MadNLP): the exact problem, at least as good as the SCP" begin
    prm = Params(λ = 10.0)
    nl, sc = NLPPlanner(demo_track(), prm), solve!(Planner(demo_track(), prm))
    @test RaceLine.step!(nl) && nl.done
    f(pl) = RaceLine.objective(sc, RaceLine.exact(positions(pl), prm)...)   # the SCP's own objective, on each line
    @test f(nl) <= f(sc) * (1 + 2e-3)                 # both stop at tolerance 1e-3: within 0.2% of the optimum
    @test maximum(abs, nl.n) <= demo_track().w / 2 + 1e-6 && nl.θ[1] == 0
    T0 = laptime(nl)
    retarget!(nl, Params(λ = 10.0, μg = 6.0))
    @test !nl.done && laptime(nl) > T0                 # the same line, rescaled to the new limit
    @test RaceLine.step!(nl) && nl.iters < 25            # warm: from the last primal-dual point
    @test laptime(nl) ≈ laptime(solve!(Planner(demo_track(), Params(λ = 10.0, μg = 6.0)))) rtol = 0.02
end

@testset "NLP: progress at each iterate; an interrupted solve continues from where it stopped" begin
    seen = Ref(0)
    nl = NLPPlanner(demo_track(), Params(λ = 10.0); progress = (θ, n, s) -> (seen[] += 1; seen[] != 10))
    @test !RaceLine.step!(nl) && !nl.done && nl.iters == 9   # stopped at the 10th callback
    @test RaceLine.step!(nl) && nl.done && seen[] > 10
    ref = NLPPlanner(demo_track(), Params(λ = 10.0)); RaceLine.step!(ref)
    @test laptime(nl) ≈ laptime(ref) rtol = 1e-3
end

@testset "NLP: objectives are parameters; switching replans warm" begin
    prm = Params(λ = 10.0)
    nl = NLPPlanner(demo_track(), prm); RaceLine.step!(nl)
    for o in RaceLine.OBJECTIVES
        retarget!(nl, Params(λ = 10.0, objective = o))
        @test RaceLine.step!(nl) && nl.iters < 30
    end
end

@testset "NLP: top speed and downforce" begin
    pl = NLPPlanner(demo_track(), Params(λ = 10.0)); RaceLine.step!(pl)
    v = maximum(speeds(pl))
    capped = NLPPlanner(demo_track(), Params(λ = 10.0, vmax = 0.8v)); RaceLine.step!(capped)
    @test maximum(speeds(capped)) ≤ 0.8v * 1.001 && laptime(capped) > laptime(pl)
    winged = NLPPlanner(demo_track(), Params(λ = 10.0, downforce = 0.01)); RaceLine.step!(winged)
    @test winged.done && laptime(winged) < laptime(pl)
end

@testset "NLP: started along a line (start_along), it converges fast to the same lap" begin
    prm = Params(λ = 10.0)
    pl = NLPPlanner(demo_track(), prm); RaceLine.step!(pl)
    θ, n = start_along(demo_track(), positions(pl), prm)
    again = NLPPlanner(demo_track(), prm, θ, n); RaceLine.step!(again)
    @test again.done && again.iters ≤ pl.iters && isapprox(laptime(again), laptime(pl); rtol = 0.01)
end
