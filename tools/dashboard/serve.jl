#!/usr/bin/env julia
module CitrusDashboard

using Dates, HTTP, JSON, Sockets

const DASHBOARD_DIRECTORY = @__DIR__
const PROJECT_DIRECTORY = normpath(joinpath(DASHBOARD_DIRECTORY, "../.."))
const JULIA_VERSION = v"1.12.7"
const STATIC_FILES = Dict(
    "/" => ("launcher.html.in", "text/html; charset=utf-8"),
    "/dashboard.js" => ("dashboard.js", "application/javascript; charset=utf-8"),
    "/dashboard.css" => ("dashboard.css", "text/css; charset=utf-8"),
)
const VALUE_OPTIONS = Set([
    "weather", "thermal-weather", "fruit-weather", "soil-type", "soil-profile", "irrigation",
    "start-date", "end-date", "days", "years",
    "start-datetime", "end-datetime", "threads", "parallel-light", "flowering-profile",
    "light-backend", "gpu-workgroup-size", "latitude", "longitude",
    "minimum-temperature", "fruit-saturation-pressure", "new-shoot-axial-fraction",
    "light-source", "light-csv", "diffuse-fraction", "peak-ppfd", "sky-model",
    "sky-zenith-bands", "sky-azimuth-sectors", "rays", "checkpoint-days",
])
const COMPLETION_STATUS = Dict("check" => "CHECK_PASSED", "run" => "RUN_COMPLETE")
const PROGRESS_LINE = Regex(
    raw"^\[(?<clock>[^\]]+)\]\s+(?<percent>\d+(?:\.\d+)?)% " *
    raw"\((?<accepted_hours>\d+)/(?<total_hours>\d+) h\) \| " *
    raw"(?<stage>[^|]+?) \| Weather (?<weather_time>[^|]+?) \| " *
    raw"Elapsed (?<elapsed>[^|]+?) \| Remaining (?<remaining>[^|]+?) \| " *
    raw"ETA (?<eta>[^|]+?) \| CPU \(Julia\) (?<cpu_percent>\d+%|n/a) \| " *
    raw"GPU \(device\) (?<gpu_percent>\d+%|n/a)$",
)
const STATUS_LINE = r"^status = \"([A-Z_]+)\"$"
const BACKEND_LINE = r"^Light backend: (cpu|metal|cuda)$"
const MAX_REQUEST_BYTES = 32768
const MAX_LOG_LINES = 100
const VIEWER_POLICY = "sandbox allow-scripts allow-downloads; default-src 'none'; " *
    "script-src 'unsafe-inline' 'wasm-unsafe-eval' blob:; style-src 'unsafe-inline'; " *
    "img-src data: blob:; worker-src blob:"

"""Translate only supported options to the CLI argument vector."""
function validate_options(options)
    options isa AbstractDict || throw(ArgumentError("Options must be a JSON object."))
    arguments = String[]
    for (option, submitted) in pairs(options)
        if option in ("leaf-temperature","fruit-temperature")
            submitted isa Bool || throw(ArgumentError("$option must be true or false."))
            submitted || push!(arguments, "--no-" * option)
            continue
        end
        option in VALUE_OPTIONS || throw(ArgumentError("Unsupported option: $option"))
        if isnothing(submitted) || submitted == ""
            continue
        end
        permitted = submitted isa AbstractString ||
            (submitted isa Real && !(submitted isa Bool) && isfinite(submitted)) ||
            (option == "parallel-light" && submitted isa Bool)
        permitted || throw(ArgumentError("Invalid value for $option."))
        value = string(submitted)
        length(value) <= 4096 && all(isprint, value) ||
            throw(ArgumentError("Invalid value for $option."))
        if option == "flowering-profile" && !(value in ("reference", "low", "high"))
            throw(ArgumentError("flowering-profile must be reference, low, or high."))
        end
        push!(arguments, "--" * option, value)
    end
    return arguments
end

function read_progress(line)
    fields = match(PROGRESS_LINE, line)
    isnothing(fields) && return nothing
    resource(name) = fields[name] == "n/a" ? nothing : parse(Int, chop(fields[name]))
    estimate(name) = fields[name] == "--" ? nothing : String(fields[name])
    return (
        percent=parse(Float64, fields["percent"]),
        accepted_hours=parse(Int, fields["accepted_hours"]),
        total_hours=parse(Int, fields["total_hours"]),
        stage=String(fields["stage"]),
        weather_time=String(fields["weather_time"]),
        elapsed=String(fields["elapsed"]),
        remaining=estimate("remaining"),
        eta=estimate("eta"),
        cpu_percent=resource("cpu_percent"),
        gpu_percent=resource("gpu_percent"),
        clock=String(fields["clock"]),
    )
end

function reported_status(path)
    isfile(path) || return nothing
    # The logged runner replaces this file atomically on each state transition.
    for line in eachline(path)
        found = match(STATUS_LINE, line)
        isnothing(found) || return String(found[1])
    end
    return nothing
end

mutable struct Job
    id::String
    mode::String
    log_directory::String
    console_path::String
    output_directory::Union{Nothing,String}
    command::Vector{String}
    process::Union{Nothing,Base.Process}
    progress::Union{Nothing,NamedTuple}
    backend::Union{Nothing,String}
    log_lines::Vector{String}
    log_offset::Int64
    lock::ReentrantLock
end

function start_job(dashboard, mode, arguments, directory)
    log_directory = joinpath(directory, "logs")
    console_path = joinpath(directory, "console.log")
    output_directory = mode == "check" ? nothing : joinpath(directory, "run")
    command = [dashboard.command_prefix; "--mode"; mode; "--log-dir"; log_directory; "--"; arguments]
    isnothing(output_directory) || append!(command, ["--output", output_directory])

    log_lines = String[]
    process = try
        open(console_path, "w") do log
            # Use the same pinned binary in a child process. Direct file
            # redirection lets it proceed independently of browser polling.
            child = Cmd(Cmd(command); dir=PROJECT_DIRECTORY, detach=true, ignorestatus=true)
            run(pipeline(child; stdin=devnull, stdout=log, stderr=log); wait=false)
        end
    catch err
        (err isa Base.IOError || err isa SystemError) || rethrow()
        push!(log_lines, "Could not launch Julia: " * sprint(showerror, err))
        nothing
    end
    return Job(basename(directory), mode, log_directory, console_path, output_directory, command,
        process, nothing, nothing, log_lines, 0, ReentrantLock())
end

status_path(job::Job) = joinpath(job.log_directory, "status.toml")
viewer_path(job::Job) = joinpath(job.output_directory, "viewer", "index.html")
database_path(job::Job) = joinpath(job.output_directory, "results.sqlite")

function receipt_path(job::Job)
    if !isnothing(job.output_directory) && reported_status(status_path(job)) == "RUN_COMPLETE"
        for folder in (joinpath(job.output_directory, "work"), job.output_directory)
            receipt = joinpath(folder, "run_receipt.toml")
            isfile(receipt) && return receipt
        end
    end
    return status_path(job)
end

function update_console!(job::Job, running)
    isfile(job.console_path) || return
    open(job.console_path) do log
        seek(log, job.log_offset)
        while !eof(log)
            line = readline(log; keep=true)
            running && !endswith(line, '\n') && break
            job.log_offset = position(log)
            clean = strip(line)
            isempty(clean) && continue
            push!(job.log_lines, first(clean, 4096))
            length(job.log_lines) > MAX_LOG_LINES && popfirst!(job.log_lines)
            progress = read_progress(clean)
            isnothing(progress) || (job.progress = progress)
            backend = match(BACKEND_LINE, clean)
            if !isnothing(backend)
                job.backend = String(backend[1])
            elseif startswith(clean, "Light backend auto selected CPU.")
                job.backend = "cpu"
            end
        end
    end
    return nothing
end

function display_command(arguments)
    # For display only. The actual execution always uses a Cmd argument vector.
    if Sys.iswindows()
        escaped = ("'" * replace(arg, "'" => "''") * "'" for arg in arguments)
        return "& " * join(escaped, " ")
    end
    escaped = ("'" * replace(arg, "'" => "'\"'\"'") * "'" for arg in arguments)
    return join(escaped, " ")
end

function snapshot(job::Job)
    return lock(job.lock) do
        running = !isnothing(job.process) && process_running(job.process)
        exit_code = isnothing(job.process) || running ? nothing : Int(job.process.exitcode)
        update_console!(job, running)
        completion_status = COMPLETION_STATUS[job.mode]
        status = reported_status(status_path(job))
        if running
            state = "running"
            status = something(status, "STARTING")
        elseif exit_code == 0 && status == completion_status
            state = "succeeded"
        else
            state = "failed"
            if !(status in ("FAILED", "FAILED_VERIFICATION"))
                status = isnothing(job.process) ? "LAUNCH_FAILED" : "FAILED"
            end
        end

        viewer_url = nothing
        if state == "succeeded" && !isnothing(job.output_directory) && isfile(viewer_path(job))
            viewer_url = "/results/$(job.id)/index.html"
        end
        database_url = !isnothing(viewer_url) && isfile(database_path(job)) ?
            "/api/jobs/$(job.id)/results.sqlite" : nothing
        return (
            id=job.id, mode=job.mode, state=state, status=status, exit_code=exit_code,
            progress=job.progress, backend=job.backend, logs=copy(job.log_lines),
            log_directory=job.log_directory, output_directory=job.output_directory,
            viewer_url=viewer_url, database_url=database_url, command=display_command(job.command),
            receipt_url=isfile(receipt_path(job)) ? "/api/jobs/$(job.id)/receipt" : nothing,
            log_url=isfile(job.console_path) ? "/api/jobs/$(job.id)/log" : nothing,
        )
    end
end

struct Dashboard
    command_prefix::Vector{String}
    work_directory::String
    jobs::Dict{String,Job}
    ids::Vector{String}
    lock::ReentrantLock
end

function Dashboard(work_directory)
    entrypoint = isfile(joinpath(PROJECT_DIRECTORY, "run_logged.jl")) ?
        "run_logged.jl" : "tools/run_log/run_logged.jl"
    executable = [joinpath(Sys.BINDIR, Base.julia_exename()), "--startup-file=no"]
    return Dashboard([executable; entrypoint], work_directory,
        Dict{String,Job}(), String[], ReentrantLock())
end

function create_job(dashboard::Dashboard, request)
    request isa AbstractDict && all(key -> key in ("mode", "options"), keys(request)) ||
        throw(ArgumentError("Provide a mode and an options object."))
    mode = get(request, "mode", nothing)
    mode isa AbstractString && haskey(COMPLETION_STATUS, mode) ||
        throw(ArgumentError("Mode must be check or run."))
    options = get(request, "options", Dict{String,Any}())
    arguments = validate_options(options)
    job = lock(dashboard.lock) do
        mkpath(dashboard.work_directory)
        date = Dates.format(now(UTC), dateformat"yyyymmddTHHMMSS")
        directory = mktempdir(dashboard.work_directory; prefix="$mode-$(date)Z-", cleanup=false)
        job = start_job(dashboard, String(mode), arguments, directory)
        dashboard.jobs[job.id] = job
        push!(dashboard.ids, job.id)
        return job
    end
    return snapshot(job)
end

function job_snapshots(dashboard::Dashboard)
    jobs = lock(dashboard.lock) do
        [dashboard.jobs[id] for id in Iterators.reverse(dashboard.ids)]
    end
    return snapshot.(jobs)
end

find_job(dashboard, id) = lock(() -> get(dashboard.jobs, id, nothing), dashboard.lock)

function start_response(stream, status, content_type, length; viewer=false)
    HTTP.setstatus(stream, status)
    HTTP.setheader(stream, "Cache-Control" => "no-store")
    HTTP.setheader(stream, "Connection" => "close")
    HTTP.setheader(stream, "Content-Type" => content_type)
    HTTP.setheader(stream, "Content-Length" => string(length))
    HTTP.setheader(stream, "X-Content-Type-Options" => "nosniff")
    HTTP.setheader(stream, "X-Frame-Options" => "DENY")
    HTTP.setheader(stream, "Referrer-Policy" => "no-referrer")
    viewer && HTTP.setheader(stream, "Content-Security-Policy" => VIEWER_POLICY)
    HTTP.startwrite(stream)
    return nothing
end

function send_json(stream, status, payload)
    content = JSON.json(payload)
    start_response(stream, status, "application/json; charset=utf-8", ncodeunits(content))
    write(stream, content)
    return nothing
end

send_error(stream, status, message) = send_json(stream, status, (error=message,))

function send_file(stream, path, content_type; viewer=false)
    isfile(path) || return send_error(stream, 404, "File not found.")
    open(path) do file
        remaining = filesize(file)
        start_response(stream, 200, content_type, remaining; viewer)
        # Keep large viewer files and logs on disk as the response is sent.
        while remaining > 0
            block = read(file, min(remaining, 65536))
            isempty(block) && break
            write(stream, block)
            remaining -= length(block)
        end
    end
    return nothing
end

function send_viewer(stream, job, requested)
    isnothing(snapshot(job).viewer_url) && return send_error(stream, 404, "Page not found.")
    # The viewer can link to its CSVs and license. Resolve any symlinks,
    # and keep serving scoped to the viewer directory for this job.
    decoded = HTTP.URIs.unescapeuri(join(requested, "/"))
    occursin('\0', decoded) && return send_error(stream, 404, "Page not found.")
    folder = realpath(joinpath(job.output_directory, "viewer"))
    candidate = joinpath(folder, decoded)
    isfile(candidate) || return send_error(stream, 404, "Page not found.")
    resolved = realpath(candidate)
    relative = relpath(resolved, folder)
    (isabspath(relative) || first(splitpath(relative)) == "..") &&
        return send_error(stream, 404, "Page not found.")
    ext = lowercase(splitext(resolved)[2])
    content_type = if ext == ".html"
        "text/html; charset=utf-8"
    elseif ext == ".csv"
        "text/csv; charset=utf-8"
    elseif ext in (".txt", ".json")
        "text/plain; charset=utf-8"
    else
        "application/octet-stream"
    end
    return send_file(stream, resolved, content_type; viewer=(ext == ".html"))
end

function handle_get(stream, dashboard, path)
    if haskey(STATIC_FILES, path)
        filename, content_type = STATIC_FILES[path]
        return send_file(stream, joinpath(DASHBOARD_DIRECTORY, filename), content_type)
    elseif path == "/api/jobs"
        return send_json(stream, 200, (jobs=job_snapshots(dashboard),))
    end

    parts = split(path, '/'; keepempty=false)
    if length(parts) in (3, 4) && parts[1] == "api" && parts[2] == "jobs"
        job = find_job(dashboard, parts[3])
        if !isnothing(job)
            length(parts) == 3 && return send_json(stream, 200, snapshot(job))
            parts[4] == "receipt" && return send_file(stream, receipt_path(job), "text/plain; charset=utf-8")
            parts[4] == "log" && return send_file(stream, job.console_path, "text/plain; charset=utf-8")
            if parts[4] == "results.sqlite" && !isnothing(snapshot(job).database_url)
                return send_file(stream, database_path(job), "application/vnd.sqlite3")
            end
        end
    elseif length(parts) >= 3 && parts[1] == "results"
        job = find_job(dashboard, parts[2])
        isnothing(job) || return send_viewer(stream, job, parts[3:end])
    end
    return send_error(stream, 404, "Page not found.")
end

function handle_post(stream, dashboard, hosts, request)
    origin = HTTP.header(request, "Origin")
    local_origin = isempty(origin) || any(host -> origin == "http://" * host, hosts)
    HTTP.header(request, "X-Citrus-Request") == "dashboard" && local_origin ||
        return send_error(stream, 403, "Use the local dashboard to start a job.")
    content_type = lowercase(strip(first(split(HTTP.header(request, "Content-Type"), ';'))))
    content_type == "application/json" || return send_error(stream, 415, "Expected JSON.")
    length = tryparse(Int, HTTP.header(request, "Content-Length"))
    if isnothing(length) || !(1 <= length <= MAX_REQUEST_BYTES) ||
            !isempty(HTTP.header(request, "Transfer-Encoding"))
        return send_error(stream, 400, "Invalid request length.")
    end
    body = try
        read!(stream, Vector{UInt8}(undef, length))
    catch err
        err isa EOFError || rethrow()
        return send_error(stream, 400, "Incomplete request body.")
    end
    request_body = try
        JSON.parse(String(body))
    catch err
        err isa InterruptException && rethrow()
        return send_error(stream, 400, "Invalid JSON.")
    end
    job = try
        create_job(dashboard, request_body)
    catch err
        err isa ArgumentError && return send_error(stream, 400, err.msg)
        (err isa Base.IOError || err isa SystemError) || rethrow()
        return send_error(stream, 500, sprint(showerror, err))
    end
    return send_json(stream, 202, job)
end

function handle_request(stream, dashboard, hosts)
    request = stream.message
    lowercase(HTTP.header(request, "Host")) in hosts ||
        return send_error(stream, 403, "Open the dashboard on localhost.")
    if request.method == "GET"
        return handle_get(stream, dashboard, HTTP.URI(request.target).path)
    elseif request.method == "POST" && request.target == "/api/jobs"
        return handle_post(stream, dashboard, hosts, request)
    end
    return send_error(stream, 404, "Page not found.")
end

function start_server(port, work_directory)
    dashboard = Dashboard(work_directory)
    listener = Sockets.listen(ip"127.0.0.1", port)
    bound_port = Int(last(getsockname(listener)))
    hosts = ("127.0.0.1:$bound_port", "localhost:$bound_port")
    server = HTTP.listen!(listener; readtimeout=15) do stream
        handle_request(stream, dashboard, hosts)
    end
    return server, bound_port
end

function main(args=ARGS)
    if args == ["--help"] || args == ["-h"]
        println("Usage: julia --project=tools/dashboard tools/dashboard/serve.jl [--port PORT] [--work-dir PATH]")
        println("Serve the dashboard locally (default port 8765; job parent runs/dashboard).")
        return
    end
    VERSION == JULIA_VERSION || error("Start the dashboard with Julia $JULIA_VERSION.")

    options = Dict{String,String}()
    iseven(length(args)) || throw(ArgumentError("Provide a value for each option. Use --help."))
    for index in 1:2:length(args)
        name = args[index]
        name in ("--port", "--work-dir") || throw(ArgumentError("Unknown option: $name"))
        haskey(options, name) && throw(ArgumentError("Duplicate option: $name"))
        options[name] = args[index + 1]
    end
    port = tryparse(Int, get(options, "--port", "8765"))
    !isnothing(port) && 0 <= port <= 65535 || throw(ArgumentError("Port must be between 0 and 65535."))
    directory = abspath(PROJECT_DIRECTORY, expanduser(get(options, "--work-dir", "runs/dashboard")))
    server, bound_port = start_server(port, directory)
    println("CitrusFSPM dashboard: http://127.0.0.1:$bound_port")
    println("Job directories: $directory")
    flush(stdout)
    try
        wait(server)
    catch err
        err isa InterruptException || rethrow()
    finally
        HTTP.forceclose(server)
    end
    return nothing
end

end # module

if abspath(PROGRAM_FILE) == @__FILE__
    CitrusDashboard.main()
end
