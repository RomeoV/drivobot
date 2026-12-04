# The docs' figures, drawn with Cairo; run from the repository root (commit the results):
#     julia --project=app docs/figures.jl
using Cairo, RaceLine, StaticArrays, LinearAlgebra
const R = RaceLine
const V2 = SVector{2,Float64}
const OUT = joinpath(@__DIR__, "src", "assets")
include(joinpath(@__DIR__, "..", "raceline", "test", "demo.jl"))   # demo_track, demo_points

# A track with long straights and hairpins: the objectives differ most there.
hairpin_points() = V2[(0, 0), (140, 0), (170, 20), (160, 50), (100, 60), (80, 90), (110, 120), (60, 140), (-20, 130), (-40, 70), (-30, 20)]
hairpin() = Track(hairpin_points(), 10.0; K = 10)

const BG, FG, GREY = (0.07, 0.07, 0.09), (0.85, 0.85, 0.85), (0.35, 0.35, 0.38)
speedcolor(f) = (f, 0.3, 1 - f)   # as the app: blue slow, red fast

"Panels of (title, draw(c, px)) side by side, each fitted to the track's bounding box."
function panels(file, tr, items; w = 420, h = 420, cols = length(items))
    rows = cld(length(items), cols)
    s = CairoRGBSurface(w * cols, h * rows); c = CairoContext(s)
    set_source_rgb(c, BG...); paint(c)
    q = [R.centerline(tr, (j - 1) / 400)[1] for j in 1:400]
    lo, hi = V2(minimum(first, q), minimum(last, q)) .- tr.w, V2(maximum(first, q), maximum(last, q)) .+ tr.w
    sc = min((w - 40) / (hi[1] - lo[1]), (h - 70) / (hi[2] - lo[2]))
    for (i, (title, draw)) in enumerate(items)
        x0, y0 = w * ((i - 1) % cols), h * ((i - 1) ÷ cols)
        px(p) = (x0 + 20 + sc * (p[1] - lo[1]), y0 + h - 20 - sc * (p[2] - lo[2]))
        borders(c, tr, px)
        draw(c, px)
        set_source_rgb(c, FG...); select_font_face(c, "Sans", 0, 0); set_font_size(c, 17)
        move_to(c, x0 + 20, y0 + 30); show_text(c, title)
    end
    write_to_png(s, joinpath(OUT, file)); println("wrote ", file)
end

function borders(c, tr, px)
    for side in (-1, 1)
        set_source_rgb(c, GREY...); set_line_width(c, 1.5)
        for j in 0:400
            p, d = R.centerline(tr, j / 400)[1:2]
            q = px(p + side * tr.w / 2 * R.rot(normalize(d)))
            j == 0 ? move_to(c, q...) : line_to(c, q...)
        end
        stroke(c)
    end
end
function polyline(c, px, p; closed = true, rgb = FG, lw = 2.0)
    set_source_rgb(c, rgb...); set_line_width(c, lw)
    move_to(c, px(p[1])...); foreach(q -> line_to(c, px(q)...), p[2:end]); closed && close_path(c); stroke(c)
end
function speedline(c, px, p, v; lw = 3.0, lo = minimum(v), hi = maximum(v))
    set_line_width(c, lw); set_line_cap(c, Cairo.CAIRO_LINE_CAP_ROUND)
    for k in eachindex(p)
        set_source_rgb(c, speedcolor((v[k] - lo) / max(hi - lo, 1e-9))...)
        move_to(c, px(p[k])...); line_to(c, px(p[mod1(k + 1, end)])...); stroke(c)
    end
end
dot(c, q, r = 3.0) = (arc(c, q..., r, 0, 2π); fill(c))
solved(tr, prm) = (pl = NLPPlanner(tr, prm); R.step!(pl); pl)

# 1. The track model: the drawn polyline, the fitted centerline c(θ), the borders, and a line
#    p_k = c(θ_k) + n_k N(θ_k) with a few samples' offsets.
let tr = demo_track(), pl = solved(tr, Params()), p = positions(pl)
    panels("track.png", tr, [
        ("drawn points → Fourier centerline c(θ)", (c, px) -> begin
            polyline(c, px, [R.centerline(tr, j / 400)[1] for j in 0:399]; rgb = (0.9, 0.7, 0.2))
            set_source_rgb(c, FG...); foreach(q -> dot(c, px(q), 4), demo_points())
        end),
        ("samples p_k = c(θ_k) + n_k N(θ_k)", (c, px) -> begin
            polyline(c, px, [R.centerline(tr, j / 400)[1] for j in 0:399]; rgb = GREY, lw = 1)
            speedline(c, px, p, speeds(pl); lw = 2)
            for k in 1:5:length(p)
                cl = R.centerline(tr, pl.θ[k])[1]
                set_source_rgb(c, 0.9, 0.7, 0.2); set_line_width(c, 1.5); move_to(c, px(cl)...); line_to(c, px(p[k])...); stroke(c)
                set_source_rgb(c, FG...); dot(c, px(p[k]), 2.5)
            end
        end)])
end

# 2. Harmonics: K = 2, 4, 8 on the same points (Lanczos-damped).
panels("fourier.png", demo_track(), [("K = $K", (c, px) -> begin
        tr = Track(demo_points(), 8.0; K)
        polyline(c, px, [R.centerline(tr, j / 400)[1] for j in 0:399]; rgb = (0.9, 0.7, 0.2))
        set_source_rgb(c, FG...); foreach(q -> dot(c, px(q), 4), demo_points())
    end) for K in (2, 4, 8)])

# 3. The objectives, on the hairpin track, at λ = 1: one speed scale for all four.
let tr = hairpin(), pls = [o => solved(tr, Params(λ = 1.0, objective = o)) for o in R.OBJECTIVES]
    lo, hi = extrema(reduce(vcat, speeds(pl) for (_, pl) in pls))
    panels("objectives.png", tr, [("$o: $(round(laptime(pl), digits = 2)) s", (c, px) -> speedline(c, px, positions(pl), speeds(pl); lo, hi))
                                  for (o, pl) in pls]; cols = 2)
    # speed profiles over normalized lap time
    s = CairoRGBSurface(900, 360); c = CairoContext(s); set_source_rgb(c, BG...); paint(c)
    cols = [(0.9, 0.7, 0.2), (0.3, 0.7, 1.0), (0.4, 0.9, 0.5), (1.0, 0.4, 0.4)]
    X(t) = 60 + 800t; Y(v) = 320 - 280 * (v - lo + 2) / (hi - lo + 4)
    set_source_rgb(c, GREY...); set_line_width(c, 1); move_to(c, X(0), Y(lo - 2)); line_to(c, X(1), Y(lo - 2)); stroke(c)
    set_font_size(c, 14)
    for v in ceil(Int, lo / 5) * 5:5:floor(Int, hi)
        set_source_rgb(c, GREY...); move_to(c, X(0), Y(v)); line_to(c, X(1), Y(v)); stroke(c)
        set_source_rgb(c, FG...); move_to(c, 15, Y(v) + 5); show_text(c, "$v")
    end
    for (i, (o, pl)) in enumerate(pls)
        v = speeds(pl); set_source_rgb(c, cols[i]...); set_line_width(c, 2)
        for k in eachindex(v); k == 1 ? move_to(c, X(0), Y(v[1])) : line_to(c, X((k - 1) / length(v)), Y(v[k])); end
        stroke(c); move_to(c, 80 + 200(i - 1), 25); show_text(c, "— $o")
    end
    set_source_rgb(c, FG...); move_to(c, X(1) - 260, 350); show_text(c, "speed (m/s) over normalized lap time τ")
    write_to_png(s, joinpath(OUT, "speeds.png")); println("wrote speeds.png")
end

# 4. λ, the weight of lap time: from smooth to fast (jerk).
panels("lambda.png", hairpin(), [begin
        pl = solved(hairpin(), Params(λ = λ))
        ("λ = $λ: $(round(laptime(pl), digits = 2)) s", (c, px) -> speedline(c, px, positions(pl), speeds(pl)))
    end for λ in (0.1, 1.0, 10.0)])

# 5. The solver's iterates (what the app draws live), from the starting line to the optimum.
let tr = hairpin(), its = Vector{V2}[]
    pl = NLPPlanner(tr, Params(); progress = (θ, n, s) -> (push!(its, R.positions(tr, collect(θ), collect(n))); true))
    R.step!(pl)
    panels("iterates.png", tr, [("$(length(its)) iterates", (c, px) -> for (i, p) in enumerate(its)
            f = (i - 1) / (length(its) - 1); polyline(c, px, p; rgb = (0.2 + 0.7f, 0.3 + 0.4f, 1 - 0.8f), lw = i == length(its) ? 3 : 1)
        end)]; w = 520, h = 520)
end

# 6. A replan: less grip, warm-started from the converged line.
let tr = hairpin(), pl = solved(tr, Params()), a = (positions(pl), speeds(pl), laptime(pl), pl.iters)
    retarget!(pl, Params(μg = 5.0)); R.step!(pl)
    b = (positions(pl), speeds(pl), laptime(pl), pl.iters)
    lo, hi = extrema(vcat(a[2], b[2]))
    panels("replan.png", tr, [("μg = $g: $(round(x[3], digits = 2)) s, $(x[4]) iterations", (c, px) -> speedline(c, px, x[1], x[2]; lo, hi))
                              for (g, x) in ((9.81, a), (5.0, b))])
end
