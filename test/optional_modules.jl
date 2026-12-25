using Test, TOML
include("../src/pipeline/run.jl")

const CONFIG=TOML.parsefile(joinpath(REPOSITORY_DIRECTORY,"config/simulation.toml"))
switches(arguments...;settings=CONFIG)=resolve_modules(parse_options(collect(String,arguments)),settings)["modules"]
with_modules(;modules...)=merge(CONFIG,Dict("modules"=>Dict{String,Any}(string(k)=>v for (k,v) in modules)))

@testset "Module switches" begin
    @test CONFIG["modules"]==Dict("fruit_cells"=>false,"curved_leaves"=>false,"whole_tree_light"=>false)
    @test switches()==CONFIG["modules"]
    for cells in (false,true), leaves in (false,true), light in (false,true)
        expected=Dict("fruit_cells"=>cells,"curved_leaves"=>leaves,"whole_tree_light"=>light)
        word(on)=on ? "on" : "off"
        arguments=("--fruit-cells",word(cells),"--curved-leaves",word(leaves),"--whole-tree-light",word(light))
        # The file and the run options reach the same eight states.
        @test switches(arguments...)==expected
        @test switches(;settings=with_modules(;fruit_cells=cells,curved_leaves=leaves,whole_tree_light=light))==expected
        # A run option overrides the file.
        @test switches(arguments...;settings=with_modules(;fruit_cells=!cells,curved_leaves=!leaves,whole_tree_light=!light))==expected
        for (name,on) in expected
            @test module_settings(merge(CONFIG,Dict("modules"=>expected)),name)==(on ? CONFIG[name] : nothing)
        end
    end
    # One option leaves the other module as the file sets it.
    @test switches("--fruit-cells","on";settings=with_modules(;curved_leaves=true))==
        Dict("fruit_cells"=>true,"curved_leaves"=>true,"whole_tree_light"=>false)
    @test switches(;settings=delete!(copy(CONFIG),"modules"))==CONFIG["modules"]
    chosen=resolve_modules(parse_options(["--curved-leaves","on","--leaf-shape","strong"]))
    @test chosen["curved_leaves"]["shape"]=="strong"
    @test describe_modules(chosen)=="Modules: fruit cells off, curved leaves on (strong), whole-tree light off"
    chosen=resolve_modules(parse_options(["--whole-tree-light","on","--ground","dry"]))
    @test chosen["whole_tree_light"]["ground"]=="dry"
    @test describe_modules(chosen)=="Modules: fruit cells off, curved leaves off, whole-tree light on (dry soil)"
    @test endswith(describe_modules(resolve_modules(parse_options(["--whole-tree-light","on","--ground","tyvek"]))),"whole-tree light on (Tyvek)")
end

@testset "Mistaken module settings stop before a run" begin
    @test_throws "must be on or off" parse_options(["--fruit-cells","true"])
    @test_throws "add --curved-leaves on" parse_options(["--leaf-shape","strong"])
    @test_throws "slight, strong" parse_options(["--curved-leaves","on","--leaf-shape","round"])
    @test_throws "add --whole-tree-light on" parse_options(["--ground","dry"])
    @test_throws "dry, wet, tyvek" parse_options(["--whole-tree-light","on","--ground","damp"])
    @test_throws "needs leaf temperature" parse_options(["--whole-tree-light","on","--no-leaf-temperature"])
    @test_throws "--fruit-water-model elastic" parse_options(["--fruit-cells","on","--fruit-water-model","fishman"])
    @test_throws "--export-only" parse_options(["--export-only","saved","--curved-leaves","on"])
    @test_throws "unknown module" module_switches(with_modules(;curved_leafs=true))
    @test_throws "true or false" module_switches(with_modules(;fruit_cells="on"))
end
