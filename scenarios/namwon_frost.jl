# Reproduce a Namwon air-cooling treatment from a new January 2015 planting.
# Example: ./run.sh script scenarios/namwon_frost.jl february -10 runs/feb10
using Dates
const RELEASE = normpath(joinpath(@__DIR__, ".."))
include(joinpath(RELEASE,"src/pipeline/run.jl"))
module FrostScenarioWeather
include(joinpath(@__DIR__,"../src/pipeline/weather_input.jl"))
end

function winter_trial(args)
    (length(args)==3 || (length(args)==4 && last(args)=="--check-inputs") || (length(args)==5 && args[4]=="--boundary")) ||
        error("Usage: namwon_frost.jl december|february 0|-1|-3|-5|-10|day0-night-10 NEW_DIRECTORY [--check-inputs | --boundary STATE.toml]")
    periods=Dict("december"=>Date(2015,12,25),"february"=>Date(2016,2,14))
    begin_day=periods[args[1]]
    day_night=args[2]=="day0-night-10"
    delta=day_night ? 0 : parse(Int,args[2])
    delta in (0,-1,-3,-5,-10) || error("unknown air offset")
    folder=abspath(args[3]);ispath(folder) && error("choose a new directory")
    finish=begin_day+Day(3)
    weather=joinpath(RELEASE,"data","optional","weather")
    original=joinpath(weather,"namwon_2015_2025_hourly_with_precipitation.csv")
    mkpath(folder)
    trial_weather=joinpath(folder,"namwon_hourly.csv")
    open(original) do source
        open(trial_weather,"w") do out
            header=readline(source);println(out,header)
            parse_row=FrostScenarioWeather.HourlyWeatherInput.parse_csv_line
            columns=parse_row(header)
            date_i=findfirst(==("timestamp_kst"),columns);temp_i=findfirst(==("air_temperature_C"),columns)
            radiation_i=findfirst(==("shortwave_global_horizontal_Wh_m2"),columns)
            for line in eachline(source)
                values=parse_row(line); t=Date(DateTime(values[date_i]))
                t>=finish && break
                if begin_day<=t && (day_night || delta!=0)
                    values[temp_i]=day_night ? (parse(Float64,values[radiation_i])>0 ? "0" : "-10") : string(parse(Float64,values[temp_i])+delta)
                    println(out,join(("\""*replace(x,"\""=>"\"\"")*"\"" for x in values),','))
                else
                    println(out,line)
                end
            end
        end
    end
    options=["--start-date","2015-01-01","--end-date",string(finish),"--weather",trial_weather,
        "--thermal-weather",joinpath(weather,"namwon_2015_2025_leaf_energy_hourly.csv"),
        "--fruit-weather",joinpath(weather,"namwon_2015_2025_canopy_fruit_weather.csv"),
        "--minimum-temperature","raw","--frost-mode","history","--reserve-trunk-maintenance",
        "--soil-type","volcanic-ash","--fruit-water-model","elastic","--fruit-active-clock","s2_miyagawa",
        "--fruit-vmax","0.00515","--fruit-clock-scale","0.025","--flowering-profile","high",
        "--rays","2000","--light-backend",get(ENV,"CITRUS_LIGHT_BACKEND","cpu"),
        "--threads",string(Threads.nthreads()),"--output",joinpath(folder,"canopy")]
    if length(args)==5
        # The published windows begin from this exact January-planted tree.
        # Boundary installation runs in a separate Julia process as the two
        # entry points have distinct module identities.
        pointer=abspath(args[5])
        isfile(pointer) || error("missing canopy checkpoint pointer")
        init_script=joinpath(RELEASE,"study/canopy_irrigation/run_to_boundary.jl")
        run(`$(Base.julia_cmd()) --threads=$(Threads.nthreads()) --project=$RELEASE $init_script $RELEASE 0 $options`)
        boundary_script=joinpath(RELEASE,"study/canopy_irrigation/establish_boundary.jl")
        run(`$(Base.julia_cmd()) --threads=$(Threads.nthreads()) --project=$RELEASE $boundary_script $RELEASE $pointer $(joinpath(folder,"canopy")) carry $original`)
        push!(options,"--resume")
    elseif length(args)==4
        push!(options,"--check-inputs")
    end
    main(options;export_viewer=false,record_leaf_light_hourly=false)
end
winter_trial(ARGS)
