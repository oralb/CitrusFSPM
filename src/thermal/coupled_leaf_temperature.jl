module CoupledLeafTemperature

include("leaf_energy_balance.jl")
using .LeafEnergyBalance: CELSIUS_TO_KELVIN, finite_float, nonnegative_float,
    leaf_thermal_inputs, leaf_heat_fluxes

export solve_coupled_leaf_temperature, solve_leaf_temperature_with_frost

# Match the molar-to-mass conversion in FunctionalPlant/src/hydraulics.jl.
const WATER_MOLAR_MASS_KG_MOL = 0.01801528

"""
    solve_coupled_leaf_temperature(gas_exchange, saturation_pressure_kpa;
        air_temperature_C, air_vapor_pressure_kpa, absorbed_shortwave_W_m2,
        incident_longwave_upper_W_m2, incident_longwave_lower_W_m2, emissivity,
        sensible_heat_conductance_W_m2_K, latent_heat_vaporization_J_kg,
        temperature_bounds_C, energy_tolerance_W_m2=1e-7, max_iterations=128)

Find a leaf-temperature root of net radiation minus sensible and latent heat
loss within the supplied `(lower_C, upper_C)` bracket. `gas_exchange(T, VPD)`
must return a record whose `E` is transpiration in mol H₂O m⁻² s⁻¹.
`saturation_pressure_kpa(T)` gives saturation vapor pressure at the leaf
temperature in °C. The solver reports the signed difference between leaf
saturation pressure and the supplied air vapor pressure, and passes the
nonnegative vapor-pressure deficit to gas exchange.

The sensible heat conductance can be a scalar or a function of the trial
leaf temperature in °C. All fluxes and conductance are normalized by
one-sided leaf area. Conductance covers both leaf surfaces and the incident
longwave inputs give the effective irradiance of each face. Choose a bracket
in which the physical response functions are supported and continuous. A
successful return has status `:converged` and an energy residual within the
requested tolerance. Missing brackets and failure to converge are errors.
"""
function solve_coupled_leaf_temperature(gas_exchange, saturation_pressure_kpa;
    air_temperature_C, air_vapor_pressure_kpa, absorbed_shortwave_W_m2,
    incident_longwave_upper_W_m2, incident_longwave_lower_W_m2, emissivity,
    sensible_heat_conductance_W_m2_K, latent_heat_vaporization_J_kg,
    temperature_bounds_C, energy_tolerance_W_m2=1e-7, max_iterations=128)
    thermal = leaf_thermal_inputs(; air_temperature_C, absorbed_shortwave_W_m2,
        incident_longwave_upper_W_m2, incident_longwave_lower_W_m2, emissivity,
        latent_heat_vaporization_J_kg)
    air_vapor_pressure = nonnegative_float(air_vapor_pressure_kpa, "air_vapor_pressure_kpa")
    temperature_bounds_C isa Tuple && length(temperature_bounds_C) == 2 ||
        throw(ArgumentError("temperature_bounds_C must be a (lower_C, upper_C) tuple"))
    lower_C = finite_float(first(temperature_bounds_C), "lower leaf temperature bound")
    upper_C = finite_float(last(temperature_bounds_C), "upper leaf temperature bound")
    -CELSIUS_TO_KELVIN < lower_C < upper_C ||
        throw(ArgumentError("leaf-temperature bounds must be ordered and above absolute zero"))
    tolerance = finite_float(energy_tolerance_W_m2, "energy_tolerance_W_m2")
    tolerance > 0 || throw(ArgumentError("energy_tolerance_W_m2 must be positive"))
    max_iterations isa Integer && !(max_iterations isa Bool) && max_iterations > 0 ||
        throw(ArgumentError("max_iterations must be a positive integer"))

    conductance_at = if sensible_heat_conductance_W_m2_K isa Real
        fixed_conductance = nonnegative_float(sensible_heat_conductance_W_m2_K, "sensible_heat_conductance_W_m2_K")
        _ -> fixed_conductance
    else
        applicable(sensible_heat_conductance_W_m2_K, lower_C) ||
            throw(ArgumentError("sensible heat conductance must be a real scalar or callable with a temperature in °C"))
        temperature_C -> nonnegative_float(sensible_heat_conductance_W_m2_K(temperature_C), "trial sensible heat conductance")
    end

    # Each evaluation obtains the water flux for the same candidate leaf
    # temperature and VPD that enter the energy equation.
    function evaluate(temperature_C)
        saturation_pressure = nonnegative_float(saturation_pressure_kpa(temperature_C), "trial leaf saturation vapor pressure")
        signed_vpd_kpa = saturation_pressure - air_vapor_pressure
        vpd_kpa = max(signed_vpd_kpa, 0.)
        exchange = gas_exchange(temperature_C, vpd_kpa)
        hasproperty(exchange, :E) || throw(ArgumentError("gas exchange must return transpiration in its E field"))
        transpiration_mol_m2_s = nonnegative_float(exchange.E, "gas exchange E")
        transpiration_kg_m2_s = transpiration_mol_m2_s * WATER_MOLAR_MASS_KG_MOL
        latent_heat = transpiration_kg_m2_s * thermal.latent_heat_per_mass
        conductance = conductance_at(temperature_C)
        fluxes = leaf_heat_fluxes(temperature_C + CELSIUS_TO_KELVIN, thermal, conductance, latent_heat)
        # Keep exactly the temperature used by the gas exchange callback.
        merge(fluxes, (; leaf_temperature_C=temperature_C, vpd_kpa, signed_vpd_kpa,
            gas_exchange=exchange, transpiration_mol_m2_s, transpiration_kg_m2_s,
            sensible_heat_conductance_W_m2_K=conductance))
    end

    converged(trial, iterations) = merge((; status=:converged, iterations), trial)
    lower = evaluate(lower_C)
    abs(lower.energy_residual_W_m2) <= tolerance && return converged(lower, 0)
    upper = evaluate(upper_C)
    abs(upper.energy_residual_W_m2) <= tolerance && return converged(upper, 0)
    start_residuals = (lower.energy_residual_W_m2, upper.energy_residual_W_m2)
    signbit(first(start_residuals)) != signbit(last(start_residuals)) ||
        throw(DomainError((temperature_bounds_C=temperature_bounds_C, residuals_W_m2=start_residuals),
            "leaf-temperature bounds do not bracket an energy-balance root"))

    for iteration in 1:max_iterations
        middle_C = lower.leaf_temperature_C / 2 + upper.leaf_temperature_C / 2
        lower.leaf_temperature_C < middle_C < upper.leaf_temperature_C || break
        middle = evaluate(middle_C)
        abs(middle.energy_residual_W_m2) <= tolerance && return converged(middle, iteration)
        if signbit(middle.energy_residual_W_m2) == signbit(lower.energy_residual_W_m2)
            lower = middle
        else
            upper = middle
        end
    end
    closest = abs(lower.energy_residual_W_m2) <= abs(upper.energy_residual_W_m2) ? lower : upper
    throw(DomainError((leaf_temperature_C=closest.leaf_temperature_C, residual_W_m2=closest.energy_residual_W_m2),
        "leaf-temperature solver did not reach the energy tolerance"))
end

"""Use the ordinary bracket first. Only a root colder than its lower endpoint
may use the approved frost extension. All fluxes use the same trial temperature."""
function solve_leaf_temperature_with_frost(gas, saturation; temperature_bounds_C,
        frost_temperature_extrapolation=false, kwargs...)
    try
        return solve_coupled_leaf_temperature(gas, saturation; temperature_bounds_C, kwargs...)
    catch err
        if !(frost_temperature_extrapolation && first(temperature_bounds_C) == -5.0 &&
                err isa DomainError && hasproperty(err.val, :residuals_W_m2) &&
                all(<(0.0), err.val.residuals_W_m2))
            rethrow()
        end
    end
    solve_coupled_leaf_temperature(gas, saturation; temperature_bounds_C=(-12.0, -5.0), kwargs...)
end

end
