# Load the result writer only after the pinned Julia project is active.
function prepare_result_writer()
    if !isdefined(@__MODULE__, :CitrusResults)
        include(joinpath(@__DIR__, "database.jl"))
    end
    Base.invokelatest(() -> CitrusResults.check_runtime())
end

function export_result_database(directory, options; viewer=true, status=nothing, destination=directory)
    path = joinpath(directory, "requested_options.toml")
    if !isfile(path)
        open(path, "w") do io
            TOML.print(io,options;sorted=true)
        end
    end
    Base.invokelatest(() -> CitrusResults.build(directory, joinpath(destination,"results.sqlite"); status))
    viewer && Base.invokelatest(() -> CitrusResults.write_viewer(joinpath(destination,"viewer")))
end

# Separate from build/export: interrupted runs and manual re-exports must retain their sources.
keep_work(options) = haskey(options,"keep-work") || haskey(options,"native-layout") ||
    get(ENV,"CITRUS_KEEP_WORK","0") == "1"

function finish_result_storage(directory, destination, options; viewer)
    keep_work(options) && return false
    # Branch streams may inherit records outside the accepted clock.
    any(name -> isfile(joinpath(directory,name)), ("trial_start.toml","failure.txt","frost_terminal.toml")) && return false
    Base.invokelatest(() -> CitrusResults.compact_run!(directory,destination; viewer))
end
