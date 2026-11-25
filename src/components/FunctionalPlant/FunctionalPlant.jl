module FunctionalPlant

using LinearAlgebra, Dates, TOML
import CitrusFSPM as Citrus
include("../SingleFruit/SingleFruit.jl")

include("types.jl")
include("leaf_cache.jl")
include("hydraulics.jl")
include("carbon.jl")
include("allocation.jl")
include("integration.jl")
include("planting.jl")
include("turnover.jl")
include("leaf_development.jl")

export VegetativeOrgan, FruitUnit, PlantState, HydraulicNetwork, FunctionalForcing,
       OrganKinetics, FunctionalParameters, carbon_stock, water_stock,
       reserve_exchange_rates, evaluate_hydraulics, evaluate_function,
       propose_step, advance_interval, solve_transit, load_scenario
export LeafExchangeCache, prepare_leaf_exchange
export carbon_allocation_rates
export PlantingOrigin, OrganProvenance, PlantingState, initialize_planting,
       update_planting_state, calendar_time, elapsed_days, organ_age_days,
       origin_ages, commit_organ_birth, initial_carbon_from_dry_mass
export commit_organ_removal
export commit_leaf_capacity

include("scenario.jl")
end
