# Static checks for the app, run with: julia --project=tools tools/jet.jl
#  - report_package: type errors anywhere in the package (MethodErrors, undefined names, ...)
#  - report_opt: runtime dispatch reachable from an entry point -- what `juliac --trim` rejects --
#    from the app's @main and its planner thread (a spawned task: not reached from @main), and from
#    the SCP planner with each KKT solver (the app uses the NLP planner, which it reaches)
pushfirst!(LOAD_PATH, joinpath(@__DIR__, "..", "app"))
using JET, JlPaint  # JlPaint.L is Luxor
using RaceLine
const Clarabel, MadNLP, ExaModels = RaceLine.Clarabel, RaceLine.MadNLP, RaceLine.ExaModels
using RaceLine: Planner, QDLDLKKT

mods = (JlPaint, JlPaint.L, JlPaint.Cairo, RaceLine, Clarabel, MadNLP, ExaModels)
results = [
    report_package(JlPaint; target_modules = (JlPaint,)),
    report_package(RaceLine; target_modules = (RaceLine,)),
    report_opt(JlPaint.main, (Vector{String},); target_modules = mods),
    report_opt(JlPaint.planner, (Channel{JlPaint.Job}, Channel{JlPaint.Plan}); target_modules = mods),
    (report_opt(f, (Planner{K},); target_modules = mods)
     for f in (RaceLine.step!, RaceLine.solve_subproblem!), K in (QDLDLKKT, BandedKKT{Float64}))...,
]
foreach(display, results)
exit(any(r -> !isempty(JET.get_reports(r)), results))
