# One unpruned, rain-fed tree. March 2015 planting and five calendar anniversaries.
const RELEASE = normpath(joinpath(@__DIR__, ".."))
include(joinpath(RELEASE, "src/pipeline/run.jl"))
function five_years(args)
    backend = get(ENV, "CITRUS_LIGHT_BACKEND", "cpu")
    weather = joinpath(RELEASE, "data", "optional", "weather")
    options = ["--start-date","2015-03-01","--end-date","2020-03-01",
        "--weather",joinpath(weather,"namwon_2015_2025_hourly_with_precipitation.csv"),
        "--thermal-weather",joinpath(weather,"namwon_2015_2025_leaf_energy_hourly.csv"),
        "--fruit-weather",joinpath(weather,"namwon_2015_2025_canopy_fruit_weather.csv"),
        "--minimum-temperature","raw","--reserve-trunk-maintenance","--soil-type","volcanic-ash",
        "--fruit-water-model","elastic","--fruit-active-clock","s2_miyagawa",
        "--fruit-vmax","0.00515","--fruit-clock-scale","0.025","--flowering-profile","high",
        "--rays","2000","--light-backend",backend,"--threads",string(Threads.nthreads()),
        "--checkpoint-days","90"]
    append!(options, args)
    main(options;export_viewer=false,record_leaf_light_hourly=false)
end
five_years(ARGS)
