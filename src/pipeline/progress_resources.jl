"""
Optional, read-only resource telemetry for CLI progress displays.

    include("progress_resources.jl")
    sampler = ProgressResources.ResourceSampler(; gpu=:metal, minimum_interval_s=15)
    resources = ProgressResources.sample!(sampler)

`cpu_percent` is the Julia process's user + system CPU-time delta divided by
monotonic elapsed time. 100% means one CPU core; a multithreaded process can
exceed 100%. It includes compilation and excludes child-process CPU time.

`gpu_percent` is a driver-reported DEVICE-WIDE value, never a Julia-process
measurement. Apple IORegistry's sample period is undocumented. NVIDIA reports
the fraction of its recent device sample period with a kernel executing.
An absent/unsupported/invalid/ambiguous reading is `nothing`, not zero.

No GPU package is loaded, no privileged command is used, no monitor starts
at import/construction, and no model state is accessed. Call `sample!` only
from the progress/reporting path. Queries are cached until the minimum
interval expires. Each external query has a bounded wait and failure states.

Sources: Julia 1.12.7's bundled include/julia/uv.h (libuv 2.0.0-dev ABI),
https://docs.libuv.org/en/v1.x/misc.html and
https://docs.nvidia.com/deploy/nvidia-smi/ . The macOS property was observed
read-only on Apple M6/macOS 27.2.1; it is an undocumented driver interface and
may disappear or change on other systems. It is not a performance benchmark.
"""
module ProgressResources

export ResourceSampler, sample!

# Julia 1.12.7 bundles libuv 2, whose timeval has fixed-width fields. Retain
# the documented libuv 1 layout for other Julia runtimes rather than assuming
# C `long` has identical width on Unix and Windows.
struct UVTimeval2
    seconds::Int64
    microseconds::Int32
end
struct UVTimeval1
    seconds::Clong
    microseconds::Clong
end
struct UVRUsage{T}
    user::T
    system::T
    other_counters::NTuple{14,UInt64}
end

"Return process CPU seconds or an explicit unavailable state, without a subprocess."
function process_cpu_seconds()
    try
        major = ccall(:uv_version, Cuint, ()) >> 16
        if major == 2
            usage = Ref{UVRUsage{UVTimeval2}}()
            code = ccall(:uv_getrusage, Cint, (Ref{UVRUsage{UVTimeval2}},), usage)
        elseif major == 1
            usage = Ref{UVRUsage{UVTimeval1}}()
            code = ccall(:uv_getrusage, Cint, (Ref{UVRUsage{UVTimeval1}},), usage)
        else
            return (seconds=nothing, status="unsupported_libuv_abi")
        end
        code == 0 || return (seconds=nothing, status="uv_getrusage_failed_$(code)")
        user, system = usage[].user, usage[].system
        if user.seconds < 0 || system.seconds < 0 ||
                !(0 <= user.microseconds < 1_000_000) ||
                !(0 <= system.microseconds < 1_000_000)
            return (seconds=nothing, status="invalid_cpu_counter")
        end
        seconds = Float64(user.seconds) + Float64(system.seconds) +
            (Float64(user.microseconds) + Float64(system.microseconds)) / 1_000_000
        isfinite(seconds) || return (seconds=nothing, status="invalid_cpu_counter")
        (seconds=seconds, status="available")
    catch error
        error isa InterruptException && rethrow()
        (seconds=nothing, status="cpu_provider_unavailable")
    end
end

"A read-only subprocess with a timeout; no shell interpolation or privileged commands."
function bounded_read(command::Cmd, timeout_s::Float64)
    pipe = Pipe()
    process = nothing
    reader = nothing
    try
        process = run(pipeline(ignorestatus(command), stdout=pipe, stderr=devnull); wait=false)
        close(pipe.in)
        reader = @async try
            read(pipe, String)
        catch
            # Closing a timed-out query's pipe is expected, not a telemetry error.
            ""
        end
        state = timedwait(() -> process_exited(process), timeout_s; pollint=0.01)
        if state != :ok
            # These providers do not spawn workers. Terminate only this child.
            try kill(process, Base.SIGKILL) catch end
            return (text=nothing, status="query_timed_out")
        end
        wait(process)
        success(process) || return (text=nothing, status="query_failed")
        (text=fetch(reader), status="available")
    catch error
        error isa InterruptException && rethrow()
        (text=nothing, status="query_unavailable")
    finally
        if process !== nothing && !process_exited(process)
            try kill(process, Base.SIGKILL) catch end
        end
        # Closing the pipe also releases the async reader after failure/timeout.
        try close(pipe) catch end
    end
end

function valid_percent(text)
    value = tryparse(Float64, strip(text))
    value !== nothing && isfinite(value) && 0 <= value <= 100 ? value : nothing
end

"Parse only the exact driver percentage property, without substituting renderer/tiler metrics."
function parse_metal_devices(text::AbstractString)
    devices = NamedTuple[]
    for (index, stats) in enumerate(eachmatch(r"\"PerformanceStatistics\"\s*=\s*\{([^\n]*)\}", text))
        match_percent = match(r"\"Device Utilization %\"\s*=\s*([+\-0-9.eE]+)(?=\s*[,}])", stats.match)
        percent = match_percent === nothing ? nothing : valid_percent(match_percent.captures[1])
        push!(devices, (id="AGXAccelerator[$index]", percent=percent))
    end
    devices
end

"NVIDIA UUIDs identify devices; N/A and malformed values remain unavailable."
function parse_nvidia_devices(text::AbstractString)
    devices = NamedTuple[]
    for line in split(strip(text), '\n')
        isempty(strip(line)) && continue
        fields = split(line, ',')
        length(fields) == 2 || return NamedTuple[]
        identifier = strip(fields[1])
        startswith(identifier, "GPU-") || startswith(identifier, "MIG-") || return NamedTuple[]
        push!(devices, (id=String(identifier), percent=valid_percent(fields[2])))
    end
    devices
end

function summarize_devices(devices, source, sample_window)
    isempty(devices) && return (percent=nothing, status="metric_unavailable", source=source,
                                sample_window=sample_window, devices=devices)
    # Never silently average several GPUs or claim one is the selected compute device.
    length(devices) == 1 || return (percent=nothing, status="multiple_devices_not_selected", source=source,
                                    sample_window=sample_window, devices=devices)
    value = only(devices).percent
    (percent=value, status=value === nothing ? "metric_unavailable" : "available",
     source=source, sample_window=sample_window, devices=devices)
end

function gpu_snapshot(provider::Symbol, timeout_s::Float64)
    unavailable(status, source="none") = (percent=nothing, status=status, source=source,
                                           sample_window="unavailable", devices=NamedTuple[])
    provider == :none && return unavailable("disabled")
    if provider == :metal
        source = "macOS IORegistry AGXAccelerator Device Utilization %"
        Sys.isapple() || return unavailable("unsupported_platform", source)
        executable = "/usr/sbin/ioreg"
        isfile(executable) || return unavailable("provider_not_installed", source)
        result = bounded_read(`$executable -r -d 1 -c AGXAccelerator -l`, timeout_s)
        result.text === nothing && return unavailable(result.status, source)
        return summarize_devices(parse_metal_devices(result.text), source,
                                 "driver-reported snapshot; averaging window undocumented")
    elseif provider == :cuda
        source = "nvidia-smi utilization.gpu"
        executable = Sys.which("nvidia-smi")
        executable === nothing && return unavailable("provider_not_installed", source)
        result = bounded_read(`$executable --query-gpu=uuid,utilization.gpu --format=csv,noheader,nounits`, timeout_s)
        result.text === nothing && return unavailable(result.status, source)
        return summarize_devices(parse_nvidia_devices(result.text), source,
                                 "NVIDIA driver sample period, device dependent; not this CLI interval")
    end
    unavailable("unsupported_provider")
end

mutable struct ResourceSampler
    gpu::Symbol
    minimum_interval_s::Float64
    query_timeout_s::Float64
    previous_wall_ns::Union{Nothing,UInt64}
    previous_cpu_s::Union{Nothing,Float64}
    last_result::Union{Nothing,NamedTuple}
end

"""
    ResourceSampler(; gpu=:none, minimum_interval_s=15.0, query_timeout_s=0.5)

Construct without sampling or starting any task. `gpu` accepts `:none`,
`:metal`, or `:cuda`; pass the actual selected compute backend explicitly.
The first CPU sample establishes a baseline and reports `warming_up`.
"""
function ResourceSampler(; gpu::Symbol=:none, minimum_interval_s::Real=15.0,
                         query_timeout_s::Real=0.5)
    gpu in (:none, :metal, :cuda) || throw(ArgumentError("gpu must be :none, :metal or :cuda"))
    isfinite(minimum_interval_s) && minimum_interval_s >= 0 ||
        throw(ArgumentError("minimum_interval_s must be finite and nonnegative"))
    isfinite(query_timeout_s) && 0 < query_timeout_s <= 5 ||
        throw(ArgumentError("query_timeout_s must be finite and in (0,5] seconds"))
    ResourceSampler(gpu, Float64(minimum_interval_s), Float64(query_timeout_s), nothing, nothing, nothing)
end

"""
    sample!(sampler)

Returns `cpu_percent`, `gpu_percent`, separate status/source/scope fields,
`gpu_devices`, `cpu_sample_interval_s`, `sample_age_s`, and `cached`.
Call from one reporting task. Cached readings retain their age; unavailable
readings remain `nothing`. Telemetry does not infer GPU work from model timers.
"""
function sample!(sampler::ResourceSampler)
    wall = time_ns()
    elapsed = sampler.previous_wall_ns === nothing ? nothing :
        Float64(wall - sampler.previous_wall_ns) / 1e9
    if elapsed !== nothing && elapsed < sampler.minimum_interval_s && sampler.last_result !== nothing
        return merge(sampler.last_result, (cached=true, sample_age_s=elapsed))
    end
    cpu = process_cpu_seconds()
    percent = nothing
    cpu_status = cpu.status
    if cpu.seconds !== nothing
        if sampler.previous_cpu_s === nothing || elapsed === nothing || elapsed <= 0
            cpu_status = "warming_up"
        elseif cpu.seconds < sampler.previous_cpu_s
            cpu_status = "cpu_counter_reset"
        else
            percent = 100 * (cpu.seconds - sampler.previous_cpu_s) / elapsed
        end
    end
    sampler.previous_wall_ns = wall
    sampler.previous_cpu_s = cpu.seconds
    gpu = gpu_snapshot(sampler.gpu, sampler.query_timeout_s)
    result = (cpu_percent=percent, cpu_status=cpu_status,
        cpu_source="libuv process user+system CPU-time delta / monotonic wall-time delta",
        cpu_scope="Julia process; 100% = one CPU core; may exceed 100%; excludes child processes",
        cpu_sample_interval_s=elapsed, gpu_percent=gpu.percent, gpu_status=gpu.status,
        gpu_source=gpu.source, gpu_scope="device-wide; not Julia-process attribution",
        gpu_sample_window=gpu.sample_window, gpu_devices=gpu.devices,
        sampled_monotonic_ns=wall, sample_age_s=0.0, cached=false)
    sampler.last_result = result
    result
end

end # module ProgressResources
