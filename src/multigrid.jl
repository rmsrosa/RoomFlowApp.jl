# Conjugate gradients preconditioned by one multigrid V-cycle for
#
#     sum over the open faces of a cell of  a * (p_cell - p_neighbor) = b.
#
# A face coefficient a is 1 between two fluid cells and 0 at a solid wall. The
# windows of a cell, whose outer neighbors have p = 0, only add to its diagonal,
# through `outside`. The coefficients on a coarse
# level are face averages of the finer ones, so solids of any shape need no
# special treatment, and the operator is symmetric.

struct Level
    nx::Int
    ny::Int
    ax::Matrix{Float64}     # (nx+1, ny), ax[i,j] on the left face of cell i
    ay::Matrix{Float64}     # (nx, ny+1)
    outside::Matrix{Float64}    # number of windows of a cell
    diagonal::Matrix{Float64}
    d::Matrix{Float64}      # inverse diagonal, zero in solid cells
    x::Matrix{Float64}      # padded by one cell
    b::Matrix{Float64}
end

Level(nx::Int, ny::Int) = Level(nx, ny, zeros(nx+1, ny), zeros(nx, ny+1), zeros(nx, ny), zeros(nx, ny), zeros(nx, ny),
                                zeros(nx+2, ny+2), zeros(nx, ny))

struct PressureSolver
    levels::Vector{Level}
    r::Matrix{Float64}
    q::Matrix{Float64}      # padded search direction
    Aq::Matrix{Float64}
end

function PressureSolver(nx::Int, ny::Int)
    levels = Level[]
    a, b = nx, ny
    while true
        push!(levels, Level(a, b))
        (iseven(a) && iseven(b) && min(a, b) > 2) || break
        a, b = a ÷ 2, b ÷ 2
    end
    return PressureSolver(levels, zeros(nx, ny), zeros(nx+2, ny+2), zeros(nx, ny))
end

function set_diagonal!(l::Level)
    @inbounds for j in 1:l.ny, i in 1:l.nx
        s = l.ax[i,j] + l.ax[i+1,j] + l.ay[i,j] + l.ay[i,j+1] + l.outside[i,j]
        l.diagonal[i,j] = s
        l.d[i,j] = s > 0 ? 1/s : 0.0
    end
end

"Propagate the face coefficients of the finest level to the coarse levels."
function coarsen!(s::PressureSolver)
    set_diagonal!(s.levels[1])
    for k in 2:length(s.levels)
        f, c = s.levels[k-1], s.levels[k]
        @inbounds for j in 1:c.ny, i in 1:c.nx+1
            c.ax[i,j] = (f.ax[2i-1,2j-1] + f.ax[2i-1,2j]) / 2
        end
        @inbounds for j in 1:c.ny+1, i in 1:c.nx
            c.ay[i,j] = (f.ay[2i-1,2j-1] + f.ay[2i,2j-1]) / 2
        end
        @inbounds for j in 1:c.ny, i in 1:c.nx
            c.outside[i,j] = (f.outside[2i-1,2j-1] + f.outside[2i,2j-1] + f.outside[2i-1,2j] + f.outside[2i,2j]) / 2
        end
        set_diagonal!(c)
    end
end

# These loops take most of the time. They use linear indices because the row
# offsets are otherwise recomputed at every access in WebAssembly.
# Entry (i,j) is x[o+i], ax[m+i], ay[n+i], d[n+i] and b[n+i].
@inline offsets(l::Level, j::Int) = (j*(l.nx+2) + 1, (j-1)*(l.nx+1), (j-1)*l.nx)

function smooth!(l::Level, color::Int)
    x, b, ax, ay, d, nx = l.x, l.b, l.ax, l.ay, l.d, l.nx
    s = nx + 2
    @inbounds for j in 1:l.ny
        o, m, n = offsets(l, j)
        for i in 1+((j+color)&1):2:nx
            x[o+i] = d[n+i] * (b[n+i] + ax[m+i]*x[o+i-1] + ax[m+i+1]*x[o+i+1] +
                               ay[n+i]*x[o+i-s] + ay[n+i+nx]*x[o+i+s])
        end
    end
end

# The first half sweep, when x is zero.
function start!(l::Level)
    x, b, d = l.x, l.b, l.d
    fill!(x, 0.0)
    @inbounds for j in 1:l.ny
        o, _, n = offsets(l, j)
        for i in 1+(j&1):2:l.nx
            x[o+i] = d[n+i]*b[n+i]
        end
    end
end

# The smoothing order is reversed after the coarse correction, which keeps the
# preconditioner symmetric.
function vcycle!(s::PressureSolver, k::Int)
    l = s.levels[k]
    start!(l)
    smooth!(l, 1)
    if k == length(s.levels)
        for _ in 1:7
            smooth!(l, 0); smooth!(l, 1)
        end
        for _ in 1:8
            smooth!(l, 1); smooth!(l, 0)
        end
        return
    end
    c = s.levels[k+1]
    x, ax, ay, d, g, b, nx = l.x, l.ax, l.ay, l.d, l.diagonal, l.b, l.nx
    t = nx + 2
    fill!(c.b, 0.0)
    # Black cells have just been relaxed, so only red ones have a residual.
    @inbounds for j in 1:l.ny
        o, m, n = offsets(l, j)
        row = ((j-1)>>1)*c.nx
        for i in 1+(j&1):2:nx
            d[n+i] == 0 && continue
            c.b[row+((i+1)>>1)] += b[n+i] - g[n+i]*x[o+i] + ax[m+i]*x[o+i-1] + ax[m+i+1]*x[o+i+1] +
                                   ay[n+i]*x[o+i-t] + ay[n+i+nx]*x[o+i+t]
        end
    end
    vcycle!(s, k+1)
    @inbounds for j in 1:l.ny
        o, _, n = offsets(l, j)
        row = ((j+1)>>1)*(c.nx+2) + 1
        for i in 1:nx
            d[n+i] == 0 || (x[o+i] += c.x[row+((i+1)>>1)])
        end
    end
    smooth!(l, 1); smooth!(l, 0)
    return
end

function apply!(y::Matrix{Float64}, l::Level, x::Matrix{Float64})
    ax, ay, g, nx, total = l.ax, l.ay, l.diagonal, l.nx, 0.0
    s = nx + 2
    @inbounds for j in 1:l.ny
        o, m, n = offsets(l, j)
        for i in 1:nx
            c = x[o+i]
            z = g[n+i]*c - ax[m+i]*x[o+i-1] - ax[m+i+1]*x[o+i+1] - ay[n+i]*x[o+i-s] - ay[n+i+nx]*x[o+i+s]
            y[n+i] = z
            total += c * z
        end
    end
    return total
end

"""
    solve_pressure!(p, s, b; tol, maxiter) -> iterations

`p` is padded by one cell and holds the initial guess. Stops when the maximum
residual is below `tol`. In a closed room the pressure is defined up to a
constant and `b` has zero sum, which conjugate gradients handles.
"""
function solve_pressure!(p::Matrix{Float64}, s::PressureSolver, b::Matrix{Float64};
                         tol::Float64, maxiter::Int=30)
    l = s.levels[1]
    r, q, Aq = s.r, s.q, s.Aq
    apply!(Aq, l, p)
    worst = 0.0
    @inbounds for k in eachindex(r)
        r[k] = l.d[k] == 0 ? 0.0 : b[k] - Aq[k]
        worst = max(worst, abs(r[k]))
    end
    fill!(q, 0.0)
    rz = 1.0
    for iteration in 1:maxiter
        worst <= tol && return iteration - 1
        copyto!(l.b, r)
        vcycle!(s, 1)
        z = l.x
        old, rz = rz, 0.0
        @inbounds for j in 1:l.ny, i in 1:l.nx
            rz += r[i,j] * z[i+1,j+1]
        end
        beta = iteration == 1 ? 0.0 : rz / old
        @inbounds for k in eachindex(q)
            q[k] = z[k] + beta * q[k]
        end
        curvature = apply!(Aq, l, q)
        curvature > 0 || return iteration
        alpha = rz / curvature
        worst = 0.0
        @inbounds for j in 1:l.ny, i in 1:l.nx
            p[i+1,j+1] += alpha * q[i+1,j+1]
            r[i,j] -= alpha * Aq[i,j]
            worst = max(worst, abs(r[i,j]))
        end
    end
    return maxiter
end
