module LuxorExtRsvg

# `readsvg()` and placing SVG images, loaded with `using Rsvg`.
using Luxor, Rsvg, Cairo

function Luxor._readsvgfile(fname::AbstractString)
    if Base.stat(fname).size == 0
        throw(error("readsvg: file $fname not found"))
    end
    r = Rsvg.handle_new_from_file(fname)

    if r.ptr == C_NULL
        throw(error("readsvg: couldn't read the file $fname"))
    end

    d = Rsvg.handle_get_dimensions(r)
    if iszero(d.width) || iszero(d.height)
        throw(error("readsvg(): can't get dimensions of this SVG image in $(fname). Perhaps it's not a valid SVG file."))
    end

    return Luxor.SVGimage(r, d.em, d.ex, d.width, d.height)
end

function Luxor._readsvgstring(str::AbstractString)
    if length(str) == 0
        throw(error("readsvg: can't read SVG from string $(str)."))
    end

    r = Rsvg.handle_new_from_data(str)

    if r.ptr == C_NULL
        throw(error("readsvg: can't read SVG from string starting $(str[1:20])."))
    end

    d = Rsvg.handle_get_dimensions(r)
    if iszero(d.width) || iszero(d.height)
        throw(error("readsvg_string(): can't get dimensions of this SVG image. Perhaps it's not valid SVG."))
    end
    return Luxor.SVGimage(r, d.em, d.ex, d.width, d.height)
end

Luxor._render_svg(cr::Cairo.CairoContext, im::Luxor.SVGimage{Rsvg.RsvgHandle}) = Rsvg.handle_render_cairo(cr, im.im)

end
