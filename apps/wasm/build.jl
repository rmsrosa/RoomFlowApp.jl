module RoomWeb

import WasmTarget
include("../strata/viewer.jl")
const OUT = joinpath(@__DIR__, "dist")
include(joinpath(pkgdir(Strata), "examples/web/element_viewer/src/shims/fonts.jl"))

struct Browser
    app::App
    ui::UIContext
    list::DrawList
    screens::Vector{Framebuffer}        # scene and panel
end

reserve(n::Int32) = WasmTarget.linear_mem_ensure!(n)

function start(n::Int32)
    ui = UIContext(atlas_from_linear(n), InputState())
    return Browser(App(), ui, DrawList(16384), [Framebuffer(16,16), Framebuffer(16,16)])
end

function resize(b::Browser, k::Int32, w::Int32, h::Int32)
    b.screens[k] = Framebuffer(Int(w), Int(h))
    return nothing
end

# Strata stores ARGB, the canvas expects the bytes R, G, B, A.
function publish(fb::Framebuffer)
    reserve(Int32(4length(fb.pixels)))
    @inbounds for i in eachindex(fb.pixels)
        p = fb.pixels[i]
        WasmTarget.linear_mem_store_i32!(Int32(4(i-1)),
            reinterpret(Int32, (p & 0xff00ff00) | ((p >> 16) & 0xff) | ((p & 0xff) << 16)))
    end
    return nothing
end

"Simulated time covered by one step of all visible rooms, zero when paused."
advance(b::Browser, dtmax::Float64) = b.app.playing ? tick!(b.app, dtmax) : 0.0
rate(b::Browser) = b.app.playing ? RATE_VALUES[b.app.rate] : 0.0
rooms(b::Browser) = Int32(shown(b.app))
measured(b::Browser, x::Float64) = (b.app.actual = x; nothing)
point(b::Browser, phase::Int32, x::Float32, y::Float32) = pointer!(b.app, phase, x, y)
remove(b::Browser) = delete_item!(b.app)

"What the panel asked the host to do since the last call, or zero."
function request(b::Browser)
    r = b.app.request
    b.app.request = 0
    return r
end

"Write the setup to memory as 32-bit integers. Returns how many."
function save(b::Browser)
    values = encode(b.app)
    reserve(Int32(4length(values)))
    for i in eachindex(values)
        WasmTarget.linear_mem_store_i32!(Int32(4(i-1)), values[i])
    end
    return Int32(length(values))
end

"Load `n` integers written by `save`. Returns 1 when they are a valid setup."
function restore(b::Browser, n::Int32)
    values = Int32[]
    for i in 1:n
        push!(values, WasmTarget.linear_mem_load_i32(Int32(4(i-1))))
    end
    return Int32(decode!(b.app, values))
end

function scene(b::Browser, w::Float32, h::Float32, scale::Float32)
    scene!(b.screens[1], b.list, b.app, b.ui.atlas, w, h, scale)
    return publish(b.screens[1])
end

function panel(b::Browser, x::Float32, y::Float32, flags::Int32, wheel::Float32, h::Float32, scale::Float32)
    input = b.ui.input
    input.mouse_x, input.mouse_y, input.wheel_y = x, y, wheel
    input.mouse_down = (flags & 1) != 0
    input.mouse_clicked = (flags & 2) != 0
    panel!(b.list, b.app, b.ui, h)
    fb = b.screens[2]
    clear!(fb, b.ui.theme.bg)
    execute!(fb, b.list, b.ui.atlas, scale, scale)
    return publish(fb)
end

# For the tests: a fingerprint of the state, and the items of the active room.
temperature(b::Browser, k::Int32) = mean_temperature(b.app.studios[k].sim)
clock(b::Browser) = b.app.time
items(b::Browser) = Int32(length(current(b.app).sim.room.items))
item_x(b::Browser, i::Int32) = current(b.app).sim.room.items[i].x

mkpath(OUT)
println("Baking the font atlas"); flush(stdout)
write(joinpath(OUT, "atlas.bin"), encode_glass_atlas(bake_glass_atlas(joinpath(@__DIR__, "../strata"))))
const E = WasmTarget.Entry
const entries = [E(reserve, (Int32,)), E(start, (Int32,)), E(resize, (Browser, Int32, Int32, Int32)),
    E(advance, (Browser, Float64)), E(rate, (Browser,)), E(rooms, (Browser,)), E(measured, (Browser, Float64)),
    E(point, (Browser, Int32, Float32, Float32)), E(remove, (Browser,)),
    E(request, (Browser,)), E(save, (Browser,)), E(restore, (Browser, Int32)),
    E(scene, (Browser, Float32, Float32, Float32)),
    E(panel, (Browser, Float32, Float32, Int32, Float32, Float32, Float32)),
    E(temperature, (Browser, Int32)), E(clock, (Browser,)), E(items, (Browser,)), E(item_x, (Browser, Int32))]
println("Compiling"); flush(stdout)
@time bytes = WasmTarget.compile(entries)
write(joinpath(OUT, "app.wasm"), bytes)
println(length(bytes), " bytes")
for file in ("index.html", "host.js", "worker.js")
    cp(joinpath(@__DIR__, file), joinpath(OUT, file); force=true)
end
end
