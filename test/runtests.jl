# Each test file loads its own model modules in a fresh Julia process.
root=normpath(joinpath(@__DIR__,".."))
for file in ("layout.jl","optional_modules.jl","fruit_canopy_clearance.jl","riemannian_leaf.jl","whole_tree_light.jl","frost_injury.jl","frost_coupling.jl",
             "organ_development.jl","cell_dynamics.jl","thermal_plateaus.jl","canopy_fruit.jl","fruit_elasticity.jl","fruit_cell_coupling.jl","organ_temperature_defaults.jl",
             "results_database.jl","namwon_rind_trial.jl")
    run(`$(Base.julia_cmd()) --startup-file=no --project=$root $(joinpath(@__DIR__,file))`)
end
