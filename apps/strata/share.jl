# The setup as a list of integers, for links and saved scenes. It holds both
# rooms and every setting, but not the state of the air. Lengths are stored in
# centimeters. Change the version when the meaning of a value changes, and keep
# reading the old ones: people keep links.
# Version 2 added the depth of the rooms and the power of the air conditioners.
const SHARE_VERSION = Int32(2)
const MAX_ITEMS = 40

quantize(x::Float64, unit::Float64) = round(Int32, x/unit)

function encode(app::App)
    q = app.physics
    out = Int32[SHARE_VERSION, app.compare, app.active, app.view, app.streaks, app.detail, app.rate,
                quantize(q.outside, 0.1), quantize(q.initial, 0.1), quantize(q.walls, 0.1),
                quantize(q.wall, 1e-5), q.buoyancy, quantize(log10(q.nu), 0.01), quantize(q.depth, 0.1)]
    for s in app.studios
        name = 0
        for (i, known) in enumerate(PRESETS)
            known == s.name && (name = i)
        end
        room = s.sim.room
        n = min(length(room.items), MAX_ITEMS)
        push!(out, Int32(name), quantize(room.width, 0.01), quantize(room.height, 0.01), Int32(n))
        for i in 1:n
            a = room.items[i]
            push!(out, a.kind, a.side, quantize(a.x, 0.01), quantize(a.y, 0.01), quantize(a.w, 0.01),
                  quantize(a.h, 0.01), quantize(a.speed, 0.01), quantize(a.angle, 1.0), quantize(a.temperature, 0.1),
                  quantize(a.power, 100.0))
        end
    end
    return out
end

# Links come from strangers: every value is limited to what the controls allow.
mutable struct Reader
    values::Vector{Int32}
    next::Int
    ok::Bool
    version::Int
end

function integer!(r::Reader, lo::Int, hi::Int)
    if r.next > length(r.values)
        r.ok = false
        return lo
    end
    value = Int(r.values[r.next])
    r.next += 1
    return clamp(value, lo, hi)
end

real!(r::Reader, unit::Float64, lo::Float64, hi::Float64) =
    clamp(integer!(r, -1_000_000, 1_000_000)*unit, lo, hi)

function read_room!(r::Reader)
    name = integer!(r, 0, length(PRESETS))
    room = Room(real!(r, 0.01, 1.0, WIDEST), real!(r, 0.01, 2.0, 4.0), Item[])
    for _ in 1:integer!(r, 0, MAX_ITEMS)
        kind, side = Int32(integer!(r, 1, length(KIND_NAMES))), Int32(integer!(r, 1, 4))
        x, y = real!(r, 0.01, 0.0, WIDEST), real!(r, 0.01, 0.0, 4.0)
        w, h = real!(r, 0.01, 0.05, 3.0), real!(r, 0.01, kind == WALL ? 0.0 : 0.1, 4.0)
        speed, angle = real!(r, 0.01, 0.0, 5.0), real!(r, 1.0, -180.0, 180.0)
        temperature = real!(r, 0.1, 0.0, 90.0)
        power = r.version == 1 ? 0.0 : real!(r, 100.0, 0.0, 60000.0)
        push!(room.items, Item(kind, x, y, w, h; speed, angle, temperature, side, power))
    end
    return name, room
end

"Load a list written by `encode`. Returns false, changing nothing, when it is not one."
function decode!(app::App, values::Vector{Int32})
    r = Reader(values, 1, true, 0)
    r.version = integer!(r, 0, 1000)
    1 <= r.version <= SHARE_VERSION || return false
    compare, active, view, streaks = integer!(r, 0, 1), integer!(r, 1, 2), integer!(r, 1, 3), integer!(r, 0, 1)
    detail, rate = integer!(r, 1, length(DETAIL_ROWS)), integer!(r, 1, length(RATE_VALUES))
    outside, initial, walls = real!(r, 0.1, 0.0, 45.0), real!(r, 0.1, 0.0, 45.0), real!(r, 0.1, 0.0, 45.0)
    wall, buoyancy, power = real!(r, 1e-5, 0.0, 0.03), integer!(r, 0, 1), real!(r, 0.01, -4.0, -1.5)
    depth = r.version == 1 ? 3.0 : real!(r, 0.1, 1.0, 10.0)
    name_a, room_a = read_room!(r)
    name_b, room_b = read_room!(r)
    r.ok && r.next == length(values) + 1 || return false

    app.compare, app.active, app.view, app.streaks = compare == 1, Int32(active), Int32(view), streaks == 1
    app.detail, app.rate = Int32(detail), Int32(rate)
    q = app.physics
    q.outside, q.initial, q.walls, q.wall = outside, initial, walls, wall
    q.buoyancy, q.nu = buoyancy == 1, 10.0^power
    q.depth = depth
    app.selected = 0
    app.dragging = false
    app.scenes_open = false
    replace_room!(app, app.studios[1], name_a, room_a)
    replace_room!(app, app.studios[2], name_b, room_b)
    restart!(app)
    return true
end

function replace_room!(app::App, s::Studio, name::Int, room::Room)
    s.name = name == 0 ? "Shared scene" : PRESETS[name]
    s.sim.room = room
    regrid!(app, s)
    for a in s.sim.room.items
        settle!(s, a)
    end
    hang!(s)                             # now that the walls are in place
    rebuild!(s.sim)
    return nothing
end

# Put an item back within its room. A window stays on its wall.
function settle!(s::Studio, a::Item)
    W, H = width(s.sim.grid), height(s.sim.grid)
    if a.kind == WINDOW
        a.side <= RIGHT ? (a.x = a.side == LEFT ? 0.0 : W) : (a.y = a.side == BOTTOM ? 0.0 : H)
    end
    move!(s, a, a.x, a.y)
    return nothing
end
