const FROST_TEXT = ("kind","temperature_source","cohort","bud_stage","vitality","assessment","fraction_source","reference")
const FROST_NUMBERS = ("organ_id","temperature_C","age_days","soil_depth_m","cold_hours","prior_cool_hours_500",
    "sustained_temperature_C","death_probability","episode_peak_probability","living_fraction","injury_grade","last_live_node")
const FROST_FIELDS = (FROST_TEXT..., FROST_NUMBERS...)

function frost_csv(f, path)
    open(path) do io
        header=csvfields(readline(io))
        length(unique(header))==length(header) || error("duplicate columns in $path")
        for line in eachline(io)
            isempty(strip(line)) && continue
            vals=csvfields(line)
            length(vals)==length(header) || error("invalid record in $path")
            f(Dict(zip(header,vals)))
        end
    end
end
frost_number(s)=isempty(s) ? nothing : parse(Float64,s)
frost_pack(data)=compressed_base64(collect(codeunits(jsontext(data))))

function has_frost_records(path)
    isfile(path) || return false
    open(path) do io
        eof(io) && return false
        readline(io)
        any(line -> !isempty(strip(line)), eachline(io))
    end
end

function frost_frames(path)
    frames=Any[]
    open(path) do io
        for line in eachline(io)
            isempty(strip(line)) && continue
            f=JSON.parse(line)
            # A partial-day terminal snapshot can reuse the previous day-start geometry.
            timestamp=get(f,"geometry_timestamp_kst",nothing)
            isnothing(timestamp) && (timestamp=get(f,"timestamp_kst",nothing))
            isnothing(timestamp) && (timestamp=string(f["date"],"T00:00:00"))
            !isempty(frames) && frames[end].time==timestamp && continue
            isempty(frames) || timestamp>frames[end].time || error("unordered frost geometry")
            leaf=[(;id=q["id"],centre=q["centre"],major=q["major"],minor=q["minor"],
                    start=q["petiole_start"],tip=q["petiole_end"],node=q["node_rank"])
                  for q in f["leaves"]]
            wood=[(;stem=q["shoot_id"]>0 ? wood_stem_id(q) : nothing,node=q["node_rank"],
                    base=q["base"],tip=q["tip"],radius=q["radius_m"]) for q in f["wood"]]
            push!(frames,(;time=timestamp,data=frost_pack((;leaf,wood))))
        end
    end
    isempty(frames) && error("no saved frost geometry")
    frames
end

function frost_bud_sites(receipt, bud_ids, input_path, run_dir)
    sites=Dict{String,Any}()
    isempty(bud_ids) && return sites
    registry=joinpath(run_dir,"flower_bud_sites.csv")
    registry_hash=get(receipt,"flower_bud_sites_sha256",nothing)
    if !isnothing(registry_hash) && isfile(registry)
        digest(registry)==registry_hash || error("flower-bud registry differs from the simulated output")
        frost_csv(registry) do r
            id=r["flower_id"]
            id in bud_ids && (sites[id]=[parse(Int,r["parent_id"]),parse(Int,r["node_rank"])])
        end
    end
    accepted=get(get(receipt,"runtime_options",Dict()),"frost_input_hashes",Dict())
    paths=if isnothing(input_path)
        [normpath(joinpath(HERE,"../..",path)) for (path,hash) in get(receipt,"checkpoint_sources_sha256",Dict())
         if endswith(lowercase(path),".csv") && get(accepted,basename(path),nothing)==hash]
    else
        [abspath(input_path)]
    end
    for path in paths
        if !isfile(path)
            isnothing(input_path) && continue
            error("missing bud input $path")
        end
        if digest(path) != get(accepted,basename(path),nothing)
            isnothing(input_path) && continue
            error("bud input differs from the simulated source")
        end
        frost_csv(path) do r
            get(r,"kind","")=="bud" && r["organ_id"] in bud_ids || return
            parent=get(r,"parent_id",""); node=get(r,"node_rank","")
            isempty(parent) || isempty(node) || (sites[r["organ_id"]]=[parse(Int,parent),parse(Int,node)])
        end
    end
    sites
end

"""Prepare date-sized recorded exposure chunks for the offline viewer."""
function frost_case(run_dir; label=basename(abspath(run_dir)), description="", initial="", layer="temperature", bud_input=nothing)
    source=joinpath(run_dir,"organ_frost_hourly.csv")
    geometry=joinpath(run_dir,"scene_frames.jsonl")
    receipt=TOML.parsefile(joinpath(run_dir,"run_receipt.toml"))
    air=Dict{String,Float64}()
    forcing=joinpath(run_dir,"forcing.csv")
    if isfile(forcing)
        frost_csv(forcing) do r
            temp=frost_number(r["air_temperature_C"])
            isnothing(temp) || (air[r["timestamp_kst"]]=temp)
        end
    end
    days=Any[]; hours=String[]; records=Vector{Vector{Any}}(); keys_in_hour=Set{String}()
    bud_ids=Set{String}(); deaths=Dict{String,String}(); current_date=""
    function flush_day()
        isempty(hours) && return
        push!(days,(;date=current_date,hours=copy(hours),air=[get(air,t,nothing) for t in hours],data=frost_pack(records)))
        empty!(hours); empty!(records)
    end
    frost_csv(source) do r
        ts=r["timestamp_kst"]; date=first(ts,10)
        if date!=current_date
            flush_day(); current_date=date
        end
        if isempty(hours) || last(hours)!=ts
            isempty(hours) || ts>last(hours) || error("unordered frost hours in $source")
            push!(hours,ts);empty!(keys_in_hour)
        end
        key=r["kind"]*"/"*r["organ_id"]
        key in keys_in_hour && error("duplicate frost organ at $ts"); push!(keys_in_hour,key)
        r["kind"]=="bud" && push!(bud_ids,r["organ_id"])
        r["vitality"]=="dead" && get!(deaths,key,ts)
        push!(records,Any[length(hours)-1; [isempty(r[k]) ? nothing : r[k] for k in FROST_TEXT];
                                  [frost_number(r[k]) for k in FROST_NUMBERS]])
    end
    flush_day()
    !isempty(days) && issorted([d.date for d in days]) && allunique([d.date for d in days]) || error("invalid frost dates")
    mode=get(receipt,"organ_frost_mode","")
    opts=get(receipt,"runtime_options",Dict())
    (; label,description,initial,layer,mode,seed=get(receipt,"frost_seed",nothing),days,deaths,
        budSites=frost_bud_sites(receipt,bud_ids,bud_input,run_dir),frames=frost_frames(geometry),
        thermal=get(opts,"leaf_temperature_enabled",false),source=digest(source),geometrySource=digest(geometry))
end

"""Embed recorded organ temperatures and injury assessments in the run viewer."""
function frost_section(cases)
    isempty(cases) && error("at least one frost run required")
    template = read(joinpath(HERE, "frost_panel.html.in"), String)
    data = replace(jsontext((;columns=FROST_FIELDS, runs=cases)), "</"=>"<\\/")
    panel = replace(template, "__FROST_DATA__"=>data,
        "__FROST_SCRIPT__"=>read(joinpath(HERE, "assets/frost_viewer.js"), String))
    contents = compressed_base64(collect(codeunits(panel)))
    links = """<a href="#canopy">Canopy</a><a href="#frost">Frost injury</a>"""
    record = """<script type="application/octet-stream" data-view="frost" data-title="Frost injury">$contents</script>"""
    replace(read(joinpath(HERE, "sections.html.in"), String), "__HOME__"=>"canopy", "__LINKS__"=>links,
        "__CONTENTS__"=>record, "__PANEL_CONTROLLER__"=>read(joinpath(HERE, "assets/sections.js"), String))
end
