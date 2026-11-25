module CitrusRunProgress

using Dates, Printf
include("progress_resources.jl")
using .ProgressResources: ResourceSampler, sample!

export RunProgress, report!, select_gpu!

const DISPLAY_FORMAT = dateformat"yyyy-mm-dd HH:MM:SS"

mutable struct RunProgress{Resources}
    output::IO
    total_hours::Int
    started_ns::UInt64
    last_report_ns::UInt64
    last_rate_ns::UInt64
    last_rate_hours::Float64
    seconds_per_hour::Union{Nothing,Float64}
    resources::Resources
end

function RunProgress(total_hours::Int; output=stdout)
    now_ns = time_ns()
    resources = ResourceSampler(; gpu=:none)
    return RunProgress(output, total_hours, now_ns, now_ns, now_ns, 0., nothing, resources)
end

function select_gpu!(progress::RunProgress, backend::AbstractString)
    gpu = backend in ("metal", "cuda") ? Symbol(backend) : :none
    progress.resources = ResourceSampler(; gpu)
    return progress
end

function duration_text(seconds::Real)
    hours, remainder = divrem(round(Int, seconds), 3600)
    minutes, seconds = divrem(remainder, 60)
    return @sprintf("%02d:%02d:%02d", hours, minutes, seconds)
end

"Report accepted crop hours; estimated completion uses recent simulation speed."
function report!(progress::RunProgress, stage, accepted_hours, weather_time::DateTime;
        force=false, reset_rate=false, estimate=true)
    now_ns = time_ns()
    # This fast path runs once per weather hour of trace or integration.
    !force && !reset_rate && now_ns - progress.last_report_ns < 15_000_000_000 && return nothing
    if reset_rate
        progress.last_rate_ns = now_ns
        progress.last_rate_hours = accepted_hours
        progress.seconds_per_hour = nothing
    elseif estimate && accepted_hours > progress.last_rate_hours
        sample_seconds_per_hour = ((now_ns - progress.last_rate_ns) / 1e9) /
            (accepted_hours - progress.last_rate_hours)
        previous_rate = progress.seconds_per_hour
        progress.seconds_per_hour = isnothing(previous_rate) ? sample_seconds_per_hour :
            0.75 * previous_rate + 0.25 * sample_seconds_per_hour
        progress.last_rate_ns = now_ns
        progress.last_rate_hours = accepted_hours
    end

    current_kst = now(UTC) + Hour(9)
    remaining = "--"
    eta = "--"
    if estimate && !isnothing(progress.seconds_per_hour) && accepted_hours < progress.total_hours
        remaining_seconds = (progress.total_hours - accepted_hours) * progress.seconds_per_hour
        remaining = "~" * duration_text(remaining_seconds)
        eta = "~" * Dates.format(current_kst + Second(round(Int, remaining_seconds)), DISPLAY_FORMAT) * " KST"
    end

    resource_usage = sample!(progress.resources)
    cpu = isnothing(resource_usage.cpu_percent) ? "n/a" : @sprintf("%.0f%%", resource_usage.cpu_percent)
    gpu = isnothing(resource_usage.gpu_percent) ? "n/a" : @sprintf("%.0f%%", resource_usage.gpu_percent)
    percentage = 100 * accepted_hours / progress.total_hours
    elapsed = duration_text((now_ns - progress.started_ns) / 1e9)
    println(progress.output, "[", Dates.format(current_kst, DISPLAY_FORMAT), " KST] ",
        @sprintf("%6.2f%%", percentage), " (", round(Int, accepted_hours), "/", progress.total_hours, " h) | ",
        stage, " | Weather ", Dates.format(weather_time, DISPLAY_FORMAT), " KST | Elapsed ", elapsed,
        " | Remaining ", remaining, " | ETA ", eta, " | CPU (Julia) ", cpu, " | GPU (device) ", gpu)
    flush(progress.output)
    progress.last_report_ns = time_ns()
    return nothing
end

end # module CitrusRunProgress
