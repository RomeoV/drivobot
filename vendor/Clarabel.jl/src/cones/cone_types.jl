# -------------------------------------
# abstract type defs
# -------------------------------------
abstract type AbstractCone{T <: AbstractFloat} end

#NB: this enum can't use Primal and Dual as its markers, 
#since Dual is already used in the solve strategies.  Julia
#won't allow a repeated use of the same marker in different 
#enums, which is dumb.

# marker for primal / dual distinctions 
@enum PrimalOrDualCone begin 
    PrimalCone
    DualCone 
end 

# -------------------------------------
# Zero Cone
# -------------------------------------

struct ZeroCone{T} <: AbstractCone{T}

    dim::DefaultInt

    function ZeroCone{T}(dim::DefaultInt) where {T}
        dim >= 1 || throw(DomainError(dim, "dimension must be positive"))
        new(dim)
    end

end

ZeroCone(args...) = ZeroCone{DefaultFloat}(args...)


# ------------------------------------
# Nonnegative Cone
# -------------------------------------

struct NonnegativeCone{T} <: AbstractCone{T}

    dim::DefaultInt

    #internal working variables for W and λ
    w::Vector{T}
    λ::Vector{T}

    function NonnegativeCone{T}(dim) where {T}

        dim >= 0 || throw(DomainError(dim, "dimension must be nonnegative"))
        w = zeros(T,dim)
        λ = zeros(T,dim)
        return new(dim,w,λ)

    end

end

NonnegativeCone(args...) = NonnegativeCone{DefaultFloat}(args...)

# ----------------------------------------------------
# Second Order Cone
# ----------------------------------------------------

mutable struct SecondOrderConeSparseData{T}

    #vectors for rank 2 update representation of W^2
    u::Vector{T}
    v::Vector{T}

    #additional scalar terms for rank-2 rep
    d::T

    function SecondOrderConeSparseData{T}(dim::DefaultInt) where {T}

        u = zeros(T,dim)
        v = zeros(T,dim)
        d = zero(T)

        return new(u,v,d)
    end
end

mutable struct SecondOrderCone{T} <: AbstractCone{T}

    dim::DefaultInt

    #internal working variables for W and its products
    w::Vector{T}

    #scaled version of (s,z)
    λ::Vector{T}

    η::T

    #sparse representation of W^2
    sparse_data::Option{SecondOrderConeSparseData{T}}

    function SecondOrderCone{T}(dim::DefaultInt) where {T}

        SOC_NO_EXPANSION_MAX_SIZE = 4

        dim >= 2 || throw(DomainError(dim, "dimension must be >= 2"))
        w = zeros(T,dim)
        λ = zeros(T,dim)
        η = zero(T)

        if dim > SOC_NO_EXPANSION_MAX_SIZE
            sparse_data = SecondOrderConeSparseData{T}(dim)
        else
            sparse_data = nothing
        end

        return new(dim,w,λ,η,sparse_data)
    end

end

SecondOrderCone(args...) = SecondOrderCone{DefaultFloat}(args...)

# the cones a CompositeCone holds: a Union, so that calls on them are union-split statically
const ConeT{T} = Union{ZeroCone{T}, NonnegativeCone{T}, SecondOrderCone{T}}

