# Paired Namwon bearing-fruit irrigation trial. All timestamps are KST.
module NamwonRindTrial
using Dates, Printf
const PACKAGE = dirname(@__DIR__)
const CHECKPOINTS = joinpath(PACKAGE, "tools", "checkpoints")
const WEATHER = joinpath(PACKAGE, "data", "optional", "weather")
const AIR = joinpath(WEATHER, "namwon_2015_2025_hourly_with_precipitation.csv")
const SOIL = joinpath(PACKAGE, "config", "soil_profiles.toml")
const EVENT = DateTime(2016, 5, 12, 4)
const FINISH = DateTime(2016, 5, 15)
include(joinpath(PACKAGE, "src", "pipeline", "weather_input.jl"))

function soil_profile(inputs, theta)
    path = joinpath(inputs, @sprintf("soil_%.3f.toml", theta))
    lines = readlines(SOIL)
    inside = false
    changed = 0
    for (i, line) in enumerate(lines)
        startswith(line, "[") && (inside = strip(line) == "[soils.volcanic]")
        if inside && strip(first(split(line, '='; limit=2))) == "initial_theta"
            lines[i] = "initial_theta = $theta"
            changed += 1
        end
    end
    changed == 1 || error("Expected one volcanic initial_theta setting.")
    write(path, join(lines, '\n') * "\n")
    return path
end

function schedule(inputs, dose)
    stamp = Dates.format(EVENT, "mmddHH")
    path = joinpath(inputs, "irrigation_$(dose)mm_$stamp.csv")
    open(path, "w") do io
        print(io, "timestamp_kst,irrigation_mm\r\n")
        if dose != 0
            for h in 0:7
                print(io, EVENT + Hour(h), ',', dose / 8, "\r\n")
            end
        end
    end
    return path
end

function csv_field(value)
    occursin(r"[,\r\n\"]", value) || return value
    return "\"" * replace(value, "\"" => "\"\"") * "\""
end
csv_row(io, values) = print(io, join(csv_field.(values), ','), "\r\n")

function rain_shelter(inputs)
    path = joinpath(inputs, "sheltered_weather.csv")
    open(AIR) do source
        open(path, "w") do dest
            fields = HourlyWeatherInput.parse_csv_line(readline(source))
            stamp = only(findall(==("timestamp_kst"), fields))
            rain = only(findall(==("precipitation_mm"), fields))
            csv_row(dest, fields)
            for line in eachline(source)
                row = HourlyWeatherInput.parse_csv_line(line)
                row[stamp] >= string(FINISH) && break
                row[rain] = "0"  # Retain the raw PRECTOTCORR column for provenance.
                csv_row(dest, row)
            end
        end
    end
    return path
end

function simulate(folder, weather, soil, water, cutoff; donor=nothing, substrate="carry", old_tree=false)
    threads = get(ENV, "CITRUS_THREADS", "1")
    options = [
        "--start-date", "2015-01-01", "--end-date", string(Date(FINISH)),
        "--weather", weather, "--thermal-weather", joinpath(WEATHER, "namwon_2015_2025_leaf_energy_hourly.csv"),
        "--fruit-weather", joinpath(WEATHER, "namwon_2015_2025_canopy_fruit_weather.csv"),
        "--minimum-temperature", "raw", "--reserve-trunk-maintenance", "--soil-type", "volcanic-ash",
        "--soil-profile", soil, "--irrigation", water, "--fruit-water-model", "elastic",
        "--fruit-water-hourly", "--fruit-active-clock", "s2_miyagawa", "--fruit-vmax", "0.00515",
        "--fruit-clock-scale", "0.025", "--flowering-profile", "high", "--rays", "2000",
        "--light-backend", get(ENV, "CITRUS_LIGHT_BACKEND", "cpu"),
        "--threads", threads, "--checkpoint-days", "7", "--output", folder,
    ]
    old_tree && push!(options, "--no-frost")
    julia = Cmd(`$(Base.julia_cmd()) --startup-file=no --project=$PACKAGE --threads=$threads`; dir=PACKAGE)
    runner = joinpath(CHECKPOINTS, "run_to_boundary.jl")
    if !isnothing(donor)
        # Initialize an empty destination, install the accepted state, then resume it.
        run(`$julia $runner $PACKAGE 0 $options`)
        boundary = joinpath(CHECKPOINTS, "establish_boundary.jl")
        run(`$julia $boundary $PACKAGE $donor $folder $substrate $AIR`)
        push!(options, "--resume")
    end
    run(`$julia $runner $PACKAGE $cutoff $options`)
    return joinpath(folder, "checkpoints", "latest.toml")
end

const USAGE = """
Usage: namwon_rind_trial.jl OUTPUT [--design bearing] [--prepare-only]
       [--april-checkpoint FILE | --intervention-checkpoint FILE]

Write inputs and run the paired 22 mm and 72 mm irrigation treatments in a new directory.
--prepare-only writes inputs without integrating the crop model.
Use a 25 April 2016 (day 480) or 12 May 2016 (day 497) checkpoint to skip earlier stages.
"""

function parse_options(args)
    opts = Dict{String,String}()
    output = nothing
    prepare = false
    i = 1
    while i <= length(args)
        arg = args[i]
        if arg in ("-h", "--help")
            print(USAGE)
            return nothing
        elseif arg == "--prepare-only"
            prepare = true
        elseif startswith(arg, "-")
            parts = split(arg, '='; limit=2)
            key = first(parts)
            key in ("--design", "--april-checkpoint", "--intervention-checkpoint") ||
                error("Unknown option $key\n$USAGE")
            if length(parts) == 2
                opts[key] = parts[2]
            else
                i += 1
                i <= length(args) && !startswith(args[i], "--") || error("Missing value for $key.")
                opts[key] = args[i]
            end
        elseif isnothing(output)
            output = arg
        else
            error(USAGE)
        end
        i += 1
    end
    isnothing(output) && error(USAGE)
    get(opts, "--design", "bearing") == "bearing" || error("Only --design bearing is supported.")
    april = get(opts, "--april-checkpoint", nothing)
    intervention = get(opts, "--intervention-checkpoint", nothing)
    !isnothing(april) && !isnothing(intervention) && error("Select only one starting checkpoint.")
    return (; output, prepare, april, intervention)
end

function main(args)
    opts = parse_options(args)
    isnothing(opts) && return
    home = abspath(opts.output)
    mkpath(dirname(home))
    mkdir(home)  # Never reuse a previous trial directory.
    inputs = mkdir(joinpath(home, "inputs"))
    rainout = rain_shelter(inputs)
    moderate = soil_profile(inputs, 0.330)
    treatment_soil = soil_profile(inputs, 0.250)
    no_water = schedule(inputs, 0)
    arms = [(dose, schedule(inputs, dose)) for dose in (22, 72)]
    opts.prepare && return println(inputs)

    if !isnothing(opts.intervention)
        may = realpath(opts.intervention)
        occursin(r"(?m)^completed_days\s*=\s*497\s*$", read(may, String)) ||
            error("Expected an intervention checkpoint on completed day 497.")
    else
        if !isnothing(opts.april)
            april = realpath(opts.april)
            occursin(r"(?m)^completed_days\s*=\s*480\s*$", read(april, String)) ||
                error("Expected the January 2015 planting on completed day 480.")
        else
            april = simulate(joinpath(home, "january_planting"), AIR, SOIL, no_water, 480; old_tree=true)
        end
        may = simulate(joinpath(home, "may9_tree"), AIR, SOIL, no_water, 494; donor=april)
        may = simulate(joinpath(home, "may12_bearing_tree"), rainout, moderate, no_water, 497;
                       donor=may, substrate=moderate)
    end
    for (dose, water) in arms
        simulate(joinpath(home, "dose_$(dose)mm"), rainout, treatment_soil, water, "end";
                 donor=may, substrate=treatment_soil)
    end
end
end

if abspath(PROGRAM_FILE) == abspath(@__FILE__)
    NamwonRindTrial.main(ARGS)
end
