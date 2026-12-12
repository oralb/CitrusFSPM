"Synthetic demonstration forcing, explicitly not observed Jeju weather. Times are local KST."
function synthetic_weather(start::DateTime,stop::DateTime;step=Hour(1),soil_psi=-.3,temperature_shift=0.,ppfd_scale=1.)
    out=Forcing[]
    for time in start:step:(stop-step)
        day=dayofyear(time);hour_fraction=hour(time)+minute(time)/60
        seasonal=16.0 + 9cos(2pi*(day-210)/365.25)
        temp=seasonal+3sin(2pi*(hour_fraction-9)/24)+temperature_shift
        light=max(0.,sin(pi*(hour_fraction-6)/12))
        ppfd=(6<=hour_fraction<=18) ? 1200light*ppfd_scale : 0.
        vpd=.35+1.3max(light,0.)
        psi=soil_psi isa Function ? soil_psi(time) : soil_psi
        push!(out,Forcing(time,temp,ppfd,vpd,420.,101.325,psi))
    end
    out
end

"Strict input CSV schema: time,Tair_C,PPFD_umol_m2_s,VPD_kPa,CO2_umol_mol,pressure_kPa,soil_psi_MPa."
function load_weather(path)
    lines=readlines(path);header=split(lines[1],',')
    header==["time","Tair_C","PPFD_umol_m2_s","VPD_kPa","CO2_umol_mol","pressure_kPa","soil_psi_MPa"] || error("Unexpected forcing CSV header")
    out=Forcing[]
    for line in lines[2:end]
        isempty(strip(line)) && continue
        fields=split(line,',');length(fields)==7 || error("Malformed forcing row")
        push!(out,Forcing(DateTime(fields[1]),parse.(Float64,fields[2:end])...))
    end
    out
end

csvvalue(v) = begin
    s=string(v)
    occursin(r"[,\"\n]",s) ? "\""*replace(s,"\""=>"\"\"")*"\"" : s
end
function write_csv(path,rows)
    open(path,"w") do io
        isempty(rows) && return
        println(io,join(string.(keys(rows[1])),','))
        for row in rows;println(io,join(csvvalue.(values(row)),','));end
    end
end

function organ_records(t::Tree)
    rows=NamedTuple[]
    for w in t.wood
        push!(rows,(id=w.id,parent=w.parent==0 ? 0 : t.wood[w.parent].id,kind="wood",alive=w.alive,
            born=w.born,length_m=w.length,radius_m=w.radius,dm_g=w.dm,count=w.count,x=w.tip[1],y=w.tip[2],z=w.tip[3]))
    end
    for l in t.leaves
        pos=leaf_position(t,l)
        push!(rows,(id=l.id,parent=t.wood[l.parent].id,kind="leaf",alive=l.alive,
            born=l.born,length_m=0.,radius_m=0.,dm_g=l.dm,count=l.count,x=pos[1],y=pos[2],z=pos[3]))
    end
    rows
end

function source_hashes()
    hashes=Dict{String,String}()
    for dir in ("src","config","evidence","data/plant","data/optics")
        for (root,_,files) in walkdir(joinpath(PACKAGE_ROOT,dir))
            for file in files
                path=joinpath(root,file);hashes[relpath(path,PACKAGE_ROOT)]=bytes2hex(sha256(read(path)))
            end
        end
    end
    for filename in ("Project.toml","Manifest.toml")
        file=joinpath(PACKAGE_ROOT,filename)
        isfile(file) && (hashes[filename]=bytes2hex(sha256(read(file))))
    end
    hashes
end

_development_serializable(x::NamedTuple)=Dict(String(k)=>_development_serializable(v) for (k,v) in pairs(x) if !isnothing(v))
_development_serializable(x::Union{Tuple,AbstractVector})=[_development_serializable(v) for v in x]
_development_serializable(x::Symbol)=String(x)
_development_serializable(x)=x

function write_results(result,p::Parameters,directory;seed=result.tree.seed,forcing_source="synthetic demonstration",input_path=nothing)
    seed==result.tree.seed || error("Exported seed must equal the actual initialization seed")
    result.session.status==:failed && throw(ArgumentError(
        "The session failed after partial Tree mutation; restore a checkpoint before exporting its state"))
    result.tree.time==result.end_time || throw(ArgumentError(
        "The live Tree advanced after this result; export each chunk before continuing its session"))
    effective_parameter_hash(p)==result.session_metadata["parameter_sha256"] ||
        throw(ArgumentError("Export parameters differ from the simulated parameter set"))
    mkpath(directory)
    write_csv(joinpath(directory,"tree_hourly.csv"),result.tree_records)
    weather_path=joinpath(directory,"weather_input.csv")
    write_csv(weather_path,[(time=f.time,Tair_C=f.temperature,PPFD_umol_m2_s=f.ppfd,VPD_kPa=f.vpd,
        CO2_umol_mol=f.co2,pressure_kPa=f.pressure,soil_psi_MPa=f.soil_psi) for f in result.forcing])
    write_csv(joinpath(directory,"fruit_hourly.csv"),result.fruit_records)
    write_csv(joinpath(directory,"raytraced_leaf_hourly.csv"),result.radiation_leaf_records)
    radiation_path=joinpath(directory,"radiation_manifest.toml")
    open(radiation_path,"w") do io
        TOML.print(io,Dict("steps"=>[_radiation_serializable(x) for x in result.radiation_records]))
    end
    session_path=joinpath(directory,"simulation_session.toml")
    open(session_path,"w") do io
        TOML.print(io,result.session_metadata;sorted=true)
    end
    snapshots_path=joinpath(directory,"development_snapshots.toml")
    open(snapshots_path,"w") do io
        TOML.print(io,Dict("schema_version"=>1,
            "scope"=>"Copies of actual modeled organ state; no inferred display geometry or physiological validation",
            "optional_values"=>"Fields with no value, such as bloom_time before flowering, are omitted",
            "snapshots"=>[_development_serializable(x) for x in result.development_snapshots]);sorted=true)
    end
    write_csv(joinpath(directory,"events.csv"),result.events)
    write_csv(joinpath(directory,"organs_final.csv"),organ_records(result.tree))
    write_csv(joinpath(directory,"gu_final.csv"),[(id=gu.id,parent_wood_id=result.tree.wood[gu.parent].id,
        born=gu.born,season=gu.season,fate=gu.fate,thermal_time=gu.thermal_time,
        node_number=length(gu.node_indices),alive=gu.alive) for gu in result.tree.gus])
    write_obj(result.tree,p,joinpath(directory,"tree_final.obj"))
    write_evidence(p,joinpath(directory,"provenance"))
    r=result.tree_records
    manifest=Dict("model_version"=>TOML.parsefile(joinpath(PACKAGE_ROOT,"Project.toml"))["version"],"julia_version"=>string(VERSION),"seed"=>seed,
        "forcing_source"=>forcing_source,"forcing_file_sha256"=>bytes2hex(sha256(read(weather_path))),"validation_status"=>"synthetic demonstration; not calibrated or field validated",
        "first_time"=>isempty(r) ? "" : string(first(r).time),"last_time"=>string(result.tree.time),
        "forcing_step_seconds"=>result.forcing_step_seconds,"fruit_max_step_seconds"=>result.fruit_max_step_seconds,
        "record_stride"=>result.record_stride,"flux_averaging_seconds"=>result.forcing_step_seconds,
        "max_carbon_balance_error_gC"=>result.balance_maxima.carbon_gC,
        "max_water_balance_error_g"=>result.balance_maxima.water_g,
        "balance_error_scope"=>"Every executed step in this chunk, including steps omitted by record_stride",
        "source_parameter_file_sha256"=>p.sha256,"effective_parameter_sha256"=>effective_parameter_hash(p),"file_sha256"=>source_hashes(),
        "empirical_extrapolations"=>result.tree.ledger.empirical_extrapolations,
        "fruit_respiration_limited"=>result.tree.ledger.respiration_limited)
    manifest["radiation_manifest_sha256"]=bytes2hex(sha256(read(radiation_path)))
    manifest["simulation_session_sha256"]=bytes2hex(sha256(read(session_path)))
    manifest["development_snapshots_sha256"]=bytes2hex(sha256(read(snapshots_path)))
    manifest["development_snapshot_count"]=length(result.development_snapshots)
    manifest["radiation_backends"]=sort(unique(x["backend"] for x in result.radiation_records))
    if !isnothing(input_path);manifest["forcing_file_sha256"]=bytes2hex(sha256(read(input_path)));end
    open(joinpath(directory,"run_manifest.toml"),"w") do io;TOML.print(io,manifest);end
    directory
end
