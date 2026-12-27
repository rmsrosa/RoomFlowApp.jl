"""
Two-dimensional air flow and heat transport in a room with fans, windows,
furniture and heaters. The numerical core has no dependencies, so that it
compiles to WebAssembly unchanged.
"""
module RoomFlowApp

include("grid.jl")
include("multigrid.jl")
include("scene.jl")
include("solver.jl")
include("tracers.jl")

export Room, Item, Physics, Simulation, FAN, WINDOW, BLOCK, TABLE, CHAIR, HEATER, AC, WALL,
       rebuild!, reset_flow!, step!, mean_temperature, zones, window_exchange, max_divergence, healthy,
       velocity_at, temperature_at, vorticity_at, preset, PRESETS, Tracers, advance!

end
