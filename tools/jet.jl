# Static checks for the app, run with: julia --project=tools tools/jet.jl
#  - report_package: type errors anywhere in the package (MethodErrors, undefined names, ...)
#  - report_opt from @main: runtime dispatch reachable from the entry point -- what `juliac --trim` rejects
pushfirst!(LOAD_PATH, joinpath(@__DIR__, "..", "app"))
using JET, JlPaint

results = [
    report_package(JlPaint; target_modules = (JlPaint,)),
    report_opt(JlPaint.main, (Vector{String},); target_modules = (JlPaint,)),
]
foreach(display, results)
exit(any(r -> !isempty(JET.get_reports(r)), results))
