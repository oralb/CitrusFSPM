# January-planted reference for winter leaf exposure and August fruit surface temperatures.
const RELEASE = normpath(joinpath(@__DIR__, ".."))
include(joinpath(RELEASE, "src/pipeline/run.jl"))
weather=joinpath(RELEASE,"data/optional/weather")
options=["--start-date","2015-01-01","--end-date","2017-01-01","--weather",joinpath(weather,"namwon_2015_2025_hourly_with_precipitation.csv"),
    "--thermal-weather",joinpath(weather,"namwon_2015_2025_leaf_energy_hourly.csv"),
    "--fruit-weather",joinpath(weather,"namwon_2015_2025_canopy_fruit_weather.csv"),"--fruit-map-date","2016-08-12",
    "--reserve-trunk-maintenance","--minimum-temperature","raw","--soil-type","volcanic-ash","--fruit-water-model","elastic",
    "--fruit-active-clock","s2_miyagawa","--fruit-vmax","0.00515","--fruit-clock-scale","0.025","--fruit-water-hourly",
    "--flowering-profile","high","--light-backend",get(ENV,"CITRUS_LIGHT_BACKEND","cpu"),"--rays","2000",
    "--threads",string(Threads.nthreads()),"--checkpoint-days","120"]
main(vcat(options,ARGS);export_viewer=false,record_leaf_light_hourly=false)
