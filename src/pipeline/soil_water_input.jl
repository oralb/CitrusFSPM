module SoilWaterInput

using Dates, SHA
import ..HourlyWeatherInput: parse_csv_line
import ..RootZoneWater

function water_depth(text, label, timestamp)
    value=tryparse(Float64,strip(text))
    !isnothing(value) && isfinite(value) && value>=0 ||
        error("Invalid $label at $timestamp KST; expected finite nonnegative mm per hour")
    value
end

"""
Read a sparse schedule of applied irrigation depths. Exact KST hours are
interval starts. Hours without events have zero scheduled irrigation.
"""
function read_irrigation_schedule(path)
    isfile(path) || error("Irrigation CSV is missing: $path")
    content=read(path)
    source=IOBuffer(content)
    eof(source) && error("Irrigation CSV is empty: $path")
    header=parse_csv_line(replace(readline(source),'\ufeff'=>""))
    allunique(header) || error("Duplicate irrigation CSV column names")
    time_column=findfirst(==("timestamp_kst"),header)
    water_column=findfirst(==("irrigation_mm"),header)
    !isnothing(time_column) && !isnothing(water_column) ||
        error("Irrigation CSV requires timestamp_kst and irrigation_mm columns")
    depths=Dict{DateTime,Float64}()
    for line in eachline(source)
        isempty(strip(line)) && continue
        row=parse_csv_line(line)
        length(row)==length(header) || error("Irrigation CSV column count mismatch")
        text=replace(strip(row[time_column]),' '=>'T')
        timestamp=tryparse(DateTime,text)
        !isnothing(timestamp) && occursin(r"^\d{4}-\d{2}-\d{2}T\d{2}:00(?::00)?$",text) ||
            error("Irrigation timestamp must be a whole KST hour: $text")
        haskey(depths,timestamp) && error("Duplicate irrigation event at $timestamp KST")
        depths[timestamp]=water_depth(row[water_column],"irrigation_mm",timestamp)
    end
    (;path=abspath(path),sha256=bytes2hex(sha256(content)),depths)
end

"""
Validate precipitation and independently scheduled irrigation over the
integrated hours. Each weather value is a water-equivalent depth in mm.
"""
function read_root_zone_inputs(weather, period, profile_path, profile_id; irrigation_path=nothing, refill_fraction=nothing)
    isfile(profile_path) || error("Soil profile TOML is missing: $profile_path")
    profile_sha=bytes2hex(open(sha256,profile_path))
    profile=RootZoneWater.load_soil_profile(profile_path,profile_id)
    bytes2hex(open(sha256,profile_path))==profile_sha ||
        error("Soil profile changed while it was being read: $profile_path")
    schedule=isnothing(irrigation_path) ? nothing : read_irrigation_schedule(irrigation_path)
    hours=Dict{DateTime,NamedTuple{(:rainfall_mm,:irrigation_mm),Tuple{Float64,Float64}}}()
    for timestamp in period.start_timestamp:Hour(1):period.end_timestamp-Hour(1)
        record=weather.records[timestamp]
        haskey(record,"precipitation_mm") ||
            error("The selected weather CSV has no precipitation_mm column; choose weather with hourly precipitation")
        lowercase(strip(get(record,"precipitation_usable","true"))) in ("true","1","yes") ||
            error("Weather quality flag rejects precipitation at $timestamp KST")
        rainfall_mm=water_depth(record["precipitation_mm"],"precipitation_mm",timestamp)
        irrigation_mm=isnothing(schedule) ? 0. : get(schedule.depths,timestamp,0.)
        hours[timestamp]=(;rainfall_mm,irrigation_mm)
    end
    (;profile,hours,profile_path=abspath(profile_path),profile_sha256=profile_sha,schedule,refill_fraction)
end

function realized_irrigation(path)
    values=Dict{DateTime,Float64}()
    open(path) do stream
        header=parse_csv_line(readline(stream))
        time=only(findall(==("interval_start_kst"),header)); water=only(findall(==("irrigation_mm"),header))
        for line in eachline(stream)
            fields=parse_csv_line(line)
            stamp=DateTime(fields[time])
            haskey(values,stamp) && error("Repeated accepted irrigation interval")
            values[stamp]=water_depth(fields[water],"realized irrigation",stamp)
        end
    end
    values
end

end
