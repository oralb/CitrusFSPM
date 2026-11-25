module CitrusThermalCache

import ..FP
using ..CoupledLeafTemperature: solve_leaf_temperature_with_frost

export prepare_thermal_leaf_exchange, thermal_leaf_exchange

struct ThermalLeafExchangeCache{Accounts,Saturation} <: FP.AbstractLeafExchangeCache
    signature::Any
    accounts::Accounts
    parameters::FP.Citrus.Parameters
    psi_open::Float64
    psi_close::Float64
    air_temperature_C::Float64
    air_vapor_pressure_kpa::Float64
    co2_ppm::Float64
    pressure_kpa::Float64
    saturation_pressure_kpa::Saturation
    temperature_bounds_C::Tuple{Float64,Float64}
    frost_temperature_extrapolation::Bool
    open_gas::Dict{Int,FP.LeafGasExchange}
    closed_gas::Dict{Int,FP.LeafGasExchange}
    plateau_lock::ReentrantLock
end

const THERMAL_FIELDS = (:absorbed_shortwave_W_m2, :incident_longwave_upper_W_m2,
    :incident_longwave_lower_W_m2, :emissivity, :sensible_heat_conductance_W_m2_K,
    :latent_heat_vaporization_J_kg)

function thermal_cache_signature(state, forcing, parameters)
    (forcing.ambient_rh, FP.leaf_cache_signature(state, forcing, parameters))
end

"""
    prepare_thermal_leaf_exchange(state, forcing, parameters, thermal_by_leaf;
        air_vapor_pressure_kpa, saturation_pressure_kpa, temperature_bounds_C)

Prepare experimental one-hour inputs for coupled thermal and hydraulic solves.
Provide one incident thermal record and one absorbed PPFD per explicit leaf ID.
Saturation pressure takes °C and returns kPa. A leaf's sensible conductance can
be a scalar or a callable of trial temperature in °C. Callbacks must give
consistent results at the same inputs throughout the hour. Rebuild the cache
when thermal forcing or a callback's environment changes.
"""
function prepare_thermal_leaf_exchange(state::FP.PlantState, forcing::FP.FunctionalForcing,
    parameters::FP.Citrus.Parameters, thermal_by_leaf::AbstractDict;
    air_vapor_pressure_kpa, saturation_pressure_kpa, temperature_bounds_C)
    isempty(forcing.leaf_light_samples) ||
        throw(ArgumentError("thermal cache requires one explicit absorbed PPFD per leaf; within-leaf light samples are unsupported"))
    leaves = [organ for organ in state.organs if organ.kind == :leaf]
    leaf_ids = Set(organ.id for organ in leaves)
    Set(keys(forcing.absorbed_ppfd)) == leaf_ids ||
        throw(ArgumentError("absorbed PAR must cover exactly the explicit leaf IDs"))
    Set(keys(thermal_by_leaf)) == leaf_ids ||
        throw(ArgumentError("thermal forcing must cover exactly the explicit leaf IDs"))
    accounts = Dict(leaf.id => thermal_account(leaf, forcing, thermal_by_leaf[leaf.id]) for leaf in leaves)
    psi_open = FP.Citrus.parameter(parameters, "psi_open")
    psi_close = FP.Citrus.parameter(parameters, "psi_close")
    psi_open > psi_close || throw(ArgumentError("leaf hydraulic opening potential must exceed closure potential"))
    temperature_bounds_C isa Tuple && length(temperature_bounds_C) == 2 ||
        throw(ArgumentError("temperature_bounds_C must be a (lower_C, upper_C) tuple"))
    minimum_supported_temperature_C = forcing.allow_temperature_extrapolation ? -5. : 9.85
    lower_C, upper_C = map(temperature_bounds_C) do temperature
        FP.scalar(temperature, :leaf_temperature_C; lower=minimum_supported_temperature_C, upper=49.85)
    end
    lower_C < upper_C || throw(ArgumentError("leaf-temperature bracket must be ordered"))
    air_vapor_pressure = FP.scalar(air_vapor_pressure_kpa, :air_vapor_pressure_kpa)
    applicable(saturation_pressure_kpa, lower_C) ||
        throw(ArgumentError("saturation_pressure_kpa must be callable with a leaf temperature in °C"))
    ThermalLeafExchangeCache(thermal_cache_signature(state, forcing, parameters), accounts,
        parameters, psi_open, psi_close, forcing.temperature_C, air_vapor_pressure,
        forcing.co2_ppm, forcing.pressure_kpa, saturation_pressure_kpa, (lower_C, upper_C), forcing.frost_temperature_extrapolation,
        Dict{Int,FP.LeafGasExchange}(), Dict{Int,FP.LeafGasExchange}(), ReentrantLock())
end

function thermal_account(leaf, forcing, inputs)
    inputs isa NamedTuple && all(name -> hasproperty(inputs, name), THERMAL_FIELDS) ||
        throw(ArgumentError("missing thermal input for leaf $(leaf.id)"))
    if hasproperty(inputs, :air_temperature_C)
        inputs.air_temperature_C == forcing.temperature_C ||
            throw(ArgumentError("thermal and hydraulic air temperatures differ for leaf $(leaf.id)"))
    end
    thermal = NamedTuple{THERMAL_FIELDS}(map(name -> getproperty(inputs, name), THERMAL_FIELDS))
    (; thermal, ppfd=forcing.absorbed_ppfd[leaf.id], capacity=leaf.capacity)
end

function FP.check_leaf_cache(cache::ThermalLeafExchangeCache, state::FP.PlantState,
    forcing::FP.FunctionalForcing, parameters::FP.Citrus.Parameters)
    isequal(cache.signature, thermal_cache_signature(state, forcing, parameters)) ||
        throw(ArgumentError("thermal leaf exchange cache is stale; rebuild it after changing forcing, capacity or parameters"))
    nothing
end

"""Solve the thermal and gas-exchange response at a specific hydraulic trial."""
function thermal_leaf_exchange(cache::ThermalLeafExchangeCache, leaf_id::Int, water_potential_mpa::Real)
    account = cache.accounts[leaf_id]
    gas_exchange(leaf_temperature_C, leaf_vpd_kpa) = FP.Citrus.leaf_exchange(cache.parameters,
        leaf_temperature_C, account.ppfd, leaf_vpd_kpa, cache.co2_ppm, cache.pressure_kpa,
        water_potential_mpa; capacity=account.capacity)
    try
        solve_leaf_temperature_with_frost(gas_exchange, cache.saturation_pressure_kpa;
            cache.air_temperature_C, cache.air_vapor_pressure_kpa, cache.temperature_bounds_C, cache.frost_temperature_extrapolation,
            account.thermal...)
    catch err
        err isa DomainError || rethrow()
        throw(DomainError((; leaf_id, water_potential_mpa, cause=err.val), err.msg))
    end
end

function FP.cached_leaf_exchange(cache::ThermalLeafExchangeCache, leaf_id::Int, water_potential_mpa::Real)
    # Potential enters leaf_exchange only through its clipped stomatal multiplier.
    # On either exact plateau the energy balance and gas exchange are identical for
    # this leaf for the lifetime of this hourly cache. Partly closed leaves are solved at each trial.
    if water_potential_mpa >= cache.psi_open
        plateau = cache.open_gas
    elseif water_potential_mpa <= cache.psi_close
        plateau = cache.closed_gas
    else
        return thermal_leaf_exchange(cache, leaf_id, water_potential_mpa).gas_exchange
    end
    lock(cache.plateau_lock) do
        get!(plateau, leaf_id) do
            thermal_leaf_exchange(cache, leaf_id, water_potential_mpa).gas_exchange
        end
    end
end

end
