module FrostInput

using Dates, SHA, TOML
import ..OrganFrost as F
import ..HourlyWeatherInput: parse_csv_line

function csv_rows(f, path)
    open(path) do io
        header = parse_csv_line(replace(readline(io),'\ufeff'=>""))
        allunique(header) || error("duplicate columns in $path")
        for (i,line) in enumerate(eachline(io))
            isempty(strip(line)) && continue
            values = parse_csv_line(line)
            length(values)==length(header) || error("wrong field count at $path line $(i+1)")
            f(Dict(zip(header,values)))
        end
    end
end

function number(r,k)
    s=get(r,k,"")
    isempty(s) && return nothing
    v=parse(Float64,s)
    isfinite(v) || error("nonfinite $k")
    v
end
optional_id(r,k) = isempty(get(r,k,"")) ? nothing : parse(Int,r[k])
function timestamp(r)
    t=DateTime(r["timestamp_kst"])
    t==floor(t,Hour) || error("frost inputs require whole hours in KST")
    t
end

function exposure(r)
    kind=Symbol(r["kind"])
    kind in (:leaf,:bud,:root,:shoot) || error("unknown frost organ $kind")
    id=parse(Int,r["organ_id"])
    id>0 || error("invalid organ ID")
    temp=number(r,"temperature_C")
    source=strip(r["temperature_source"])
    !isnothing(temp) && isempty(source) && error("supply tissue temperature provenance")
    depth=number(r,"soil_depth_m")
    kind==:root && !isnothing(temp) && (isnothing(depth) || depth<=0) &&
        error("root temperature needs the positive measurement depth in m")
    stage=get(r,"bud_stage","")
    len=number(r,"bud_length_mm")
    isnothing(len) || len>=0 || error("negative bud length")
    if !isempty(stage)
        stage in ("short","long","late") || error("unknown bud stage $stage")
        lo,hi=F.TABLE["bud"][stage]["length_mm"]
        isnothing(len) || lo<=len<=hi || error("bud stage disagrees with length")
    else
        stage=F.bud_stage(len)
    end
    parent=optional_id(r,"parent_id"); rank=optional_id(r,"node_rank")
    (isnothing(parent) == isnothing(rank)) && (isnothing(parent) || min(parent,rank)>0) ||
        error("bud attachment needs both a positive parent stem ID and node rank")
    F.Exposure(;kind,id,temperature=temp,source,age=number(r,"age_days"),cohort=get(r,"cohort",""),
        flush=get(r,"flush",""),stage,depth,parent,rank,fraction=number(r,"living_fraction"),
        fraction_source=get(r,"fraction_source",""),last_live_node=optional_id(r,"last_live_node"))
end

function read_exposures(path)
    hours = Dict{DateTime,Dict{F.Key,F.Exposure}}()
    isnothing(path) && return hours
    attachments=Dict{F.Key,Tuple{Int,Int}}()
    root_depths=Dict{Int,Float64}()
    csv_rows(path) do r
        if haskey(r,"leaf_id") && haskey(r,"leaf_temperature_C") && !haskey(r,"organ_id")
            r["kind"]="leaf"; r["organ_id"]=r["leaf_id"]; r["temperature_C"]=r["leaf_temperature_C"]
            r["temperature_source"]="modeled_leaf_energy_balance"
        end
        x=exposure(r); t=timestamp(r); key=(x.kind,x.id)
        row=get!(() -> Dict{F.Key,F.Exposure}(),hours,t)
        haskey(row,key) && error("duplicate exposure for $key at $t")
        if !isnothing(x.parent)
            site=(x.parent,x.rank)
            get!(attachments,key,site)==site || error("bud attachment changed for $key")
        end
        if x.kind==:root && !isnothing(x.depth)
            get!(root_depths,x.id,x.depth)==x.depth || error("depth changed for root ID $(x.id)")
        end
        row[key]=x
    end
    isempty(hours) && error("no organ exposures in $path")
    hours
end

# Read weather independently of the crop biochemical domain. Only pre-event
# temperatures are used. A gap is retained, never replaced by an artificial winter.
function air_temperatures(path, from, until; floor_C=nothing)
    air=Dict{DateTime,Union{Nothing,Float64}}()
    isnothing(path) && return air
    csv_rows(path) do r
        t=timestamp(r)
        from<=t<=until || return
        haskey(air,t) && error("duplicate frost air history at $t")
        value=number(r,"air_temperature_C")
        get(r,"temperature_usable","true") in ("false","0") && (value=nothing)
        air[t]=isnothing(value) || isnothing(floor_C) ? value : max(value,floor_C)
    end
    air
end

function prime!(state, air, first_hour)
    for t in first_hour-Hour(500):Hour(1):first_hour-Hour(1)
        F.record_air!(state,t,get(air,t,nothing))
    end
end

csvcell(x::Nothing)=""
csvcell(x)= "\"" * replace(string(x),"\""=>"\"\"") * "\""
function write_row(io,row)
    println(io,join((csvcell(getproperty(row,k)) for k in F.COLUMNS),','))
end
filehash(path)=bytes2hex(open(sha256,path))

function configure(options,weather_path,first_hour,end_hour,temperature_floor)
    organ_path=get(options,"frost-organs",nothing)
    profile_path=get(options,"frost-root-profile",nothing)
    exposures=read_exposures(organ_path)
    all(t->first_hour<=t<end_hour,keys(exposures)) || error("organ frost observation outside the selected run period")
    paths=String[F.TABLE_FILE,joinpath(@__DIR__,"organ_frost.jl"),@__FILE__,joinpath(@__DIR__,"frost_crop.jl")]
    isnothing(organ_path) || push!(paths,abspath(organ_path))
    isnothing(profile_path) || push!(paths,abspath(profile_path))
    prehistory=air_temperatures(weather_path,first_hour-Hour(500),first_hour-Hour(1);floor_C=temperature_floor)
    (; mode=options["frost-mode"], seed=parse(Int,get(options,"frost-seed",string(F.DEFAULT_SEED))),
       roots=F.read_root_profiles(profile_path),exposures,prehistory,paths,sparse=haskey(options,"frost-sparse"))
end

function replay(options)
    path=abspath(options["frost-replay"])
    observations=read_exposures(path)
    times=sort!(collect(keys(observations)))
    weather_path=get(options,"weather",nothing)
    air=air_temperatures(weather_path,first(times)-Hour(500),last(times))
    profiles_path=get(options,"frost-root-profile",nothing)
    profiles=F.read_root_profiles(profiles_path)
    state=F.State(options["frost-mode"],parse(Int,get(options,"frost-seed",string(F.DEFAULT_SEED))))
    prime!(state,air,first(times))
    out=abspath(options["output"])
    ispath(out) && error("choose a new frost output directory")
    mkpath(dirname(out))
    tempdir=mktempdir(dirname(out);cleanup=false)
    try
        assessments=Dict{String,Int}()
        open(joinpath(tempdir,"organ_frost_hourly.csv"),"w") do io
            println(io,join(F.COLUMNS,','))
            for t in first(times):Hour(1):last(times)
                inputs=get(observations,t,nothing)
                if !isnothing(inputs)
                    for key in sort!(collect(keys(inputs)))
                        row=F.assess!(state,t,inputs[key];root_profiles=profiles)
                        write_row(io,row)
                        assessments[row.assessment]=get(assessments,row.assessment,0)+1
                    end
                end
                F.record_air!(state,t,get(air,t,nothing))
            end
        end
        receipt=Dict("mode"=>state.mode,"seed"=>state.seed,"source_sha256"=>filehash(path),
            "table_sha256"=>filehash(F.TABLE_FILE),"start_kst"=>string(first(times)),"last_kst"=>string(last(times)),
            "weather_sha256"=>isnothing(weather_path) ? "" : filehash(weather_path),
            "root_profile_sha256"=>isnothing(profiles_path) ? "" : filehash(profiles_path),
            "assessments"=>assessments,"dead"=>[string(k,"/",id) for (k,id) in sort!(collect(state.dead))],
            "injured_surviving"=>[string(k,"/",id) for (k,id) in sort!(collect(setdiff(state.injured,state.dead)))],
            "scope"=>"Organ exposure replay; no whole-tree carbon trajectory or validation of orchard injury.")
        open(io->TOML.print(io,receipt;sorted=true),joinpath(tempdir,"frost_receipt.toml"),"w")
        mv(tempdir,out)
        return receipt
    finally
        isdir(tempdir) && rm(tempdir;recursive=true)
    end
end

end
