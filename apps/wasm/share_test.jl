# The scene format: julia --project=apps/wasm apps/wasm/share_test.jl
import WasmTarget
using Random, Test
include("../strata/viewer.jl")

@testset "Scene format" begin
    a, b = App(), App()
    first_scene = encode(a)
    @test decode!(b, first_scene) && encode(b) == first_scene

    # A crowded, resized room with other settings.
    for kind in 1:6
        add_item!(a, Int32(kind))
    end
    a.compare, a.detail, a.physics.nu = false, 1, 10.0^-2.3
    current(a).sim.room.width = 7.0
    @test decode!(b, encode(a))
    settled = encode(b)
    @test length(current(b).sim.room.items) == length(current(a).sim.room.items)
    @test decode!(b, settled) && encode(b) == settled

    # What is not a scene changes nothing.
    for bad in (Int32[], Int32[2, 1], first_scene[1:end-1], [first_scene; Int32(0)])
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
