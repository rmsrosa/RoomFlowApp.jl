const FAN, WINDOW, BLOCK, TABLE, CHAIR, HEATER = Int32(1), Int32(2), Int32(3), Int32(4), Int32(5), Int32(6)
const AC, WALL = Int32(7), Int32(8)
const LEFT, RIGHT, BOTTOM, TOP = Int32(1), Int32(2), Int32(3), Int32(4)

"""
An object in the room, in meters, with the origin at the lower left corner.

`x, y` is the center. For a fan, `h` is the diameter, `speed` the nominal air
speed in m/s and `angle` its direction in degrees (0 blows to the right, 90
upwards). For a window, `side` is the wall and `h` the length of the opening.
`temperature` is used by heaters (which may also be cold).

An air conditioner hangs on a wall. `side` is LEFT when the wall is on its left,
so that it blows to the right, `angle` degrees below the horizontal. It takes
room air at the top and returns the same amount, at about `speed`, at the bottom.
`power` is the capacity in BTU/h and `temperature` the thermostat. The solver
writes to `cooling` the heat being removed, in BTU/h, and to `supply` the outlet
temperature.

An interior wall divides the room from floor to ceiling. Its opening has height
`h` and center `y`.
"""
mutable struct Item
    kind::Int32
    x::Float64
    y::Float64
    w::Float64
    h::Float64
    speed::Float64
    angle::Float64
    temperature::Float64
    side::Int32
    power::Float64
    cooling::Float64
    supply::Float64
end

Item(kind::Int32, x, y, w, h; speed=2.0, angle=0.0, temperature=50.0, side=LEFT, power=0.0) =
    Item(kind, Float64(x), Float64(y), Float64(w), Float64(h), Float64(speed), Float64(angle),
         Float64(temperature), side, Float64(power), 0.0, Float64(temperature))
Base.copy(a::Item) = Item(a.kind, a.x, a.y, a.w, a.h, a.speed, a.angle, a.temperature, a.side,
                         a.power, a.cooling, a.supply)

mutable struct Room
    width::Float64
    height::Float64
    items::Vector{Item}
end
Base.copy(r::Room) = Room(r.width, r.height, Item[copy(a) for a in r.items])

"""
Physical settings. `nu` is an effective (eddy) viscosity, not the molecular
viscosity of air. `wall` is the heat transfer coefficient of walls and
furniture divided by the volumetric heat capacity of air, in m/s. `depth` is the
size of the rooms in the third dimension, over which the power of an air
conditioner is spread. Interior walls are insulated.
"""
mutable struct Physics
    nu::Float64
    prandtl::Float64
    initial::Float64
    outside::Float64
    walls::Float64
    wall::Float64
    buoyancy::Bool
    depth::Float64
end
Physics(; nu=1e-3, prandtl=0.9, initial=34.0, outside=20.0, walls=34.0, wall=0.006, buoyancy=true, depth=3.0) =
    Physics(nu, prandtl, initial, outside, walls, wall, buoyancy, depth)

table(x, w=1.0) = Item(TABLE, x, 0.375, w, 0.75)
chair(x) = Item(CHAIR, x, 0.5, 0.5, 1.0)
window(side, position, length) = Item(WINDOW, side == RIGHT ? 5.0 : side == LEFT ? 0.0 : position,
    side <= RIGHT ? position : side == TOP ? 3.0 : 0.0, 0.1, length; side)
conditioner(x, y=2.4; side=LEFT, power=12000.0) =
    Item(AC, x, y, 0.22, 0.3; speed=1.0, angle=60.0, temperature=22.0, side, power)
interior_wall(x, door=2.1) = Item(WALL, x, door/2, 0.1, door)
fan(x, y=1.5; speed=2.0, angle=0.0, d=0.7) = Item(FAN, x, y, 0.12, d; speed, angle)

const PRESETS = ["Fan at the window", "Fan 1 m back", "Fan blowing out", "Cross ventilation",
                 "Heater, no fan", "Empty room",
                 "AC next door", "AC next door, fan"]

function preset(k::Int)
    room = Room(5.0, 3.0, Item[])
    items = room.items
    if k == 1 || k == 2 || k == 3
        push!(items, window(LEFT, 1.55, 1.4))
        push!(items, k == 1 ? fan(0.3) : k == 2 ? fan(1.2) : fan(0.45; angle=180.0))
        push!(items, chair(3.75), table(4.45))
    elseif k == 4
        push!(items, window(LEFT, 1.55, 1.2), window(RIGHT, 2.1, 0.8), fan(1.2))
        push!(items, chair(2.95), table(3.65))
    elseif k == 5
        push!(items, window(LEFT, 1.75, 1.0))
        push!(items, Item(HEATER, 4.7, 0.4, 0.15, 0.6; temperature=60.0), table(2.6))
    elseif k == 7 || k == 8
        room.width = 8.1
        push!(items, interior_wall(4.05), conditioner(0.11), table(2.2), table(6.9), chair(6.1))
        k == 8 && push!(items, fan(4.05, 0.5; d=0.6))
    end
    return room
end

"""
Calls `f(x0, y0, x1, y1)` for each solid rectangle of an item in a room of height
`H`. Table and chair legs do not block the flow.
"""
function solids(f::F, a::Item, H::Float64) where {F}
    x0, x1, y0, y1 = a.x - a.w/2, a.x + a.w/2, a.y - a.h/2, a.y + a.h/2
    if a.kind == BLOCK || a.kind == HEATER || a.kind == AC
        f(x0, y0, x1, y1)
    elseif a.kind == TABLE
        f(x0, y1 - 0.05, x1, y1)
    elseif a.kind == CHAIR
        seat = y0 + 0.45a.h
        f(x0, seat - 0.05, x1, seat)
        f(x0, seat + 0.1a.h, x0 + 0.05, y1)
    elseif a.kind == WALL
        y0 > 0.02 && f(x0, 0.0, x1, y0)
        y1 < H - 0.02 && f(x0, y1, x1, H)
    end
    return nothing
end

const MAX_ZONES = 4

"""
The spaces between interior walls, from left to right, as pairs of coordinates.
At most `MAX_ZONES`: further walls are ignored here.
"""
function zones(room::Room)
    walls = Item[]
    for a in room.items
        (a.kind == WALL && length(walls) < MAX_ZONES - 1) || continue
        k = 1
        while k <= length(walls) && walls[k].x < a.x
            k += 1
        end
        insert!(walls, k, a)
    end
    out = NTuple{2,Float64}[]
    left = 0.0
    for a in walls
        push!(out, (left, a.x - a.w/2))
        left = a.x + a.w/2
    end
    push!(out, (left, room.width))
    return out
end
