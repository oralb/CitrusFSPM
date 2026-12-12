#!/usr/bin/env julia
module LoggedCitrusRun

using Dates, TOML, SHA

const ROOT = normpath(joinpath(@__DIR__, "../.."))
const CLI_PATH = joinpath(ROOT, "src/pipeline/run.jl")
const PROJECT_PATH = ROOT
const PUBLIC_ENTRYPOINT = isfile(joinpath(ROOT, "run_logged.jl")) ? "run_logged.jl" : "tools/run_log/run_logged.jl"
const FLOWERING_DIAGNOSTIC_FILES = ("flowering_context_daily.csv","flowering_mother_autumn.csv")

# Loading these definitions uses only Julia standard libraries. In particular,
# plan mode does not import the crop model, instantiate packages, or run a child.
module ExistingCLI
include("../../src/pipeline/run.jl")
end

utc_now() = Dates.format(now(UTC),dateformat"yyyy-mm-ddTHH:MM:SS.sss")*"Z"
sha(path) = bytes2hex(open(sha256,path))
write_toml(path,value) = open(io->TOML.print(io,value;sorted=true),path,"w")

function usage()
    println("""
    CitrusFSPM execution command and change journal

    julia +1.12.7 --startup-file=no $PUBLIC_ENTRYPOINT \
      --mode plan|check|run --log-dir NEW_DIRECTORY [--journal FILE.toml] \
      -- [options from run.jl --help]

    plan (default): record the request and portable command only; no child runs.
    check: run the existing input check only; never run the crop calculation.
    run: explicitly execute the requested calculation or --export-only action.
    --check-inputs after -- always remains an input check, even in mode run.

    Each invocation requires a new log directory. A run/export/resume also needs
    an explicit --output to bind the receipts to the intended output directory.
    The optional journal supplies reasons; it cannot override command options,
    claim success, change equations, or bypass existing guards.
    """)
end

function parse_request(arguments)
    separator = findfirst(==("--"),arguments)
    wrapper_args = isnothing(separator) ? arguments : arguments[1:separator-1]
    cli_args = isnothing(separator) ? String[] : String.(arguments[separator+1:end])
    wrapper = Dict("mode"=>"plan")
    index = 1
    while index<=length(wrapper_args)
        key = wrapper_args[index]
        key=="--help" && return nothing
        key in ("--mode","--log-dir","--journal") || error("Unknown wrapper option $key; put existing CLI flags after --")
        index<length(wrapper_args) || error("Missing value after $key")
        name = key[3:end]
        (name!="mode" && haskey(wrapper,name)) && error("Duplicate wrapper option $key")
        name=="mode" && count(==("--mode"),wrapper_args)>1 && error("Duplicate --mode")
        wrapper[name] = wrapper_args[index+1]
        index += 2
    end
    wrapper["mode"] in ("plan","check","run") || error("--mode must be plan, check or run")
    haskey(wrapper,"log-dir") || error("--log-dir NEW_DIRECTORY is required")
    options = ExistingCLI.parse_options(cli_args)
    any(haskey(options,k) for k in ("help","internal-worker")) && error("Use wrapper --help; --internal-worker is reserved by the existing CLI")
    wrapper["mode"]=="check" && haskey(options,"export-only") && error("Input-check mode cannot export a viewer")
    haskey(options,"export-only") && haskey(options,"check-inputs") && error("Do not combine --export-only and --check-inputs")
    haskey(options,"light-csv") && haskey(options,"light-source") &&
        error("Choose --light-csv or --light-source; the companion does not silently ignore a requested light source")
    if haskey(options,"export-only")
        all(k->k in ("export-only","output","threads"),keys(options)) ||
            error("Export accepts only --export-only, --output and --threads; simulation options would be ignored")
    else
        ExistingCLI.resolve_new_shoot_axial_fraction(options)
    end
    action = haskey(options,"check-inputs") || wrapper["mode"]=="check" ? "check" :
        haskey(options,"export-only") ? "export" : "simulation"
    wrapper["mode"]=="run" && action!="check" && !haskey(options,"output") &&
        error("Logged run/export requires explicit --output; automatic output names cannot bind an audit receipt")
    haskey(options,"resume") && !haskey(options,"output") && error("Resume requires explicit --output")
    (wrapper=wrapper,options=options,cli_args=cli_args,action=action)
end

"Read literal defaults from the actual CLI source, not a second crop configuration."
function cli_defaults()
    source = read(CLI_PATH,String)
    defaults = Dict{String,String}()
    for name in ("start-date","days","threads","parallel-light","light-backend","gpu-workgroup-size","latitude","longitude",
            "minimum-temperature","fruit-saturation-pressure","fruit-active-clock","new-shoot-axial-fraction","light-source","diffuse-fraction","peak-ppfd","sky-model",
            "sky-zenith-bands","sky-azimuth-sectors","rays","checkpoint-days")
        pattern = Regex("get\\(options,\\s*\""*name*"\",\\s*\"([^\"]*)\"\\)")
        matches = unique(String(m.captures[1]) for m in eachmatch(pattern,source))
        length(matches)==1 || error("Cannot identify one authoritative CLI default for --$name; update the logging adapter")
        defaults[name] = only(matches)
    end
    defaults["weather"] = ExistingCLI.resolve_weather_path()
    defaults["output"] = "AUTO_NEW_DIRECTORY"
    for name in ("years","end-date","start-datetime","end-datetime","light-csv","export-only",
            "soil-water-potential","soil-type","irrigation")
        defaults[name] = "NOT_SET"
    end
    defaults["soil-profile"] = ExistingCLI.resolve_soil_profile_path(Dict{String,String}())
    defaults["resume"] = "false"
    defaults["check-inputs"] = "false"
    defaults["leaf-temperature"] = string(ExistingCLI.leaf_temperature_enabled(Dict()))
    defaults["no-leaf-temperature"] = "false"
    defaults["no-fruit-temperature"] = "false"
    defaults["fruit-weather"] = "MATCHED_SITE_COMPANION"
    for name in ("leaf-temperature-date","leaf-temperature-end-date","fruit-map-date")
        defaults[name] = "NOT_SET"
    end
    defaults["fruit-water-hourly"] = "true"
    defaults["native-layout"] = "false"
    defaults["keep-work"] = "false"
    defaults["flowering-profile"] = ExistingCLI.DEFAULT_FLOWERING_PROFILE
    defaults["thermal-weather"] = "MATCHED_SITE_COMPANION"
    defaults
end

function version_record()
    version_path = joinpath(ROOT,"VERSION")
    model_project = joinpath(PROJECT_PATH, "Project.toml")
    Dict("model_name"=>"CitrusFSPM",
        "software_version"=>isfile(version_path) ? strip(read(version_path,String)) : TOML.parsefile(model_project)["version"],
        "version_source"=>isfile(version_path) ? "VERSION" : "Project.toml (model version; source hashes identify this companion)",
        "julia_version_recorded"=>string(VERSION),"required_execution_julia"=>"1.12.7",
        "cli_sha256"=>sha(CLI_PATH),"wrapper_sha256"=>sha(@__FILE__),
        "manifest_sha256"=>sha(joinpath(PROJECT_PATH, "Manifest.toml")))
end

"The journal describes intent only. Values must match the actual CLI request."
function validate_journal(path,options,defaults)
    isnothing(path) && return Dict{String,Any}(),Dict{String,Any}()
    journal = TOML.parsefile(path)
    allowed = Set(["schema_version","title","author","recorded_at_utc","baseline_cli_sha256","changes","proposals"])
    all(k->k in allowed,keys(journal)) || error("Unknown journal field: journals cannot provide execution status or applied values")
    get(journal,"schema_version",0)==1 || error("Journal schema_version must be1")
    for name in ("title","author","recorded_at_utc")
        value=get(journal,name,"")
        value isa AbstractString && !isempty(strip(value)) || error("Journal requires nonempty $name")
    end
    occursin(r"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?Z$",journal["recorded_at_utc"]) ||
        error("Journal recorded_at_utc must be an ISO UTC timestamp ending in Z")
    haskey(journal,"baseline_cli_sha256") && journal["baseline_cli_sha256"]!=sha(CLI_PATH) &&
        error("Journal baseline CLI hash differs from the current CLI")
    changes = Dict{String,Any}()
    for change in get(journal,"changes",Any[])
        Set(keys(change))==Set(["option","expected_default","requested","reason"]) ||
            error("Each journal change requires only option, expected_default, requested and reason")
        all(v->v isa AbstractString,values(change)) || error("Journal change values must be strings")
        option = change["option"]
        haskey(defaults,option) || error("Unknown journal option $option")
        haskey(options,option) || error("Journal option --$option is absent from the actual command")
        haskey(changes,option) && error("Duplicate journal entry for --$option")
        change["expected_default"]==defaults[option] || error("Stale journal default for --$option")
        change["requested"]==options[option] || error("Journal requested value differs from command --$option")
        isempty(strip(change["reason"])) && error("A listed journal change needs a reason")
        changes[option] = change
    end
    proposal_ids=Set{String}()
    for proposal in get(journal,"proposals",Any[])
        Set(keys(proposal))==Set(["id","description","reason","status"]) ||
            error("A pending proposal requires only id, description, reason and status")
        all(v->v isa AbstractString && !isempty(strip(v)),values(proposal)) || error("Proposal values must be nonempty strings")
        proposal["status"]=="PENDING_NOT_EXECUTABLE" || error("A journal cannot approve or execute a proposed physiological change")
        proposal["id"] in proposal_ids && error("Duplicate pending proposal ID")
        push!(proposal_ids,proposal["id"])
    end
    journal,changes
end

function setting_applicability(option,options)
    haskey(options,"export-only") && return "export only; crop/environment options are not applied"
    option in ("start-date","days","years","end-date") && haskey(options,"start-datetime") &&
        return "inactive for an explicit datetime window"
    option in ("start-datetime","end-datetime") && !haskey(options,"start-datetime") &&
        return "inactive for a calendar-date run"
    option=="days" && any(haskey(options,k) for k in ("years","end-date")) && return "replaced by explicit years/end-date"
    source = haskey(options,"light-csv") ? "csv" : get(options,"light-source","weather-par")
    option in ("diffuse-fraction","peak-ppfd") && source!="synthetic" && return "inactive for source-derived light"
    option=="light-source" && haskey(options,"light-csv") && return "overridden by explicit light-csv"
    option=="gpu-workgroup-size" && get(options,"light-backend","")=="cpu" &&
        return "inactive for explicitly selected CPU tracing"
    option in ("leaf-temperature","thermal-weather") && !ExistingCLI.leaf_temperature_enabled(options) && return "disabled by --no-leaf-temperature"
    option=="fruit-weather" && !ExistingCLI.fruit_temperature_enabled(options) && return "disabled by --no-fruit-temperature"
    option in ("soil-profile","irrigation") && !haskey(options,"soil-type") &&
        return "inactive without rainfall-driven root-zone water"
    option=="weather" && haskey(options,"soil-type") && get(options,"weather","2015_2025")=="2015_2025" &&
        return "bundled selector resolves to the weather with precipitation when --soil-type is used"
    "requested; application is unverified until Julia observation"
end

function setting_changes(options,defaults,reasons)
    rows = Dict{String,Any}[]
    for option in sort!(collect(keys(defaults)))
        requested = get(options,option,defaults[option])
        units = option=="days" || option=="checkpoint-days" ? "days" : option=="years" ? "calendar years" :
            option in ("start-date","end-date") ? "calendar date; endpoint exclusive" :
            option in ("start-datetime","end-datetime") ? "whole KST hour; endpoint exclusive" :
            option in ("latitude","longitude") ? "degrees; north/east positive" :
            option=="minimum-temperature" ? "deg C; raw means no floor" :
            option=="new-shoot-axial-fraction" ? "dimensionless fraction of the reference new-shoot length cap" :
            option=="flowering-profile" ? "named observed flower density per 100 previous-spring mother nodes" :
            option=="peak-ppfd" ? "umol photons m^-2 s^-1" : option=="diffuse-fraction" ? "dimensionless fraction [0,1]" :
            option=="rays" ? "primary rays per component per wavelength band" :
            option in ("sky-zenith-bands","sky-azimuth-sectors") ? "patch subdivisions (count)" :
            option=="threads" ? "Julia worker threads (count or auto)" :
            option=="gpu-workgroup-size" ? "GPU threads per workgroup (count)" :
            option in ("parallel-light","resume","check-inputs","leaf-temperature","no-leaf-temperature","no-fruit-temperature","fruit-water-hourly","native-layout","keep-work") ? "boolean" :
            option=="weather" ? "CSV path or bundled selector 2015_2025 or 2015_2025_precip" :
            option in ("output","light-csv","export-only","thermal-weather","soil-water-potential","soil-profile","irrigation") ?
                "filesystem path" : "named option"
        push!(rows,Dict("option"=>option,"units"=>units,"default_value"=>defaults[option],"requested_value"=>requested,
            "explicitly_provided"=>haskey(options,option),"differs_from_declared_default"=>requested!=defaults[option],
            "setting_source"=>haskey(options,option) ? "explicit CLI request" : "declared CLI default",
            "reason"=>haskey(reasons,option) ? reasons[option]["reason"] : "NOT_PROVIDED",
            "applicability"=>setting_applicability(option,options)))
    end
    rows
end

"Expected values are a request interpretation, never evidence that Julia applied them."
function expected_runtime(options,defaults)
    haskey(options,"export-only") && return Dict{String,Any}()
    value(key)=get(options,key,defaults[key])
    period = ExistingCLI.resolve_run_period(options)
    source = haskey(options,"light-csv") ? "csv" : value("light-source")
    expected=merge(ExistingCLI.period_settings(period),Dict{String,Any}(
        "weather_csv"=>ExistingCLI.resolve_simulation_weather_path(options),"latitude_deg"=>parse(Float64,value("latitude")),
        "leaf_temperature_enabled"=>ExistingCLI.leaf_temperature_enabled(options),
        "fruit_thermal_coupling"=>ExistingCLI.fruit_temperature_enabled(options),
        "leaf_temperature_scope"=>!ExistingCLI.leaf_temperature_enabled(options) ? "disabled" :
            haskey(options,"leaf-temperature-date") ? "specified date interval" : "all simulated hours",
        "longitude_deg"=>parse(Float64,value("longitude")),"minimum_temperature_C"=>value("minimum-temperature"),
        "fruit_saturation_pressure_model"=>value("fruit-saturation-pressure"),
        "new_shoot_axial_fraction"=>ExistingCLI.resolve_new_shoot_axial_fraction(options),
        "flowering_profile"=>ExistingCLI.resolve_flowering_profile(options),
        "julia_threads"=>value("threads")=="auto" ? Sys.CPU_THREADS : parse(Int,value("threads")),
        "light_backend_requested"=>value("light-backend"),
        "light_gpu_workgroup_size_requested"=>ExistingCLI.resolve_gpu_workgroup_size(options),
        "parallel_wavelength_bands_requested"=>parse(Bool,value("parallel-light")),
        "ray_count_per_component_per_band"=>parse(Int,value("rays")),"sky_zenith_bands"=>parse(Int,value("sky-zenith-bands")),
        "sky_azimuth_sectors"=>parse(Int,value("sky-azimuth-sectors")),"sky_model"=>value("sky-model"),
        "synthetic_peak_horizontal_ppfd"=>parse(Float64,value("peak-ppfd")),
        "diffuse_fraction"=>source=="synthetic" ? parse(Float64,value("diffuse-fraction")) : "hourly values from source; see forcing.csv",
        "light_source"=>source=="weather-par" ? "NASA POWER hourly PAR energy; inferred photon flux under inherited spectrum" :
            source=="synthetic" ? "SYNTHETIC solar-positive hourly profile; not measured irradiance" : abspath(options["light-csv"])))
    if value("light-backend") != "auto"
        expected["light_backend_selected"] = value("light-backend")
        expected["light_gpu_workgroup_size"] = value("light-backend") == "cpu" ? 0 : expected["light_gpu_workgroup_size_requested"]
        expected["parallel_wavelength_bands"] = value("light-backend") == "cpu" && parse(Bool,value("parallel-light"))
    end
    isfile(expected["weather_csv"]) && (expected["weather_sha256"]=sha(expected["weather_csv"]))
    haskey(options,"light-csv") && isfile(options["light-csv"]) && (expected["light_csv_sha256"]=sha(options["light-csv"]))
    if haskey(options,"soil-water-potential")
        path=abspath(options["soil-water-potential"])
        expected["soil_water_potential_csv"]=path
        isfile(path) && (expected["soil_water_potential_sha256"]=sha(path))
    end
    if haskey(options,"soil-type")
        profile=ExistingCLI.resolve_soil_profile_path(options)
        expected["soil_type"]=options["soil-type"]
        expected["soil_profile_toml"]=profile
        isfile(profile) && (expected["soil_profile_sha256"]=sha(profile))
        if haskey(options,"irrigation")
            path=abspath(options["irrigation"])
            expected["irrigation_csv"]=path
            isfile(path) && (expected["irrigation_sha256"]=sha(path))
        end
    end
    haskey(options,"fruit-water-hourly") && (expected["record_fruit_water_hourly"]=true)
    value("fruit-active-clock")=="fishman" || (expected["fruit_active_clock"]=value("fruit-active-clock"))
    if ExistingCLI.leaf_temperature_enabled(options)
        path=ExistingCLI.resolve_thermal_input_paths(options).thermal_weather
        if !isnothing(path)
            expected["thermal_weather_csv"]=path
            isfile(path) && (expected["thermal_weather_sha256"]=sha(path))
        end
    end
    if ExistingCLI.fruit_temperature_enabled(options) && isfile(expected["weather_csv"])
        path=ExistingCLI.resolve_fruit_weather_path(options,expected["weather_csv"],expected["weather_sha256"])
        if !isnothing(path)
            expected["fruit_weather_csv"]=path
            isfile(path) && (expected["fruit_weather_sha256"]=sha(path))
        end
    end
    expected
end

function source_inputs(options,defaults)
    inputs = Dict{String,Any}()
    for name in ("weather","light-csv","thermal-weather","fruit-weather","soil-water-potential","soil-profile","irrigation")
        name in ("light-csv","soil-water-potential","irrigation") && !haskey(options,name) && continue
        name in ("thermal-weather","fruit-weather") && haskey(options,"export-only") && continue
        name=="thermal-weather" && !ExistingCLI.leaf_temperature_enabled(options) && continue
        name=="fruit-weather" && !ExistingCLI.fruit_temperature_enabled(options) && continue
        name=="soil-profile" && !haskey(options,"soil-type") && continue
        path = if name=="weather"
            ExistingCLI.resolve_simulation_weather_path(options)
        elseif name=="soil-profile"
            ExistingCLI.resolve_soil_profile_path(options)
        elseif name=="thermal-weather"
            ExistingCLI.resolve_thermal_input_paths(options).thermal_weather
        elseif name=="fruit-weather"
            weather=ExistingCLI.resolve_simulation_weather_path(options)
            ExistingCLI.resolve_fruit_weather_path(options,weather,isfile(weather) ? sha(weather) : "")
        else
            abspath(get(options,name,defaults[name]))
        end
        if isnothing(path)
            inputs[name]=Dict("path"=>"MATCHED_SITE_COMPANION_REQUIRED","exists_when_recorded"=>false,"sha256_when_recorded"=>"NOT_AVAILABLE")
            continue
        end
        inputs[name]=Dict("path"=>path,"exists_when_recorded"=>isfile(path),
            "sha256_when_recorded"=>isfile(path) ? sha(path) : "NOT_AVAILABLE")
    end
    inputs
end

function append_status(log_dir,status; details=Dict{String,Any}())
    folder=joinpath(log_dir,"status_events")
    mkpath(folder)
    sequence=length(readdir(folder))+1
    record=merge(Dict{String,Any}("sequence"=>sequence,"recorded_at_utc"=>utc_now(),"status"=>status),details)
    event_path=joinpath(folder,lpad(string(sequence),4,'0')*".toml")
    ispath(event_path) && error("Refusing to overwrite a status event")
    write_toml(event_path,record)
    temporary=joinpath(log_dir,"status.toml.tmp")
    write_toml(temporary,record)
    mv(temporary,joinpath(log_dir,"status.toml");force=true)
    record
end

function portable_command(request)
    args=copy(request.cli_args)
    needs_output=!(request.action=="check") && !haskey(request.options,"output")
    needs_output && append!(args,["--output","NEW_OUTPUT_DIRECTORY"])
    wrapper_args=["+1.12.7","--startup-file=no",PUBLIC_ENTRYPOINT,"--mode",
        request.action=="check" ? "check" : "run","--log-dir","NEW_EXECUTION_LOG_DIRECTORY"]
    haskey(request.wrapper,"journal") && append!(wrapper_args,["--journal",request.wrapper["journal"]])
    append!(wrapper_args,vcat(["--"],args))
    # These commands are text only. Actual execution always uses Cmd(argv), never
    # a shell or eval. POSIX and PowerShell escapes differ for embedded quotes.
    posix_quote(s)="'"*replace(s,"'"=>"'\"'\"'")*"'"
    powershell_quote(s)="'"*replace(s,"'"=>"''")*"'"
    Dict("executable_hint"=>"julia","arguments"=>wrapper_args,"working_directory"=>"project/capsule root",
        "posix_command"=>join(vcat(["julia"],posix_quote.(wrapper_args))," "),
        "powershell_command"=>"& "*join(vcat(["julia"],powershell_quote.(wrapper_args))," "),
        "requires_edit"=>true,"edit_instructions"=>needs_output ?
            "Replace NEW_EXECUTION_LOG_DIRECTORY and NEW_OUTPUT_DIRECTORY; confirm all paths on this machine." :
            "Replace NEW_EXECUTION_LOG_DIRECTORY with a new folder; confirm all input/output paths on this machine.",
        "execution_performed_by_this_text"=>false)
end

function read_check_observation(stdout_path)
    text=read(stdout_path,String)
    marker="Input coverage verified; no simulation was run."
    pieces=split(text,marker)
    length(pieces)==2 && isempty(strip(pieces[2])) || error("Input check exited without its authoritative completion marker")
    TOML.parse(strip(pieces[1]))
end

function compare_applied(expected,observed)
    mismatches=String[]
    for key in sort!(collect(keys(expected)))
        !haskey(observed,key) ? push!(mismatches,"Missing applied option: $key") :
            observed[key]!=expected[key] && push!(mismatches,"Requested/applied mismatch: $key")
    end
    mismatches
end

function observed_artifacts(out)
    files=Dict{String,Any}()
    for name in ("pipeline_options.toml","run_receipt.toml","failure.txt","forcing.csv","daily.csv",
            "hourly_balance.csv","leaf_temperature_hourly.csv","thermal_radiation_hourly.csv","fruit_water_hourly.csv","soil_water_hourly.csv",
            FLOWERING_DIAGNOSTIC_FILES...,
            "results.sqlite","viewer/index.html","index.html","viewer_receipt.json")
        path=joinpath(out,name)
        !isfile(path) && isfile(joinpath(out,"work",name)) && (path=joinpath(out,"work",name))
        isfile(path) && (files[name]=Dict("sha256"=>sha(path),"bytes"=>filesize(path)))
    end
    files
end

"Assess real child outputs separately from process exit status and LLM intent."
function assess_execution(request,exit_code,stdout_path,expected)
    if exit_code!=0
        details=Dict{String,Any}("child_exit_code"=>exit_code,"completion_claim"=>false,
            "error"=>"Existing CLI returned a failure; inspect stdout.log/stderr.log and any original run failure.txt")
        if haskey(request.options,"output")
            out=abspath(request.options["output"])
            details["output_artifacts"]=observed_artifacts(out)
            work=isdir(joinpath(out,"work","checkpoints")) ? joinpath(out,"work") : out
            options_path=joinpath(work,"pipeline_options.toml")
            if isfile(options_path)
                details["output_options_observed_after_failure"]=TOML.parsefile(options_path)
                details["failed_output_option_mismatches"]=compare_applied(expected,details["output_options_observed_after_failure"])
                details["failed_output_options_scope"]=haskey(request.options,"resume") ?
                    "May predate this failed resume; NOT proof this invocation applied them" :
                    "Options written by this new failed invocation; NOT proof requested horizon completed"
            end
        end
        return (status="FAILED",applied=nothing,details=details)
    end
    if request.action=="check"
        observed=read_check_observation(stdout_path)
        mismatches=compare_applied(expected,observed)
        isempty(mismatches) || error(join(mismatches,"; "))
        return (status="CHECK_PASSED",applied=observed,details=Dict{String,Any}("child_exit_code"=>0,
            "completion_claim"=>false,"observation_scope"=>"Julia input-check resolution; no crop simulation ran",
            "not_observed_by_check"=>["checkpoint interval applied during a run","output creation","resume checkpoint compatibility"]))
    end
    out=abspath(request.options["output"])
    if request.action=="export"
        all(name->isfile(joinpath(out,name)),("index.html","viewer_receipt.json")) ||
            error("Export exited0 but required generated-viewer artifacts are missing")
        return (status="EXPORT_GENERATED",applied=nothing,details=Dict{String,Any}("child_exit_code"=>0,
            "completion_claim"=>false,"observation_scope"=>"Viewer export generated; no crop simulation and no browser verification",
            "output_artifacts"=>observed_artifacts(out)))
    end
    work=isdir(joinpath(out,"work","checkpoints")) ? joinpath(out,"work") : out
    options_path=joinpath(work,"pipeline_options.toml")
    receipt_path=joinpath(work,"run_receipt.toml")
    isfile(options_path) && isfile(receipt_path) || error("Exit0 is not completion: applied options/run receipt are missing")
    observed=TOML.parsefile(options_path);receipt=TOML.parsefile(receipt_path)
    get(receipt,"status","")=="COMPLETE_PHASE1_COUPLED_REFERENCE" || error("Run receipt does not report the expected completed simulation")
    get(receipt,"runtime_options",nothing)==observed || error("Run receipt and pipeline_options disagree")
    mismatches=compare_applied(expected,observed)
    isempty(mismatches) || error(join(mismatches,"; "))
    dates_match = if haskey(expected,"start_datetime_kst")
        receipt["duration_h"]==expected["duration_h"] &&
            get(receipt,"start_datetime_kst",nothing)==expected["start_datetime_kst"] &&
            get(receipt,"end_datetime_exclusive_kst",nothing)==expected["end_datetime_exclusive_kst"]
    else
        receipt["duration_h"]==24expected["duration_days"] &&
            receipt["start_date"]==expected["start_date"] && receipt["end_date"]==expected["end_date_exclusive"]
    end
    receipt["duration_days"]==expected["duration_days"] && dates_match ||
        error("Run receipt did not reach the requested physical/calendar endpoint")
    checkpoint_days=parse(Int,get(request.options,"checkpoint-days",cli_defaults()["checkpoint-days"]))
    get(receipt,"checkpoint_interval_days",nothing)==checkpoint_days ||
        error("Requested/applied checkpoint interval mismatch in run receipt")
    all(name->isfile(joinpath(work,name)),("daily.csv","hourly_balance.csv","forcing.csv")) &&
        all(name->isfile(joinpath(out,name)),("results.sqlite","viewer/index.html")) ||
        error("Simulation receipt exists but required pipeline outputs are incomplete")
    if haskey(request.options,"leaf-temperature")
        thermal_audit=joinpath(work,"thermal_radiation_hourly.csv")
        isfile(joinpath(work,"leaf_temperature_hourly.csv")) && isfile(thermal_audit) &&
            countlines(thermal_audit)==receipt["duration_h"]+1 ||
            error("Requested hourly leaf temperature outputs are missing or incomplete")
    end
    if haskey(request.options,"fruit-water-hourly")
        fruit_water_path=joinpath(work,"fruit_water_hourly.csv")
        isfile(fruit_water_path) && filesize(fruit_water_path)>0 ||
            error("Requested hourly fruit water output is missing")
    end
    if haskey(request.options,"soil-type")
        soil_audit=joinpath(work,"soil_water_hourly.csv")
        isfile(soil_audit) && countlines(soil_audit)==receipt["duration_h"]+1 ||
            error("Requested hourly root-zone water output is missing or incomplete")
    end
    for name in FLOWERING_DIAGNOSTIC_FILES
        path=joinpath(work,name)
        isfile(path) && filesize(path)>0 || error("Flowering diagnostics output is missing: $name")
    end
    (status="RUN_COMPLETE",applied=observed,details=Dict{String,Any}("child_exit_code"=>0,"completion_claim"=>true,
        "observation_scope"=>"Existing CLI exit0 plus matching completed physical-clock receipt and required output files",
        "output_artifacts"=>observed_artifacts(out),"biological_validation"=>false,
        "observed_checkpoint_interval_days"=>receipt["checkpoint_interval_days"],
        "observed_output_directory"=>out))
end

function forward_child_output(pipe, log, terminal)
    show_on_terminal = true
    while !eof(pipe)
        bytes = readavailable(pipe)
        write(log, bytes)
        flush(log)
        if show_on_terminal
            try
                write(terminal, bytes)
                flush(terminal)
            catch err
                err isa Base.IOError || rethrow()
                # The terminal may close a downstream pipe before the run ends.
                show_on_terminal = false
            end
        end
    end
end

function execute_child(arguments,stdout_path,stderr_path)
    executable=joinpath(Sys.BINDIR,Base.julia_exename())
    # The parent verifies the raw streams and their hashes before releasing them.
    command=addenv(Cmd(vcat([executable,"--startup-file=no",CLI_PATH],arguments)), "CITRUS_KEEP_WORK"=>"1")
    open(stdout_path,"w") do stdout_io
        open(stderr_path,"w") do stderr_io
            stdout_pipe, stderr_pipe = Pipe(), Pipe()
            process = run(pipeline(ignorestatus(command);stdout=stdout_pipe,stderr=stderr_pipe); wait=false)
            close(stdout_pipe.in)
            close(stderr_pipe.in)
            try
                stdout_task = @async forward_child_output(stdout_pipe, stdout_io, stdout)
                stderr_task = @async forward_child_output(stderr_pipe, stderr_io, stderr)
                wait(process)
                fetch(stdout_task)
                fetch(stderr_task)
                return process.exitcode
            finally
                process_running(process) && kill(process)
                close(stdout_pipe)
                close(stderr_pipe)
            end
        end
    end
end

function main(arguments=ARGS; child_executor=execute_child)
    request=parse_request(arguments)
    isnothing(request) && (usage();return 0)
    defaults=cli_defaults()
    all(k->haskey(defaults,k),keys(request.options)) || error("CLI option has no logged default contract; update companion")
    journal_path=get(request.wrapper,"journal",nothing)
    journal,reasons=validate_journal(journal_path,request.options,defaults)
    expected=expected_runtime(request.options,defaults)
    log_dir=abspath(request.wrapper["log-dir"])
    ispath(log_dir) && error("Use a NEW log directory; previous logs are immutable")
    if haskey(request.options,"output")
        out=abspath(request.options["output"])
        (out==log_dir || startswith(log_dir,out*string(Base.Filesystem.path_separator))) &&
            error("Keep the companion log outside the model output folder")
    end
    if request.wrapper["mode"]=="run" && request.action!="check"
        out=abspath(request.options["output"])
        haskey(request.options,"resume") ? isdir(out) || error("Resume output does not exist") :
            !ispath(out) || error("Requested output already exists; existing runs are never overwritten")
    end
    mkpath(dirname(log_dir));mkdir(log_dir)
    version=version_record()
    request_record=Dict{String,Any}("schema_version"=>1,"recorded_at_utc"=>utc_now(),"mode"=>request.wrapper["mode"],
        "requested_action"=>request.action,"working_directory_when_recorded"=>pwd(),"software"=>version,
        "original_cli_arguments"=>request.cli_args,"explicit_cli_options"=>request.options,
        "declared_cli_defaults"=>defaults,"expected_from_request_not_observed"=>expected,
        "settings"=>setting_changes(request.options,defaults,reasons),"input_files"=>source_inputs(request.options,defaults),
        "journal_provided"=>!isnothing(journal_path),"biological_override_available"=>false)
    if !isnothing(journal_path)
        request_record["journal_sha256"]=sha(journal_path)
        request_record["journal_metadata"]=Dict(k=>v for (k,v) in journal if !(k in ("changes","proposals")))
        request_record["pending_non_executable_proposals"]=get(journal,"proposals",Any[])
        cp(journal_path,joinpath(log_dir,"supplied_change_journal.toml"))
    end
    write_toml(joinpath(log_dir,"request.toml"),request_record)
    write_toml(joinpath(log_dir,"portable_command.toml"),portable_command(request))
    append_status(log_dir,"PENDING";details=Dict("execution_started"=>false,"applied_options_observed"=>false))
    if request.wrapper["mode"]=="plan"
        println("Command and request recorded; no check or simulation ran: ",log_dir)
        return 0
    end
    child_args=copy(request.cli_args)
    request.action=="check" && !haskey(request.options,"check-inputs") && push!(child_args,"--check-inputs")
    write_toml(joinpath(log_dir,"executed_command.toml"),Dict("executable"=>joinpath(Sys.BINDIR,Base.julia_exename()),
        "arguments"=>vcat(["--startup-file=no",CLI_PATH],child_args),"working_directory"=>pwd()))
    append_status(log_dir,"RUNNING_"*uppercase(request.action);details=Dict("execution_started"=>true,"completion_claim"=>false))
    stdout_path=joinpath(log_dir,"stdout.log");stderr_path=joinpath(log_dir,"stderr.log")
    exit_code=-1
    try
        exit_code=child_executor(child_args,stdout_path,stderr_path)
        sha(CLI_PATH)==version["cli_sha256"] && sha(@__FILE__)==version["wrapper_sha256"] ||
            error("CLI/companion source changed during execution; completion cannot be verified")
        sha(joinpath(PROJECT_PATH, "Manifest.toml"))==version["manifest_sha256"] ||
            error("Manifest changed during execution; completion cannot be verified")
        result=assess_execution(request,exit_code,stdout_path,expected)
        if !isnothing(result.applied)
            write_toml(joinpath(log_dir,"applied_options.toml"),result.applied)
            write_toml(joinpath(log_dir,"requested_vs_applied.toml"),Dict("matches"=>true,
                "comparison_scope"=>sort!(collect(keys(expected))),
                "observation_scope"=>result.details["observation_scope"],"requested_interpretation"=>expected,
                "observed_julia_options"=>result.applied))
        end
        if result.status == "RUN_COMPLETE" && !ExistingCLI.keep_work(request.options)
            out = result.details["observed_output_directory"]
            work = isdir(joinpath(out,"work","checkpoints")) ? joinpath(out,"work") : out
            pushfirst!(LOAD_PATH,PROJECT_PATH)
            try
                ExistingCLI.prepare_result_writer()
                result.details["intermediates_removed"] =
                    ExistingCLI.finish_result_storage(work,out,request.options;viewer=true)
            finally
                popfirst!(LOAD_PATH)
            end
        end
        append_status(log_dir,result.status;details=result.details)
        println("Logged status: ",result.status," — ",log_dir)
        return result.status=="FAILED" ? (exit_code>0 ? exit_code : 1) : 0
    catch error_value
        append_status(log_dir,"FAILED_VERIFICATION";details=Dict("child_exit_code"=>exit_code,"completion_claim"=>false,
            "error"=>sprint(showerror,error_value)))
        println(stderr,"Logged execution could not be verified: ",sprint(showerror,error_value))
        return 1
    end
end

end # module LoggedCitrusRun

if abspath(PROGRAM_FILE)==abspath(@__FILE__)
    exit(LoggedCitrusRun.main())
end
