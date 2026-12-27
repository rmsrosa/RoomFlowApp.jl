# The scene format: julia --project=apps/wasm apps/wasm/share_test.jl
import WasmTarget
using Random, Test
include("../strata/viewer.jl")

@testset "Scene format" begin
    a, b = App(), App()
    first_scene = encode(a)
    @test decode!(b, first_scene) && encode(b) == first_scene

    # A crowded, resized room with other settings.
    for kind in 1:8
        add_item!(a, Int32(kind))
    end
    a.compare, a.detail, a.physics.nu = false, 1, 10.0^-2.3
    current(a).sim.room.width = 7.0
    @test decode!(b, encode(a))
    settled = encode(b)
    @test length(current(b).sim.room.items) == length(current(a).sim.room.items)
    @test decode!(b, settled) && encode(b) == settled

    # Links made before the air conditioner still open.
    old = "1.1.1.1.1.2.2.5k.9g.9g.go.1.-8c.1.dw.8c.4.2.1.0.4b.a.3w.5k.0.dw.1.1.u.46.c.1y.5k.0.dw.5.1.af.1e.1e.2s.5k.0.dw.4.1.cd.12.2s.23.5k.0.dw.2.dw.8c.4.2.1.0.4b.a.3w.5k.0.dw.1.1.3c.46.c.1y.5k.0.dw.5.1.af.1e.1e.2s.5k.0.dw.4.1.cd.12.2s.23.5k.0.dw"
    c = App()
    @test decode!(c, [parse(Int32, x; base=36) for x in split(old, ".")])
    @test encode(c) == first_scene

    # Room sizes. What is to the right of a resized room moves with it.
    load_scene!(c, 8)
    s = current(c)
    resize_space!(c, s, 1, 5.0)
    @test all(isapprox.(zones(s.sim.room)[2], (5.1, 9.1); atol=1e-6))
    @test s.sim.room.items[1].x ≈ 5.05 && s.sim.room.items[2].x ≈ 0.11
    @test s.sim.room.items[end].x ≈ 5.05
    resize_space!(c, s, 2, 2.0)
    @test s.sim.room.width ≈ 7.1 && all(a -> a.x <= 7.1, s.sim.room.items)
    # An air conditioner hangs on the nearest wall and follows it.
    unit = s.sim.room.items[2]
    move!(s, unit, 5.3, 2.4)
    @test unit.side == LEFT && unit.x ≈ 5.1 + 0.11
    move!(s, unit, 4.7, 2.4)
    @test unit.side == RIGHT && unit.x ≈ 5.0 - 0.11
    wall = s.sim.room.items[1]
    old = wall.x
    move!(s, wall, 4.0, 0.0)
    follow!(s, wall, old)
    @test unit.side == RIGHT && unit.x ≈ 3.95 - 0.11

    # What is not a scene changes nothing.
    for bad in (Int32[], Int32[3, 1], first_scene[1:end-1], [first_scene; Int32(0)])
        @test !decode!(b, bad) && encode(b) == settled
    end

    # Damaged scenes are either refused or safe to run.
    Random.seed!(1)
    for _ in 1:200
        values = copy(first_scene)
        for _ in 1:8
            values[rand(2:length(values))] = rand(Bool) ? rand(Int32) : Int32(rand(-50:500))
        end
        decode!(b, values) || continue
        for _ in 1:3
            tick!(b, 0.02)
        end
        @test all(s -> all(isfinite, s.sim.u) && all(isfinite, s.sim.T), b.studios)
    end
end
