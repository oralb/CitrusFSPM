# Package the accepted observations without introducing a solver dependency on SQLite.
function result_python()
    local_path=get(ENV,"CITRUS_PYTHON","")
    candidates=isempty(local_path) ? ("python3.12","python3.11","python3","python") : (local_path,)
    for name in candidates
        exe=Sys.which(name)
        isnothing(exe) && continue
        success(pipeline(`$exe -c "import sqlite3,tomllib"`; stdout=devnull,stderr=devnull)) && return exe
    end
    error("The results database requires Python 3.11+ with sqlite3. Set CITRUS_PYTHON to its executable.")
end

function export_result_database(directory, options; viewer=true, status=nothing, destination=directory)
    python=result_python()
    cli=joinpath(REPOSITORY_DIRECTORY,"tools","results_database.py")
    path=joinpath(directory,"requested_options.toml")
    if !isfile(path)
        open(path,"w") do io
            TOML.print(io,options;sorted=true)
        end
    end
    args=String["build",directory,"--destination-dir",destination]
    isnothing(status) || append!(args,["--status",status])
    viewer && push!(args,"--viewer")
    run(`$python $cli $args`)
end
