module LeafTemperatureInputs

using Dates, SHA
using ..HemisphereLight: solar_position
using ..HourlyWeatherInput: parse_csv_line
include("nonpar_shortwave.jl")
using .NonPARShortwave: reconcile_nonpar_shortwave

export read_inputs

const REFERENCE_SPECTRUM_SHA256 = "91964ac23c0ec82dbbda4a7f160a5f5faf551dfe18ffae7e2446d74b57ee7859"
const THERMAL_WEATHER_FIELDS = ("wind_speed_2m_m_s", "longwave_down_horizontal_Wh_m2", "longwave_up_horizontal_Wh_m2")
const THERMAL_WEATHER_FLAGS = ("wind_speed_2m_usable", "longwave_down_usable", "longwave_up_usable")
const SHORTWAVE_FIELDS = ("shortwave_global_horizontal_Wh_m2", "shortwave_diffuse_horizontal_Wh_m2",
    "par_total_horizontal_Wh_m2", "par_diffuse_horizontal_Wh_m2")

file_digest(path) = open(io -> bytes2hex(sha256(io)), path)

function nonnegative_field(text, field, timestamp)
    value = tryparse(Float64, text)
    !isnothing(value) && isfinite(value) && value >= 0 ||
        throw(ArgumentError("Expected a nonnegative $field at $timestamp KST"))
    return value
end

function read_hourly_thermal_weather(path, timestamps)
    selected = Set(timestamps)
    records = Dict{DateTime,NTuple{3,Float64}}()
    open(path) do csv
        names = parse_csv_line(replace(readline(csv), '\ufeff' => ""))
        length(Set(names)) == length(names) || error("Duplicate columns in thermal weather CSV")
        columns = Dict(name => index for (index, name) in enumerate(names))
        # Both companion formats give hourly mean radiative flux and 2 m wind.
        fields = all(haskey(columns, k) for k in THERMAL_WEATHER_FIELDS) ? THERMAL_WEATHER_FIELDS :
            ("wind_2m_m_s", "down_lw_W_m2", "up_lw_W_m2")
        required = ("timestamp_kst", fields...)
        all(haskey(columns, name) for name in required) ||
            error("Thermal weather CSV requires columns $(join(required, ", "))")
        for (line_index, line) in enumerate(eachline(csv))
            isempty(strip(line)) && continue
            values = parse_csv_line(line)
            length(values) == length(names) || error("Invalid thermal weather CSV line $(line_index + 1)")
            timestamp = DateTime(replace(strip(values[columns["timestamp_kst"]]), ' ' => 'T'))
            timestamp in selected || continue
            haskey(records, timestamp) && error("Duplicate thermal weather at $timestamp KST")
            for flag in THERMAL_WEATHER_FLAGS
                if haskey(columns, flag)
                    lowercase(strip(values[columns[flag]])) in ("true", "1", "yes") ||
                        error("Thermal weather quality flag $flag rejects $timestamp KST")
                end
            end
            records[timestamp] = map(fields) do name
                nonnegative_field(values[columns[name]], name, timestamp)
            end
        end
    end
    for timestamp in timestamps
        haskey(records, timestamp) || error("Thermal weather CSV has no record for $timestamp KST")
    end
    return records
end

function interpolate_spectrum(wavelengths, irradiance, wavelength)
    index = searchsortedlast(wavelengths, wavelength)
    wavelengths[index] == wavelength && return irradiance[index]
    weight = (wavelength - wavelengths[index]) / (wavelengths[index+1] - wavelengths[index])
    return (1 - weight) * irradiance[index] + weight * irradiance[index+1]
end

function integrate_spectrum(wavelengths, irradiance, lower, upper)
    nodes = vcat(lower, filter(wavelength -> lower < wavelength < upper, wavelengths), upper)
    values = [interpolate_spectrum(wavelengths, irradiance, wavelength) for wavelength in nodes]
    return sum(diff(nodes) .* (values[1:end-1] + values[2:end]) ./ 2)
end

function read_nir_bands(spectrum_path, optics_path)
    reference = [parse.(Float64, split(line, ',')) for line in readlines(spectrum_path)[3:end]]
    wavelengths, irradiance = getindex.(reference, 1), getindex.(reference, 3)
    integrate(lower, upper) = integrate_spectrum(wavelengths, irradiance, lower, upper)
    outside_par = integrate(280., 400.) + integrate(700., 4000.)
    points = [parse.(Float64, split(line, ',')[1:3]) for line in readlines(optics_path)[2:end]]
    length(points) >= 2 || error("Expected at least two NIR optics points")
    for (wavelength, reflectance, transmittance) in points
        700 <= wavelength <= 2500 && reflectance >= 0 && transmittance >= 0 && reflectance + transmittance <= 1 ||
            error("Invalid NIR optical point at $wavelength nm")
    end
    all(>(0), diff(first.(points))) || error("NIR optical wavelengths must increase strictly")
    bands = map(1:length(points)-1) do index
        lower, reflectance_lower, transmittance_lower = points[index]
        upper, reflectance_upper, transmittance_upper = points[index+1]
        (id=Symbol("nir_", index), wavelength_min_nm=lower, wavelength_max_nm=upper,
         nonpar_fraction=integrate(lower, upper) / outside_par,
         reflectance=(reflectance_lower + reflectance_upper) / 2,
         transmittance=(transmittance_lower + transmittance_upper) / 2)
    end
    return bands, integrate(first(first(points)), first(last(points))) / outside_par
end

function source_shortwave(weather_row, timestamp)
    values = map(SHORTWAVE_FIELDS) do name
        haskey(weather_row, name) ||
            error("Leaf temperature needs $name in the PAR weather CSV at $timestamp KST")
        nonnegative_field(weather_row[name], name, timestamp)
    end
    for flag in ("shortwave_global_usable", "shortwave_diffuse_usable")
        if haskey(weather_row, flag)
            lowercase(strip(weather_row[flag])) in ("true", "1", "yes") ||
                error("Shortwave quality flag $flag rejects $timestamp KST")
        end
    end
    partition = try
        reconcile_nonpar_shortwave(values...)
    catch err
        err isa ArgumentError || rethrow()
        throw(ArgumentError("Non-PAR shortwave at $timestamp KST: $(err.msg)"))
    end
    return (; global_shortwave_W_m2=values[1], raw_diffuse_shortwave_W_m2=values[2],
        total_par_W_m2=values[3], diffuse_par_W_m2=values[4], partition)
end

# Use the same geometric sunlit-minute quadrature as the PAR inputs whenever
# a direct NIR beam is present, even when the PAR itself is all diffuse.
function nir_solar_hour(timestamp, direct_nonpar, latitude_deg, longitude_deg)
    interval_hour = hour(timestamp)
    iszero(direct_nonpar) && return interval_hour + 0.5
    date = Date(timestamp)
    sunlit_times = [sample for minute in 0:59
        for sample in (interval_hour + (minute + 0.5) / 60,)
        if solar_position(date, sample; latitude_deg, longitude_deg, timezone_hours=9.).above_horizon]
    isempty(sunlit_times) && error("Positive direct non-PAR below the geometric solar horizon at $timestamp KST. Check radiation, site, and time alignment.")
    return sum(sunlit_times) / length(sunlit_times)
end

"""
Load and validate all hourly thermal forcing before creating a result directory.
Hourly Wh/m² values are numerically equal to the hourly mean W/m².
"""
function read_inputs(thermal_weather_path, spectrum_path, optics_path, weather, timestamps;
        latitude_deg, longitude_deg)
    spectrum_digest = file_digest(spectrum_path)
    spectrum_digest == REFERENCE_SPECTRUM_SHA256 || error("Expected the documented ASTM G173-03 spectrum bytes")
    bands, retained_fraction = read_nir_bands(spectrum_path, optics_path)
    thermal_weather = read_hourly_thermal_weather(thermal_weather_path, timestamps)
    hours = Dict(timestamp => begin
        wind_reference_2m_m_s, longwave_down_W_m2, longwave_up_W_m2 = thermal_weather[timestamp]
        shortwave = source_shortwave(weather.records[timestamp], timestamp)
        solar_sample_hour = nir_solar_hour(timestamp, shortwave.partition.direct_W_m2, latitude_deg, longitude_deg)
        (; wind_reference_2m_m_s, longwave_down_W_m2, longwave_up_W_m2, solar_sample_hour, shortwave)
    end for timestamp in timestamps)
    metadata = Dict{String,Any}(
        "leaf_temperature_model" => "coupled leaf energy and gas exchange",
        "thermal_weather_csv" => abspath(thermal_weather_path),
        "thermal_weather_sha256" => file_digest(thermal_weather_path),
        "leaf_temperature_spectrum_csv" => abspath(spectrum_path),
        "leaf_temperature_spectrum_sha256" => spectrum_digest,
        "leaf_temperature_nir_optics_csv" => abspath(optics_path),
        "leaf_temperature_nir_optics_sha256" => file_digest(optics_path),
        "leaf_temperature_nonpar_corrected_hours" => count(record -> record.shortwave.partition.allocation == :all_diffuse, values(hours)),
        "leaf_temperature_nonpar_roundoff_hours" => count(record -> record.shortwave.partition.allocation == :roundoff, values(hours)),
        "leaf_temperature_nir_coverage_nm" => [first(bands).wavelength_min_nm, last(bands).wavelength_max_nm],
        "leaf_temperature_nir_spectral_fraction" => retained_fraction)
    return (; hours, bands, metadata)
end

end # module LeafTemperatureInputs
