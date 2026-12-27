# Massless particles that show the velocity as short streaks.
mutable struct Tracers
    x::Vector{Float64}
    y::Vector{Float64}
    age::Vector{Float64}
    seed::UInt32
end

function random!(t::Tracers)
    z = t.seed
    z ⊻= z << 13; z ⊻= z >> 17; z ⊻= z << 5
    t.seed = z
    return Float64(z) / 4294967296.0
end

function Tracers(n::Int, s::Simulation)
    t = Tracers(zeros(n), zeros(n), zeros(n), 0x9e3779b9)
    for k in 1:n
        respawn!(t, k, s)
        t.age[k] = 3random!(t)
    end
    return t
end

function respawn!(t::Tracers, k::Int, s::Simulation)
    t.x[k] = random!(t) * width(s.grid)
    t.y[k] = random!(t) * height(s.grid)
    t.age[k] = 2 + 3random!(t)
    return nothing
end

"Move the tracers by `dt` with the midpoint rule. Old and lost ones restart elsewhere."
function advance!(t::Tracers, s::Simulation, dt::Float64)
    W, H, h = width(s.grid), height(s.grid), s.grid.h
    @inbounds for k in eachindex(t.x)
        x, y = t.x[k], t.y[k]
        u, v = velocity_at(s, x, y)
        u, v = velocity_at(s, clamp(x + dt*u/2, 0.0, W), clamp(y + dt*v/2, 0.0, H))
        x += dt*u; y += dt*v
        t.age[k] -= dt
        inside = 0 < x < W && 0 < y < H
        if t.age[k] < 0 || !inside || s.solid[unsafe_trunc(Int, x/h)+G+1, unsafe_trunc(Int, y/h)+G+1] == 1
            respawn!(t, k, s)
        else
            t.x[k] = x; t.y[k] = y
        end
    end
    return nothing
end
