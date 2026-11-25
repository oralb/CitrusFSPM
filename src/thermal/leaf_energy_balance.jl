module LeafEnergyBalance

export solve_leaf_energy_balance

const CELSIUS_TO_KELVIN = 273.15
# CODATA value, rounded for this Float64 implementation.
# https://physics.nist.gov/cgi-bin/cuu/Value?sigma%7Csearch_for=stefan+boltzmann
const STEFAN_BOLTZMANN_W_M2_K4 = 5.670374419e-8

function finite_float(value, name)
    value isa Real && !(value isa Bool) || throw(ArgumentError("$name must be a real number"))
    number = Float64(value)
    isfinite(number) || throw(ArgumentError("$name must be finite"))
    number
end

function nonnegative_float(value, name)
    number = finite_float(value, name)
    number >= 0 || throw(ArgumentError("$name must be nonnegative"))
    number
end

function leaf_thermal_inputs(; air_temperature_C, absorbed_shortwave_W_m2,
    incident_longwave_upper_W_m2, incident_longwave_lower_W_m2, emissivity,
    latent_heat_vaporization_J_kg)
    air_temperature_K = finite_float(air_temperature_C, "air_temperature_C") + CELSIUS_TO_KELVIN
    air_temperature_K > 0 || throw(ArgumentError("air temperature must exceed absolute zero"))
    shortwave = nonnegative_float(absorbed_shortwave_W_m2, "absorbed_shortwave_W_m2")
    longwave_upper = nonnegative_float(incident_longwave_upper_W_m2, "incident_longwave_upper_W_m2")
    longwave_lower = nonnegative_float(incident_longwave_lower_W_m2, "incident_longwave_lower_W_m2")
    leaf_emissivity = finite_float(emissivity, "emissivity")
    0 < leaf_emissivity <= 1 || throw(ArgumentError("emissivity must be in (0, 1]"))
    latent_heat_per_mass = finite_float(latent_heat_vaporization_J_kg, "latent_heat_vaporization_J_kg")
    latent_heat_per_mass > 0 || throw(ArgumentError("latent_heat_vaporization_J_kg must be positive"))
    absorbed_longwave = leaf_emissivity * longwave_upper + leaf_emissivity * longwave_lower
    # Scaling temperature before taking the fourth power avoids intermediate
    # overflow when the resulting radiative flux is representable.
    emissive_scale = sqrt(sqrt(2 * STEFAN_BOLTZMANN_W_M2_K4)) * sqrt(sqrt(leaf_emissivity))
    (; air_temperature_K, shortwave, absorbed_longwave, emissive_scale, latent_heat_per_mass)
end

longwave_emission(temperature_K, thermal) = (thermal.emissive_scale * temperature_K)^4

function leaf_heat_fluxes(leaf_temperature_K, thermal, heat_conductance, latent_heat)
    emitted_longwave = longwave_emission(leaf_temperature_K, thermal)
    net_longwave = thermal.absorbed_longwave - emitted_longwave
    net_radiation = thermal.shortwave + net_longwave
    sensible_heat = heat_conductance * (leaf_temperature_K - thermal.air_temperature_K)
    residual = net_radiation - sensible_heat - latent_heat
    isfinite(residual) || throw(DomainError(residual, "energy balance fluxes must be finite"))
    (
        leaf_temperature_C = leaf_temperature_K - CELSIUS_TO_KELVIN,
        delta_temperature_C = leaf_temperature_K - thermal.air_temperature_K,
        absorbed_shortwave_W_m2 = thermal.shortwave,
        absorbed_longwave_W_m2 = thermal.absorbed_longwave,
        emitted_longwave_W_m2 = emitted_longwave,
        net_longwave_W_m2 = net_longwave,
        net_radiation_W_m2 = net_radiation,
        sensible_heat_W_m2 = sensible_heat,
        latent_heat_W_m2 = latent_heat,
        energy_residual_W_m2 = residual,
    )
end

"""
    solve_leaf_energy_balance(; air_temperature_C, absorbed_shortwave_W_m2,
        incident_longwave_upper_W_m2, incident_longwave_lower_W_m2, emissivity,
        sensible_heat_conductance_W_m2_K, transpiration_kg_m2_s,
        latent_heat_vaporization_J_kg)

Solve the steady energy balance of an isothermal leaf with two emitting faces.
All fluxes and the sensible conductance are expressed per unit one-sided leaf
area. Shortwave absorption, conductance, and transpiration each represent the
combined contribution of both faces. Incident longwave is provided separately
for each face after accounting for its orientation and surroundings. The same
provided gray longwave emissivity applies to absorption and emission on both
faces. Positive sensible and latent fluxes remove heat from the leaf.

Transpiration and the latent heat per unit water mass are prescribed inputs.
Use an energy flux in W/m² for absorbed broadband shortwave. The solver needs
the effective incident longwave at each face, so a horizontal downward flux
requires separate projection and surroundings information before use here.
"""
function solve_leaf_energy_balance(; air_temperature_C, absorbed_shortwave_W_m2,
    incident_longwave_upper_W_m2, incident_longwave_lower_W_m2, emissivity,
    sensible_heat_conductance_W_m2_K, transpiration_kg_m2_s,
    latent_heat_vaporization_J_kg)
    thermal = leaf_thermal_inputs(; air_temperature_C, absorbed_shortwave_W_m2,
        incident_longwave_upper_W_m2, incident_longwave_lower_W_m2, emissivity,
        latent_heat_vaporization_J_kg)
    heat_conductance = nonnegative_float(sensible_heat_conductance_W_m2_K, "sensible_heat_conductance_W_m2_K")
    transpiration = nonnegative_float(transpiration_kg_m2_s, "transpiration_kg_m2_s")
    latent_heat = transpiration * thermal.latent_heat_per_mass
    # In Kelvin, the balance rearranges to a strictly increasing loss function.
    loss(temperature_K) = longwave_emission(temperature_K, thermal) + heat_conductance * temperature_K
    load = thermal.shortwave + thermal.absorbed_longwave - latent_heat + heat_conductance * thermal.air_temperature_K
    isfinite(load) && load > 0 || throw(DomainError(load, "the supplied fluxes require a finite equilibrium above absolute zero"))

    # The radiative-only and convective-only solutions both bound the combined
    # solution from above. The factor of two puts the bracket beyond roundoff.
    radiation_bound = sqrt(sqrt(load)) / thermal.emissive_scale
    convection_bound = iszero(heat_conductance) ? Inf : load / heat_conductance
    lower_K = 0.
    upper_K = 2 * min(radiation_bound, convection_bound)
    isfinite(upper_K) && upper_K > 0 || throw(DomainError(upper_K, "temperature root bracket is not representable"))
    while true
        middle_K = lower_K + (upper_K - lower_K) / 2
        (middle_K == lower_K || middle_K == upper_K) && break
        middle_loss = loss(middle_K)
        if middle_loss < load
            lower_K = middle_K
        elseif middle_loss > load
            upper_K = middle_K
        else
            lower_K = upper_K = middle_K
            break
        end
    end
    leaf_temperature_K = abs(loss(lower_K) - load) <= abs(loss(upper_K) - load) ? lower_K : upper_K
    leaf_temperature_K > 0 || throw(DomainError(leaf_temperature_K, "temperature equilibrium is not representable above absolute zero"))

    leaf_heat_fluxes(leaf_temperature_K, thermal, heat_conductance, latent_heat)
end

end
