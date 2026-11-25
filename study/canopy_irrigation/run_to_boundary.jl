# Execute the unmodified CitrusFSPM crop runner, optionally ending at a daily checkpoint.
package, cutoff = ARGS[1:2]
include(joinpath(package, "src", "pipeline", "run.jl"))
main(ARGS[3:end]; export_viewer=false, record_leaf_light_hourly=false,
     stop_after_days=cutoff == "end" ? nothing : parse(Int, cutoff))
