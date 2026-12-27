using Test, RoomFlowApp
using RoomFlowApp: G, FAN, xc

function run!(s, t)
    while s.time < t
        step!(s)
    end
    return s
end

# Ghia, Ghia & Shin (1982), Re = 100: extrema of the centerline velocities. On
# finer grids this solver converges to about -0.2138, -0.254 and 0.180, one to
# four percent beyond the table, hence the tolerance.
@testset "Lid-driven cavity" begin
    s = Simulation(Room(1.0, 1.0, Item[]), Physics(nu=0.01, buoyancy=false); ny=64)
    s.lid = 1.0
    run!(s, 25.0)
    u = s.u[G+33, G+1:G+64]
    v = s.v[G+1:G+64, G+33]
    println("cavity: ", round.((minimum(u), minimum(v), maximum(v)), digits=4))
    @test minimum(u) ≈ -0.2109 rtol=0.03
    @test minimum(v) ≈ -0.2453 rtol=0.03
    @test maximum(v) ≈ 0.1753 rtol=0.03
end

# de Vahl Davis (1983), Ra = 1e5, Pr = 0.71: mean Nusselt number 4.519.
@testset "Heated cavity" begin
    n, Pr, Ra = 64, 0.71, 1e5
    kappa = sqrt(RoomFlowApp.GRAVITY*RoomFlowApp.BETA/(Ra*Pr))
    block(x, T) = Item(HEATER, x, 0.5, 8/n, 1.0; temperature=T)
    room = Room(1 + 16/n, 1.0, [block(4/n, 1.0), block(1 + 12/n, 0.0)])
    s = Simulation(room, Physics(nu=Pr*kappa, prandtl=Pr, initial=0.5, outside=0.5, walls=0.5, wall=0.0); ny=n)
    h = s.grid.h
    for k in eachindex(s.hs)
        s.hs[k] > 0 && (s.hs[k] = 2kappa/h)     # fixed wall temperature
    end
    run!(s, 700.0)
    flux(i, side) = sum(abs(s.T[i,j] - side)*2kappa for j in G+1:G+n)/kappa
    hot, cold = flux(G+9, 1.0), flux(G+n+8, 0.0)
    println("heated cavity: Nu = ", round.((hot, cold), digits=3))
    @test hot ≈ 4.519 rtol=0.02
    @test hot ≈ cold rtol=0.005
end

@testset "Window rasterization" begin
    s = Simulation(Room(2.0, 1.0, [Item(WINDOW, 0.0, 0.5, 0.1, 1.0; side=Int32(1)),
                                   Item(WINDOW, 1.0, 1.0, 0.1, 0.5; side=Int32(4))]); ny=32)
    @test s.open
    @test sum(s.au[G+1,:]) == 32 && sum(s.au[G+65,:]) == 0
    @test sum(s.av[:,G+33]) == 16
end

@testset "Scenes" begin
    for k in eachindex(PRESETS)
        s = run!(Simulation(preset(k); ny=64), 10.0)
        hot = max(34.0, maximum(a -> a.kind == HEATER ? a.temperature : 0.0, s.room.items; init=0.0))
        @test all(isfinite, s.u) && all(isfinite, s.v)
        @test minimum(s.T) >= 20 - 0.05 && maximum(s.T) <= hot + 0.05
        @test max_divergence(s) < 0.05
        # The net flow through all windows vanishes.
        net = sum(s.u[G+1,:]) - sum(s.u[G+s.grid.nx+1,:]) + sum(s.v[:,G+1]) - sum(s.v[:,G+s.grid.ny+1])
        @test abs(net)*s.grid.h < 1e-2
        k == 6 && @test maximum(abs, s.u) < 1e-3
    end
end

@testset "Sealed room" begin
    # Without windows and with adiabatic walls a fan only mixes the air.
    room = Room(5.0, 3.0, [Item(FAN, 1.0, 1.5, 0.1, 0.7; angle=30.0), Item(TABLE, 3.0, 0.4, 1.0, 0.8)])
    s = Simulation(room, Physics(wall=0.0, buoyancy=false); ny=64)
    s.T[G+1:G+20,:] .= 20.0
    RoomFlowApp.rebuild!(s)
    before = mean_temperature(s)
    run!(s, 10.0)
    @test mean_temperature(s) ≈ before atol=1e-2
    @test maximum(abs, s.u) > 1
end

@testset "Moving an item" begin
    s = run!(Simulation(preset(1); ny=48), 2.0)
    a = first(filter(a -> a.kind == FAN, s.room.items))
    a.x += 1.0
    push!(s.room.items, Item(BLOCK, 2.0, 0.5, 0.5, 1.0))
    rebuild!(s)
    run!(s, 4.0)
    @test all(isfinite, s.T) && max_divergence(s) < 0.05
    t = Tracers(200, s)
    for _ in 1:50
        advance!(t, s, 0.02)
    end
    @test all(x -> 0 <= x <= 5, t.x) && all(y -> 0 <= y <= 3, t.y)
end
