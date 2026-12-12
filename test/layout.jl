using Test, SHA, TOML
include("../src/lighting/gpu_light.jl")
const JSONReader = Base.require(Base.PkgId(Base.UUID("682c06a0-de6a-54ab-a142-c8b1cf79cde6"), "JSON"))
const root = normpath(joinpath(@__DIR__, ".."))
digest(path) = bytes2hex(open(sha256, joinpath(root, path)))

@testset "Scenario inputs and provenance" begin
    config = joinpath(root, "config")
    @test all(endswith(".toml"), filter(!startswith("."), readdir(config)))
    for name in ("simulation.toml", "nursery.toml")
        settings = TOML.parsefile(joinpath(config, name))
        plant = JSONReader.parsefile(joinpath(root, settings["structural_source"]))
        inventory = settings["initial_inventory"]
        @test plant["initial_inventory"] == inventory
        @test plant["source_sha256"][inventory] == digest(inventory)
    end
    optics = TOML.parsefile(joinpath(config, "spectral_inputs.toml"))
    @test optics["source_csv_sha256"] == digest("data/optics/band_representatives_10nm.csv")
    colour = TOML.parsefile(joinpath(config, "aoshima_dafb.toml"))
    @test isfile(joinpath(root, colour["source"]["provenance"]))
    @test colour["display"]["source_csv_sha256"] == digest("evidence/mitalo2022_fig3b_cci.csv")
    for name in ("run_to_boundary.jl", "establish_boundary.jl")
        @test isfile(joinpath(root, "tools", "checkpoints", name))
    end
end

@testset "GPU projects can be located without a device" begin
    withenv("CITRUS_GPU_PROJECT" => nothing) do
        for backend in ("metal", "cuda")
            @test CitrusGPULight.gpu_environment(backend) == joinpath(root, "environments", backend)
        end
    end
    withenv("CITRUS_GPU_PROJECT" => root) do
        @test CitrusGPULight.gpu_environment("metal") == root
    end
end
