# Marker-and-cell (staggered) grid with square cells of side h.
#
# Interior cells are i = G+1:G+nx, j = G+1:G+ny, with j increasing upwards.
# G ghost layers on each side keep the stencils free of index checks.
#   p[i,j], T[i,j]   cell centers
#   u[i,j]           face between cells (i-1,j) and (i,j)
#   v[i,j]           face between cells (i,j-1) and (i,j)
const G = 2

struct Grid
    nx::Int
    ny::Int
    h::Float64
end

"Square cells, `ny` of them across `height`; `nx` is rounded to a multiple of 8."
function Grid(width::Float64, height::Float64, ny::Int)
    h = height / ny
    nx = max(16, 8 * round(Int, width / h / 8))
    return Grid(nx, ny, h)
end

width(g::Grid) = g.nx * g.h
height(g::Grid) = g.ny * g.h
field(g::Grid) = zeros(Float64, g.nx + 2G + 1, g.ny + 2G + 1)
xc(g::Grid, i::Int) = (i - G - 0.5) * g.h      # center of cell i
xf(g::Grid, i::Int) = (i - G - 1) * g.h        # left (or lower) face of cell i
