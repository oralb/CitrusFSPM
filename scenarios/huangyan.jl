const RELEASE = normpath(joinpath(@__DIR__, ".."))
include(joinpath(RELEASE, "src/pipeline/run.jl"))
data = joinpath(RELEASE, "data/huangyan")
options = ["--start-date","1999-01-01","--end-date","2000-12-03",
    "--weather",joinpath(data,"huangyan_1999_2000_hourly.csv"),"--fruit-weather",joinpath(data,"huangyan_1999_2000_organ_weather.csv"),
    "--fruit-map-date","2000-09-01","--par-forcing-description","NASA POWER daily PAR with ERA5 hourly shortwave weighting and diffuse fraction",
    "--minimum-temperature","raw","--latitude",string(28+38/60+36/3600),"--longitude",string(121+9/60+30/3600),
    "--reserve-trunk-maintenance","--fruit-active-clock","s2_miyagawa","--fruit-vmax","0.00515","--fruit-clock-scale","0.025",
    "--fruit-water-model","elastic","--fruit-water-hourly","--flowering-profile","high","--rays","2000",
    "--light-backend",get(ENV,"CITRUS_LIGHT_BACKEND","cpu"),"--threads",string(Threads.nthreads()),"--checkpoint-days","440"]
main(vcat(options,ARGS); export_viewer=false,record_leaf_light_hourly=false)
