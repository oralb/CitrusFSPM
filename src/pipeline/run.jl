#!/usr/bin/env julia
# CitrusFSPM simulation and viewer entry point.
#
# This file uses Julia for simulation, CSV export and HTML generation. The
# browser only displays saved results; changing its camera never reruns a crop
# equation. Run with --help first. All generated runs use new output folders.

using Dates, TOML, SHA

const PIPELINE_DIRECTORY = @__DIR__
const REPOSITORY_DIRECTORY = normpath(joinpath(PIPELINE_DIRECTORY, "../.."))
const MODEL_PROJECT_DIRECTORY = REPOSITORY_DIRECTORY
include(joinpath(PIPELINE_DIRECTORY,"../results/export.jl"))
include(joinpath(PIPELINE_DIRECTORY,"../simulation/modules.jl"))
const EXPECTED_MANIFEST_SHA256 = "06fa8059f208307a0e14d72cabaf58832ec5507b67d15d16d8b091878f04449b"
const NAMWON_WEATHER_SHA256 = "35663a17ed2dbdf2540be04bea1079cddfd12332a6d1bd989ada8f1009a483ec"
const NAMWON_PRECIPITATION_SHA256 = "7c3a2d89ee7d0c0319ef70ca269218887ea8a18a927448a91e8c46190d7e7f3c"
const NAMWON_SAMPLE_SHA256 = "a4e7caebcde48f1495c2c3d9965e93e23d6553e661f86c3ce67f193ccfdb2359"
const NAMWON_SAMPLE_ORGAN_WEATHER = joinpath(REPOSITORY_DIRECTORY,"data/samples/namwon_2015-01-01_48h_organ_weather.csv")
const SOIL_PROFILE_IDS = Dict("volcanic-ash"=>"volcanic","non-volcanic-ash"=>"nonvolcanic")

function print_usage()
    entrypoint = isfile(joinpath(REPOSITORY_DIRECTORY, "run.jl")) ? "run.jl" : "src/pipeline/run.jl"
    println("""
    CitrusFSPM: Julia simulation -> SQLite + offline HTML

    julia $entrypoint [options]

    Optional modules (default: [modules] in config/simulation.toml, all off)
    --fruit-cells on|off     Fruit expansion limited by cell number (De Visser et al. 2026)
    --curved-leaves on|off   Curved leaf blades from a Riemannian L-system (Godin & Boudon 2025)
    --leaf-shape slight|strong  How far the curved leaves fold and bend (default slight)
    --whole-tree-light on|off  Ray trace branches, fruit and soil together with the leaves
    --soil-surface wet|dry   Soil reflectance under the tree: 0.15 or 0.25 (default wet)

    Model options
    --weather PATH|2015_2025|2015_2025_precip  Hourly KST CSV or Namwon example
    --soil-water-potential PATH  Optional hourly root-zone water potential CSV (MPa)
    --soil-type NAME          Root-zone profile (volcanic-ash, non-volcanic-ash, or a key in --soil-profile)
    --soil-profile PATH      Override the soil parameter TOML for the selected soil
    --irrigation PATH        Optional sparse hourly KST schedule of irrigation in mm
    --irrigation-fc FRACTION  Apply fraction (0..1) of each plot’s field-capacity deficit at 06:00 KST
    --keep-work             Retain CSV, metadata and checkpoints after a successful export
    --native-layout         Keep working tables beside the results database (script compatibility)
    --fruit-water-hourly    Accepted water fluxes and stocks are always recorded (compatibility flag)
    --start-date YYYY-MM-DD   Planting / simulation origin (default 2015-01-01)
    --days N                 Number of whole simulation days (default 1461)
    --years N                Calendar years instead of --days (leap days included)
    --end-date YYYY-MM-DD     Exclusive endpoint instead of --days / --years
    --start-datetime YYYY-MM-DDTHH:00  Exact whole-hour origin in KST
    --end-datetime YYYY-MM-DDTHH:00    Exclusive whole-hour endpoint in KST
    --output DIRECTORY       New result folder; existing outputs are never replaced
    --threads N|auto          Julia worker threads; the script restarts itself once
    --parallel-light true|false  Parallel independent wavelength bands (default true)
    --light-backend cpu|metal|cuda|auto  Ray tracing device (default auto)
    --gpu-workgroup-size N   GPU threads per workgroup (default 64)
    --latitude DEGREES       Default Namwon AWS780 latitude
    --longitude DEGREES      Default Namwon AWS780 longitude
    --minimum-temperature raw|13  Raw weather or explicit previously approved heating
    --fruit-saturation-pressure ashrae_hyland_wexler|fishman_1998  Default ashrae_hyland_wexler
    --new-shoot-axial-fraction VALUE  Experimental new-shoot length cap fraction (default 1.0)
    --reserve-trunk-maintenance  Hold the next hourly trunk respiration cost before bud and fruit payments
    --flowering-profile high|low|reference  Prescribe potential flowering density (default high)
    --light-source weather-par|synthetic  Default uses PAR energy in the weather CSV
    --diffuse-fraction VALUE Required only for synthetic light
    --peak-ppfd VALUE        Synthetic maximum hourly horizontal PPFD (default 1000)
    --light-csv PATH         Optional measured horizontal PPFD + diffuse fraction CSV
    --leaf-temperature       Calculate each leaf's temperature and exchange (already on for every hour)
    --no-leaf-temperature    Explicit legacy air-temperature leaf exchange
    --no-fruit-temperature   Explicit legacy fruit exchange without the fruit energy balance
    --leaf-temperature-date YYYY-MM-DD  Historical experiment: restrict coupled leaves to this date
    --leaf-temperature-end-date YYYY-MM-DD  Last coupled KST date, inclusive
    --no-frost               Disable crop frost assessment and its cold extrapolation
    --frost-mode MODE        Organ frost injury (default history, sparse organ log): history, november, december, january, sugiyama-winter
    --frost-organs PATH      Hourly organ temperatures and stages; measured leaves override modeled leaves
    --frost-seed N           Repeatable organ/episode mortality draws (default 20261121)
    --frost-root-profile PATH  Optional age-specific root-zone mortality evidence TOML
    --frost-replay PATH      Replay organ-temperature CSV independently of crop temperature limits
    --thermal-weather PATH   Leaf wind and longwave companion; a matching fruit companion can also supply both
    --sky-model uniform_radiance|standard_overcast  Default uniform_radiance
    --sky-zenith-bands N     Equal-solid-angle hemisphere rings (default 4)
    --sky-azimuth-sectors N  Azimuth sectors per ring (default 12)
    --fruit-active-clock fishman|s2_raw|s2_miyagawa  Active-uptake age multiplier (default fishman)
    --fruit-vmax VALUE        Fruit active uptake in g substrate per g DW per hour
    --fruit-water-model elastic|fishman  Per-fruit elastic storage (default), or original algebraic turgor
    --fruit-clock-scale VALUE  Dimensionless S2 transport time scale for s2_miyagawa (default 55/180)
    --rays N                 Rays per band for each direct/diffuse component (default 2000)
    --checkpoint-days N      Save accepted daily state every N days (default 30)
    --resume                 Continue the same incomplete output with identical inputs
    --check-inputs           Validate input coverage and settings, then stop
    --export-only RUN_DIR    Build a viewer from a saved database or native run
    --fruit-cracking-csv PATH  Add saved per-fruit cracking records with --export-only
    --help                   Print this help without loading the crop model

    Use both datetime options together, without --start-date, --end-date,
    --days, or --years. Only hours inside the requested window are integrated.
    Whole calendar days of weather supply the daily temperature context.
    Soil water potential CSV columns are timestamp_kst and soil_psi_mpa. Only the
    integrated hours are required. Choose --soil-type for dynamic soil water
    from precipitation and optional irrigation. Irrigation CSV columns are
    timestamp_kst and irrigation_mm. Without either soil option, the soil water
    potential uses the constant in config/simulation.toml.
    The default weather selector needs the separate Namwon input pack. See data/README.md.
    Missing hours and failed quality records stop before simulation; no interpolation,
    year wrapping or nearby-station substitution occurs. Temperature/RH do not imply
    radiation. Default light uses public total/diffuse PAR energy with the inherited spectral shape.
    Synthetic light is available only through the explicit --light-source synthetic option.
    Simulation progress appears in the terminal about every 15 seconds when a stage yields.
    Instantiate environments/metal or environments/cuda in a release before using that GPU.
    CITRUS_GPU_PROJECT can override the bundled optional GPU project.
    auto probes the platform GPU before starting; explicit metal or cuda reports any failure.
    --fruit-weather FILE supplies hourly shortwave, longwave and wind for developing fruit.
    --fruit-map-date YYYY-MM-DD saves each attached fruit surface cell on this date.
    --reserve-trunk-maintenance retains the next hour's trunk respiration before floral payments.
    Each attached fruit uses its own peel and pulp heat balance by default. Reference Namwon
    and Huangyan runs resolve their hourly forcing automatically; custom inputs require a matching companion.
    The default fruit saturation-pressure equation follows De Visser et al. (2026).
    Low-temperature fruit biology uses provisional coefficients.
    A fraction below 1 is a geometry sensitivity. After the shorter cap, paid
    wood carbon contributes to radius earlier; stored NSC is not drawn directly.
    """)
end

"Keep option parsing explicit so future users can see every supported setting."
function parse_options(arguments)
    options = Dict{String,String}()
    flags = Set(["help", "resume", "native-layout", "keep-work", "check-inputs", "internal-worker", "leaf-temperature", "no-leaf-temperature", "no-fruit-temperature", "fruit-water-hourly",
        "reserve-trunk-maintenance","no-frost"])
    value_options = Set(["weather", "soil-water-potential", "soil-type", "soil-profile", "irrigation", "irrigation-fc",
        "start-date", "days", "years", "end-date",
        "start-datetime", "end-datetime", "output",
        "threads", "parallel-light", "light-backend", "gpu-workgroup-size", "latitude", "longitude", "minimum-temperature", "fruit-saturation-pressure",
        "new-shoot-axial-fraction", "flowering-profile", "fruit-cells", "curved-leaves", "leaf-shape", "whole-tree-light", "soil-surface", "fruit-active-clock", "fruit-vmax", "fruit-clock-scale", "fruit-water-model",
        "diffuse-fraction", "peak-ppfd", "light-csv", "light-source", "par-forcing-description", "fruit-weather", "fruit-map-date", "leaf-temperature-date", "leaf-temperature-end-date", "sky-model", "sky-zenith-bands",
        "sky-azimuth-sectors", "rays", "checkpoint-days", "export-only", "thermal-weather", "fruit-cracking-csv",
        "frost-mode", "frost-organs", "frost-seed", "frost-root-profile", "frost-replay"])
    index = 1
    while index <= length(arguments)
        argument = arguments[index]
        startswith(argument, "--") || error("Expected an option starting with --, got $argument")
        name = argument[3:end]
        haskey(options, name) && error("Option --$name was supplied twice")
        if name in flags
            options[name] = "true"
        elseif name in value_options
            index += 1
            index <= length(arguments) || error("Missing value after --$name")
            options[name] = arguments[index]
        else
            error("Unknown option --$name; use --help")
        end
        index += 1
    end
    if haskey(options,"no-frost") && any(k->startswith(k,"frost-"),keys(options))
        error("--no-frost conflicts with frost options")
    end
    if any(k->startswith(k,"frost-"),keys(options))
        get!(options,"frost-mode","history")
        get(options,"frost-mode","") in ("history","november","december","january","sugiyama-winter") ||
            error("supply a supported --frost-mode")
        parse(Int,get(options,"frost-seed","20261121"))
        if haskey(options,"frost-replay")
            allowed=("frost-mode","frost-seed","frost-root-profile","frost-replay","weather","output","internal-worker","help","threads","keep-work","native-layout")
            all(k->k in allowed,keys(options)) && haskey(options,"output") ||
                error("frost replay needs --output and accepts only frost mode/seed/root profile, hourly weather and threads")
            return options
        end
        haskey(options,"export-only") && error("organ frost requires a new crop run")
        leaf_temperature_enabled(options) || haskey(options,"frost-organs") ||
            error("Supply --frost-organs for organ exposures when using --no-leaf-temperature")
    end
    haskey(options,"fruit-cracking-csv") && !haskey(options,"export-only") &&
        error("--fruit-cracking-csv requires --export-only RUN_DIR")
    if haskey(options, "light-backend")
        options["light-backend"] in ("cpu", "metal", "cuda", "auto") || error("--light-backend must be cpu, metal, cuda, or auto")
        haskey(options, "export-only") && error("--light-backend requires a simulation; --export-only uses saved results")
    end
    if haskey(options, "gpu-workgroup-size")
        haskey(options, "export-only") && error("--gpu-workgroup-size requires a simulation; --export-only uses saved results")
        resolve_gpu_workgroup_size(options)
    end
    resolve_flowering_profile(options)
    haskey(options, "flowering-profile") && haskey(options, "export-only") &&
        error("--flowering-profile requires a simulation; --export-only uses saved results")
    resolve_modules(options)
    haskey(options, "export-only") && any(k -> haskey(options, k), ("fruit-cells", "curved-leaves", "leaf-shape", "whole-tree-light", "soil-surface")) &&
        error("Module options require a simulation; --export-only uses saved results")
    !leaf_temperature_enabled(options) && any(k -> haskey(options,k),
        ("leaf-temperature","thermal-weather","leaf-temperature-date","leaf-temperature-end-date")) &&
        error("--no-leaf-temperature conflicts with coupled leaf temperature options")
    !fruit_temperature_enabled(options) && any(k -> haskey(options,k),("fruit-weather","fruit-map-date")) &&
        error("--no-fruit-temperature conflicts with fruit weather or a fruit surface map")
    haskey(options, "leaf-temperature-end-date") && !haskey(options, "leaf-temperature-date") &&
        error("--leaf-temperature-end-date requires --leaf-temperature-date")
    if haskey(options, "soil-type")
        soil_name = options["soil-type"]
        isempty(strip(soil_name)) && error("--soil-type requires a profile name")
        haskey(SOIL_PROFILE_IDS,soil_name) || haskey(options,"soil-profile") ||
            error("A site-specific --soil-type requires --soil-profile with its measured soil parameters")
        haskey(options,"soil-water-potential") &&
            error("Choose --soil-type or --soil-water-potential for the root-zone boundary")
        if haskey(options,"irrigation-fc")
            haskey(options,"irrigation") && error("Select either a schedule or field-capacity management")
            fraction=tryparse(Float64,options["irrigation-fc"])
            !isnothing(fraction) && 0 <= fraction <= 1 || error("--irrigation-fc requires a fraction from 0 to 1")
        end
    elseif any(k -> haskey(options,k), ("soil-profile","irrigation","irrigation-fc"))
        error("Soil profile and irrigation options require --soil-type")
    end
    haskey(options,"export-only") && (haskey(options,"soil-type") || haskey(options,"soil-water-potential")) &&
        error("Root-zone options require a simulation; --export-only uses saved results")
    haskey(options, "fruit-water-hourly") && haskey(options, "export-only") &&
        error("--fruit-water-hourly requires a simulation; --export-only uses saved results")
    if haskey(options,"export-only")
        any(k->haskey(options,k),("leaf-temperature","no-leaf-temperature","no-fruit-temperature","leaf-temperature-date",
            "leaf-temperature-end-date","thermal-weather","fruit-map-date","fruit-weather")) &&
            error("Organ temperature options require a simulation; --export-only uses saved results")
    elseif leaf_temperature_enabled(options)
        (haskey(options, "light-csv") || get(options, "light-source", "weather-par") != "weather-par") &&
            error("The default leaf energy balance requires weather PAR and shortwave. For a synthetic or PPFD-only comparison, select --no-leaf-temperature explicitly.")
    end
    options
end

const DEFAULT_FLOWERING_PROFILE = "high"

function resolve_flowering_profile(options)
    profile = lowercase(get(options, "flowering-profile", DEFAULT_FLOWERING_PROFILE))
    profile in ("high", "low", "reference") || error("--flowering-profile must be high, low, or reference")
    profile
end

"Optional modules after the command line: the [modules] switches and the module settings in use."
function resolve_modules(options, settings=TOML.parsefile(joinpath(PIPELINE_DIRECTORY, "../../config/simulation.toml")))
    switches = module_switches(settings)
    for name in OPTIONAL_MODULES
        option = replace(name, "_" => "-")
        haskey(options, option) || continue
        options[option] in ("on", "off") || error("--$option must be on or off")
        switches[name] = options[option] == "on"
    end
    leaves = settings["curved_leaves"]
    if haskey(options, "leaf-shape")
        switches["curved_leaves"] || error("--leaf-shape needs the curved leaves; add --curved-leaves on")
        haskey(leaves["shapes"], options["leaf-shape"]) ||
            error("--leaf-shape must be a shape in [curved_leaves.shapes]: $(join(sort!(collect(keys(leaves["shapes"]))), ", "))")
        leaves = merge(leaves, Dict{String,Any}("shape" => options["leaf-shape"]))
    end
    switches["fruit_cells"] && get(options, "fruit-water-model", "elastic") != "elastic" &&
        error("The fruit_cells module needs --fruit-water-model elastic; use --fruit-cells off with another model")
    light = settings["whole_tree_light"]
    if haskey(options, "soil-surface")
        switches["whole_tree_light"] || error("--soil-surface needs the whole-tree light; add --whole-tree-light on")
        haskey(light["soil_reflectance"], options["soil-surface"]) ||
            error("--soil-surface must be one of $(join(sort!(collect(keys(light["soil_reflectance"]))), ", "))")
        light = merge(light, Dict{String,Any}("soil_surface" => options["soil-surface"]))
    end
    switches["whole_tree_light"] && (!leaf_temperature_enabled(options) || haskey(options, "leaf-temperature-date")) &&
        error("The whole_tree_light module needs leaf temperature in every hour, because it supplies the near infrared")
    Dict{String,Any}("modules" => switches, "curved_leaves" => leaves, "whole_tree_light" => light)
end

function describe_modules(chosen)
    state(name) = chosen["modules"][name] ? "on" : "off"
    shape = chosen["modules"]["curved_leaves"] ? " ($(chosen["curved_leaves"]["shape"]))" : ""
    soil = chosen["modules"]["whole_tree_light"] ? " ($(chosen["whole_tree_light"]["soil_surface"]) soil)" : ""
    "Modules: fruit cells $(state("fruit_cells")), curved leaves $(state("curved_leaves"))$shape, whole-tree light $(state("whole_tree_light"))$soil"
end

function resolve_gpu_workgroup_size(options)
    size = tryparse(Int, get(options, "gpu-workgroup-size", "64"))
    !isnothing(size) && 1 <= size <= 1024 || error("--gpu-workgroup-size must be an integer from 1 to 1024")
    size
end

"Read the same experimental fraction in the interactive and logged runners."
function resolve_new_shoot_axial_fraction(options)
    value = tryparse(Float64, get(options, "new-shoot-axial-fraction", "1.0"))
    seed_fraction = TOML.parsefile(joinpath(PIPELINE_DIRECTORY, "../../config/simulation.toml"))["birth_seed_fraction"]
    !isnothing(value) && seed_fraction < value <= 1 ||
        error("--new-shoot-axial-fraction must be greater than the birth seed fraction ($seed_fraction) and at most 1")
    value
end

function resolve_weather_path(value="2015_2025")
    value in ("2015_2025","2015_2025_precip") || return abspath(value)
    filename = value=="2015_2025" ? "namwon_2015_2025_hourly.csv" : "namwon_2015_2025_hourly_with_precipitation.csv"
    joinpath(REPOSITORY_DIRECTORY, "data", "optional", "weather", filename)
end

function resolve_simulation_weather_path(options)
    selection=get(options,"weather","2015_2025")
    haskey(options,"soil-type") && selection=="2015_2025" && (selection="2015_2025_precip")
    resolve_weather_path(selection)
end

resolve_soil_profile_path(options)=abspath(get(options,"soil-profile",
    joinpath(PIPELINE_DIRECTORY, "../../config/soil_profiles.toml")))

leaf_temperature_enabled(options) = !haskey(options,"no-leaf-temperature")
fruit_temperature_enabled(options) = !haskey(options,"no-fruit-temperature")

function namwon_thermal_reference(options, digest)
    digest in (NAMWON_WEATHER_SHA256,NAMWON_PRECIPITATION_SHA256,NAMWON_SAMPLE_SHA256) &&
        parse(Float64,get(options,"latitude","33.276944444444446")) == 33.276944444444446 &&
        parse(Float64,get(options,"longitude","126.70416666666667")) == 126.70416666666667
end

function resolve_fruit_weather_path(options, weather_path, digest)
    haskey(options,"fruit-weather") && return abspath(options["fruit-weather"])
    if digest==NAMWON_SAMPLE_SHA256 && namwon_thermal_reference(options,digest)
        return NAMWON_SAMPLE_ORGAN_WEATHER
    end
    namwon_thermal_reference(options,digest) && return joinpath(REPOSITORY_DIRECTORY,"data/optional/weather/namwon_2015_2025_canopy_fruit_weather.csv")
    local_companion = joinpath(dirname(weather_path),"canopy_fruit_weather.csv")
    isfile(local_companion) ? local_companion : nothing
end

function resolve_thermal_input_paths(options, weather_path=resolve_simulation_weather_path(options),
        digest=isfile(weather_path) ? bytes2hex(open(sha256,weather_path)) : "")
    directory = joinpath(REPOSITORY_DIRECTORY, "data", "optional", "weather")
    thermal_weather = if haskey(options,"thermal-weather")
        abspath(options["thermal-weather"])
    elseif digest==NAMWON_SAMPLE_SHA256 && namwon_thermal_reference(options,digest)
        NAMWON_SAMPLE_ORGAN_WEATHER
    elseif namwon_thermal_reference(options,digest)
        joinpath(directory,"namwon_2015_2025_leaf_energy_hourly.csv")
    else
        resolve_fruit_weather_path(options,weather_path,digest)
    end
    spectrum = joinpath(REPOSITORY_DIRECTORY, "data/optics/astmg173_pvlib_v0.15.0.csv")
    optics = joinpath(REPOSITORY_DIRECTORY, "data/optics/gausman_fig1_optical_points.csv")
    (; thermal_weather, spectrum, optics)
end

function parse_kst_hour(text, flag)
    occursin(r"^\d{4}-\d{2}-\d{2}T\d{2}:00(?::00)?$", text) ||
        error("--$flag requires a whole KST hour in YYYY-MM-DDTHH:00 format, without a timezone suffix")
    timestamp = tryparse(DateTime, text)
    isnothing(timestamp) && error("Invalid date or hour for --$flag: $text")
    timestamp
end

"Interpret the same date or datetime options in the direct and logged runners."
function resolve_run_period(options)
    hourly_window = haskey(options, "start-datetime") || haskey(options, "end-datetime")
    if hourly_window
        haskey(options, "start-datetime") && haskey(options, "end-datetime") ||
            error("Supply both --start-datetime and --end-datetime")
        !any(key -> haskey(options, key), ("start-date", "end-date", "days", "years")) ||
            error("Datetime options cannot be combined with date or day/year duration options")
        start_timestamp = parse_kst_hour(options["start-datetime"], "start-datetime")
        end_timestamp = parse_kst_hour(options["end-datetime"], "end-datetime")
    else
        start_date = Date(get(options, "start-date", "2015-01-01"))
        count(key -> haskey(options, key), ("days", "years", "end-date")) <= 1 ||
            error("Choose only one of --days, --years or --end-date")
        end_date = if haskey(options, "years")
            start_date + Year(parse(Int, options["years"]))
        elseif haskey(options, "end-date")
            Date(options["end-date"])
        else
            start_date + Day(parse(Int, get(options, "days", "1461")))
        end
        start_timestamp = DateTime(start_date)
        end_timestamp = DateTime(end_date)
    end
    end_timestamp > start_timestamp || error("End must follow start")
    calendar_dates = Date(start_timestamp):Day(1):Date(end_timestamp - Hour(1))
    duration_h = Dates.value(end_timestamp - start_timestamp) ÷ 3_600_000
    (;start_timestamp, end_timestamp, calendar_dates, duration_h, hourly_window)
end

function selected_hours(period, date)
    first_hour = date == first(period.calendar_dates) ? hour(period.start_timestamp) : 0
    stop_hour = date == Date(period.end_timestamp) ? hour(period.end_timestamp) : 24
    first_hour:stop_hour-1
end

function period_settings(period)
    settings = Dict{String,Any}("start_date" => string(first(period.calendar_dates)),
        "end_date_exclusive" => string(last(period.calendar_dates) + Day(1)),
        "duration_days" => length(period.calendar_dates))
    if period.hourly_window
        settings["start_datetime_kst"] = string(period.start_timestamp)
        settings["end_datetime_exclusive_kst"] = string(period.end_timestamp)
        settings["duration_h"] = period.duration_h
    end
    settings
end

"Julia sets its worker count at process startup, so relaunch rather than pretend to resize it."
function ensure_runtime(options, original_arguments)
    VERSION == v"1.12.7" || error("Use the pinned Julia 1.12.7 runtime; current Julia is $VERSION. The system Julia is not modified.")
    manifest_path = joinpath(MODEL_PROJECT_DIRECTORY, "Manifest.toml")
    bytes2hex(sha256(read(manifest_path))) == EXPECTED_MANIFEST_SHA256 ||
        error("The pinned Manifest.toml differs from the verified baseline; review the environment before running")
    requested_threads = get(options, "threads", "1")
    thread_count = requested_threads == "auto" ? Sys.CPU_THREADS : parse(Int, requested_threads)
    thread_count > 0 || error("--threads must be a positive integer or auto")
    expected_project = joinpath(MODEL_PROJECT_DIRECTORY, "Project.toml")
    needs_restart = Threads.nthreads() != thread_count || Base.active_project() != expected_project
    if needs_restart
        haskey(options, "internal-worker") && error("Could not activate requested project/thread count")
        # Cmd interpolation safely preserves spaces in CloudStorage paths.
        julia_executable = joinpath(Sys.BINDIR, Base.julia_exename())
        command = `$julia_executable --startup-file=no --project=$MODEL_PROJECT_DIRECTORY --threads=$thread_count $(@__FILE__) $original_arguments --internal-worker`
        run(command)
        return false
    end
    true
end

"Read supplied PPFD directly; no radiation-to-PAR or direct/diffuse coefficient is guessed."
function read_light_csv(path; period=nothing)
    records = Dict{DateTime,Tuple{Float64,Float64}}()
    open(path) do input
        header = HourlyWeatherInput.parse_csv_line(replace(readline(input), '\ufeff' => ""))
        length(unique(header)) == length(header) || error("Duplicate light CSV column names")
        required = ["timestamp_kst", "horizontal_ppfd", "diffuse_fraction"]
        all(name -> name in header, required) || error("Light CSV requires $(join(required, ", "))")
        for line in eachline(input)
            isempty(strip(line)) && continue
            fields = HourlyWeatherInput.parse_csv_line(line)
            length(fields) == length(header) || error("Light CSV has an inconsistent column count")
            record = Dict(zip(header, fields))
            timestamp = DateTime(replace(record["timestamp_kst"], ' ' => 'T'))
            minute(timestamp) == second(timestamp) == millisecond(timestamp) == 0 || error("Light timestamp must be a whole KST hour: $timestamp")
            if !isnothing(period) && !(period.start_timestamp <= timestamp < period.end_timestamp)
                continue
            end
            haskey(records, timestamp) && error("Duplicate light timestamp $timestamp")
            ppfd = parse(Float64, record["horizontal_ppfd"])
            diffuse = parse(Float64, record["diffuse_fraction"])
            isfinite(ppfd) && ppfd >= 0 || error("Invalid PPFD at $timestamp")
            isfinite(diffuse) && 0 <= diffuse <= 1 || error("Invalid diffuse fraction at $timestamp")
            records[timestamp] = (ppfd, diffuse)
        end
    end
    records
end

function main(arguments=ARGS; export_viewer::Bool=true, record_leaf_light_hourly::Bool=true, stop_after_days=nothing)
    options = parse_options(arguments)
    haskey(options, "help") && (print_usage(); return)
    ensure_runtime(options, arguments) || return
    if leaf_temperature_enabled(options) && !any(k -> haskey(options,k),
            ("no-frost","frost-mode","export-only"))
        options["frost-mode"]="history"
        options["frost-sparse"]="true"
    end
    if haskey(options,"frost-mode")
        include(joinpath(PIPELINE_DIRECTORY,"weather_input.jl"))
        include(joinpath(PIPELINE_DIRECTORY,"../frost/organ_frost.jl"))
        include(joinpath(PIPELINE_DIRECTORY,"../frost/frost_input.jl"))
        if haskey(options,"frost-replay")
            prepare_result_writer()
            receipt=Base.invokelatest(() -> FrostInput.replay(options))
            result = abspath(options["output"])
            export_result_database(result,options;viewer=export_viewer,status="FROST_EXPOSURE_REPLAY")
            finish_result_storage(result,result,options;viewer=export_viewer)
            return receipt
        end
    end
    include(joinpath(PIPELINE_DIRECTORY, "../viewer/viewer.jl"))
    if haskey(options, "export-only")
        haskey(options, "new-shoot-axial-fraction") &&
            error("--new-shoot-axial-fraction requires a simulation; --export-only uses saved geometry")
        haskey(options, "output") || error("--export-only requires a NEW --output directory")
        output_directory = abspath(options["output"])
        ispath(output_directory) && error("Export output already exists: $output_directory")
        source_run = abspath(options["export-only"])
        database=isdir(source_run) ? joinpath(source_run,"results.sqlite") : source_run
        if isfile(database) && !haskey(options,"fruit-cracking-csv")
            prepare_result_writer()
            Base.invokelatest(() -> CitrusResults.from_database(database, output_directory))
            return
        end
        isdir(joinpath(source_run,"work")) && (source_run=joinpath(source_run,"work"))
        isfile(joinpath(source_run, "run_receipt.toml")) || error("Export requires a completed run with run_receipt.toml")
        Base.invokelatest(() -> CitrusInteractiveViewer.generate_viewer(output_directory;
            run_dir=source_run, title="CitrusFSPM", preview_label="Saved simulation",
            fruit_cracking_csv=get(options,"fruit-cracking-csv",nothing)))
        println("Interactive viewer: ", joinpath(output_directory, "index.html"))
        return
    end
    isdefined(@__MODULE__,:HourlyWeatherInput) || include(joinpath(PIPELINE_DIRECTORY, "weather_input.jl"))
    include(joinpath(PIPELINE_DIRECTORY, "../lighting/hemisphere_light.jl"))
    resolve_modules(options)["modules"]["whole_tree_light"] &&
        include(joinpath(PIPELINE_DIRECTORY, "../lighting/whole_tree_light.jl"))
    include(joinpath(PIPELINE_DIRECTORY, "../lighting/radiation_input.jl"))
    include(joinpath(PIPELINE_DIRECTORY, "../lighting/gpu_light.jl"))
    include(joinpath(PIPELINE_DIRECTORY, "progress_reporter.jl"))
    if haskey(options,"soil-type")
        include(joinpath(PIPELINE_DIRECTORY, "../soil/root_zone.jl"))
        include(joinpath(PIPELINE_DIRECTORY, "soil_water_input.jl"))
    end
    if leaf_temperature_enabled(options)
        include(joinpath(PIPELINE_DIRECTORY, "../thermal/leaf_temperature_inputs.jl"))
    end
    fruit_temperature_enabled(options) && include(joinpath(PIPELINE_DIRECTORY, "../thermal/fruit_weather_input.jl"))
    haskey(options,"check-inputs") || prepare_result_writer()
    Base.invokelatest(run_configured_simulation, options; export_viewer, record_leaf_light_hourly, stop_after_days)
end

"Resolve dates, inspect all source data, and only then create a new run directory."
function run_configured_simulation(options; export_viewer::Bool=true, record_leaf_light_hourly::Bool=true, stop_after_days=nothing)
    period = resolve_run_period(options)
    progress = haskey(options, "check-inputs") ? nothing : CitrusRunProgress.RunProgress(period.duration_h)
    isnothing(progress) || CitrusRunProgress.report!(progress, "Reading weather inputs", 0, period.start_timestamp;
        force=true, estimate=false)
    new_shoot_axial_fraction = resolve_new_shoot_axial_fraction(options)
    flowering_profile = resolve_flowering_profile(options)
    weather_path = resolve_simulation_weather_path(options)
    isfile(weather_path) || error("Weather file is missing: $weather_path. See data/README.md for inputs, "
        * "or pass --weather data/samples/namwon_2015-01-01_48h.csv --days 2 for a smoke run.")
    weather = HourlyWeatherInput.read_hourly_weather(weather_path; calendar_dates=period.calendar_dates)
    HourlyWeatherInput.validate_weather_period(weather, first(period.calendar_dates), length(period.calendar_dates))
    soil_water_potential = if haskey(options, "soil-water-potential")
        HourlyWeatherInput.read_soil_water_potential(options["soil-water-potential"],
            period.start_timestamp, period.end_timestamp)
    else
        nothing
    end
    root_zone=if haskey(options,"soil-type")
        SoilWaterInput.read_root_zone_inputs(weather,period,resolve_soil_profile_path(options),
            get(SOIL_PROFILE_IDS,options["soil-type"],options["soil-type"]);irrigation_path=get(options,"irrigation",nothing),
            refill_fraction=haskey(options,"irrigation-fc") ? parse(Float64,options["irrigation-fc"]) : nothing)
    else
        nothing
    end
    latitude_deg = parse(Float64, get(options, "latitude", "33.276944444444446"))
    longitude_deg = parse(Float64, get(options, "longitude", "126.70416666666667"))
    isfinite(latitude_deg) && -90 <= latitude_deg <= 90 || error("Invalid latitude")
    isfinite(longitude_deg) && -180 <= longitude_deg <= 180 || error("Invalid longitude")
    temperature_option = get(options, "minimum-temperature", "raw")
    temperature_option in ("raw", "13") || error("Use raw or the previously approved 13 C facility scenario; new physiological conditions need review")
    minimum_temperature_C = temperature_option == "raw" ? nothing : 13.
    fruit_pressure_model = get(options, "fruit-saturation-pressure", "ashrae_hyland_wexler")
    water_model=get(options,"fruit-water-model","elastic")
    water_model in ("elastic","fishman") || error("--fruit-water-model must be elastic or fishman")
    active_clock=get(options,"fruit-active-clock","fishman")
    active_clock in ("fishman","s2_raw","s2_miyagawa") || error("Unsupported --fruit-active-clock")
    if haskey(options,"fruit-clock-scale")
        active_clock == "s2_miyagawa" || error("--fruit-clock-scale requires --fruit-active-clock s2_miyagawa")
        scale=parse(Float64,options["fruit-clock-scale"])
        isfinite(scale) && scale>=0 || error("--fruit-clock-scale requires a finite nonnegative value")
    end
    fruit_pressure_model in ("ashrae_hyland_wexler", "fishman_1998") ||
        error("--fruit-saturation-pressure must be ashrae_hyland_wexler or fishman_1998")
    parallel_light = parse(Bool, get(options, "parallel-light", "true"))
    requested_backend = get(options, "light-backend", "auto")
    gpu_workgroup_size = resolve_gpu_workgroup_size(options)
    ray_count = parse(Int, get(options, "rays", "2000"))
    sky_zenith_bands = parse(Int, get(options, "sky-zenith-bands", "4"))
    sky_azimuth_sectors = parse(Int, get(options, "sky-azimuth-sectors", "12"))
    ray_count > 0 && sky_zenith_bands > 0 && sky_azimuth_sectors > 0 || error("Ray/sky dimensions must be positive")
    sky_model = Symbol(get(options, "sky-model", "uniform_radiance"))
    sky_model in (:uniform_radiance, :standard_overcast) || error("Unsupported sky model")
    peak_ppfd = parse(Float64, get(options, "peak-ppfd", "1000"))
    isfinite(peak_ppfd) && peak_ppfd >= 0 || error("Peak PPFD must be finite and nonnegative")
    light_records = haskey(options, "light-csv") ? read_light_csv(abspath(options["light-csv"]); period) : nothing
    light_source = haskey(options, "light-csv") ? "csv" : get(options, "light-source", "weather-par")
    light_source in ("csv", "weather-par", "synthetic") || error("Unsupported light source")
    if light_source == "synthetic" && !haskey(options, "diffuse-fraction")
        error("Supply --diffuse-fraction explicitly. Temperature and humidity cannot determine it.")
    end
    diffuse_fraction = parse(Float64, get(options, "diffuse-fraction", "0"))
    0 <= diffuse_fraction <= 1 || error("Diffuse fraction must be between 0 and 1")
    conversion = HourlyRadiationInput.inherited_photon_conversion(joinpath(REPOSITORY_DIRECTORY, "config/spectral_inputs.toml"))
    light_days = Dict{Date,Any}()
    for date in period.calendar_dates
        hours = selected_hours(period, date)
        if light_source == "weather-par"
            light_days[date] = HourlyRadiationInput.radiation_for_day(weather, date, conversion, HemisphereLight.solar_position;
                latitude_deg, longitude_deg, timezone_hours=9., hours)
            continue
        elseif light_source == "synthetic"
            ppfd = HemisphereLight.synthetic_daily_ppfd(date; latitude_deg, longitude_deg,
                timezone_hours=9., peak_horizontal_ppfd=peak_ppfd)
            fractions = fill(diffuse_fraction, 24)
        else
            ppfd = zeros(24)
            fractions = zeros(24)
            for hour in hours
                timestamp = DateTime(date) + Hour(hour)
                haskey(light_records, timestamp) || error("Light CSV is missing $timestamp KST")
                ppfd[hour+1], fractions[hour+1] = light_records[timestamp]
            end
        end
        sample_hours = light_source == "synthetic" ? collect(0.:23.) : collect(0.5:1.:23.5)
        for hour in hours
            sun = HemisphereLight.solar_position(date,sample_hours[hour+1];latitude_deg,longitude_deg,timezone_hours=9.)
            ppfd[hour+1] * (1-fractions[hour+1]) > 0 && !sun.above_horizon &&
                error("Positive direct PPFD below the horizon on $date hour $hour; verify light CSV interval/time alignment")
        end
        light_days[date] = (horizontal_ppfd=ppfd, diffuse_fraction=fractions, solar_sample_hours=sample_hours)
    end
    thermal_enabled = leaf_temperature_enabled(options)
    thermal_date = haskey(options, "leaf-temperature-date") ? Date(options["leaf-temperature-date"]) : nothing
    thermal_last = haskey(options, "leaf-temperature-end-date") ? Date(options["leaf-temperature-end-date"]) : thermal_date
    if !isnothing(thermal_date)
        (thermal_date <= thermal_last && thermal_date in period.calendar_dates && thermal_last in period.calendar_dates) ||
            error("The leaf-temperature interval must be ordered and within the crop simulation")
    end
    thermal_paths = thermal_enabled ? resolve_thermal_input_paths(options,weather.source_path,weather.source_sha256) : nothing
    thermal_inputs = if thermal_enabled
        isnothing(thermal_paths.thermal_weather) && error("Supply a site-matched --thermal-weather or --fruit-weather file for leaf wind and longwave")
        for path in values(thermal_paths)
            isfile(path) || error("Leaf-temperature input is missing: $path. See data/README.md.")
        end
        first_thermal = isnothing(thermal_date) ? period.start_timestamp : max(period.start_timestamp, DateTime(thermal_date))
        end_thermal = isnothing(thermal_date) ? period.end_timestamp : min(period.end_timestamp, DateTime(thermal_last) + Day(1))
        timestamps = first_thermal:Hour(1):end_thermal-Hour(1)
        LeafTemperatureInputs.read_inputs(thermal_paths.thermal_weather, thermal_paths.spectrum, thermal_paths.optics,
            weather, timestamps; latitude_deg, longitude_deg)
    else
        nothing
    end
    fruit_weather = fruit_temperature_enabled(options) ?
        resolve_fruit_weather_path(options,weather.source_path,weather.source_sha256) : nothing
    fruit_hours = if fruit_temperature_enabled(options)
        !isnothing(fruit_weather) && isfile(fruit_weather) ||
            error("The default per-fruit heat balance needs matching radiation and wind. Supply --fruit-weather PATH or an adjacent canopy_fruit_weather.csv.")
        FruitWeatherInput.read_weather(fruit_weather;period)
    end
    ray_count < sky_zenith_bands * sky_azimuth_sectors &&
        error("Diffuse tracing needs at least one ray per sky patch; increase --rays or reduce sky subdivisions")
    checkpoint_days = parse(Int, get(options, "checkpoint-days", "30"))
    checkpoint_days > 0 || error("--checkpoint-days must be positive")
    isnothing(progress) || CitrusRunProgress.report!(progress, "Checking light backend", 0, period.start_timestamp;
        force=true, estimate=false)
    gpu_tracer, backend_information = CitrusGPULight.resolve_light_backend(requested_backend; gpu_workgroup_size)
    if haskey(backend_information, "light_backend_fallback_reason")
        println(stderr, "Light backend auto selected CPU. ", backend_information["light_backend_fallback_reason"])
    else
        println(stderr, "Light backend: ", backend_information["light_backend_selected"])
    end
    runtime_options = merge(period_settings(period), backend_information, Dict{String,Any}(
        "weather_csv" => weather.source_path, "weather_sha256" => weather.source_sha256,
        "leaf_temperature_enabled" => thermal_enabled, "fruit_thermal_coupling" => !isnothing(fruit_hours),
        "latitude_deg" => latitude_deg, "longitude_deg" => longitude_deg, "timezone_hours" => 9.,
        "temperature_policy" => isnothing(minimum_temperature_C) ? "raw hourly CSV" :
            "explicit facility minimum 13 C; observed RH retained; not a greenhouse humidity or energy model",
        "fruit_saturation_pressure_model" => fruit_pressure_model,
        "fruit_water_model" => water_model,
        "fruit_respiration_model" => "P084_nonnegative_growth",
        "fruit_low_temperature_physiology" =>
            "Existing provisional fruit coefficients applied at the input temperature. Low-temperature fruit physiology is uncalibrated.",
        "minimum_temperature_C" => temperature_option, "julia_threads" => Threads.nthreads(),
        "light_gpu_workgroup_size_requested" => gpu_workgroup_size,
        "parallel_wavelength_bands_requested" => parallel_light,
        "parallel_wavelength_bands" => parallel_light && isnothing(gpu_tracer), "ray_count_per_component_per_band" => ray_count,
        "sky_zenith_bands" => sky_zenith_bands, "sky_azimuth_sectors" => sky_azimuth_sectors,
        "sky_model" => string(sky_model), "diffuse_fraction" => light_source == "synthetic" ? diffuse_fraction : "hourly values from source; see forcing.csv",
        "light_source" => light_source == "weather-par" ? "NASA POWER hourly PAR energy; inferred photon flux under inherited spectrum" :
            light_source == "synthetic" ? "SYNTHETIC solar-positive hourly profile; not measured irradiance" : abspath(options["light-csv"]),
        "par_energy_to_photons_umol_per_J" => conversion.micromoles_per_joule,
        "par_spectrum_provenance" => conversion.provenance,
        "solar_direction_time" => light_source == "weather-par" ? "mean sunlit minute time within source hour; source energy unchanged" : "explicit hourly sample",
        "synthetic_peak_horizontal_ppfd" => peak_ppfd,
        "new_shoot_axial_fraction" => new_shoot_axial_fraction,
        "new_shoot_axial_role" => new_shoot_axial_fraction == 1 ? "baseline geometry" :
            "experimental paid-wood geometry; earlier radial partition; no additional NSC withdrawal or new cambial kinetics",
        "fruit_surface_equation_changed" => fruit_pressure_model != "fishman_1998"))
    runtime_options["flowering_profile"] = flowering_profile
    chosen_modules = resolve_modules(options)
    println(stderr, describe_modules(chosen_modules))
    runtime_options["modules"] = chosen_modules["modules"]
    chosen_modules["modules"]["curved_leaves"] && (runtime_options["leaf_shape"] = chosen_modules["curved_leaves"]["shape"])
    chosen_modules["modules"]["whole_tree_light"] && (runtime_options["soil_surface"] = chosen_modules["whole_tree_light"]["soil_surface"])
    haskey(options,"reserve-trunk-maintenance") && (runtime_options["reserve_trunk_maintenance"]=true)
    haskey(options,"par-forcing-description") && (runtime_options["light_source"]=options["par-forcing-description"])
    if !isnothing(light_records)
        runtime_options["light_csv_sha256"] = bytes2hex(sha256(read(options["light-csv"])))
    end
    if !isnothing(soil_water_potential)
        runtime_options["soil_water_potential_csv"] = soil_water_potential.source_path
        runtime_options["soil_water_potential_sha256"] = soil_water_potential.source_sha256
        runtime_options["soil_water_potential_policy"] = "Prescribed hourly root-zone boundary in MPa"
    end
    active_clock=="fishman" || (runtime_options["fruit_active_clock"]=active_clock)
    if haskey(options,"fruit-clock-scale")
        runtime_options["fruit_clock_scale"]=scale
    end
    if haskey(options, "fruit-vmax")
        vmax = parse(Float64, options["fruit-vmax"])
        isfinite(vmax) && vmax >= 0 || error("--fruit-vmax requires a finite nonnegative rate")
        runtime_options["fruit_vmax_g_gDW_h"] = vmax
    end
    runtime_options["record_fruit_water_hourly"] = true
    if !isnothing(root_zone)
        runtime_options["soil_type"]=options["soil-type"]
        runtime_options["soil_profile_toml"]=root_zone.profile_path
        runtime_options["soil_profile_sha256"]=root_zone.profile_sha256
        runtime_options["soil_water_potential_policy"]="Dynamic root-zone water balance from precipitation and scheduled irrigation"
        if !isnothing(root_zone.refill_fraction)
            runtime_options["irrigation_fc_fraction"]=root_zone.refill_fraction
            runtime_options["irrigation_fc_hour_kst"]=6
            runtime_options["soil_water_potential_policy"]="Hourly rain with a 06:00 field-capacity deficit refill"
        end
        if !isnothing(root_zone.schedule)
            runtime_options["irrigation_csv"]=root_zone.schedule.path
            runtime_options["irrigation_sha256"]=root_zone.schedule.sha256
        end
    end
    if thermal_enabled
        merge!(runtime_options, thermal_inputs.metadata)
        runtime_options["thermal_weather_csv"] = thermal_paths.thermal_weather
        isnothing(thermal_date) || (runtime_options["leaf_temperature_date_kst"] = string(thermal_date))
        haskey(options, "leaf-temperature-end-date") && (runtime_options["leaf_temperature_end_date_kst"] = string(thermal_last))
    end
    if !isnothing(fruit_weather)
        runtime_options["fruit_weather_csv"]=fruit_weather
        runtime_options["fruit_weather_sha256"]=bytes2hex(open(sha256,fruit_weather))
        if haskey(options,"fruit-map-date")
            Date(options["fruit-map-date"]) in period.calendar_dates || error("Fruit map date must fall within the simulation")
            runtime_options["fruit_map_date"]=options["fruit-map-date"]
        end
    end
    runtime_options["leaf_temperature_scope"] = !thermal_enabled ? "disabled" : isnothing(thermal_date) ? "all simulated hours" : "specified date interval"
    frost_driver = nothing
    if haskey(options,"frost-mode")
        frost_driver = FrostInput.configure(options,weather.source_path,period.start_timestamp,
            period.end_timestamp,minimum_temperature_C)
        runtime_options["frost_mode"]=frost_driver.mode
        runtime_options["frost_seed"]=frost_driver.seed
        runtime_options["frost_leaf_response_lower_C"]=-12.0
        runtime_options["frost_organ_log"]="all accepted hours"
        runtime_options["frost_warm_hour_solver_shortcut"]=frost_driver.sparse
        runtime_options["frost_shoot_bud_temperature_fallback"]="air_temperature_proxy"
        runtime_options["frost_input_hashes"] = Dict(basename(p)=>FrostInput.filehash(p) for p in frost_driver.paths)
    end
    if haskey(options, "check-inputs")
        TOML.print(stdout, runtime_options; sorted=true)
        println("\nInput coverage verified; no simulation was run.")
        return
    end
    CitrusRunProgress.select_gpu!(progress, backend_information["light_backend_selected"])
    CitrusRunProgress.report!(progress, "Loading crop model", 0, period.start_timestamp;
        force=true, estimate=false)
    include(joinpath(PIPELINE_DIRECTORY, "../simulation/run_phase1.jl"))
    if !isnothing(frost_driver)
        include(joinpath(PIPELINE_DIRECTORY,"../frost/frost_crop.jl"))
    end
    if thermal_enabled
        include(joinpath(PIPELINE_DIRECTORY, "../thermal/leaf_temperature_runtime.jl"))
    end
    Base.invokelatest(execute_pipeline, options, period, runtime_options, weather, light_days, minimum_temperature_C;
        gpu_tracer, progress, thermal_inputs, thermal_paths, fruit_hours, fruit_weather, soil_water_potential, root_zone,frost_driver,
        export_viewer, record_leaf_light_hourly, stop_after_days)
end

"Connect input adapters to the existing crop loop and generate HTML after success."
function execute_pipeline(options, period, runtime_options, weather, light_days, minimum_temperature_C;
        frost_driver=nothing,
        gpu_tracer=nothing, progress=CitrusRunProgress.RunProgress(period.duration_h),
        thermal_inputs=nothing, thermal_paths=nothing, fruit_hours=nothing, fruit_weather=nothing, soil_water_potential=nothing, root_zone=nothing,
        export_viewer::Bool=true, record_leaf_light_hourly::Bool=true, stop_after_days=nothing)
    result_directory = abspath(get(options, "output", joinpath(REPOSITORY_DIRECTORY, "runs",
        "interactive_" * Dates.format(now(), "yyyymmdd_HHMMSS"))))
    resume = haskey(options, "resume")
    resume ? isdir(result_directory) || error("Resume requires the existing output directory") :
        !ispath(result_directory) || error("Use a new output directory")
    # Named study runners consume the native stream and checkpoint paths directly.
    flat = haskey(options,"native-layout") || !export_viewer
    if resume
        flat = !isdir(joinpath(result_directory,"work","checkpoints"))
    end
    output_directory = flat ? result_directory : joinpath(result_directory,"work")
    effective_settings = deepcopy(SETTINGS)
    window_start = get(runtime_options, "start_datetime_kst", runtime_options["start_date"])
    window_end = get(runtime_options, "end_datetime_exclusive_kst", runtime_options["end_date_exclusive"])
    effective_settings["scope"] = "Configured period " * window_start * " to " *
        window_end * "; " * runtime_options["temperature_policy"] *
        "; hemisphere radiation from " * runtime_options["light_source"] *
        "; backend " * get(runtime_options, "light_backend_selected", "cpu")
    effective_settings["decision"] = "P076/P077/P080/P083/P084 crop model with configured weather and hemisphere light"
    thermal_enabled = !isnothing(thermal_inputs)
    thermal_date = haskey(runtime_options, "leaf_temperature_date_kst") ? Date(runtime_options["leaf_temperature_date_kst"]) : nothing
    thermal_last = haskey(runtime_options, "leaf_temperature_end_date_kst") ? Date(runtime_options["leaf_temperature_end_date_kst"]) : thermal_date
    if thermal_enabled
        effective_settings["decision"] *= "; P081 coupled leaf temperature and non-PAR reconciliation"
        effective_settings["leaf_temperature_enabled"] = true
        isnothing(thermal_date) || (effective_settings["leaf_temperature_date_kst"] = string(thermal_date))
        haskey(runtime_options, "leaf_temperature_end_date_kst") &&
            (effective_settings["leaf_temperature_end_date_kst"] = runtime_options["leaf_temperature_end_date_kst"])
    end
    effective_settings["new_shoot_axial_fraction"] = runtime_options["new_shoot_axial_fraction"]
    effective_settings["reproduction"]["flowering_profile"] = runtime_options["flowering_profile"]
    effective_settings["reproduction"]["fruit_water_model"] = runtime_options["fruit_water_model"]
    effective_settings["modules"] = runtime_options["modules"]
    haskey(runtime_options,"leaf_shape") && (effective_settings["curved_leaves"]["shape"] = runtime_options["leaf_shape"])
    haskey(runtime_options,"soil_surface") && (effective_settings["whole_tree_light"]["soil_surface"] = runtime_options["soil_surface"])
    if get(runtime_options,"reserve_trunk_maintenance",false)
        effective_settings["reproduction"]["reserve_trunk_maintenance"]=true
    end
    effective_settings["environment"]["fruit_saturation_pressure_model"] =
        runtime_options["fruit_saturation_pressure_model"]
    if haskey(runtime_options,"fruit_active_clock")
        effective_settings["environment"]["fruit_active_clock"]=runtime_options["fruit_active_clock"]
    end
    if haskey(runtime_options,"fruit_clock_scale")
        effective_settings["environment"]["fruit_clock_scale"]=runtime_options["fruit_clock_scale"]
    end
    if haskey(runtime_options, "fruit_vmax_g_gDW_h")
        effective_settings["reproduction"]["vmax_g_gDW_h"] = runtime_options["fruit_vmax_g_gDW_h"]
    end
    for unused_key in ("diurnal_temperature_amplitude_C", "relative_humidity_min", "relative_humidity_max", "peak_horizontal_ppfd")
        delete!(effective_settings["environment"], unused_key)
    end
    effective_settings["environment"]["weather_csv"] = weather.source_path
    soil_water_potential_driver = if isnothing(soil_water_potential)
        nothing
    else
        environment = effective_settings["environment"]
        delete!(environment, "soil_psi_mpa")
        environment["soil_water_potential_csv"] = soil_water_potential.source_path
        timestamp -> soil_water_potential.records[timestamp]
    end
    if !isnothing(root_zone)
        effective_settings["environment"]["soil_profile_toml"]=root_zone.profile_path
        delete!(effective_settings["environment"],"soil_psi_mpa")
    end
    if isnothing(minimum_temperature_C)
        delete!(effective_settings["environment"], "environmental_minimum_C")
    else
        effective_settings["environment"]["environmental_minimum_C"] = minimum_temperature_C
    end
    effective_settings["environment"]["sky"] = "Hemisphere patches plus coordinate/date-dependent Sun"
    climate_driver = (date, configuration) -> HourlyWeatherInput.weather_for_day(weather, date; minimum_temperature_C)
    traced_days = 0
    trace_seconds = 0.
    latitude_deg = runtime_options["latitude_deg"]
    longitude_deg = runtime_options["longitude_deg"]
    sky_patches = (runtime_options["sky_zenith_bands"], runtime_options["sky_azimuth_sectors"])
    sky_model = Symbol(runtime_options["sky_model"])
    function trace_driver(geometry, optics, rays, day_index, date; tree_scene=nothing)
        started_ns = time_ns()
        hours = selected_hours(period, date)
        first_timestamp = DateTime(date) + Hour(first(hours))
        accepted_hours = Dates.value(first_timestamp - period.start_timestamp) ÷ 3_600_000
        on_trace_hour(hour) = CitrusRunProgress.report!(progress, "Tracing light", accepted_hours,
            DateTime(date) + Hour(hour))
        par_energy_by_hour = Dict{Int,Dict{Int,Float64}}()
        fruit_par_by_hour = Dict{Int,Dict{Int,Vector{Float64}}}()
        on_par_trace = thermal_enabled && (isnothing(thermal_date) || thermal_date <= date <= thermal_last) ?
            function (hour, result)
                par_energy_by_hour[hour] = LeafTemperatureRuntime.absorbed_par_energy_by_leaf(result)
                isnothing(tree_scene) || (fruit_par_by_hour[hour] = WholeTreeLight.fruit_energy(tree_scene, result.bands))
            end : nothing
        light = HemisphereLight.trace_day_hemisphere(C, geometry, optics, rays, day_index, date;
            latitude_deg, longitude_deg, timezone_hours=9., sky_patches, sky_model,
            parallel_bands=runtime_options["parallel_wavelength_bands"],
            horizontal_ppfd_by_hour=light_days[date].horizontal_ppfd,
            diffuse_fraction=light_days[date].diffuse_fraction,
            solar_sample_hour_by_hour=light_days[date].solar_sample_hours,
            hours, on_trace_hour, on_par_trace,
            forcing_provenance=runtime_options["light_source"], gpu_tracer, tree_scene)
        trace_seconds += Float64(time_ns() - started_ns) / 1e9
        traced_days += 1
        isnothing(tree_scene) || return (light..., par_energy_by_hour, fruit_par_by_hour)
        thermal_enabled ? (light..., par_energy_by_hour) : light
    end
    function prepare_thermal_hour(geometry, par_energy, state, forcing, parameters, timestamp; nir_energy=nothing)
        CitrusRunProgress.report!(progress, "Solving leaf temperature", state.time_h, timestamp)
        LeafTemperatureRuntime.prepare_hour(thermal_inputs, geometry, par_energy, state, forcing,
            parameters, timestamp; latitude_deg, longitude_deg, sky_patches, sky_model,
            rays=runtime_options["ray_count_per_component_per_band"], gpu_tracer, nir_energy)
    end
    # Optional module whole_tree_light: branches, fruit and soil in the traced scene.
    tree_config = module_settings(effective_settings, "whole_tree_light")
    whole_tree_driver = if isnothing(tree_config)
        nothing
    else
        reflectance = WholeTreeLight.surface_reflectance(tree_config;
            fruit=TOML.parsefile(CanopyFruit.MATERIAL)["shortwave_reflectance"])
        runtime_options["whole_tree_light_reflectance"] = Dict(string(surface) => Dict("par" => r.par, "nir" => r.nir)
            for (surface, r) in pairs(reflectance))
        (scene=(geometry, fruits, positions) -> WholeTreeLight.tree_scene(geometry,
                [(id=f.id, centre=positions[f.id], radius_m=CanopyFruit.radius_m(f)) for f in fruits], tree_config, reflectance),
         nir=(geometry, scene, timestamp) -> LeafTemperatureRuntime.whole_tree_nir(thermal_inputs, geometry, scene,
                WholeTreeLight.fruit_energy, timestamp; latitude_deg, longitude_deg, sky_patches, sky_model,
                rays=runtime_options["ray_count_per_component_per_band"], gpu_tracer))
    end
    leaf_temperature_driver = thermal_enabled ?
        (prepare=prepare_thermal_hour, accepted_rows=LeafTemperatureRuntime.accepted_leaf_rows,
         leaf_columns=LeafTemperatureRuntime.LEAF_OUTPUT_FIELDS,
         radiation_columns=LeafTemperatureRuntime.RADIATION_OUTPUT_FIELDS) : nothing
    hourly_light_driver = (hours, hour, leaf_ids) -> Dict(id => get(hours[hour], id, 0.) for id in leaf_ids)
    source_paths = [joinpath(REPOSITORY_DIRECTORY, path) for path in (
        "src/viewer/canopy.html.in", "src/viewer/frost_panel.html.in", "src/viewer/sections.html.in",
        "src/viewer/assets/sections.js", "src/viewer/assets/frost_viewer.js", "src/viewer/assets/three-r180.bundle.js",
        "src/viewer/assets/THREE_LICENSE.txt", "src/viewer/assets/viewer.js",
        "src/viewer/assets/playback_clock.js", "src/viewer/assets/citrus_materials.js",
        "src/viewer/assets/solar_view.js", "src/viewer/assets/peel_appearance.js",
        "src/viewer/assets/fruit_explorer.js")]
    push!(source_paths, weather.source_path)
    isnothing(soil_water_potential) || push!(source_paths, soil_water_potential.source_path)
    if !isnothing(root_zone)
        push!(source_paths,joinpath(PIPELINE_DIRECTORY, "soil_water_input.jl"),root_zone.profile_path)
        isnothing(root_zone.schedule) || push!(source_paths,root_zone.schedule.path)
    end
    haskey(options, "light-csv") && push!(source_paths, abspath(options["light-csv"]))
    if thermal_enabled
        append!(source_paths, LeafTemperatureRuntime.source_paths())
        append!(source_paths, values(thermal_paths))
    end
    fruit_climate=if isnothing(fruit_hours)
        nothing
    else
        append!(source_paths,[fruit_weather,joinpath(PIPELINE_DIRECTORY,"../thermal/fruit_weather_input.jl"),
            CanopyFruit.MATERIAL,CanopyFruit.PEEL])
        maps=haskey(options,"fruit-map-date") ? Date(options["fruit-map-date"]) : nothing
        solar(t)=HemisphereLight.solar_position(Date(t),light_days[Date(t)].solar_sample_hours[hour(t)+1];
            latitude_deg=runtime_options["latitude_deg"],longitude_deg=runtime_options["longitude_deg"],
            timezone_hours=9.).sun_direction
        CanopyFruit.driver(fruit_hours;solar,detail_date=maps)
    end
    runtime_options["fruit_rind_adaptation_hours"]=[24.,48.,72.]
    runtime_options["fruit_rind_strain_threshold"]=0.10
    # The crop loop creates the output directory only after all input validation.
    failure_path = joinpath(output_directory, "failure.txt")
    previous_failure_mtime = isfile(failure_path) ? stat(failure_path).mtime : -Inf
    function report_model_progress(stage, accepted_hours, weather_time)
        CitrusRunProgress.report!(progress, stage, accepted_hours, weather_time;
            reset_rate=stage == "Running crop simulation")
    end
    receipt = try
        run_phase1(output_directory; days=runtime_options["duration_days"], nrays=runtime_options["ray_count_per_component_per_band"],
            start_date=first(period.calendar_dates), start_hour=hour(period.start_timestamp), end_hour=hour(period.end_timestamp),
            hourly_window=period.hourly_window, settings=effective_settings, climate_driver, trace_driver,
            hourly_light_driver, runtime_metadata=runtime_options, additional_source_paths=source_paths,
            progress_callback=report_model_progress, leaf_temperature_driver, whole_tree_driver, soil_water_potential_driver,
            fruit_climate,record_fruit_water=true,root_zone,record_leaf_light_hourly,frost_driver,
            checkpoint_every_days=parse(Int, get(options, "checkpoint-days", "30")), resume,stop_after_days)
    catch simulation_error
        if isfile(failure_path) && stat(failure_path).mtime > previous_failure_mtime &&
                isfile(joinpath(output_directory,"clock_hourly.csv"))
            try
                export_result_database(output_directory,options;destination=result_directory,viewer=export_viewer,status="STOPPED_WITH_ERROR")
            catch export_error
                println(stderr,"Accepted-hour database export failed: ",sprint(showerror,export_error))
            end
        end
        rethrow(simulation_error)
    end
    if get(receipt,"status","")=="WHOLE_ROOT_SYSTEM_DEAD"
        export_result_database(output_directory,options;destination=result_directory,viewer=export_viewer,status="WHOLE_ROOT_SYSTEM_DEAD")
        println("Whole root system lost at ",receipt["time_kst"],". See frost_terminal.toml.")
        return receipt
    end
    if get(receipt,"status","")=="STOPPED_AT_ACCEPTED_CHECKPOINT"
        export_result_database(output_directory,options;destination=result_directory,viewer=export_viewer,status="STOPPED_AT_ACCEPTED_CHECKPOINT")
        println("Saved accepted checkpoint at day ",receipt["completed_days"])
        return receipt
    end
    CitrusRunProgress.report!(progress, export_viewer ? "Exporting results and viewer" : "Exporting results",
        period.duration_h, period.end_timestamp;
        force=true, estimate=false)
    open(joinpath(output_directory, "light_timing.toml"), "w") do timing
        TOML.print(timing, Dict("selected_backend"=>runtime_options["light_backend_selected"],
            "trace_days"=>traced_days, "trace_elapsed_seconds"=>trace_seconds,
            "scope"=>"current invocation; includes CPU preparation, transfers, trace, and observable readback; excludes model updates, CSV writes, export, and startup probe"))
    end
    write_forcing_csv(joinpath(output_directory, "forcing.csv"), weather, light_days, period,
        runtime_options, minimum_temperature_C; soil_water_potential_driver,root_zone)
    export_result_database(output_directory,options;destination=result_directory,viewer=export_viewer)
    finish_result_storage(output_directory,result_directory,options;viewer=export_viewer)
    CitrusRunProgress.report!(progress, "Complete", period.duration_h, period.end_timestamp;
        force=true, estimate=false)
    println("Complete: ", joinpath(result_directory,"results.sqlite"))
    export_viewer && println("Viewer: ", joinpath(result_directory,"viewer","index.html"))
    receipt
end

"Save raw and applied weather side by side with the exact lighting inputs."
function write_forcing_csv(path, weather, light_days, period, runtime_options, minimum_temperature_C;
        soil_water_potential_driver=nothing,root_zone=nothing)
    # A feedback treatment's applied depths are known after integration.
    realized = haskey(runtime_options,"irrigation_fc_fraction") ?
        SoilWaterInput.realized_irrigation(joinpath(dirname(path),"soil_water_hourly.csv")) : nothing
    open(path, "w") do output
        columns = "timestamp_kst,air_temperature_C,relative_humidity_percent,raw_air_temperature_C,latitude_deg,longitude_deg,horizontal_ppfd,diffuse_fraction,solar_elevation_deg,solar_azimuth_deg,solar_sample_hour"
        isnothing(soil_water_potential_driver) || (columns *= ",soil_psi_mpa")
        isnothing(root_zone) || (columns *= ",precipitation_mm,irrigation_mm")
        println(output, columns)
        for date in sort!(collect(keys(light_days)))
            climate = HourlyWeatherInput.weather_for_day(weather, date; minimum_temperature_C)
            for hour in selected_hours(period, date)
                sun = HemisphereLight.solar_position(date, light_days[date].solar_sample_hours[hour+1]; latitude_deg=runtime_options["latitude_deg"],
                    longitude_deg=runtime_options["longitude_deg"], timezone_hours=9.)
                timestamp = DateTime(date) + Hour(hour)
                values = (timestamp, climate.hourly_C[hour + 1],
                    100climate.hourly_rh[hour + 1], climate.outdoor_hourly_C[hour + 1],
                    runtime_options["latitude_deg"], runtime_options["longitude_deg"],
                    light_days[date].horizontal_ppfd[hour + 1], light_days[date].diffuse_fraction[hour + 1],
                    sun.elevation_deg, sun.azimuth_deg, light_days[date].solar_sample_hours[hour+1])
                if !isnothing(soil_water_potential_driver)
                    values = (values..., soil_water_potential_driver(timestamp))
                end
                if !isnothing(root_zone)
                    water=root_zone.hours[timestamp]
                    applied=isnothing(realized) ? water.irrigation_mm : realized[timestamp]
                    values=(values...,water.rainfall_mm,applied)
                end
                println(output, join(values, ','))
            end
        end
    end
end

if abspath(PROGRAM_FILE) == abspath(@__FILE__)
    main()
end
