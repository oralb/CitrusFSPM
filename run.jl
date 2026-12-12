#!/usr/bin/env julia
# Launch a named scenario or pass model flags directly to the pinned Julia project.
using Dates, SHA, TOML
const HOME_DIR = @__DIR__
const MODEL = HOME_DIR
const PIPELINE = joinpath(MODEL,"src","pipeline","run.jl")
const SCENARIOS = joinpath(HOME_DIR, "scenarios")
const RUNS = joinpath(HOME_DIR, "runs")
const REQUIRED = v"1.12.7"

function pinned_julia()
    haskey(ENV,"CITRUS_JULIA") && return Cmd([ENV["CITRUS_JULIA"]])
    VERSION == REQUIRED && return Base.julia_cmd()
    depot = joinpath(homedir(), ".julia", "juliaup")
    if isdir(depot)
        for release in readdir(depot)
            startswith(release,"julia-$REQUIRED+") || continue
            p = joinpath(depot,release)
            for dir in (joinpath(p,"Julia-1.12.app","Contents","Resources","julia"),p)
                exe = joinpath(dir,"bin",Base.julia_exename())
                isfile(exe) && return Cmd([exe])
            end
        end
    end
    error("Julia $REQUIRED is required. Set CITRUS_JULIA to its executable.")
end

function check_files()
    for line in eachline(joinpath(MODEL,"SHA256SUMS"))
        sha, relative = split(line,"  ";limit=2)
        path = joinpath(HOME_DIR,relative)
        isfile(path) && !islink(path) && bytes2hex(open(sha256,path)) == sha ||
            error("Changed or missing file: $relative")
    end
    println("Julia $VERSION · SHA-256 OK")
end

function launch(args)
    action = isempty(args) ? "smoke" : popfirst!(args)
    action == "--version" && return println("CitrusFSPM ", TOML.parsefile(joinpath(MODEL,"Project.toml"))["version"])
    if action in ("-h","--help","help")
        println("""CitrusFSPM v0.0.1 · Julia 1.12.7
        julia run.jl                         48-hour Namwon run
        julia run.jl list                    available scenarios
        julia run.jl SCENARIO [options]      new run under runs/
        julia run.jl run [model options]     custom run
        Append --keep-work to retain raw streams and checkpoints after success.
        julia run.jl options                 model options
        julia run.jl viewer DATABASE         rebuild an offline reader
        julia run.jl check | test | setup     verify files, run tests or install packages""")
        return
    end
    names = [splitext(f)[1] for f in readdir(SCENARIOS) if endswith(f, ".jl")]
    action == "list" && return println(join(names,"\n"))
    julia = pinned_julia()
    threads = get(ENV,"CITRUS_THREADS","1")
    cmd = `$julia --startup-file=no --project=$MODEL --threads=$threads`
    if VERSION != REQUIRED || get(ENV, "CITRUS_BOOTSTRAPPED","") != "1"
        get(ENV,"CITRUS_BOOTSTRAPPED","") == "1" && error("Use Julia $REQUIRED")
        sep = Sys.iswindows() ? ";" : ":"
        env = addenv(`$cmd $(@__FILE__) $action $args`,
             "CITRUS_BOOTSTRAPPED"=>"1", "JULIA_LOAD_PATH"=>"@"*sep*"@stdlib",
             "JULIA_DEPOT_PATH"=>get(ENV,"JULIA_DEPOT_PATH",joinpath(HOME_DIR,".depot")*sep*joinpath(homedir(),".julia")*sep))
        return run(env)
    end
    pop!(ENV,"CITRUS_BOOTSTRAPPED",nothing)
    TOML.parsefile(joinpath(MODEL,"Manifest.toml"))["julia_version"] == string(REQUIRED) || error("Unexpected Julia environment")
    # Preserve the original package interface for scripts that pass flags directly.
    startswith(action,"--") && return run(`$cmd $PIPELINE $action $args`)
    action == "check" && return check_files()
    action == "setup" && return run(`$cmd -e "using Pkg; Pkg.instantiate(;update_registry=false)"`)
    action == "test" && return run(`$cmd $(joinpath(MODEL,"test","runtests.jl"))`)
    if action == "options"
        return run(`$cmd $(PIPELINE) --help`)
    end
    action in ("smoke","run","viewer") || action in names || error("Unknown command. See julia run.jl help")
    if action in ("smoke","namwon_frost","namwon_rind_trial") && "--keep-work" in args
        filter!(!=("--keep-work"), args)
        cmd = addenv(cmd, "CITRUS_KEEP_WORK"=>"1")
    end
    action == "smoke" && !isempty(args) && error("Use run for custom arguments")
    action == "run" && isempty(args) && error("Select options using julia run.jl options")
    action == "viewer" && length(args)!=1 && error("Pass one results.sqlite path")
    any(x -> x in ("--resume","--output","--internal-worker"),args) &&
        error("New outputs are automatic. To resume, pass --resume and --output directly to run.jl without the run subcommand.")
    mkpath(RUNS)
    id = Dates.format(now(),dateformat"yyyymmdd-HHMMSS-sss") * "_" * action
    dest = joinpath(RUNS,id)
    ispath(dest) && error("Output already exists: $dest")
    if action == "viewer"
        entry = joinpath(MODEL,"tools","results_database.jl")
        return run(`$cmd $entry viewer $(only(args)) $dest`)
    elseif action == "smoke"
        entry = joinpath(SCENARIOS,"namwon_march_five_years.jl")
        args = ["--smoke","--output",dest]
    elseif action == "run"
        entry = PIPELINE
        append!(args,["--output",dest])
    else
        entry = joinpath(SCENARIOS,action*".jl")
        if action == "namwon_rind_trial"
            pushfirst!(args,dest)
        elseif action == "namwon_frost"
            length(args)>=2 || error("Supply december or february and a temperature offset")
            insert!(args,3,dest)
        else
            append!(args,["--output",dest])
        end
    end
    println("Output: ", dest)
    run(`$cmd $entry $args`)
end
launch(copy(ARGS))
