using Test, TOML
include("../src/pipeline/run.jl")

const CONFIG=TOML.parsefile(joinpath(REPOSITORY_DIRECTORY,"config/simulation.toml"))
switches(arguments...;settings=CONFIG)=resolve_modules(parse_options(collect(String,arguments)),settings)["modules"]
with_modules(;modules...)=merge(CONFIG,Dict("modules"=>Dict{String,Any}(string(k)=>v for (k,v) in modules)))

@testset "Module switches" begin
    @test CONFIG["modules"]==Dict("fruit_cells"=>false,"curved_leaves"=>false)
    @test switches()==CONFIG["modules"]
    for cells in (false,true), leaves in (false,true)
        expected=Dict("fruit_cells"=>cells,"curved_leaves"=>leaves)
        word(on)=on ? "on" : "off"
        # The file and the run options reach the same four states.
        @test switches("--fruit-cells",word(cells),"--curved-leaves",word(leaves))==expected
        @test switches(;settings=with_modules(;fruit_cells=cells,curved_leaves=leaves))==expected
        # A run option overrides the file.
        @test switches("--fruit-cells",word(cells),"--curved-leaves",word(leaves);
            settings=with_modules(;fruit_cells=!cells,curved_leaves=!leaves))==expected
        for (name,on) in expected
            @test module_settings(merge(CONFIG,Dict("modules"=>expected)),name)==(on ? CONFIG[name] : nothing)
        end
    end
    # One option leaves the other module as the file sets it.
    @test switches("--fruit-cells","on";settings=with_modules(;curved_leaves=true))==Dict("fruit_cells"=>true,"curved_leaves"=>true)
    @test switches(;settings=delete!(copy(CONFIG),"modules"))==CONFIG["modules"]
    chosen=resolve_modules(parse_options(["--curved-leaves","on","--leaf-shape","strong"]))
    @test chosen["curved_leaves"]["shape"]=="strong"
    @test describe_modules(chosen)=="Modules: fruit cells off, curved leaves on (strong)"
end

@testset "Mistaken module settings stop before a run" begin
    @test_throws "must be on or off" parse_options(["--fruit-cells","true"])
    @test_throws "add --curved-leaves on" parse_options(["--leaf-shape","strong"])
    @test_throws "slight, strong" parse_options(["--curved-leaves","on","--leaf-shape","round"])
    @test_throws "--fruit-water-model elastic" parse_options(["--fruit-cells","on","--fruit-water-model","fishman"])
    @test_throws "--export-only" parse_options(["--export-only","saved","--curved-leaves","on"])
    @test_throws "unknown module" module_switches(with_modules(;curved_leafs=true))
    @test_throws "true or false" module_switches(with_modules(;fruit_cells="on"))
end
