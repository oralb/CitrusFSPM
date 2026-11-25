module HourlyWeatherInput

using Dates, SHA
export HourlyWeather, read_hourly_weather, validate_weather_period, weather_for_day, parse_csv_line,
    read_soil_water_potential

"An hourly CSV record is retained verbatim alongside the numerical input."
struct HourlyWeather
    source_path::String
    source_sha256::String
    records::Dict{DateTime,Dict{String,String}}
end

"Parse one CSV record, including commas and escaped quotes inside quoted fields."
function parse_csv_line(line::AbstractString)
    # The bundled POWER CSV quotes every field. Split on the boundary between
    # quoted fields when none contains an escaped quote. Other CSV forms use
    # the same character parser as before.
    record = chomp(line)
    if startswith(record, '"') && endswith(record, '"') && ncodeunits(record) >= 2
        interior = SubString(record, nextind(record, firstindex(record)), prevind(record, lastindex(record)))
        values = split(interior, "\",\""; keepempty=true)
        all(value -> !occursin('"', value), values) && return String.(values)
    elseif !occursin('"', record)
        return String.(split(record, ','; keepempty=true))
    end
    fields = String[]
    field_buffer = IOBuffer()
    quoted = false
    characters = collect(record)
    index = 1
    while index <= length(characters)
        character = characters[index]
        if character == '"'
            if quoted && index < length(characters) && characters[index + 1] == '"'
                write(field_buffer, '"')
                index += 1
            else
                quoted = !quoted
            end
        elseif character == ',' && !quoted
            push!(fields, String(take!(field_buffer)))
        else
            write(field_buffer, character)
        end
        index += 1
    end
    quoted && error("CSV fields spanning multiple lines are not supported in hourly weather files")
    push!(fields, String(take!(field_buffer)))
    fields
end

"""
Read explicit KST timestamps, optionally retaining only the calendar days used
by the model. Whole days provide the temperature context for daily processes.
The source hash always covers the original, untrimmed file.
"""
function read_hourly_weather(source_path::AbstractString; calendar_dates=nothing)
    isfile(source_path) || error("Hourly weather CSV is missing: $source_path. See examples/weather/ for the bundled dataset.")
    coverage_start = isnothing(calendar_dates) ? nothing : DateTime(first(calendar_dates))
    coverage_end = isnothing(calendar_dates) ? nothing : DateTime(last(calendar_dates) + Day(1))
    records = Dict{DateTime,Dict{String,String}}()
    open(source_path) do source_file
        header = parse_csv_line(replace(readline(source_file), '\ufeff' => ""))
        length(unique(header)) == length(header) || error("Duplicate weather CSV column names")
        required = ["timestamp_kst", "air_temperature_C", "relative_humidity_percent"]
        all(name -> name in header, required) || error("Weather CSV requires columns: $(join(required, ", "))")
        timestamp_column = findfirst(==("timestamp_kst"), header)
        for (line_number, line) in enumerate(eachline(source_file))
            isempty(strip(line)) && continue
            values = parse_csv_line(line)
            length(values) == length(header) || error("Weather CSV column count mismatch at line $(line_number + 1)")
            timestamp = DateTime(replace(strip(values[timestamp_column]), ' ' => 'T'))
            minute(timestamp) == second(timestamp) == millisecond(timestamp) == 0 ||
                error("Weather timestamp is not a whole hour: $timestamp")
            if !isnothing(coverage_start) && !(coverage_start <= timestamp < coverage_end)
                continue
            end
            haskey(records, timestamp) && error("Duplicate weather timestamp: $timestamp")
            records[timestamp] = Dict(zip(header, values))
        end
    end
    if isempty(records)
        isnothing(coverage_start) && error("Hourly weather CSV contains no records")
        error("Hourly weather CSV has no records for the requested dates starting at $coverage_start KST")
    end
    HourlyWeather(abspath(source_path), bytes2hex(open(sha256, source_path)), records)
end

"""
Read a prescribed root-zone water potential (MPa) at the start of each selected
whole KST hour. The model holds each boundary value through that hour. No soil
water balance, irrigation response or substitution for missing values is fitted.
"""
function read_soil_water_potential(source_path::AbstractString, start_timestamp::DateTime, end_timestamp::DateTime)
    start_timestamp < end_timestamp || throw(ArgumentError("Soil water potential coverage must have a positive duration"))
    all(timestamp -> timestamp == Dates.floor(timestamp, Hour), (start_timestamp, end_timestamp)) ||
        throw(ArgumentError("Soil water potential coverage bounds must be whole KST hours"))
    isfile(source_path) || error("Soil water potential CSV is missing: $source_path")
    records = Dict{DateTime,Float64}()
    open(source_path) do source_file
        eof(source_file) && error("Soil water potential CSV is empty: $source_path")
        header = parse_csv_line(replace(readline(source_file), '\ufeff' => ""))
        length(unique(header)) == length(header) || error("Duplicate soil water potential CSV column names")
        timestamp_column = findfirst(==("timestamp_kst"), header)
        potential_column = findfirst(==("soil_psi_mpa"), header)
        !isnothing(timestamp_column) && !isnothing(potential_column) ||
            error("Soil water potential CSV requires columns: timestamp_kst, soil_psi_mpa")
        for (line_number, line) in enumerate(eachline(source_file))
            isempty(strip(line)) && continue
            values = parse_csv_line(line)
            length(values) == length(header) || error("Soil water potential CSV column count mismatch at line $(line_number + 1)")
            timestamp_text = replace(strip(values[timestamp_column]), ' ' => 'T')
            timestamp = tryparse(DateTime, timestamp_text)
            !isnothing(timestamp) && occursin(r"^\d{4}-\d{2}-\d{2}T\d{2}:00(?::00)?$", timestamp_text) ||
                error("Soil water potential timestamp must be a whole KST hour at line $(line_number + 1): $timestamp_text")
            start_timestamp <= timestamp < end_timestamp || continue
            haskey(records, timestamp) && error("Duplicate soil water potential timestamp: $timestamp KST")
            potential = tryparse(Float64, strip(values[potential_column]))
            !isnothing(potential) && isfinite(potential) ||
                error("Soil water potential at $timestamp KST must be a finite value in MPa")
            records[timestamp] = potential
        end
    end
    for timestamp in start_timestamp:Hour(1):end_timestamp-Hour(1)
        haskey(records, timestamp) || error("Soil water potential CSV has no record for $timestamp KST")
    end
    (; source_path=abspath(source_path), source_sha256=bytes2hex(open(sha256, source_path)), records)
end

"Check one value without replacing missing observations or failed quality flags."
function checked_weather_value(record, variable, timestamp)
    value = tryparse(Float64, strip(record[variable]))
    isnothing(value) && error("Missing $variable at $timestamp; no interpolation is applied")
    isfinite(value) || error("Nonfinite $variable at $timestamp")
    lower, upper = variable == "air_temperature_C" ? (-90., 65.) : (0., 100.)
    lower <= value <= upper || error("Out-of-range $variable=$value at $timestamp")
    # The normalizer may retain the original source flag and add an explicit
    # usable indicator. Unknown source flags are never reinterpreted here.
    usable_column = variable == "air_temperature_C" ? "temperature_usable" : "humidity_usable"
    if haskey(record, usable_column)
        lowercase(strip(record[usable_column])) in ("true", "1", "yes") ||
            error("Source quality check rejected $variable at $timestamp")
    end
    value
end

"Validate the complete requested horizon before creating any simulation output."
function validate_weather_period(weather::HourlyWeather, start_date::Date, duration_days::Int)
    duration_days > 0 || error("Simulation duration must be positive")
    for timestamp in DateTime(start_date):Hour(1):DateTime(start_date + Day(duration_days)) - Hour(1)
        haskey(weather.records, timestamp) || error("Weather CSV has no record for $timestamp KST; no year wrapping is applied")
        record = weather.records[timestamp]
        checked_weather_value(record, "air_temperature_C", timestamp)
        checked_weather_value(record, "relative_humidity_percent", timestamp)
    end
    nothing
end

"""
Build the environmental adapter expected by the existing integration loop.

Raw station/reanalysis observations remain unchanged. Optional minimum heating
is a separately recorded scenario. Its actual daily mean drives thermal clocks.
Relative humidity is used as supplied; this adapter does not claim to simulate
greenhouse ventilation, humidity control, or a greenhouse water/energy budget.
"""
function weather_for_day(weather::HourlyWeather, date::Date; minimum_temperature_C=nothing)
    raw_temperature_C = Float64[]
    relative_humidity = Float64[]
    for hour in 0:23
        timestamp = DateTime(date) + Hour(hour)
        haskey(weather.records, timestamp) || error("Missing weather hour $timestamp KST")
        record = weather.records[timestamp]
        push!(raw_temperature_C, checked_weather_value(record, "air_temperature_C", timestamp))
        push!(relative_humidity, checked_weather_value(record, "relative_humidity_percent", timestamp) / 100)
    end
    if !isnothing(minimum_temperature_C)
        isfinite(minimum_temperature_C) || error("Facility setpoint must be finite")
    end
    effective_temperature_C = isnothing(minimum_temperature_C) ? copy(raw_temperature_C) :
        max.(Float64(minimum_temperature_C), raw_temperature_C)
    (outdoor_mean_C=sum(raw_temperature_C) / 24,
        outdoor_hourly_C=raw_temperature_C,
        hourly_C=effective_temperature_C,
        hourly_rh=relative_humidity,
        actual_mean_C=sum(effective_temperature_C) / 24,
        heating_degree_hours=sum(effective_temperature_C .- raw_temperature_C))
end

end # module HourlyWeatherInput
