# sin and cos for the model's Fourier terms: x reduced to [-π, π], folded to [-π/2, π/2], then an odd
# polynomial of degree 11 (least squares on [0, π/2]; error < 2e-11). A dozen floating-point
# operations, no table or extended-precision reduction: under emulation every one of them counts,
# and the model evaluates ~5000 of these per callback. Registered with their derivatives, which
# are each other, so the model is consistent to the approximation's error.
const SIN11 = (0.9999999999145419, -0.16666666557789034, 0.008333329595357304,
               -0.0001984073128334342, 2.751994673008394e-6, -2.3810148613259034e-8)

@inline function fsin(x::Float64)
    r = x - 2π * round(x * (1 / 2π))
    r = r > π / 2 ? π - r : r < -π / 2 ? -π - r : r
    return r * evalpoly(r * r, SIN11)
end
@inline fcos(x::Float64) = fsin(x + π / 2)
@inline nfsin(x::Float64) = -fsin(x)
@inline nfcos(x::Float64) = -fcos(x)
ExaModels.@register_univariate(fsin, fcos, nfsin)
ExaModels.@register_univariate(fcos, nfsin, nfcos)
