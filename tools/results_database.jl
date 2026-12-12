#!/usr/bin/env julia
# Run from the repository root with --project=.
include(joinpath(@__DIR__,"../src/results/database.jl"))

function results_cli(args)
    usage = """
    results_database.jl build RUN [--destination-dir DIR] [--status STATUS] [--viewer]
    results_database.jl example RUN NEW_DATABASE
    results_database.jl viewer DATABASE NEW_DIRECTORY
    """
    (isempty(args) || first(args) in ("-h","--help")) && return print(usage)
    mode = popfirst!(args)
    isempty(args) && error(usage)
    source = abspath(popfirst!(args))
    if mode == "viewer"
        return CitrusResults.from_database(source, only(args))
    end
    work = isfile(joinpath(source,"work","clock_hourly.csv")) ? joinpath(source,"work") : source
    if mode == "example"
        return CitrusResults.build(work,only(args);public_example=true)
    end
    mode == "build" || error(usage)
    target, status, viewer = source, nothing, false
    while !isempty(args)
        flag = popfirst!(args)
        if flag == "--viewer"
            viewer = true
        elseif flag == "--destination-dir" && !isempty(args)
            target = abspath(popfirst!(args))
        elseif flag == "--status" && !isempty(args)
            status = popfirst!(args)
        else
            error(usage)
        end
    end
    isdir(work) || error("Run directory does not exist")
    mkpath(target)
    CitrusResults.build(work,joinpath(target,"results.sqlite");status)
    viewer && CitrusResults.write_viewer(joinpath(target,"viewer"))
end
results_cli(copy(ARGS))
