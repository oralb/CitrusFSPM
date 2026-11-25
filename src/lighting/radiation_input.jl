module HourlyRadiationInput

using Dates, TOML
export inherited_photon_conversion, radiation_for_day

"""
Convert integrated PAR energy using the EXISTING equal-photon spectral scenario.

NASA POWER supplies PAR energy, not photon counts. No empirical shortwave-to-PAR
fraction is introduced: total/diffuse PAR are used directly. Within PAR, the
inherited 30 equal-photon bands are represented at their wavelength midpoints.
The exact SI constants h, c and N_A then determine joules per micromole. This is
a documented spectral approximation, not a measured Namwon spectrum.
"""
function inherited_photon_conversion(optics_path)
    registry = TOML.parsefile(optics_path)
    optical_case = only(filter(case -> case["id"] == "joint_high_reading_endpoints", registry["cases"]))
    bands = optical_case["bands"]
    wavelengths_m = [(band["lower_nm"] + band["upper_nm"]) / 2 * 1e-9 for band in bands]
    planck_constant_J_s = 6.62607015e-34
    speed_of_light_m_s = 299792458.
    avogadro_constant_per_mol = 6.02214076e23
    joules_per_micromole = 1e-6 * avogadro_constant_per_mol * planck_constant_J_s *
        speed_of_light_m_s * sum(1 ./ wavelengths_m) / length(wavelengths_m)
    (micromoles_per_joule=1 / joules_per_micromole,
        wavelength_midpoints_nm=wavelengths_m .* 1e9,
        photon_fractions=fill(1 / length(bands), length(bands)),
        provenance="Inherited equal photons in 30 PAR bands; exact SI h*c*N_A at band midpoints; not a measured solar spectrum")
end

function checked_energy(record, column, timestamp)
    haskey(record, column) || error("Weather CSV lacks $column. Use an explicit light CSV or --light-source synthetic.")
    value = tryparse(Float64, record[column])
    !isnothing(value) && isfinite(value) && value >= 0 || error("Missing/invalid $column at $timestamp")
    usable_name = column == "par_total_horizontal_Wh_m2" ? "par_total_usable" : "par_diffuse_usable"
    if haskey(record, usable_name)
        lowercase(record[usable_name]) in ("true", "1", "yes") || error("Radiation source flag rejects $column at $timestamp")
    end
    value
end

"""
Read hourly integrated PAR and select a representative sun direction.

The source timestamp denotes the START of [hour, hour+1). The mean power in W/m2
equals the numeric Wh/m2 value divided by one hour. For direct light, use the
mean time of the positive solar-elevation part of the interval (one-minute
geometric samples). This handles sunrise/sunset partial hours without clipping
energy or assigning a below-horizon beam. It remains an hourly directional
quadrature, not a sub-hourly irradiance reconstruction.
"""
function radiation_for_day(weather, date, conversion, solar_position;
        latitude_deg, longitude_deg, timezone_hours=9., hours=0:23)
    # Keep existing hour+1 indexing. Entries outside hours are not used by the
    # ray tracer or exported as forcing records.
    horizontal_ppfd = zeros(24)
    diffuse_fraction = zeros(24)
    solar_sample_hours = collect(0.5:1.:23.5)
    for hour in hours
        timestamp = DateTime(date) + Hour(hour)
        record = weather.records[timestamp]
        total_energy = checked_energy(record, "par_total_horizontal_Wh_m2", timestamp)
        diffuse_energy = checked_energy(record, "par_diffuse_horizontal_Wh_m2", timestamp)
        diffuse_energy <= total_energy || error("Diffuse PAR exceeds total PAR at $timestamp; source values are not silently corrected")
        horizontal_ppfd[hour+1] = total_energy * conversion.micromoles_per_joule
        diffuse_fraction[hour+1] = total_energy == 0 ? 0. : diffuse_energy / total_energy
        representative_hour = hour + 0.5
        if total_energy > diffuse_energy
            sunlit_times = [hour + (minute + 0.5) / 60 for minute in 0:59
                if solar_position(date, hour + (minute + 0.5) / 60;
                    latitude_deg, longitude_deg, timezone_hours).above_horizon]
            isempty(sunlit_times) && error("Positive direct PAR during an entirely dark local hour at $timestamp; inspect source-grid and time alignment")
            representative_hour = sum(sunlit_times) / length(sunlit_times)
        end
        solar_sample_hours[hour+1] = representative_hour
    end
    (;horizontal_ppfd, diffuse_fraction, solar_sample_hours)
end

end # module HourlyRadiationInput
