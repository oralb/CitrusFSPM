module LeafTemperatureRuntime

using Dates, LinearAlgebra
import ..C
import ..FP
import ..HemisphereLight
include("coupled_leaf_temperature.jl")
include("leaf_temperature_diagnostic.jl")
include("leaf_thermal_radiation.jl")
include("citrus_thermal_cache.jl")
using .CitrusLeafTemperatureDiagnostic: absorbed_par_energy_by_leaf
using .CitrusThermalCache: prepare_thermal_leaf_exchange, thermal_leaf_exchange
using .LeafThermalRadiation: absorbed_nir_energy_by_leaf, open_sky_longwave

export absorbed_par_energy_by_leaf, prepare_hour, whole_tree_nir, accepted_leaf_rows, source_paths,
    LEAF_OUTPUT_FIELDS, RADIATION_OUTPUT_FIELDS

const LEAF_OUTPUT_FIELDS = (:timestamp_kst, :leaf_id, :leaf_temperature_C, :air_temperature_C,
    :absorbed_par_W_m2, :absorbed_nir_W_m2, :leaf_vpd_kpa, :signed_leaf_vpd_kpa, :energy_residual_W_m2,
    :leaf_water_potential_mpa, :net_assimilation_umol_m2_s, :absorbed_ppfd_umol_m2_s, :leaf_area_m2,
    :gross_assimilation_umol_m2_s, :leaf_respiration_umol_m2_s, :cold_response_extrapolated)
const RADIATION_OUTPUT_FIELDS = (:timestamp_kst, :wind_reference_2m_m_s, :longwave_down_W_m2,
    :longwave_up_W_m2, :global_shortwave_W_m2, :raw_diffuse_shortwave_W_m2, :total_par_W_m2,
    :diffuse_par_W_m2, :total_nonpar_W_m2, :raw_direct_nonpar_W_m2, :raw_diffuse_nonpar_W_m2,
    :direct_nonpar_W_m2, :diffuse_nonpar_W_m2, :nonpar_allocation, :solar_sample_hour)

function source_paths()
    return [normpath(joinpath(@__DIR__, file)) for file in
        ("leaf_temperature_inputs.jl", "leaf_temperature_runtime.jl", "coupled_leaf_temperature.jl",
         "leaf_temperature_diagnostic.jl", "leaf_thermal_radiation.jl", "leaf_energy_balance.jl",
         "citrus_thermal_cache.jl",
         "nonpar_shortwave.jl")]
end

saturation_pressure_kpa(temperature_C) = 0.6108 * exp(17.27 * temperature_C / (temperature_C + 237.3))

function sensible_conductance(leaf_temperature_C, air_temperature_C, pressure_kpa, wind_m_s, width_m)
    # Same isolated, two-sided leaf calculation used by the approved Namwon
    # snapshot (MAESPA/Leuning formulation as transcribed in DynACof).
    air_density_kg_m3 = 1000 * pressure_kpa / (287.05 * (air_temperature_C + 273.15))
    forced_m_s = 0.003 * sqrt(wind_m_s / width_m)
    grashof = 1.6e8 * abs(leaf_temperature_C - air_temperature_C) * width_m^3
    free_m_s = 0.5 * 2.12e-5 * grashof^0.25 / width_m
    return 2 * air_density_kg_m3 * 1005 * (forced_m_s + free_m_s)
end

function trace_nir(inputs, geometry, partition, timestamp, solar_sample_hour; latitude_deg, longitude_deg,
        sky_patches, sky_model, rays, gpu_tracer, tree_scene=nothing, on_nir_trace=nothing)
    # Avoid the mesh and spectral setup at night or for an empty canopy.
    if isempty(geometry.leaves) || iszero(partition.total_nonpar_W_m2)
        return Dict(leaf.id => 0. for leaf in geometry.leaves)
    end
    bands = map(inputs.bands) do band
        optic = C.PAROptics(; band.reflectance, band.transmittance, scattering=:lambertian)
        (; band.id, band.wavelength_min_nm, band.wavelength_max_nm,
         direct_horizontal_W_m2=partition.direct_W_m2 * band.nonpar_fraction,
         diffuse_horizontal_W_m2=partition.diffuse_W_m2 * band.nonpar_fraction,
         optics=Dict((:leaf, leaf.id) => optic for leaf in geometry.leaves),
         provenance="Gausman Fig. 1 sweet-orange optics; fixed ASTM G173-03 shape for both components")
    end
    return absorbed_nir_energy_by_leaf(C, HemisphereLight, geometry.mesh, bands, Date(timestamp), solar_sample_hour;
        latitude_deg, longitude_deg, sky_patches, sky_model, direct_rays_per_band=rays,
        diffuse_rays_per_band=rays, gpu_tracer, tree_scene, on_nir_trace)
end

"""
Near infrared of one hour in the optional module whole_tree_light: absorbed energy by leaf (W/m²)
and by fruit heat cell (W). The caller passes the leaf values on to `prepare_hour`.
"""
function whole_tree_nir(inputs, geometry, tree_scene, fruit_energy, timestamp; options...)
    (; solar_sample_hour, shortwave) = inputs.hours[timestamp]
    fruit = nothing
    leaf = trace_nir(inputs, geometry, shortwave.partition, timestamp, solar_sample_hour; options..., tree_scene,
        on_nir_trace=traced -> (fruit = fruit_energy(tree_scene, traced)))
    return (; leaf, fruit)
end

function leaf_heat_input(leaf, forcing, wind_reference_2m_m_s, longwave_down_W_m2, longwave_up_W_m2, shortwave_W_m2)
    width_m = 2 * norm(leaf.minor)
    isfinite(width_m) && width_m > 0 || error("Missing positive width for leaf $(leaf.id)")
    air_temperature_C = forcing.temperature_C
    pressure_kpa = forcing.pressure_kpa
    surface_normal_z = normalize(cross(leaf.major, leaf.minor))[3]
    conductance_at(temperature_C) = sensible_conductance(temperature_C, air_temperature_C,
        pressure_kpa, wind_reference_2m_m_s, width_m)
    return merge(open_sky_longwave(longwave_down_W_m2, longwave_up_W_m2, surface_normal_z),
        (; air_temperature_C, absorbed_shortwave_W_m2=shortwave_W_m2, emissivity=.95,
         latent_heat_vaporization_J_kg=2.45e6, sensible_heat_conductance_W_m2_K=conductance_at))
end

"""
Prepare the coupled leaf exchange cache without modifying crop or forcing state.
The caller supplies PAR energy from the same spectral trace used for its PPFD.
NIR is traced over the same canopy and through the selected light backend.
"""
function prepare_hour(inputs, geometry, par_energy, state, forcing, leaf_parameters, timestamp;
        latitude_deg, longitude_deg, sky_patches, sky_model, rays, gpu_tracer=nothing, nir_energy=nothing)
    (; wind_reference_2m_m_s, longwave_down_W_m2, longwave_up_W_m2, solar_sample_hour, shortwave) = inputs.hours[timestamp]
    (; global_shortwave_W_m2, raw_diffuse_shortwave_W_m2, total_par_W_m2, diffuse_par_W_m2, partition) = shortwave
    if isnothing(nir_energy)
        nir_energy = trace_nir(inputs, geometry, partition, timestamp, solar_sample_hour;
            latitude_deg, longitude_deg, sky_patches, sky_model, rays, gpu_tracer)
    end
    thermal_by_leaf = Dict(leaf.id => leaf_heat_input(leaf, forcing, wind_reference_2m_m_s, longwave_down_W_m2,
        longwave_up_W_m2, par_energy[leaf.id] + nir_energy[leaf.id]) for leaf in geometry.leaves)
    air_vapor_pressure_kpa = saturation_pressure_kpa(forcing.temperature_C) * forcing.ambient_rh
    temperature_bounds_C = (forcing.allow_temperature_extrapolation ? -5. : 9.85, 49.85)
    cache = prepare_thermal_leaf_exchange(state, forcing, leaf_parameters, thermal_by_leaf;
        air_vapor_pressure_kpa, saturation_pressure_kpa, temperature_bounds_C)
    radiation_row = (; timestamp_kst=timestamp, wind_reference_2m_m_s, longwave_down_W_m2, longwave_up_W_m2,
        global_shortwave_W_m2, raw_diffuse_shortwave_W_m2, total_par_W_m2, diffuse_par_W_m2,
        partition.total_nonpar_W_m2, raw_direct_nonpar_W_m2=partition.raw_direct_W_m2,
        raw_diffuse_nonpar_W_m2=partition.raw_diffuse_W_m2, direct_nonpar_W_m2=partition.direct_W_m2,
        diffuse_nonpar_W_m2=partition.diffuse_W_m2, nonpar_allocation=partition.allocation, solar_sample_hour)
    return (; cache, radiation_row, nir_energy, par_energy)
end

"""Report temperatures from the last accepted hydraulic rate evaluation in the hour."""
function accepted_leaf_rows(prepared, hour_result, hourly_parameters, timestamp)
    (; cache, par_energy, nir_energy) = prepared
    gravity_mpa_per_m = C.parameter(hourly_parameters.leaf_parameters, "gravity_mpa")
    heads = hour_result.evaluation.hydraulics.heads_mpa
    heights = hourly_parameters.network.height_m
    return [begin
        node = organ.hydraulic_node
        potential = heads[node] - gravity_mpa_per_m * heights[node]
        thermal = thermal_leaf_exchange(cache, organ.id, potential)
        rates = hour_result.evaluation.hydraulics.leaf_rates[organ.id]
        # Convert the accepted whole-leaf carbon rates back to the area basis used by gas exchange.
        scale = 12.0107e-6 * 3600 * organ.area_m2
        net_assimilation = organ.area_m2 > 0 ?
            (rates.gross_c_g_h - rates.respiration_c_g_h) / scale : missing
        (; timestamp_kst=timestamp, leaf_id=organ.id, thermal.leaf_temperature_C,
         air_temperature_C=cache.air_temperature_C, absorbed_par_W_m2=par_energy[organ.id],
         absorbed_nir_W_m2=nir_energy[organ.id], leaf_vpd_kpa=thermal.vpd_kpa,
         signed_leaf_vpd_kpa=thermal.signed_vpd_kpa, thermal.energy_residual_W_m2,
         leaf_water_potential_mpa=potential, net_assimilation_umol_m2_s=net_assimilation,
         absorbed_ppfd_umol_m2_s=cache.accounts[organ.id].ppfd, leaf_area_m2=organ.area_m2,
         gross_assimilation_umol_m2_s=scale>0 ? rates.gross_c_g_h/scale : missing,
         leaf_respiration_umol_m2_s=scale>0 ? rates.respiration_c_g_h/scale : missing,
         cold_response_extrapolated=thermal.leaf_temperature_C < -5.0)
    end for organ in hour_result.state.organs if organ.kind == :leaf]
end

end # module LeafTemperatureRuntime
