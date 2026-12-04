"""
A tiny paint app: Cairo (strokes) and Luxor (the UI) draw into a buffer whose changed rows
are written to `/dev/fb0`; touch/mouse comes from evdev. Prints its frame time once a second.
Drag to paint, tap the red bar to clear. A stroke that closes on itself becomes a racetrack, and
its racing line is planned live (RaceLine) on a thread of its own, so drawing never waits for a
solve: one NLP solve (ExaModels + MadNLP) per job, sent back to the UI as a `Plan`, drawn, and printed on stdout.
Settings (`Params`, immutable) are edited with HTML controls on the page: JSON over stdin/stdout, see `Page`.
`jlpaint --png out.png` paints a scripted track, plans it, replans it with less grip, and writes a PNG (no framebuffer needed).
"""
module JlPaint
using Cairo, StaticArrays
using RaceLine: RaceLine, Track, NLPPlanner, retarget!, positions, speeds, laptime
import Luxor as L
import JSON
const V2 = SVector{2,Float64}
const MPP, WIDTH = 0.5, 12.0    # metres per pixel, track width in metres

# --- Linux plumbing: raw syscalls only (same constants on x86_64 and aarch64) ---
const O_RDWR, O_NONBLOCK = Cint(2), Cint(0o4000)
const FBIOGET_VSCREENINFO, FBIOGET_FSCREENINFO = Culong(0x4600), Culong(0x4602)
const EV_KEY, EV_REL, EV_ABS = 0x01, 0x02, 0x03
const BTN_LEFT, BTN_TOUCH, ABS_MAX = 0x110, 0x14a, 32767

struct InputEvent  # struct input_event on 64-bit Linux
    sec::Int64; usec::Int64; type::UInt16; code::UInt16; value::Int32
end

struct Fb
    fd::Cint; w::Int; h::Int; stride::Int
end
function Fb(path::String)
    fd = @ccall open(path::Cstring, O_RDWR::Cint)::Cint
    var, fix = zeros(UInt32, 40), zeros(UInt32, 20)
    @ccall ioctl(fd::Cint, FBIOGET_VSCREENINFO::Culong; var::Ptr{UInt32})::Cint
    @ccall ioctl(fd::Cint, FBIOGET_FSCREENINFO::Culong; fix::Ptr{UInt32})::Cint
    Fb(fd, Int(var[1]), Int(var[2]), Int(fix[13]))  # fb_fix_screeninfo.line_length is at byte 48
end
function present(fb::Fb, buf::Matrix{UInt32}, rows::UnitRange{Int})  # write only these rows
    isempty(rows) && return
    if fb.stride == 4fb.w
        @ccall pwrite(fb.fd::Cint, pointer(buf, (first(rows) - 1) * fb.w + 1)::Ptr{UInt32}, (4fb.w * length(rows))::Csize_t, ((first(rows) - 1) * fb.stride)::Int64)::Cssize_t
    else
        for y in rows
            @ccall pwrite(fb.fd::Cint, pointer(buf, (y - 1) * fb.w + 1)::Ptr{UInt32}, (4fb.w)::Csize_t, ((y - 1) * fb.stride)::Int64)::Cssize_t
        end
    end
end

open_inputs() = Cint[fd for fd in (@ccall open(joinpath("/dev/input", f)::Cstring, O_NONBLOCK::Cint)::Cint
                                   for f in readdir("/dev/input") if startswith(f, "event")) if fd >= 0]

mutable struct Pointer
    x::Float64; y::Float64; down::Bool; pressed::Bool  # `pressed` latches taps shorter than a frame
end

function poll!(p::Pointer, fds::Vector{Cint}, w::Int, h::Int)
    ev = Ref{InputEvent}()
    for fd in fds
        while (@ccall read(fd::Cint, ev::Ptr{InputEvent}, sizeof(InputEvent)::Csize_t)::Cssize_t) == sizeof(InputEvent)
            e = ev[]
            if e.type == EV_ABS && e.code == 0;     p.x = e.value / ABS_MAX * w
            elseif e.type == EV_ABS && e.code == 1; p.y = e.value / ABS_MAX * h
            elseif e.type == EV_REL && e.code == 0; p.x = clamp(p.x + e.value, 0, w - 1)
            elseif e.type == EV_REL && e.code == 1; p.y = clamp(p.y + e.value, 0, h - 1)
            elseif e.type == EV_KEY && (e.code == BTN_LEFT || e.code == BTN_TOUCH)
                p.down = e.value != 0; p.pressed |= p.down
            end
        end
    end
end

# --- Settings, edited on the web page: no parsing code, JSON.jl maps them to and from JSON ---
JSON.@kwarg struct Params   # immutable: the page sends all fields, JSON.parse makes a new value
    thickness::Float64 = 18.0
    grip::Float64 = 9.81        # m/s², the largest total acceleration (μg)
    braking::Float64 = 8.0      # m/s², the largest deceleration
    time_vs_jerk::Float64 = 1.0 # log₁₀ λ: the weight of lap time against jerk
end
const UI = (thickness = (min = 2, max = 60), grip = (min = 3, max = 20), braking = (min = 2, max = 15),
            time_vs_jerk = (min = -1, max = 3))   # how the page renders each field (a slider)
planner_params(p::Params) = RaceLine.Params(μg = p.grip, a_brake = p.braking, λ = exp10(p.time_vs_jerk))

say(s::String) = @ccall write(1::Cint, s::Cstring, sizeof(s)::Csize_t)::Cssize_t  # raw: no event loop flushes Julia's stdout

# The page, over the app's stdin/stdout: on startup the app prints `ui {"params":…,"ui":…}`; the page
# renders a control per field and, on each edit, sends all the params as one JSON line.
struct Page
    buf::Vector{UInt8}; chunk::Vector{UInt8}
end
function Page(params::Params)
    @ccall fcntl(0::Cint, 4::Cint; O_NONBLOCK::Cint)::Cint   # F_SETFL: stdin without blocking
    say(string("ui ", JSON.json((params = params, ui = UI)), "\n"))
    return Page(UInt8[], zeros(UInt8, 4096))
end
function poll!(pg::Page, params::Params)   # the latest params from the page (or these)
    while (n = @ccall read(0::Cint, pg.chunk::Ptr{UInt8}, length(pg.chunk)::Csize_t)::Cssize_t) > 0
        append!(pg.buf, view(pg.chunk, 1:n))
    end
    while (i = findfirst(==(UInt8('\n')), pg.buf)) !== nothing
        line = String(pg.buf[1:i-1]); deleteat!(pg.buf, 1:i)
        params = try JSON.parse(line, Params) catch; println(Core.stderr, "jlpaint: ignored settings: ", line); params end
    end
    return params
end

# --- The planner thread. With two threads (JULIA_NUM_THREADS=1,1: the UI on the interactive one)
# it runs alongside the UI; with one, it yields after every step. ---
struct Job    # UI → planner: plan a new track, or (tr === nothing) replan with new params; or stop
    gen::Int; tr::Union{Nothing,Track}; prm::RaceLine.Params; stop::Bool
end
struct Plan   # planner → UI: an iterate of the solve (at most one a frame), and its end
    gen::Int; p::Vector{V2}; v::Vector{Float64}; lap::Float64
    iters::Int; ok::Bool; done::Bool; step_ns::UInt64; total_ns::UInt64
end
"The solver's progress callback: sends iterates to the UI, at most one a frame; a new job stops the solve."
mutable struct Live
    tr::Track; plans::Channel{Plan}; jobs::Channel{Job}
    gen::Int; iters::Int; t0::UInt64; last::UInt64; sent::UInt64   # last: the previous iterate
end
Live(tr, plans, jobs) = Live(tr, plans, jobs, 0, 0, 0, 0, 0)
function start!(l::Live, gen)
    t = time_ns()
    l.gen, l.iters, l.t0, l.last, l.sent = gen, 0, t, t, 0
    return l
end
function (l::Live)(θ, n, s)
    l.iters += 1
    t = time_ns(); dt = t - l.last
    l.last = t
    if t - l.sent >= 16_000_000
        T, p = sqrt(s), positions(l.tr, θ, n)
        put!(l.plans, Plan(l.gen, p, speeds(p, T), T, l.iters, true, false, dt, t - l.t0))
        l.sent = t
        yield()   # with one thread, the UI runs now
    end
    return !isready(l.jobs)
end
function planner(jobs::Channel{Job}, plans::Channel{Plan})
    pl, live = nothing, nothing
    while true
        while isready(jobs) || pl === nothing || pl.done   # idle: wait for a job
            j = take!(jobs)
            tr = j.tr
            if j.stop
                pl = nothing
            elseif tr !== nothing
                live = Live(tr, plans, jobs)
                pl = NLPPlanner(tr, j.prm; progress = live)
            elseif pl !== nothing
                retarget!(pl, j.prm)
            end
            live === nothing || start!(live, j.gen)
        end
        cur, l = pl::NLPPlanner, live::Live
        t = time_ns()
        ok = RaceLine.step!(cur)
        cur.done || continue                               # interrupted: a job is waiting
        t1 = time_ns()
        put!(plans, Plan(l.gen, positions(cur), speeds(cur), laptime(cur), cur.iters, ok, true, t1 - t, t1 - l.t0))
        yield()
    end
end

# --- The app: strokes with Cairo, the UI with Luxor, all drawn straight into the frame ---
# Only what changes is redrawn: a stroke segment, and the bar (copied back from a cached image,
# then the star on top); `dirty` tracks the rows to write to the framebuffer.
mutable struct App
    w::Int; h::Int
    frame::Matrix{UInt32}; ctx::CairoContext   # the screen; layout matches the framebuffer
    lux::L.Drawing                             # Luxor's current drawing, drawing into ctx
    barimg::Matrix{UInt32}                     # the bar without the star, rendered once
    trackimg::Matrix{UInt32}                   # the screen with the track, without the line: once a track (0×0: stale)
    params::Params
    last::Union{Nothing,Tuple{Float64,Float64}}
    dirty::UnitRange{Int}                      # rows changed since the last present
    stroke::Vector{V2}                         # the stroke being drawn
    tr::Union{Nothing,Track}                   # the racetrack, if any
    gen::Int                                   # bumped on each job: plans of older ones are stale
    plan::Union{Nothing,Plan}                  # the latest racing line
    jobs::Channel{Job}; plans::Channel{Plan}   # to and from the planner thread
end
function App(w::Int, h::Int, params::Params = Params())
    frame = zeros(UInt32, w, h)  # column-major (w, h) == row-major rows of w pixels
    ctx = CairoContext(CairoImageSurface(frame, Cairo.FORMAT_RGB24; flipxy = false))
    lux = L.Drawing(w, h, :image)               # becomes Luxor's current drawing; point it at our frame
    lux.surface, lux.cr = ctx.surface, ctx
    a = App(w, h, frame, ctx, lux, zeros(UInt32, 0, 0), zeros(UInt32, 0, 0), params, nothing, 1:0, V2[], nothing, 0, nothing,
            Channel{Job}(Inf), Channel{Plan}(16))
    Threads.@spawn :default planner(a.jobs, a.plans)
    background!(a)
    a.barimg = a.frame[:, 1:bar(a)]
    return a
end

bar(a::App) = max(a.h ÷ 10, 40)
hue(t) = (0.5 + 0.5sin(t), 0.5 + 0.5sin(t + 2.1), 0.5 + 0.5sin(t + 4.2))
touch!(a::App, lo, hi) =
    a.dirty = isempty(a.dirty) ? (clamp(lo, 1, a.h):clamp(hi, 1, a.h)) : (clamp(min(first(a.dirty), lo), 1, a.h):clamp(max(last(a.dirty), hi), 1, a.h))
flush!(a::App) = ccall((:cairo_surface_flush, Cairo.libcairo), Cvoid, (Ptr{Cvoid},), a.ctx.surface.ptr)
mark_dirty!(a::App) = ccall((:cairo_surface_mark_dirty, Cairo.libcairo), Cvoid, (Ptr{Cvoid},), a.ctx.surface.ptr)

function background!(a::App)  # the whole screen: background, Julia logo, the bar
    set_source_rgb(a.ctx, 0.07, 0.07, 0.1); paint(a.ctx)
    L.gsave(); L.translate(a.w - 100, a.h - 70); L.scale(0.28); L.julialogo(bodycolor = L.Colors.RGB(0.9, 0.9, 0.9)); L.grestore()
    b = bar(a)
    L.sethue(0.75, 0.19, 0.19)
    L.box(L.Point(a.w / 2, b / 2), a.w - 8, b - 8, [12.0, 12.0, 12.0, 12.0]; action = :fill)
    flush!(a); touch!(a, 1, a.h)
end

"A stroke is a loop if it is long and ends near where it started; then it becomes the track."
function finish_stroke!(a::App)
    pts = a.stroke
    len = sum(i -> hypot((pts[i+1] - pts[i])...), 1:length(pts)-1; init = 0.0)
    if length(pts) > 10 && len > 400 && hypot((pts[end] - pts[1])...) < 0.25len
        track!(a, Track([MPP * q for q in pts], WIDTH))
        submit!(a, a.tr)
        scene!(a)
    end
    empty!(a.stroke)
end

px(q::V2) = q / MPP
function scene!(a::App)   # the track and the current racing line, coloured by speed (blue slow, red fast)
    c = a.ctx
    if size(a.trackimg) == size(a.frame)   # the track as last drawn: copied, not drawn again
        copyto!(a.frame, a.trackimg); mark_dirty!(a)
    else
        background!(a)
        tr = a.tr::Track
        set_line_join(c, Cairo.CAIRO_LINE_JOIN_ROUND)
        for k in 0:300
            q = px(RaceLine.centerline(tr, k / 300)[1])
            k == 0 ? move_to(c, q...) : line_to(c, q...)
        end
        set_source_rgb(c, 0.25, 0.25, 0.28); set_line_width(c, WIDTH / MPP); stroke_preserve(c)
        set_source_rgb(c, 0.5, 0.5, 0.5); set_line_width(c, 1); stroke(c)
        flush!(a); a.trackimg = copy(a.frame)
    end
    pn = a.plan
    pn === nothing && (flush!(a); touch!(a, 1, a.h); return)
    p, v = pn.p, pn.v
    lo, hi = extrema(v)
    set_line_width(c, 4); set_line_cap(c, Cairo.CAIRO_LINE_CAP_ROUND)
    for k in eachindex(p)
        f = (v[k] - lo) / max(hi - lo, 1e-9)
        set_source_rgb(c, f, 0.3, 1 - f)
        move_to(c, px(p[k])...); line_to(c, px(p[mod1(k + 1, end)])...); stroke(c)
    end
    flush!(a); touch!(a, 1, a.h)
end

"A new track (or none): its cached image is stale."
track!(a::App, tr) = (a.tr = tr; a.trackimg = zeros(UInt32, 0, 0); a)

"A job for the planner: plan this track, or (nothing) replan the current one with the params; `stop`: neither."
function submit!(a::App, tr::Union{Nothing,Track}; stop = false)
    a.gen += 1; a.plan = nothing
    put!(a.jobs, Job(a.gen, tr, planner_params(a.params), stop))
end
"New settings; a planned line is replanned from where it is."
function settings!(a::App, p::Params)
    p == a.params && return
    a.params = p
    a.tr === nothing || submit!(a, nothing)
end
"The planner's latest step, if there is one: drawn, and printed as one status line."
function plan!(a::App)
    pn = nothing
    while isready(a.plans)
        q = take!(a.plans)
        q.gen == a.gen && (pn = q)
    end
    pn === nothing && return
    a.plan = pn
    scene!(a)
    say(string("lap ", round(pn.lap, digits = 2), " s, step ", pn.iters, pn.ok ? "" : " rejected", ", ",
               round(Int, pn.step_ns / 1e6), " ms, ", round(Int, pn.total_ns / 1e6), " ms in all", pn.done ? ", done" : "", "\n"))
end

function step!(a::App, p::Pointer, t::Float64)
    active = p.down || p.pressed
    p.pressed = false
    if active && p.y < bar(a)
        background!(a); a.last = nothing; empty!(a.stroke)
        a.tr === nothing || (track!(a, nothing); submit!(a, nothing; stop = true))
    elseif active
        c = a.ctx
        set_source_rgb(c, hue(t)...); set_line_width(c, a.params.thickness); set_line_cap(c, Cairo.CAIRO_LINE_CAP_ROUND)
        x0, y0 = something(a.last, (p.x, p.y))
        move_to(c, x0, y0); line_to(c, p.x, p.y); stroke(c)
        r = ceil(Int, a.params.thickness / 2) + 2
        touch!(a, floor(Int, min(y0, p.y)) - r, ceil(Int, max(y0, p.y)) + r)
        a.last = p.down ? (p.x, p.y) : nothing
        push!(a.stroke, V2(p.x, p.y))
    else
        a.last = nothing
    end
    p.down || isempty(a.stroke) || finish_stroke!(a)
    plan!(a)
    b = bar(a)                                                     # the bar: cached image, then the star
    copyto!(a.frame, 1, a.barimg, 1, length(a.barimg)); mark_dirty!(a)
    L.gsave()
    L.translate(24 + (0.5 + 0.5sin(t)) * (a.w - 48), b / 2); L.rotate(2t)
    L.sethue(1, 1, 1); L.star(L.Point(0, 0), 14, 5, 0.45, 0; action = :fill)
    L.grestore()
    flush!(a); touch!(a, 1, b)
end

function run_fb()
    fb = Fb("/dev/fb0")
    fb.fd < 0 && (println(Core.stderr, "jlpaint: cannot open /dev/fb0"); return Cint(1))
    a, p, fds, t0 = App(fb.w, fb.h), Pointer(0, 0, false, false), open_inputs(), time_ns()
    pg = Page(a.params)
    work, frames, report = UInt64(0), 0, time_ns()
    while true
        start = time_ns()
        poll!(p, fds, a.w, a.h); settings!(a, poll!(pg, a.params))
        step!(a, p, (start - t0) / 1e9)
        present(fb, a.frame, a.dirty); a.dirty = 1:0
        dt = time_ns() - start
        work += dt; frames += 1
        if start - report > 1_000_000_000                         # frame time and rate, once a second, on stdout
            say(string("frame ", round(Int, work / frames / 1e6), " ms, ", round(Int, frames / ((start - report) / 1e9)), " fps\n"))
            work, frames, report = UInt64(0), 0, start
        end
        sleep(max(0.001, 0.016 - dt / 1e9))                         # (lets the planner run, on one thread)
    end
end

"Waits for the planner to converge on the current job."
function converge!(a::App)
    while (pn = a.plan) === nothing || !pn.done
        wait(a.plans); plan!(a)
    end
end

function run_png(path::String)
    a, p = App(400, 600), Pointer(0, 0, false, false)
    for i in 0:80                                          # a scripted closed stroke, then plan it
        φ = 2π * min(i, 72) / 72
        p.x, p.y, p.down = 200 + 150cos(φ) + 25cos(3φ), 340 + 220sin(φ) - 40sin(2φ)^2, i < 72
        step!(a, p, i / 10)
    end
    a.tr === nothing && (say("no track\n"); return Cint(1))
    converge!(a)
    q = a.params                                           # then a slider: less grip, replanned
    settings!(a, Params(q.thickness, 6.0, q.braking, q.time_vs_jerk))
    converge!(a)
    write_to_png(a.ctx.surface, path)
    return Cint(0)
end

function (@main)(args::Vector{String})::Cint
    length(args) == 2 && args[1] == "--png" ? run_png(args[2]) : run_fb()
end

end # module
