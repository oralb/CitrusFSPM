module LeafThermalRadiation

using SHA

export absorbed_nir_energy_by_leaf, open_sky_longwave

const JOULES_NM_PER_MICROMOLE = 6.62607015e-34 * 299792458 * 6.02214076e23 * 1e3

"""
    absorbed_nir_energy_by_leaf(C, light, mesh, nir_bands, date, local_hour; ...)

Trace supplied NIR bands through the existing VPL or GPU transport. Each band
has `id`, `wavelength_min_nm`, `wavelength_max_nm`, `optics`, `provenance`,
`direct_horizontal_W_m2` and `diffuse_horizontal_W_m2`. Optics follow the crop
tracer's explicit organ-keyed reflectance and transmittance contract. Band
irradiances are converted to photon-equivalent transport units with the band
midpoint and converted back to W/m² per one-sided leaf area before summing.
The caller must supply the actual modeled spectral coverage and forcing.
"""
function absorbed_nir_energy_by_leaf(C, light, mesh, nir_bands, date, local_hour;
        latitude_deg, longitude_deg, timezone_hours=9., sky_patches=(4, 12),
        sky_model=:uniform_radiance, direct_rays_per_band=2000, diffuse_rays_per_band=2000,
        seed=20261115, maxiter=16, pkill=.2, gpu_tracer=nothing, tree_scene=nothing, on_nir_trace=nothing)
    isempty(nir_bands) && throw(ArgumentError("Explicit NIR bands are required"))
    time_key = repr(("hemisphere-nir-hour-v1", seed, date, local_hour))
    hour_seed = Int(parse(UInt32, bytes2hex(sha256(time_key))[1:8]; base=16))
    sun = light.solar_position(date, local_hour; latitude_deg, longitude_deg, timezone_hours)
    patches = light.hemisphere_patches(sky_patches; sky_model)
    ordered_bands = sort(collect(nir_bands); by=band -> band.wavelength_min_nm)
    length(unique(band.id for band in ordered_bands)) == length(ordered_bands) ||
        throw(ArgumentError("NIR bands must have unique IDs"))
    transport_bands = map(ordered_bands) do band
        (; wavelength_min_nm, wavelength_max_nm) = band
        700 <= wavelength_min_nm < wavelength_max_nm <= 2500 ||
            throw(ArgumentError("NIR bounds must lie between 700 and 2500 nm"))
        isempty(strip(band.provenance)) && throw(ArgumentError("NIR band provenance is required"))
        direct = light.finite_number(band.direct_horizontal_W_m2, "direct NIR irradiance"; lower=0)
        diffuse = light.finite_number(band.diffuse_horizontal_W_m2, "diffuse NIR irradiance"; lower=0)
        energy = direct + diffuse
        joules_per_micromole = JOULES_NM_PER_MICROMOLE / ((wavelength_min_nm + wavelength_max_nm) / 2)
        beams = light.sky_beams(C, sun, energy / joules_per_micromole,
            iszero(energy) ? 0. : diffuse / energy, patches, direct_rays_per_band, diffuse_rays_per_band)
        (; band.id, wavelength_min_nm, wavelength_max_nm, band.optics, band.provenance, beams)
    end
    all(previous.wavelength_max_nm <= next.wavelength_min_nm
        for (previous, next) in zip(transport_bands, Iterators.drop(transport_bands, 1))) ||
        throw(ArgumentError("NIR bands must not overlap"))
    traced = !isnothing(tree_scene) ?
        tree_scene(C, mesh, transport_bands; seed=hour_seed, maxiter, pkill, gpu_tracer) :
        isnothing(gpu_tracer) ?
        light.trace_cpu_bands(C, mesh, transport_bands; seed=hour_seed, maxiter, pkill, parallel_bands=false) :
        gpu_tracer(C, mesh, transport_bands; seed=hour_seed, maxiter, pkill, source_details=false)
    isnothing(on_nir_trace) || on_nir_trace(traced)
    leaf_ids = first(traced).result.leaf_ids
    total_absorbed = zeros(Float64, length(leaf_ids))
    for band in traced
        band.result.leaf_ids == leaf_ids || error("NIR results must align by leaf ID")
        wavelength_nm = (band.wavelength_min_nm + band.wavelength_max_nm) / 2
        total_absorbed .+= band.result.absorbed_ppfd .* (JOULES_NM_PER_MICROMOLE / wavelength_nm)
    end
    return Dict(zip(leaf_ids, total_absorbed))
end

"""
    open_sky_longwave(down_W_m2, up_W_m2, leaf_normal_vertical)

Project horizontal downward and upward longwave irradiances onto the two leaf
faces. Each hemisphere is isotropic and unobstructed. The signed vertical
component of the unit surface normal defines the upper face's view of the sky.
"""
function open_sky_longwave(down_W_m2::Real, up_W_m2::Real, leaf_normal_vertical::Real)
    isfinite(down_W_m2) && down_W_m2 >= 0 && isfinite(up_W_m2) && up_W_m2 >= 0 ||
        throw(ArgumentError("Horizontal longwave fluxes must be finite and nonnegative"))
    -1 <= leaf_normal_vertical <= 1 || throw(ArgumentError("Expected the vertical component of a unit normal"))
    upper_sky_fraction = (1 + leaf_normal_vertical) / 2
    lower_sky_fraction = 1 - upper_sky_fraction
    (incident_longwave_upper_W_m2 = upper_sky_fraction * down_W_m2 + lower_sky_fraction * up_W_m2,
     incident_longwave_lower_W_m2 = lower_sky_fraction * down_W_m2 + upper_sky_fraction * up_W_m2)
end

end # module LeafThermalRadiation
