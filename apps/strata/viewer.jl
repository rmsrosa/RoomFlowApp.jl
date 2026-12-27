# The application, independent of the browser: state, input and drawing.
# `scene!` draws the rooms and `panel!` the controls. Both work in logical
# pixels, and the caller chooses the scale of the framebuffer.
using Strata
using RoomFlowApp
import RoomFlowApp: G, LEFT, RIGHT, BOTTOM, TOP, width, height

include("colors.jl")

const KIND_NAMES = ["Fan", "Window", "Block", "Table", "Chair", "Heater"]
const VIEWS = ["Temperature", "Speed", "Vorticity"]
const DETAILS = ["Fast", "Normal", "Fine", "Finest"]
const DETAIL_ROWS = (48, 72, 96, 144)
const RATES = ["0.5×", "1×", "2×", "4×"]
const RATE_VALUES = (0.5, 1.0, 2.0, 4.0)
const HEADER = 24f0
const ROOM_COLORS = (rgba(255,184,92), rgba(106,224,203))

mutable struct Studio                   # one room and what is shown of it
    sim::Simulation
    tracers::Tracers
    name::String
    history::Vector{Float32}            # mean temperature every HISTORY_STEP seconds
    display::Matrix{Float64}
    rect::Rect                          # interior of the room, in logical pixels
end

const HISTORY_STEP = 0.5

mutable struct App
    studios::Vector{Studio}             # always two, the second one shown on demand
    physics::Physics
    active::Int32
    compare::Bool
    playing::Bool
    time::Float64
    selected::Int                       # index of an item in the active room
    dragging::Bool
    grab::NTuple{2,Float64}
    view::Int32
    streaks::Bool
    detail::Int32
    rate::Int32
    scenes_open::Bool
    actual::Float64                     # simulated seconds per second
    request::Int32                      # for the host: 1 copy a link, 2 open the saved scenes
end

function Studio(k::Int, physics::Physics, ny::Int)
    sim = Simulation(preset(k), physics; ny)
    return Studio(sim, Tracers(260, sim), PRESETS[k], Float32[physics.initial],
                  zeros(size(sim.T)), Rect(0f0,0f0,0f0,0f0))
end

function App()
    physics = Physics()
    ny = DETAIL_ROWS[2]
    return App([Studio(1, physics, ny), Studio(2, physics, ny)], physics, 1, true, true, 0.0, 0, false,
               (0.0,0.0), 1, true, 2, 2, false, 0.0, 0)
end

shown(app::App) = app.compare ? 2 : 1
visible(app::App, k::Int) = app.compare || k == app.active
current(app::App) = app.studios[app.active]

function restart!(app::App)
    app.time = 0.0
    for s in app.studios
        reset_flow!(s.sim)
        empty!(s.history)
        push!(s.history, Float32(app.physics.initial))
    end
    return nothing
end

# Replace the simulation after a change of grid or room size.
function regrid!(app::App, s::Studio)
    s.sim = Simulation(s.sim.room, app.physics; ny=DETAIL_ROWS[app.detail])
    s.tracers = Tracers(260, s.sim)
    s.display = zeros(size(s.sim.T))
    return nothing
end

function load_scene!(app::App, k::Int)
    s = current(app)
    s.sim.room = preset(k)
    s.name = PRESETS[k]
    regrid!(app, s)
    app.selected = 0
    restart!(app)
end

"Advance the visible rooms together by one time step. Returns its length."
function tick!(app::App, dtmax::Float64)
    dt = dtmax
    for k in 1:2
        visible(app, k) && (dt = min(dt, RoomFlowApp.stable_dt(app.studios[k].sim)))
    end
    for k in 1:2
        visible(app, k) || continue
        s = app.studios[k]
        step!(s.sim, dt)
        RoomFlowApp.advance!(s.tracers, s.sim, dt)
        if app.time + dt >= length(s.history)*HISTORY_STEP && length(s.history) < 1200
            push!(s.history, Float32(mean_temperature(s.sim)))
        end
    end
    app.time += dt
    return dt
end

# ---------------------------------------------------------------- the scene

"Place the rooms in a `w` by `h` area, stacked or side by side, whichever is larger."
function arrange!(app::App, w::Float32, h::Float32)
    n = shown(app)
    aspect = 0f0
    for k in 1:2
        visible(app, k) || continue
        r = app.studios[k].sim.grid
        aspect = max(aspect, Float32(height(r)/width(r)))
    end
    margin = 8f0
    one_column = min(w - 2margin, (h/n - HEADER - margin)/aspect)
    one_row = min(w/n - 2margin, (h - HEADER - margin)/aspect)
    stacked = one_column >= one_row
    room_w = max(40f0, one_column, one_row)
    cell_w, cell_h = stacked ? (w, h/n) : (w/n, h)
    slot = 0
    for k in 1:2
        visible(app, k) || continue
        s = app.studios[k]
        g = s.sim.grid
        a = Float32(height(g)/width(g))
        x = (stacked ? 0f0 : slot*cell_w) + (cell_w - room_w)/2
        y = (stacked ? slot*cell_h : 0f0) + (cell_h - HEADER - margin - aspect*room_w)/2 + HEADER
        s.rect = Rect(x, y, room_w, a*room_w)
        slot += 1
    end
    return nothing
end

unit(s::Studio) = s.rect.w / Float32(width(s.sim.grid))      # logical pixels per meter
px(s::Studio, x::Float64) = s.rect.x + Float32(x)*unit(s)
py(s::Studio, y::Float64) = s.rect.y + s.rect.h - Float32(y)*unit(s)

# Copy the shown quantity to `display`. Solid and exterior cells take the mean
# of their fluid neighbors, so that no wall value bleeds into the picture.
function prepare!(app::App, s::Studio)
    sim, D, solid = s.sim, s.display, s.sim.solid
    nx, ny = sim.grid.nx, sim.grid.ny
    lo, hi = temperature_range(app)
    @inbounds for j in G+1:G+ny, i in G+1:G+nx
        solid[i,j] == 1 && continue
        if app.view == 1
            D[i,j] = (sim.T[i,j] - lo)/(hi - lo)
        elseif app.view == 2
            u, v = 0.5*(sim.u[i,j]+sim.u[i+1,j]), 0.5*(sim.v[i,j]+sim.v[i,j+1])
            D[i,j] = sqrt(u*u + v*v)/speed_scale(app)
        else
            w = 0.25*(vorticity_at(sim,i,j) + vorticity_at(sim,i+1,j) + vorticity_at(sim,i,j+1) + vorticity_at(sim,i+1,j+1))
            D[i,j] = 0.5 + w/40
        end
    end
    @inbounds for j in G:G+ny+1, i in G:G+nx+1
        solid[i,j] == 1 || continue
        total, n = 0.0, 0
        for b in -1:1, a in -1:1
            if solid[i+a,j+b] == 0
                total += D[i+a,j+b]
                n += 1
            end
        end
        D[i,j] = n > 0 ? total/n : 0.0
    end
end

function temperature_range(app::App)
    q = app.physics
    lo, hi = min(q.outside, q.initial, q.walls), max(q.outside, q.initial, q.walls)
    return lo, max(hi, lo + 1)
end

function speed_scale(app::App)
    fastest = 1.0
    for s in app.studios, a in s.sim.room.items
        a.kind == FAN && (fastest = max(fastest, 1.5a.speed))
    end
    return fastest
end

# Bilinear heat map, written straight into the framebuffer at `scale` pixels
# per logical pixel. A draw list with one rectangle per cell would be slower.
function heatmap!(fb::Framebuffer, app::App, s::Studio, scale::Float32)
    prepare!(app, s)
    D, g = s.display, s.sim.grid
    palette = PALETTES[app.view]
    r = s.rect
    x0, x1 = round(Int, r.x*scale), round(Int, (r.x+r.w)*scale)
    y0, y1 = round(Int, r.y*scale), round(Int, (r.y+r.h)*scale)
    W = Int(fb.width)
    fx, fy = g.nx/(x1-x0), g.ny/(y1-y0)
    pixels = fb.pixels
    (x0 < 0 || y0 < 0 || x1 > W || y1 > Int(fb.height)) && return
    @inbounds for y in y0:y1-1
        t = G + 0.5 + (y1 - y - 0.5)*fy
        j = unsafe_trunc(Int, t); b = t - j
        row = y*W
        column = 0
        p, slope, last = 0.0, 0.0, 0.0
        for x in x0:x1-1
            q = G + 0.5 + (x - x0 + 0.5)*fx
            i = unsafe_trunc(Int, q)
            if i != column
                last = (1-b)*D[i,j] + b*D[i,j+1]
                slope = (1-b)*D[i+1,j] + b*D[i+1,j+1] - last
                column = i
            end
            p = last + (q - i)*slope
            pixels[row+x+1] = palette[clamp(unsafe_trunc(Int, 255p + 0.5), 0, 255) + 1]
        end
    end
end

line!(list, x0, y0, x1, y1, color, w) = draw!(list, Line(x0, y0, x1, y1), Stroke(color, w))
text!(list, atlas, x, y, t, size, color) = draw_sdf_text!(list, atlas, x, y, t, size, color)

function streaks!(list, app::App, s::Studio)
    color = app.view == 2 ? rgba(255,255,255,120) : rgba(12,20,40,150)
    k = unit(s)
    t = s.tracers
    @inbounds for i in eachindex(t.x)
        u, v = velocity_at(s.sim, t.x[i], t.y[i])
        speed = sqrt(u*u + v*v)
        speed < 0.04 && continue
        len = min(0.09, 0.32/speed)*k
        x, y = px(s, t.x[i]), py(s, t.y[i])
        line!(list, x, y, x - Float32(u*len), y + Float32(v*len), color, 1.1f0)
    end
end

function draw_item!(list, app::App, s::Studio, a::Item)
    k = unit(s)
    x, y = px(s, a.x), py(s, a.y)
    w, h = Float32(a.w)*k, Float32(a.h)*k
    left, right, top, bottom = x - w/2, x + w/2, y - h/2, y + h/2
    wood, metal = rgba(150,98,58), rgba(46,54,68)
    if a.kind == FAN
        c, e = Float32(cosd(a.angle)), Float32(sind(a.angle))
        ground = s.rect.y + s.rect.h
        line!(list, x, y, x, ground, rgba(214,222,232), max(2f0, 0.03f0k))
        line!(list, x - 0.15f0k, ground - 1.5f0, x + 0.15f0k, ground - 1.5f0, metal, 3f0)
        # The disc seen from the side, perpendicular to the direction (c, e).
        dx, dy = e*h/2, c*h/2
        line!(list, x-dx, y-dy, x+dx, y+dy, rgba(226,234,244), max(7f0, 0.14f0k))
        line!(list, x-dx, y-dy, x+dx, y+dy, metal, max(4.5f0, 0.10f0k))
        line!(list, x-0.8f0dx, y-0.8f0dy, x+0.8f0dx, y+0.8f0dy, rgba(92,200,255), max(1f0, 0.02f0k))
        draw!(list, Circle(x, y, max(4f0, 0.075f0k)), Fill(metal))
        l, m = 0.30f0k, 0.075f0k
        u, v = x + l*c, y - l*e
        line!(list, x, y, u, v, rgba(255,255,255), 2f0)
        draw!(list, Triangle(Vec2(u + m*c, v - m*e), Vec2(u + m*e, v + m*c), Vec2(u - m*e, v - m*c)), Fill(rgba(255,255,255)))
    elseif a.kind == WINDOW
        orange, blue = rgba(255,158,48), rgba(120,205,255)
        if a.side <= RIGHT
            X = a.side == LEFT ? s.rect.x - 3f0 : s.rect.x + s.rect.w + 3f0
            line!(list, X, top, X, bottom, blue, 6f0)
            for Y in (top, bottom)
                draw!(list, Rect(X - 5f0, Y - 2f0, 10f0, 4f0), Fill(orange))
            end
        else
            Y = a.side == TOP ? s.rect.y - 3f0 : s.rect.y + s.rect.h + 3f0
            l, r = x - h/2, x + h/2
            line!(list, l, Y, r, Y, blue, 6f0)
            for X in (l, r)
                draw!(list, Rect(X - 2f0, Y - 5f0, 4f0, 10f0), Fill(orange))
            end
        end
    elseif a.kind == TABLE
        for X in (left + 0.06f0k, right - 0.06f0k)
            line!(list, X, top + 0.05f0k, X, bottom, rgba(112,72,42), max(2f0, 0.045f0k))
        end
        draw!(list, Rect(left, top, w, max(3f0, 0.06f0k)), Fill(wood))
    elseif a.kind == CHAIR
        seat = bottom - 0.45f0h
        line!(list, x, seat, x, bottom - 0.05f0k, metal, max(2f0, 0.05f0k))
        line!(list, left + 0.05f0k, bottom - 0.03f0k, right - 0.05f0k, bottom - 0.03f0k, metal, max(2f0, 0.05f0k))
        draw!(list, Rect(left, seat, w, max(3f0, 0.06f0k)), Fill(metal))
        draw!(list, Rect(left, top, max(3f0, 0.06f0k), seat - top - 0.1f0h), Fill(metal))
    elseif a.kind == HEATER
        color = a.temperature >= app.physics.initial ? rgba(226,84,46) : rgba(70,150,240)
        draw!(list, Rect(left, top, w, h), Fill(color))
        n = max(1, round(Int, h/(0.09f0k)))
        for i in 1:n-1
            Y = top + i*h/n
            line!(list, left, Y, right, Y, rgba(255,255,255,150), 1f0)
        end
    else
        draw!(list, Rect(left, top, w, h), Fill(rgba(96,106,122)))
        draw!(list, Rect(left, top, w, h), Stroke(rgba(190,200,214), 1f0))
    end
end

# Half extents of the area that selects an item, in meters.
function extent(a::Item)
    a.kind == WINDOW && return a.side <= RIGHT ? (0.05, a.h/2) : (a.h/2, 0.05)
    a.kind == FAN && return (abs(sind(a.angle))*a.h/2 + 0.08, abs(cosd(a.angle))*a.h/2 + 0.08)
    return (a.w/2, a.h/2)
end

function one_decimal(x::Real)
    n = round(Int, 10*Float64(x))
    return (n < 0 ? "-" : "") * string(abs(n) ÷ 10) * "." * string(abs(n) % 10)
end

function two_decimals(x::Real)
    n = round(Int, 100*Float64(x))
    r = abs(n) % 100
    return (n < 0 ? "-" : "") * string(abs(n) ÷ 100) * (r < 10 ? ".0" : ".") * string(r)
end

function scene!(fb::Framebuffer, list::DrawList, app::App, atlas, w::Float32, h::Float32, scale::Float32)
    arrange!(app, w, h)
    reset!(list)
    clear!(fb, rgba(10,17,32))
    for k in 1:2
        visible(app, k) || continue
        s = app.studios[k]
        r = s.rect
        draw!(list, Rect(r.x - 6f0, r.y - 6f0, r.w + 12f0, r.h + 12f0), Fill(rgba(52,64,84)))
        if app.compare && k == app.active
            draw!(list, Rect(r.x - 7f0, r.y - 7f0, r.w + 14f0, r.h + 14f0), Stroke(ROOM_COLORS[k], 1.5f0))
        end
    end
    execute!(fb, list, atlas, scale, scale)
    reset!(list)
    for k in 1:2
        visible(app, k) || continue
        s = app.studios[k]
        r = s.rect
        heatmap!(fb, app, s, scale)
        set_clip!(list, r.x, r.y, r.w, r.h)
        app.streaks && streaks!(list, app, s)
        for a in s.sim.room.items
            a.kind == WINDOW || draw_item!(list, app, s, a)
        end
        reset_clip!(list)
        for a in s.sim.room.items
            a.kind == WINDOW && draw_item!(list, app, s, a)
        end
        if k == app.active && 1 <= app.selected <= length(s.sim.room.items)
            a = s.sim.room.items[app.selected]
            ex, ey = extent(a)
            pad = 5f0
            draw!(list, Rect(px(s, a.x-ex) - pad, py(s, a.y+ey) - pad,
                             Float32(2ex)*unit(s) + 2pad, Float32(2ey)*unit(s) + 2pad),
                  Stroke(rgba(255,255,255), 1.8f0))
        end
        label = app.compare ? (k == 1 ? "A   " : "B   ") * s.name : s.name
        text!(list, atlas, r.x, r.y - HEADER + 1f0, label, 14f0, app.compare ? ROOM_COLORS[k] : rgba(225,235,247))
        value = "mean " * one_decimal(mean_temperature(s.sim)) * " °C"
        text!(list, atlas, r.x + r.w - measure_text_width(atlas, value, 14f0), r.y - HEADER + 1f0, value, 14f0, rgba(225,235,247))
    end
    execute!(fb, list, atlas, scale, scale)
    return nothing
end

# ------------------------------------------------------- moving the objects

"Pointer in logical scene pixels. `phase` is 1 for press, 2 for motion, 3 for release."
function pointer!(app::App, phase::Int32, x::Float32, y::Float32)
    if phase == 1
        app.selected = 0
        app.dragging = false
        for k in 1:2
            visible(app, k) || continue
            s = app.studios[k]
            r = s.rect
            r.x - 14 <= x <= r.x + r.w + 14 && r.y - 14 <= y <= r.y + r.h + 14 || continue
            app.active = k
            select!(app, s, x, y)
        end
    elseif phase == 2 && app.dragging
        s = current(app)
        a = s.sim.room.items[app.selected]
        move!(s, a, Float64((x - s.rect.x)/unit(s)) - app.grab[1],
              Float64((s.rect.y + s.rect.h - y)/unit(s)) - app.grab[2])
        rebuild!(s.sim)
    elseif phase == 3
        app.dragging = false
    end
    return nothing
end

function select!(app::App, s::Studio, x::Float32, y::Float32)
    X, Y = Float64((x - s.rect.x)/unit(s)), Float64((s.rect.y + s.rect.h - y)/unit(s))
    slack = Float64(12/unit(s))
    best = Inf
    for (i, a) in enumerate(s.sim.room.items)
        ex, ey = extent(a)
        dx, dy = max(abs(X-a.x) - ex, 0.0), max(abs(Y-a.y) - ey, 0.0)
        max(dx, dy) <= slack || continue
        # Prefer an exact hit, then the smaller object.
        score = 1e3*(dx + dy) + ex*ey
        if score < best
            best = score
            app.selected = i
            app.dragging = true
            app.grab = (X - a.x, Y - a.y)
        end
    end
end

"Move an item, keeping it inside the room. Windows slide along the nearest wall."
function move!(s::Studio, a::Item, x::Float64, y::Float64)
    W, H = width(s.sim.grid), height(s.sim.grid)
    if a.kind == WINDOW
        distances = (abs(x), abs(W-x), abs(y), abs(H-y))
        side, nearest = Int(a.side), distances[a.side] - 0.15   # some inertia at the corners
        for i in 1:4
            if distances[i] < nearest
                side, nearest = i, distances[i]
            end
        end
        a.side = Int32(side)
        half = min(a.h, side <= 2 ? H : W)/2
        a.h = 2half
        if side <= 2
            a.x, a.y = side == 1 ? 0.0 : W, clamp(y, half, H - half)
        else
            a.x, a.y = clamp(x, half, W - half), side == 3 ? 0.0 : H
        end
        return nothing
    end
    ex, ey = a.kind == FAN ? extent(a) : (a.w/2, a.h/2)
    ex, ey = min(ex, W/2), min(ey, H/2)
    a.x, a.y = clamp(x, ex, W - ex), clamp(y, ey, H - ey)
    return nothing
end

function add_item!(app::App, kind::Int32)
    s = current(app)
    W, H = width(s.sim.grid), height(s.sim.grid)
    a = kind == FAN ? Item(FAN, W/2, H/2, 0.12, 0.7) :
        kind == WINDOW ? Item(WINDOW, W, H/2, 0.1, 1.0; side=RIGHT) :
        kind == BLOCK ? Item(BLOCK, W/2, 0.5, 0.5, 1.0) :
        kind == TABLE ? Item(TABLE, W/2, 0.375, 1.0, 0.75) :
        kind == CHAIR ? Item(CHAIR, W/2, 0.5, 0.5, 1.0) :
                        Item(HEATER, W/2, 0.3, 0.8, 0.6; temperature=60.0)
    move!(s, a, a.x, a.y)
    push!(s.sim.room.items, a)
    app.selected = length(s.sim.room.items)
    rebuild!(s.sim)
    return nothing
end

function delete_item!(app::App)
    s = current(app)
    items = s.sim.room.items
    1 <= app.selected <= length(items) || return nothing
    kept = Item[]
    for (i, a) in enumerate(items)
        i == app.selected || push!(kept, a)
    end
    s.sim.room.items = kept
    app.selected = 0
    app.dragging = false
    rebuild!(s.sim)
    return nothing
end

include("share.jl")

# ------------------------------------------------------------- the controls

const SCROLL = widget_id("controls")
const CHART = widget_id("chart")
const LEGEND = widget_id("legend")
const PANEL_W = 360f0
const BUTTON_W = 102f0

slider!(ui, key, label, value, lo, hi; step=0.0, is_int=false) =
    Float64(ui_slider!(ui, widget_id(key), label, Float32(value), Float32(lo), Float32(hi);
                       width=306f0, step=Float32(step), is_int))

function button!(ui, key, label; variant=VARIANT_SECONDARY, w=BUTTON_W)
    return ui_button!(ui, widget_id(key), label; variant, height=36f0, min_w=w, fixed_w=w)
end

function panel!(list::DrawList, app::App, ui, h::Float32)
    reset!(list)
    begin_frame!(ui, Rect(0f0,0f0,PANEL_W,h), 0.016f0)
    begin_vstack!(ui; width=PANEL_W, height=h, padding=Edges(6f0))
    begin_scroll!(ui, SCROLL; gap=8f0, padding=Edges(10f0))
    app.scenes_open ? scene_list!(ui, app) : controls!(ui, app)
    end_scroll!(ui)
    end_container!(ui)
    end_base!(ui, list)
    if !app.scenes_open
        r, _ = begin_canvas!(ui, list, LEGEND)
        r.w > 20 && legend!(list, app, r, ui.atlas)
        end_canvas!(ui, list)
        r, _ = begin_canvas!(ui, list, CHART)
        r.w > 20 && chart!(list, app, r, ui.atlas)
        end_canvas!(ui, list)
    end
    end_overlays!(ui, list)
    return nothing
end

function scene_list!(ui, app::App)
    if button!(ui, "back", "Back to controls"; w=306f0)
        app.scenes_open = false
    end
    ui_label!(ui, app.compare ? (app.active == 1 ? "Load into room A" : "Load into room B") : "Load a scene")
    for (i, name) in enumerate(PRESETS)
        if button!(ui, "scene$i", name; w=306f0, variant=name == current(app).name ? VARIANT_PRIMARY : VARIANT_SECONDARY)
            load_scene!(app, i)
            app.scenes_open = false
        end
    end
end

function controls!(ui, app::App)
    begin_hstack!(ui; height=36f0, gap=8f0)
    if button!(ui, "play", app.playing ? "Pause" : "Play"; w=149f0, variant=VARIANT_PRIMARY)
        app.playing = !app.playing
    end
    button!(ui, "restart", "Restart air"; w=149f0) && restart!(app)
    end_container!(ui)
    selected_controls!(ui, app)

    s = current(app)
    ui_label!(ui, app.compare ? (app.active == 1 ? "Add to room A" : "Add to room B") : "Add to the room")
    for kinds in ((FAN, WINDOW, HEATER), (TABLE, CHAIR, BLOCK))
        begin_hstack!(ui; height=36f0, gap=6f0)
        for kind in kinds
            button!(ui, KIND_NAMES[kind], KIND_NAMES[kind]; w=98f0) && add_item!(app, kind)
        end
        end_container!(ui)
    end
    button!(ui, "scenes", "Ready-made scenes…"; w=306f0) && (app.scenes_open = true)
    begin_hstack!(ui; height=36f0, gap=8f0)
    button!(ui, "saved", "My scenes…"; w=149f0) && (app.request = 2)
    button!(ui, "link", "Copy link"; w=149f0) && (app.request = 1)
    end_container!(ui)

    compare = ui_toggle!(ui, widget_id("compare"), "Compare two rooms", app.compare)
    if compare != app.compare
        app.compare = compare
        # The hidden room has not advanced: start both again from the same state.
        compare && restart!(app)
    end
    if app.compare && button!(ui, "copy", app.active == 1 ? "Copy A to B" : "Copy B to A"; w=306f0)
        target = app.studios[3 - app.active]
        target.sim.room = copy(s.sim.room)
        target.name = s.name
        regrid!(app, target)
        restart!(app)
    end

    ui_label!(ui, "Mean temperature over time")
    ui_canvas!(ui, CHART; width=306f0, height=96f0, weight=0f0)

    push_style!(ui; font_sm=13f0)
    app.view = ui_segmented!(ui, widget_id("view"), VIEWS, app.view; height=34f0)
    pop_style!(ui)
    ui_canvas!(ui, LEGEND; width=306f0, height=30f0, weight=0f0)
    app.streaks = ui_toggle!(ui, widget_id("streaks"), "Show moving air as streaks", app.streaks)
    ui_label!(ui, "Speed   (running at " * one_decimal(app.actual) * "×)")
    app.rate = ui_segmented!(ui, widget_id("rate"), RATES, app.rate; height=34f0)

    physics_controls!(ui, app)

    ui_label!(ui, "Grid")
    detail = ui_segmented!(ui, widget_id("detail"), DETAILS, app.detail; height=34f0)
    W = slider!(ui, "room_w", "Room width (m)", s.sim.room.width, 2, 8; step=0.5)
    H = slider!(ui, "room_h", "Room height (m)", s.sim.room.height, 2, 4; step=0.5)
    if detail != app.detail
        app.detail = detail
        for t in app.studios
            regrid!(app, t)
        end
        restart!(app)
    elseif W != s.sim.room.width || H != s.sim.room.height
        s.sim.room.width, s.sim.room.height = W, H
        regrid!(app, s)
        w, h = width(s.sim.grid), height(s.sim.grid)
        for a in s.sim.room.items
            a.kind == WINDOW && a.side == RIGHT && (a.x = w)
            a.kind == WINDOW && a.side == TOP && (a.y = h)
            move!(s, a, a.x, a.y)
        end
        rebuild!(s.sim)
        restart!(app)
    end
    ui_label!(ui, string(s.sim.grid.nx) * " × " * string(s.sim.grid.ny) * " cells of " *
              one_decimal(100s.sim.grid.h) * " cm, " * two_decimals(width(s.sim.grid)) * " × " *
              two_decimals(height(s.sim.grid)) * " m"; size_px=13f0)
    return nothing
end

function selected_controls!(ui, app::App)
    s = current(app)
    items = s.sim.room.items
    if !(1 <= app.selected <= length(items))
        ui_label!(ui, "Drag objects in the room. Tap one to edit it."; size_px=13f0)
        return nothing
    end
    a = items[app.selected]
    before = (a.w, a.h, a.speed, a.angle, a.temperature)
    begin_hstack!(ui; height=36f0, gap=8f0)
    ui_label!(ui, KIND_NAMES[a.kind]; bold=true, weight=1f0)
    delete = button!(ui, "delete", "Delete")
    end_container!(ui)
    if delete
        delete_item!(app)
        return nothing
    end
    if a.kind == FAN
        a.speed = slider!(ui, "speed", "Air speed (m/s)", a.speed, 0, 5; step=0.1)
        a.angle = slider!(ui, "angle", "Direction (degrees)", a.angle, -180, 180; step=5)
        a.h = slider!(ui, "diameter", "Diameter (m)", a.h, 0.3, 1.5; step=0.05)
    elseif a.kind == WINDOW
        a.h = slider!(ui, "opening", "Opening (m)", a.h, 0.2, 3; step=0.1)
    else
        a.w = slider!(ui, "item_w", "Width (m)", a.w, 0.1, 3; step=0.05)
        a.h = slider!(ui, "item_h", "Height (m)", a.h, 0.1, 3; step=0.05)
        a.kind == HEATER && (a.temperature = slider!(ui, "item_t", "Temperature (°C)", a.temperature, 0, 90; step=1))
    end
    if before != (a.w, a.h, a.speed, a.angle, a.temperature)
        grounded = before[2] != a.h && a.kind >= BLOCK && abs(a.y - before[2]/2) < 0.02
        move!(s, a, a.x, grounded ? a.h/2 : a.y)
        rebuild!(s.sim)
    end
    return nothing
end

function physics_controls!(ui, app::App)
    q = app.physics
    before = (q.outside, q.walls, q.wall, q.nu)
    ui_label!(ui, "Air and walls")
    q.outside = slider!(ui, "outside", "Outside air (°C)", q.outside, 0, 45; step=1)
    initial = slider!(ui, "initial", "Room at the start (°C)", q.initial, 0, 45; step=1)
    q.walls = slider!(ui, "walls", "Walls and furniture (°C)", q.walls, 0, 45; step=1)
    q.wall = slider!(ui, "exchange", "Heat from the walls (mm/s)", 1000q.wall, 0, 30; step=1)/1000
    q.buoyancy = ui_toggle!(ui, widget_id("buoyancy"), "Warm air rises", q.buoyancy)
    power = slider!(ui, "viscosity", "log10 of effective viscosity (m²/s)", log10(q.nu), -4, -1.5; step=0.1)
    abs(power - log10(q.nu)) > 1e-3 && (q.nu = 10.0^power)
    if initial != q.initial
        q.initial = initial
        restart!(app)
    end
    if before != (q.outside, q.walls, q.wall, q.nu)
        for s in app.studios
            rebuild!(s.sim)
        end
    end
    return nothing
end

function legend!(list, app::App, r::Rect, atlas)
    palette = PALETTES[app.view]
    n = 64
    for i in 0:n-1
        c = ColorRGBA(palette[1 + (255i) ÷ (n-1)])
        draw!(list, Rect(r.x + i*r.w/n, r.y, r.w/n + 0.6f0, 9f0), Fill(c))
    end
    lo, hi = temperature_range(app)
    a, b = app.view == 1 ? (one_decimal(lo) * " °C", one_decimal(hi) * " °C") :
           app.view == 2 ? ("0", one_decimal(speed_scale(app)) * " m/s") : ("-20 1/s", "20 1/s")
    ink = rgba(180,198,218)
    text!(list, atlas, r.x, r.y + 12f0, a, 12f0, ink)
    text!(list, atlas, r.x + r.w - measure_text_width(atlas, b, 12f0), r.y + 12f0, b, 12f0, ink)
end

function chart_range(app::App)
    lo, hi = temperature_range(app)
    longest = 1
    for k in 1:2
        visible(app, k) || continue
        for T in app.studios[k].history
            lo, hi = min(lo, Float64(T)), max(hi, Float64(T))
        end
        longest = max(longest, length(app.studios[k].history))
    end
    return lo, hi, longest
end

function chart!(list, app::App, r::Rect, atlas)
    ink = rgba(150,168,190)
    left, right, top, bottom = r.x + 34f0, r.x + r.w - 4f0, r.y + 8f0, r.y + r.h - 18f0
    lo, hi, longest = chart_range(app)
    span = max(30.0, longest*HISTORY_STEP)
    Y(T) = bottom - Float32((T - lo)/(hi - lo))*(bottom - top)
    for T in (lo, (lo+hi)/2, hi)
        line!(list, left, Y(T), right, Y(T), rgba(60,76,98), 1f0)
        text!(list, atlas, r.x, Y(T) - 7f0, one_decimal(T), 11f0, ink)
    end
    text!(list, atlas, left, bottom + 3f0, "0", 11f0, ink)
    label = string(round(Int, span)) * " s"
    text!(list, atlas, right - measure_text_width(atlas, label, 11f0), bottom + 3f0, label, 11f0, ink)
    for k in 1:2
        visible(app, k) || continue
        values = app.studios[k].history
        # At most 150 segments however long the run is.
        stride = 1 + length(values) ÷ 150
        color = ROOM_COLORS[k]
        X(i) = left + Float32((i-1)*HISTORY_STEP/span)*(right - left)
        i = 1
        while i < length(values)
            j = min(i + stride, length(values))
            line!(list, X(i), Y(Float64(values[i])), X(j), Y(Float64(values[j])), color, 2f0)
            i = j
        end
    end
end
