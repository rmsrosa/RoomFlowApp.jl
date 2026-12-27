# Boussinesq equations with an effective viscosity,
#
#   u_t + div(u u) = -grad p + nu lap u + fans + beta g (T - T_out) e_y,   div u = 0,
#   T_t + div(u T) = kappa lap T + exchange with walls and furniture,
#
# on a staggered grid. Advection uses finite volumes with van Leer limited
# Lax-Wendroff fluxes, so the temperature creates no new extrema. Each step
# ends with a projection onto discretely divergence-free velocities.

const GRAVITY = 9.81
const BETA = 1/300
const HEAT_CAPACITY = 1200.0            # of a cubic meter of air, J/(m^3 K)
const WATTS_PER_BTU = 0.29307           # 1 BTU/h in watts
const SLOT = 0.15                       # nominal outlet of an air conditioner, m
const COLDEST = 8.0                     # its lowest outlet temperature, C

# The faces of an air conditioner through which air passes. The velocity on them
# is given and not computed: they are closed for the pressure.
struct Duct
    item::Item
    intake::Vector{Int}                 # indices into v
    outlet::Vector{Int}                 # indices into v
    vanes::Vector{Int}                  # indices into u, just above the outlet
    zone::NTuple{2,Float64}             # the room it hangs in
end

mutable struct Simulation
    room::Room
    physics::Physics
    ny::Int
    grid::Grid
    u::Matrix{Float64}
    v::Matrix{Float64}
    T::Matrix{Float64}
    p::Matrix{Float64}          # padded by one cell, kinematic pressure times dt/h
    un::Matrix{Float64}         # work arrays: new values and fluxes
    vn::Matrix{Float64}
    Tn::Matrix{Float64}
    fx::Matrix{Float64}
    fy::Matrix{Float64}
    au::Matrix{Float64}         # 1 on open faces, 0 on blocked ones
    av::Matrix{Float64}
    solid::Matrix{Float64}      # 1 in solid and exterior cells
    Ts::Matrix{Float64}         # temperature of solid cells
    hs::Matrix{Float64}         # heat transfer velocity of solid cells
    b::Matrix{Float64}
    pressure::PressureSolver
    time::Float64
    dt::Float64
    iterations::Int
    lid::Float64                # tangential velocity of the ceiling, for validation
    open::Bool                  # whether the room has a window
    ducts::Vector{Duct}
end

function Simulation(room::Room, physics::Physics=Physics(); ny::Int=96)
    ny % 8 == 0 || throw(ArgumentError("ny must be a multiple of 8."))
    g = Grid(room.width, room.height, ny)
    f() = field(g)
    # The multigrid solver needs a multiple of 8 columns: the extra ones are solid.
    columns = 8cld(g.nx, 8)
    s = Simulation(room, physics, ny, g, f(), f(), f(), zeros(columns+2, g.ny+2), f(), f(), f(), f(), f(),
                   f(), f(), f(), f(), f(), zeros(columns, g.ny), PressureSolver(columns, g.ny),
                   0.0, 0.01, 0, 0.0, false, Duct[])
    rebuild!(s)
    reset_flow!(s)
    return s
end

function reset_flow!(s::Simulation)
    fill!(s.u, 0.0); fill!(s.v, 0.0); fill!(s.p, 0.0)
    fill!(s.T, s.physics.initial)
    s.time = 0.0
    ambient!(s)
    blow_ducts!(s, s.u, s.v)
    return nothing
end

"Rasterize the room again after an item moved. Keeps the flow and the temperature."
function rebuild!(s::Simulation)
    g, q = s.grid, s.physics
    nx, ny, h = g.nx, g.ny, g.h
    fill!(s.solid, 1.0)
    fill!(s.Ts, q.walls)
    fill!(s.hs, q.wall)
    @inbounds for j in G+1:G+ny, i in G+1:G+nx
        s.solid[i,j] = 0.0
    end
    for a in s.room.items
        Ts, hs = a.kind == HEATER ? (a.temperature, 0.03) :
                 a.kind == AC || a.kind == WALL ? (q.walls, 0.0) : (q.walls, q.wall)
        solids(a, height(g)) do x0, y0, x1, y1
            # At least one cell thick, so that thin objects are never porous.
            i0 = clamp(round(Int, x0/h) + 1, 1, nx); i1 = clamp(max(i0, round(Int, x1/h)), 1, nx)
            j0 = clamp(round(Int, y0/h) + 1, 1, ny); j1 = clamp(max(j0, round(Int, y1/h)), 1, ny)
            @inbounds for j in j0:j1, i in i0:i1
                s.solid[i+G,j+G] = 1.0
                s.Ts[i+G,j+G] = Ts
                s.hs[i+G,j+G] = hs
            end
        end
    end
    fill!(s.au, 0.0); fill!(s.av, 0.0)
    @inbounds for j in G+1:G+ny, i in G+2:G+nx
        s.au[i,j] = (1 - s.solid[i-1,j]) * (1 - s.solid[i,j])
    end
    @inbounds for j in G+2:G+ny, i in G+1:G+nx
        s.av[i,j] = (1 - s.solid[i,j-1]) * (1 - s.solid[i,j])
    end
    s.open = false
    for a in s.room.items
        a.kind == WINDOW || continue
        vertical = a.side <= RIGHT
        center, n = vertical ? (a.y, ny) : (a.x, nx)
        k0 = clamp(round(Int, (center - a.h/2)/h) + 1, 1, n)
        k1 = clamp(round(Int, (center + a.h/2)/h), 1, n)
        @inbounds for k in k0:k1
            if vertical
                i = a.side == LEFT ? G+1 : G+nx
                s.au[a.side == LEFT ? G+1 : G+nx+1, k+G] = 1 - s.solid[i,k+G]
            else
                j = a.side == BOTTOM ? G+1 : G+ny
                s.av[k+G, a.side == BOTTOM ? G+1 : G+ny+1] = 1 - s.solid[k+G,j]
            end
        end
        s.open = true
    end
    empty!(s.ducts)
    for a in s.room.items
        a.kind == AC && push!(s.ducts, duct(s, a))
    end
    # Only interior faces couple the pressure of two cells. The columns that pad
    # the pressure grid stay closed.
    l = s.pressure.levels[1]
    @inbounds for j in 1:ny, i in 2:nx
        l.ax[i,j] = s.au[i+G,j+G]
    end
    @inbounds for j in 2:ny, i in 1:nx
        l.ay[i,j] = s.av[i+G,j+G]
    end
    fill!(l.outside, 0.0)
    @inbounds for j in 1:ny
        l.outside[1,j] += s.au[G+1,j+G]
        l.outside[nx,j] += s.au[G+nx+1,j+G]
    end
    @inbounds for i in 1:nx
        l.outside[i,1] += s.av[i+G,G+1]
        l.outside[i,ny] += s.av[i+G,G+ny+1]
    end
    coarsen!(s.pressure)
    @inbounds for k in eachindex(s.u)
        s.u[k] *= s.au[k]
        s.v[k] *= s.av[k]
    end
    blow_ducts!(s, s.u, s.v)
    # Cells that stop being solid start from the solid temperature.
    @inbounds for k in eachindex(s.T)
        s.solid[k] == 1 && (s.T[k] = s.Ts[k])
    end
    ambient!(s)
    return nothing
end

# Collect the open faces of an air conditioner: air goes in at the top and out at
# the bottom. An outlet in front would be closer to the real thing, but in two
# dimensions such a jet closes off the space above it, and the unit then takes in
# its own cold air. In a real room air flows around the sides of the jet.
function duct(s::Simulation, a::Item)
    g, h, S = s.grid, s.grid.h, size(s.u, 1)
    i0 = clamp(round(Int, (a.x - a.w/2)/h) + 1, 1, g.nx) + G
    i1 = clamp(max(i0 - G, round(Int, (a.x + a.w/2)/h)), 1, g.nx) + G
    j0 = clamp(round(Int, (a.y - a.h/2)/h) + 1, 1, g.ny) + G
    j1 = clamp(max(j0 - G, round(Int, (a.y + a.h/2)/h)), 1, g.ny) + G
    outlet, intake = Int[], Int[]
    for i in i0:i1
        s.solid[i,j0-1] == 0 && push!(outlet, (j0-1)*S + i)
        s.solid[i,j1+1] == 0 && push!(intake, j1*S + i)
    end
    vanes = Int[(j0-1)*S + i for i in i0+1:i1]
    zone = (0.0, Inf)
    for z in zones(s.room)
        z[1] - h <= a.x <= z[2] + h && (zone = z)
    end
    return Duct(a, intake, outlet, vanes, zone)
end

# Air through a duct in m^2/s.
flow(d::Duct) = isempty(d.intake) || isempty(d.outlet) ? 0.0 : d.item.speed*SLOT

direction(d::Duct) = d.item.side == LEFT ? 1.0 : -1.0

function blow_ducts!(s::Simulation, u::Matrix{Float64}, v::Matrix{Float64})
    for d in s.ducts
        q = flow(d)/s.grid.h
        for k in d.outlet
            v[k] = -q/length(d.outlet)
        end
        for k in d.intake
            v[k] = -q/length(d.intake)
        end
        # The vanes are inside the unit. Advection carries their velocity out
        # through the outlet, which tilts the jet.
        for k in d.vanes
            u[k] = q > 0 ? direction(d)*q/length(d.outlet)/tand(clamp(d.item.angle, 15.0, 90.0)) : 0.0
        end
    end
end

# Heat through the ducts. The unit removes up to its capacity, less when the mean
# temperature of its room is within one degree of the thermostat, and nothing
# below it. The intake alone would not do as a sensor: in two dimensions a single
# pocket of cold air passing by switches the unit off.
function cool!(s::Simulation)
    for d in s.ducts
        a, q = d.item, flow(d)
        a.cooling = 0.0
        q > 0 || continue
        warm = 0.0
        for k in d.intake
            warm += s.T[k]/length(d.intake)
        end
        watts = WATTS_PER_BTU*a.power*clamp(mean_temperature(s, d.zone...) - a.temperature, 0.0, 1.0)
        a.supply = max(warm - watts/(HEAT_CAPACITY*s.physics.depth*q), min(warm, COLDEST))
        a.cooling = (warm - a.supply)*HEAT_CAPACITY*s.physics.depth*q/WATTS_PER_BTU
        for k in d.outlet
            s.fy[k] = s.v[k]*a.supply
        end
        for k in d.intake
            s.fy[k] = s.v[k]*s.T[k]
        end
    end
end

# Exterior cells next to a window hold outside air.
function ambient!(s::Simulation)
    nx, ny, T0 = s.grid.nx, s.grid.ny, s.physics.outside
    @inbounds for j in G+1:G+ny, i in 1:G
        s.au[G+1,j] == 1 && (s.T[i,j] = T0)
        s.au[G+nx+1,j] == 1 && (s.T[G+nx+i,j] = T0)
    end
    @inbounds for i in G+1:G+nx, j in 1:G
        s.av[i,G+1] == 1 && (s.T[i,j] = T0)
        s.av[i,G+ny+1] == 1 && (s.T[i,G+ny+j] = T0)
    end
end

@inline vanleer(a::Float64, b::Float64) = a*b > 0 ? 2a*b/(a+b) : 0.0

# Upwind value between c1 and c2 for velocity w, with Courant number c = |w| dt/h.
@inline function upwind(w::Float64, c::Float64, c0::Float64, c1::Float64, c2::Float64, c3::Float64)
    d = c2 - c1
    return w >= 0 ? c1 + 0.5*(1-c)*vanleer(c1-c0, d) : c2 - 0.5*(1-c)*vanleer(d, c3-c2)
end

# Viscous coefficient of a tangential neighbor. A blocked neighbor means a wall
# half a cell away, where the velocity vanishes.
@inline wallweight(a::Float64) = 2 - a

# Linear indices of cells `is` in row j. With S = size(u,1), the neighbors of
# k are k-1, k+1, k-S and k+S. This is faster than u[i,j] in WebAssembly.
@inline row(S::Int, j::Int, is::UnitRange{Int}) = (j-1)*S .+ is

function advance_u!(s::Simulation, dt::Float64)
    g = s.grid; nx, ny, h = g.nx, g.ny, g.h
    u, v, fx, fy, au = s.u, s.v, s.fx, s.fy, s.au
    S = size(u, 1)
    r, d = dt/h, s.physics.nu*dt/h^2
    @inbounds for j in G+1:G+ny, k in row(S, j, G:G+nx+1)          # cell centers
        w = 0.5*(u[k] + u[k+1])
        fx[k] = w * upwind(w, abs(w)*r, u[k-1], u[k], u[k+1], u[k+2])
    end
    @inbounds for j in G+1:G+ny+1, k in row(S, j, G+1:G+nx+1)      # corners
        w = 0.5*(v[k-1] + v[k])
        fy[k] = w * upwind(w, abs(w)*r, u[k-2S], u[k-S], u[k], u[k+S])
    end
    lid = 2*s.lid*d
    @inbounds for j in G+1:G+ny, k in row(S, j, G+2:G+nx)
        au[k] == 0 && (s.un[k] = 0.0; continue)
        c = u[k]
        diffusion = u[k-1] + u[k+1] - 2c + u[k-S] - wallweight(au[k-S])*c +
                    u[k+S] - wallweight(au[k+S])*c
        s.un[k] = c - r*(fx[k] - fx[k-1] + fy[k+S] - fy[k]) + d*diffusion
        j == G+ny && (s.un[k] += lid)
    end
end

function advance_v!(s::Simulation, dt::Float64)
    g = s.grid; nx, ny, h = g.nx, g.ny, g.h
    u, v, fx, fy, av = s.u, s.v, s.fx, s.fy, s.av
    S = size(u, 1)
    r, d = dt/h, s.physics.nu*dt/h^2
    @inbounds for j in G:G+ny+1, k in row(S, j, G+1:G+nx)          # cell centers
        w = 0.5*(v[k] + v[k+S])
        fy[k] = w * upwind(w, abs(w)*r, v[k-S], v[k], v[k+S], v[k+2S])
    end
    @inbounds for j in G+1:G+ny+1, k in row(S, j, G+1:G+nx+1)      # corners
        w = 0.5*(u[k-S] + u[k])
        fx[k] = w * upwind(w, abs(w)*r, v[k-2], v[k-1], v[k], v[k+1])
    end
    lift = s.physics.buoyancy ? 0.5*dt*GRAVITY*BETA : 0.0
    T, T0 = s.T, s.physics.outside
    @inbounds for j in G+2:G+ny, k in row(S, j, G+1:G+nx)
        av[k] == 0 && (s.vn[k] = 0.0; continue)
        c = v[k]
        diffusion = v[k-S] + v[k+S] - 2c + v[k-1] - wallweight(av[k-1])*c +
                    v[k+1] - wallweight(av[k+1])*c
        s.vn[k] = c - r*(fx[k+1] - fx[k] + fy[k] - fy[k-S]) + d*diffusion +
                    lift*(T[k-S] + T[k] - 2T0)
    end
end

# Air at rest far outside has total pressure zero, hence p = -w^2/2 where it
# enters. Leaving air meets p = 0 and carries its momentum out. `w` is the
# window velocity, positive inwards, `inner` the next one inside.
@inline function through_window(w::Float64, inner::Float64, r::Float64)
    return w >= 0 ? w - 0.5*r*w*abs(w) : w + r*w*(w - inner)
end

function advance_windows!(s::Simulation, dt::Float64)
    nx, ny, r = s.grid.nx, s.grid.ny, dt/s.grid.h
    a, b = G+nx+1, G+ny+1
    @inbounds for j in G+1:G+ny
        s.un[G+1,j] = s.au[G+1,j] * through_window(s.u[G+1,j], s.u[G+2,j], r)
        s.un[a,j] = -s.au[a,j] * through_window(-s.u[a,j], -s.u[a-1,j], r)
    end
    lift = s.physics.buoyancy ? 0.5*dt*GRAVITY*BETA : 0.0
    T0 = s.physics.outside
    @inbounds for i in G+1:G+nx
        s.vn[i,G+1] = s.av[i,G+1] * (through_window(s.v[i,G+1], s.v[i,G+2], r) + lift*(s.T[i,G+1]-T0))
        s.vn[i,b] = -s.av[i,b] * (through_window(-s.v[i,b], -s.v[i,b-1], r) - lift*(s.T[i,b-1]-T0))
    end
end

# A fan is an actuator strip with a linear pressure curve: the pressure rise
# falls from 2U^2 at zero flow to zero at twice the nominal speed U.
function blow!(s::Simulation, a::Item, dt::Float64)
    g = s.grid; h = g.h
    c, e = cosd(a.angle), sind(a.angle)
    thickness = max(2.5h, 0.08)
    U = max(a.speed, 0.0)
    U == 0 && return
    reach = a.h/2 + thickness + h
    i0 = clamp(floor(Int, (a.x-reach)/h), 0, g.nx) + G + 1; i1 = clamp(ceil(Int, (a.x+reach)/h), 0, g.nx) + G + 1
    j0 = clamp(floor(Int, (a.y-reach)/h), 0, g.ny) + G + 1; j1 = clamp(ceil(Int, (a.y+reach)/h), 0, g.ny) + G + 1
    @inbounds for j in j0:j1, i in i0:i1
        if s.au[i,j] == 1
            w = strip_weight(xf(g,i)-a.x, xc(g,j)-a.y, c, e, a.h, thickness, h)
            if w > 0
                speed = c*s.u[i,j] + e*0.25*(s.v[i-1,j]+s.v[i,j]+s.v[i-1,j+1]+s.v[i,j+1])
                s.un[i,j] += dt*w*c*U^2*clamp(2 - speed/U, 0.0, 3.0)
            end
        end
        if s.av[i,j] == 1
            w = strip_weight(xc(g,i)-a.x, xf(g,j)-a.y, c, e, a.h, thickness, h)
            if w > 0
                speed = e*s.v[i,j] + c*0.25*(s.u[i,j-1]+s.u[i,j]+s.u[i+1,j-1]+s.u[i+1,j])
                s.vn[i,j] += dt*w*e*U^2*clamp(2 - speed/U, 0.0, 3.0)
            end
        end
    end
end

@inline function strip_weight(x, y, c, e, diameter, thickness, h)
    along, across = abs(c*x + e*y), abs(c*y - e*x)
    along < thickness || return 0.0
    return (1 - along/thickness)/thickness * clamp((diameter/2 - across)/h + 0.5, 0.0, 1.0)
end

function project!(s::Simulation, dt::Float64)
    nx, ny, columns = s.grid.nx, s.grid.ny, s.pressure.levels[1].nx
    u, v, un, vn, au, av, b, p = s.u, s.v, s.un, s.vn, s.au, s.av, s.b, s.p
    S, P = size(u, 1), columns + 2
    fastest = 0.0
    @inbounds for j in 1:ny
        k, m = (j+G-1)*S + G, (j-1)*columns
        for i in 1:nx
            b[m+i] = un[k+i] - un[k+i+1] + vn[k+i] - vn[k+i+S]
            fastest = max(fastest, abs(un[k+i]), abs(vn[k+i]))
        end
    end
    s.iterations = solve_pressure!(p, s.pressure, b; tol=3e-4*max(fastest, 0.05))
    @inbounds for j in 1:ny+1
        k, m = (j+G-1)*S + G, j*P + 1
        for i in 1:nx+1
            q = p[m+i]
            u[k+i] = au[k+i] * (un[k+i] - q + p[m+i-1])
            v[k+i] = av[k+i] * (vn[k+i] - q + p[m+i-P])
        end
    end
end

function advance_temperature!(s::Simulation, dt::Float64)
    g = s.grid; nx, ny, h = g.nx, g.ny, g.h
    u, v, T, fx, fy, au, av = s.u, s.v, s.T, s.fx, s.fy, s.au, s.av
    solid, Ts, hs = s.solid, s.Ts, s.hs
    S = size(T, 1)
    r, kappa = dt/h, s.physics.nu/s.physics.prandtl/h
    ambient!(s)
    # Flux through each face. The limiter ignores differences across walls.
    @inbounds for j in G+1:G+ny, k in row(S, j, G+1:G+nx+1)
        if au[k] == 1
            w, d = u[k], T[k] - T[k-1]
            back = w >= 0 ? au[k-1]*(T[k-1]-T[k-2]) : au[k+1]*(T[k+1]-T[k])
            slope = 0.5*(1 - abs(w)*r)*vanleer(back, d)
            fx[k] = w*(w >= 0 ? T[k-1]+slope : T[k]-slope) - kappa*d
        else
            fx[k] = solid[k-1] == solid[k] ? 0.0 :
                      solid[k] == 1 ? hs[k]*(T[k-1]-Ts[k]) : hs[k-1]*(Ts[k-1]-T[k])
        end
    end
    @inbounds for j in G+1:G+ny+1, k in row(S, j, G+1:G+nx)
        if av[k] == 1
            w, d = v[k], T[k] - T[k-S]
            back = w >= 0 ? av[k-S]*(T[k-S]-T[k-2S]) : av[k+S]*(T[k+S]-T[k])
            slope = 0.5*(1 - abs(w)*r)*vanleer(back, d)
            fy[k] = w*(w >= 0 ? T[k-S]+slope : T[k]-slope) - kappa*d
        else
            fy[k] = solid[k-S] == solid[k] ? 0.0 :
                      solid[k] == 1 ? hs[k]*(T[k-S]-Ts[k]) : hs[k-S]*(Ts[k-S]-T[k])
        end
    end
    cool!(s)
    @inbounds for j in G+1:G+ny, k in row(S, j, G+1:G+nx)
        solid[k] == 1 && continue
        # Subtracting T div(u) removes the effect of the pressure tolerance.
        div = u[k+1] - u[k] + v[k+S] - v[k]
        s.Tn[k] = T[k] - r*(fx[k+1] - fx[k] + fy[k+S] - fy[k] - T[k]*div)
    end
    @inbounds for j in G+1:G+ny, k in row(S, j, G+1:G+nx)
        solid[k] == 1 || (T[k] = s.Tn[k])
    end
end

"Largest stable step: Courant number 0.7 (sum over both directions), viscous limit, and fan start-up."
function stable_dt(s::Simulation)
    fastest = 0.2
    @inbounds for k in eachindex(s.u)
        fastest = max(fastest, abs(s.u[k]) + abs(s.v[k]))
    end
    for a in s.room.items
        a.kind == FAN && (fastest = max(fastest, 1.5a.speed))
    end
    h = s.grid.h
    diffusivity = s.physics.nu * max(1.0, 1/s.physics.prandtl)
    return min(0.7h/fastest, 0.2h^2/diffusivity, 0.05)
end

"Whether the state is that of air in a room: no velocity of 60 m/s, infinity or NaN."
function healthy(s::Simulation)
    @inbounds for k in eachindex(s.u)
        abs(s.u[k]) + abs(s.v[k]) < 60 && abs(s.T[k]) < 1000 || return false
    end
    return true
end

"Advance one time step, at most `dtmax` long. Returns its length."
function step!(s::Simulation, dtmax::Float64=Inf)
    dt = min(stable_dt(s), dtmax)
    # The stored unknown is p dt/h: rescale the initial guess.
    if dt != s.dt
        ratio = dt/s.dt
        @inbounds for k in eachindex(s.p)
            s.p[k] *= ratio
        end
        s.dt = dt
    end
    advance_u!(s, dt)
    advance_v!(s, dt)
    s.open && advance_windows!(s, dt)
    for a in s.room.items
        a.kind == FAN && blow!(s, a, dt)
    end
    blow_ducts!(s, s.un, s.vn)
    project!(s, dt)
    blow_ducts!(s, s.u, s.v)
    advance_temperature!(s, dt)
    s.time += dt
    return dt
end

"Mean air temperature between two abscissas, or of everything. NaN where there is no air."
function mean_temperature(s::Simulation, x0::Float64=0.0, x1::Float64=Inf)
    total, n = 0.0, 0
    @inbounds for j in G+1:G+s.grid.ny, i in G+1:G+s.grid.nx
        (s.solid[i,j] == 1 || !(x0 < xc(s.grid, i) < x1)) && continue
        total += s.T[i,j]
        n += 1
    end
    return total / n
end

"Outside air entering through all windows, in m^2/s (m^3/s per meter of room depth)."
function window_exchange(s::Simulation)
    nx, ny, q = s.grid.nx, s.grid.ny, 0.0
    @inbounds for j in G+1:G+ny
        q += max(s.u[G+1,j], 0.0) + max(-s.u[G+nx+1,j], 0.0)
    end
    @inbounds for i in G+1:G+nx
        q += max(s.v[i,G+1], 0.0) + max(-s.v[i,G+ny+1], 0.0)
    end
    return q * s.grid.h
end

"Largest divergence over the fluid cells, in 1/s."
function max_divergence(s::Simulation)
    worst = 0.0
    @inbounds for j in G+1:G+s.grid.ny, i in G+1:G+s.grid.nx
        s.solid[i,j] == 1 || (worst = max(worst, abs(s.u[i+1,j] - s.u[i,j] + s.v[i,j+1] - s.v[i,j])))
    end
    return worst / s.grid.h
end

# Bilinear interpolation of a field whose entry [1,1] sits at (ox, oy), in cells.
@inline function bilinear(f::Matrix{Float64}, x::Float64, y::Float64)
    i, j = unsafe_trunc(Int, x), unsafe_trunc(Int, y)
    i = clamp(i, 1, size(f,1)-1); j = clamp(j, 1, size(f,2)-1)
    a, b = x - i, y - j
    @inbounds return (1-b)*((1-a)*f[i,j] + a*f[i+1,j]) + b*((1-a)*f[i,j+1] + a*f[i+1,j+1])
end

function velocity_at(s::Simulation, x::Float64, y::Float64)
    a, b = x/s.grid.h + G + 1, y/s.grid.h + G + 1
    return (bilinear(s.u, a, b-0.5+0.0), bilinear(s.v, a-0.5, b))
end

temperature_at(s::Simulation, x::Float64, y::Float64) =
    bilinear(s.T, x/s.grid.h + G + 0.5, y/s.grid.h + G + 0.5)

"Vorticity at the lower left corner of cell (i,j)."
@inline function vorticity_at(s::Simulation, i::Int, j::Int)
    @inbounds return (s.v[i,j] - s.v[i-1,j] - s.u[i,j] + s.u[i,j-1]) / s.grid.h
end
