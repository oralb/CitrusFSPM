using Dates, SHA, Test
include("../src/pipeline/run.jl")
include("../src/thermal/fruit_weather_input.jl")
include("../src/viewer/viewer.jl")

@testset "Sparse frost logs and registered bud geometry" begin
    mktempdir() do folder
        log=joinpath(folder,"organ_frost_hourly.csv")
        @test !CitrusInteractiveViewer.has_frost_records(log)
        write(log,"timestamp_kst,kind,organ_id\n\n")
        @test !CitrusInteractiveViewer.has_frost_records(log)
        open(io -> println(io,"2015-12-25T00:00:00,bud,2000001"),log,"a")
        @test CitrusInteractiveViewer.has_frost_records(log)

        registry=joinpath(folder,"flower_bud_sites.csv")
        write(registry,"flower_id,parent_id,node_rank\n2000001,102,6\n2000002,103,5\n")
        receipt=Dict("flower_bud_sites_sha256"=>bytes2hex(sha256(read(registry))))
        ids=Set(["2000001"])
        @test CitrusInteractiveViewer.frost_bud_sites(receipt,ids,nothing,folder)==Dict("2000001"=>[102,6])
        @test isempty(CitrusInteractiveViewer.frost_bud_sites(Dict(),ids,nothing,folder))
        open(io -> println(io,"2000003,104,5"),registry,"a")
        @test_throws ErrorException CitrusInteractiveViewer.frost_bud_sites(receipt,ids,nothing,folder)
    end
end

@testset "Default organ temperatures and explicit historical modes" begin
    defaults=parse_options(String[])
    @test leaf_temperature_enabled(defaults) && fruit_temperature_enabled(defaults)
    @test leaf_temperature_enabled(parse_options(["--frost-mode","history"]))
    @test leaf_temperature_enabled(parse_options(["--leaf-temperature-date","2016-01-24"]))
    @test !leaf_temperature_enabled(parse_options(["--no-leaf-temperature","--light-source","synthetic"]))
    @test !fruit_temperature_enabled(parse_options(["--no-fruit-temperature"]))
    @test_throws ErrorException parse_options(["--no-leaf-temperature","--leaf-temperature"])
    @test_throws ErrorException parse_options(["--no-fruit-temperature","--fruit-weather","x.csv"])
    @test_throws ErrorException parse_options(["--no-leaf-temperature","--leaf-temperature-date","2016-01-24"])
    @test_throws ErrorException parse_options(["--light-source","synthetic"])
    @test_throws ErrorException parse_options(["--export-only","saved","--no-fruit-temperature"])
    @test haskey(parse_options(["--export-only","saved"]),"export-only")
    sample=joinpath(REPOSITORY_DIRECTORY,"data/samples/namwon_2015-01-01_48h.csv")
    digest=bytes2hex(open(sha256,sample))
    @test digest==NAMWON_SAMPLE_SHA256 && namwon_thermal_reference(defaults,digest)
    @test !namwon_thermal_reference(Dict("latitude"=>"28.6"),digest)
    @test isfile(resolve_fruit_weather_path(defaults,sample,digest))
    @test isfile(resolve_thermal_input_paths(defaults,sample,digest).thermal_weather)
    @test resolve_thermal_input_paths(Dict("fruit-weather"=>"alternate.csv"),sample,digest).thermal_weather==NAMWON_SAMPLE_ORGAN_WEATHER
    @test resolve_fruit_weather_path(defaults,sample,digest)==NAMWON_SAMPLE_ORGAN_WEATHER
    mktempdir() do folder
        weather=joinpath(folder,"other_site.csv");write(weather,"custom input")
        @test isnothing(resolve_fruit_weather_path(defaults,weather,"custom"))
        @test isnothing(resolve_thermal_input_paths(defaults,weather,"custom").thermal_weather)
        companion=joinpath(folder,"canopy_fruit_weather.csv")
        t=DateTime(2016,1,1);period=(start_timestamp=t,end_timestamp=t+Hour(2))
        header="timestamp_kst,wind_2m_m_s,up_lw_W_m2,down_lw_W_m2,global_W_m2,diffuse_W_m2,up_sw_W_m2"
        rows=[string(t+Hour(h),",2,350,300,45,20,5") for h in 0:1]
        write(companion,join([header;rows],"\n")*"\n")
        @test resolve_fruit_weather_path(defaults,weather,"custom")==companion
        @test resolve_thermal_input_paths(defaults,weather,"custom").thermal_weather==companion
        @test FruitWeatherInput.read_weather(companion;period)[t].down_lw_W_m2==300
        write(companion,join([header,rows[1]],"\n")*"\n")
        @test_throws ErrorException FruitWeatherInput.read_weather(companion;period)
        write(companion,join([header,rows[1],rows[1],rows[2]],"\n")*"\n")
        @test_throws ErrorException FruitWeatherInput.read_weather(companion;period)
    end
end

@testset "SQLite retention defaults and opt-outs" begin
    withenv("CITRUS_KEEP_WORK"=>nothing) do
        @test !keep_work(parse_options(String[]))
        @test keep_work(parse_options(["--keep-work"]))
        @test keep_work(parse_options(["--native-layout"]))
        @test keep_work(parse_options(["--frost-replay","input.csv","--output","new","--keep-work"]))
    end
    withenv("CITRUS_KEEP_WORK"=>"1") do
        @test keep_work(parse_options(String[]))
    end
end
