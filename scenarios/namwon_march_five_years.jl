# One unpruned, rain-fed tree. March 2015 planting and five calendar anniversaries.
const RELEASE = dirname(@__DIR__)
include(joinpath(RELEASE, "src/pipeline/run.jl"))
function five_years(args)
    smoke = !isempty(args) && first(args) == "--smoke"
    smoke && popfirst!(args)
    backend = smoke ? "cpu" : get(ENV, "CITRUS_LIGHT_BACKEND", "cpu")
    stop = smoke ? "2015-03-03" : "2020-03-01"
    weather = joinpath(RELEASE, "data", "optional", "weather")
    options = ["--start-date","2015-03-01","--end-date",stop,
        "--weather",joinpath(weather,"namwon_2015_2025_hourly_with_precipitation.csv"),
        "--thermal-weather",joinpath(weather,"namwon_2015_2025_leaf_energy_hourly.csv"),
        "--fruit-weather",joinpath(weather,"namwon_2015_2025_canopy_fruit_weather.csv"),
        "--minimum-temperature","raw","--reserve-trunk-maintenance","--soil-type","volcanic-ash",
        "--fruit-water-model","elastic","--fruit-active-clock","s2_miyagawa",
        "--fruit-vmax","0.00515","--fruit-clock-scale","0.025","--flowering-profile","high",
        "--rays","2000","--light-backend",backend,"--threads",string(Threads.nthreads()),
        "--checkpoint-days","90"]
    append!(options, args)
    main(options;export_viewer=smoke,record_leaf_light_hourly=smoke)
end
five_years(ARGS)
