"""
A tiny paint app: Cairo (strokes) and Luxor (the UI layer) draw into a buffer that is
written to `/dev/fb0`; touch/mouse comes from evdev. Tap or drag to paint, tap the red bar to clear.
`jlpaint --png out.png` renders a scripted stroke to a PNG instead (no framebuffer needed).
"""
module JlPaint
using Cairo
import Luxor as L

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
function present(fb::Fb, buf::Matrix{UInt32})
    if fb.stride == 4fb.w
        @ccall pwrite(fb.fd::Cint, buf::Ptr{UInt32}, sizeof(buf)::Csize_t, 0::Int64)::Cssize_t
    else
        for y in 1:fb.h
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

# --- The app: strokes with Cairo, the UI layer with Luxor ---
mutable struct App
    w::Int; h::Int
    frame::Matrix{UInt32}; fctx::CairoContext   # what is shown; layout matches the framebuffer
    canvas::CairoSurface; cctx::CairoContext    # the persistent painting
    lux::L.Drawing                              # Luxor's current drawing, drawing into fctx
    last::Union{Nothing,Tuple{Float64,Float64}}
end
function App(w::Int, h::Int)
    frame = zeros(UInt32, w, h)  # column-major (w, h) == row-major rows of w pixels
    canvas = CairoARGBSurface(w, h)
    fctx = CairoContext(CairoImageSurface(frame, Cairo.FORMAT_RGB24; flipxy = false))
    lux = L.Drawing(w, h, :image)               # becomes Luxor's current drawing; point it at our frame
    lux.surface, lux.cr = fctx.surface, fctx
    App(w, h, frame, fctx, canvas, CairoContext(canvas), lux, nothing)
end

bar(a::App) = max(a.h ÷ 10, 40)

hue(t) = (0.5 + 0.5sin(t), 0.5 + 0.5sin(t + 2.1), 0.5 + 0.5sin(t + 4.2))

function step!(a::App, p::Pointer, t::Float64)
    active = p.down || p.pressed
    p.pressed = false
    if active && p.y < bar(a)
        set_operator(a.cctx, Cairo.OPERATOR_CLEAR); paint(a.cctx); set_operator(a.cctx, Cairo.OPERATOR_OVER)
        a.last = nothing
    elseif active
        c = a.cctx
        set_source_rgb(c, hue(t)...); set_line_width(c, 18); set_line_cap(c, Cairo.CAIRO_LINE_CAP_ROUND)
        x0, y0 = something(a.last, (p.x, p.y))
        move_to(c, x0, y0); line_to(c, p.x, p.y); stroke(c)
        a.last = p.down ? (p.x, p.y) : nothing
    else
        a.last = nothing
    end
    draw(a, p, t)
end

function draw(a::App, p::Pointer, t::Float64)
    c = a.fctx
    set_source_rgb(c, 0.07, 0.07, 0.1); paint(c)
    set_source_surface(c, a.canvas, 0, 0); paint(c)
    b = bar(a)
    L.sethue(0.75, 0.19, 0.19)                                     # the "clear" bar, rounded
    L.box(L.Point(a.w / 2, b / 2), a.w - 8, b - 8, [12.0, 12.0, 12.0, 12.0]; action = :fill)
    L.gsave()                                                      # spinning star: proves it's live
    L.translate(24 + (0.5 + 0.5sin(t)) * (a.w - 48), b / 2); L.rotate(2t)
    L.sethue(1, 1, 1); L.star(L.Point(0, 0), 14, 5, 0.45, 0; action = :fill)
    L.grestore()
    L.gsave(); L.translate(a.w - 100, a.h - 70); L.scale(0.28); L.julialogo(bodycolor = L.Colors.RGB(0.9, 0.9, 0.9)); L.grestore()
    L.sethue(1, 1, 1); L.setopacity(p.down ? 0.9 : 0.4)            # cursor ring
    L.setline(2); L.circle(L.Point(p.x, p.y), 10; action = :stroke); L.setopacity(1)
    ccall((:cairo_surface_flush, Cairo.libcairo), Cvoid, (Ptr{Cvoid},), a.fctx.surface.ptr)  # pixels are in a.frame now
end

function run_fb()
    fb = Fb("/dev/fb0")
    fb.fd < 0 && (println(Core.stderr, "jlpaint: cannot open /dev/fb0"); return Cint(1))
    a, p, fds, t0 = App(fb.w, fb.h), Pointer(0, 0, false, false), open_inputs(), time_ns()
    while true
        poll!(p, fds, a.w, a.h)
        step!(a, p, (time_ns() - t0) / 1e9)
        present(fb, a.frame)
        @ccall usleep(16_000::Cuint)::Cint
    end
end

function run_png(path::String)
    a, p = App(400, 600), Pointer(0, 0, false, false)
    for i in 0:40                                          # a scripted wavy stroke
        p.x, p.y, p.down = 40 + 8i, 300 + 80sin(i / 6), i < 40
        step!(a, p, i / 10)
    end
    write_to_png(a.fctx.surface, path)
    return Cint(0)
end

function (@main)(args::Vector{String})::Cint
    length(args) == 2 && args[1] == "--png" ? run_png(args[2]) : run_fb()
end

end # module
