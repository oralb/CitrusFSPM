module CitrusLeafTemperatureDiagnostic

include("leaf_energy_balance.jl")
using .LeafEnergyBalance: solve_leaf_energy_balance

export absorbed_par_energy_by_leaf, diagnose_leaf_temperatures

"""
    absorbed_par_energy_by_leaf(trace)

Convert a `trace_hour_hemisphere` result to absorbed PAR energy by leaf, in
W/m² of one-sided leaf area. The conversion uses the representative wavelength
at the midpoint of each PAR band, as in the existing PAR forcing. Summing
over bands preserves the change in relative photon abundance after absorption.
"""
function absorbed_par_energy_by_leaf(trace)
    # Exact SI h, c, and Avogadro constant, with wavelengths in nm and flux in µmol.
    joules_nanometres_per_micromole = 6.62607015e-34 * 299792458 * 6.02214076e23 * 1e3
    absorption = zeros(Float64, length(trace.leaf_ids))
    for band in trace.bands
        band.result.leaf_ids == trace.leaf_ids || throw(ArgumentError("Spectral bands must align by leaf ID"))
        lower_nm = band.wavelength_min_nm
        upper_nm = band.wavelength_max_nm
        400 <= lower_nm < upper_nm <= 700 || throw(ArgumentError("Expected bands within 400–700 nm PAR"))
        wavelength_nm = (lower_nm + upper_nm) / 2
        absorption .+= band.result.absorbed_ppfd .* (joules_nanometres_per_micromole / wavelength_nm)
    end
    return Dict(zip(trace.leaf_ids, absorption))
end

"""
    diagnose_leaf_temperatures(hour_result, thermal_inputs_by_leaf)

Use the transpiration rates from the last accepted calculation returned by
`advance_interval`. Each input is a named tuple keyed by leaf ID that supplies radiation,
air temperature, emissivity, sensible heat conductance and latent heat of
vaporization required by `solve_leaf_energy_balance`. Fluxes are expressed per
one-sided leaf area. The returned temperatures describe that accepted rate
evaluation under the supplied thermal inputs. A rate from one substep does not
represent the mean transpiration over the interval.
"""
function diagnose_leaf_temperatures(hour_result, thermal_inputs_by_leaf::AbstractDict)
    leaf_rates = hour_result.evaluation.hydraulics.leaf_rates
    # The hydraulic ledger contains a rate for every live leaf. Leaf surfaces
    # with zero area do not have a rate per unit area.
    leaf_areas = Dict(organ.id => organ.area_m2 for organ in hour_result.state.organs
        if organ.kind == :leaf && organ.area_m2 > 0)
    Set(keys(thermal_inputs_by_leaf)) == Set(keys(leaf_areas)) ||
        throw(ArgumentError("Supply one thermal input for each live leaf with positive area"))

    return map(sort!(collect(keys(leaf_areas)))) do leaf_id
        transpiration_g_h = leaf_rates[leaf_id].transpiration_g_h
        transpiration_kg_m2_s = transpiration_g_h / (1000 * 3600 * leaf_areas[leaf_id])
        input = thermal_inputs_by_leaf[leaf_id]
        haskey(input, :transpiration_kg_m2_s) &&
            throw(ArgumentError("Transpiration comes from the accepted hydraulic result"))
        balance = solve_leaf_energy_balance(; input..., transpiration_kg_m2_s)
        merge((; leaf_id, air_temperature_C=input.air_temperature_C, transpiration_kg_m2_s), balance)
    end
end

end # module CitrusLeafTemperatureDiagnostic
