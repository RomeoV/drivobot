# MadNLP's dot, norm and axpy! (not LinearAlgebra's, which call BLAS on dense float vectors, and
# so load OpenBLAS): plain loops there, LinearAlgebra's methods for everything else. For the
# small problems this vendored copy solves, the loops are as fast; and no BLAS is loaded at all.
const DenseFloats = Vector{<:Union{Float32,Float64}}

dot(x, y) = LinearAlgebra.dot(x, y)
function dot(x::V, y::V) where {V<:DenseFloats}
    s = zero(eltype(x))
    @inbounds @simd for i in eachindex(x, y)
        s += x[i] * y[i]
    end
    return s
end

norm(x, p::Real = 2) = LinearAlgebra.norm(x, p)
norm(x::DenseFloats, p::Real = 2) =   # LinearAlgebra's own pure-Julia kernels
    p == 2 ? LinearAlgebra.generic_norm2(x) : p == Inf ? LinearAlgebra.generic_normInf(x) :
    p == 1 ? LinearAlgebra.generic_norm1(x) : LinearAlgebra.generic_normp(x, p)

axpy!(a, x, y) = LinearAlgebra.axpy!(a, x, y)
function axpy!(a::Number, x::V, y::V) where {V<:DenseFloats}
    @inbounds @simd for i in eachindex(x, y)
        y[i] += a * x[i]
    end
    return y
end
