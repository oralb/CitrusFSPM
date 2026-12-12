"""CSV-backed offline WebGL presentation of already-computed plant states.

This module does not integrate physiology, alter organ coordinates, or infer
missing measurements. The browser reads the exact CSV bytes exported here.
"""
module CitrusInteractiveViewer
using Base64, SHA, Dates, TOML
export generate_viewer

# JSON and zlib are already present in the pinned simulation environment.
# Requiring their existing package IDs avoids changing the physiological Project.
const JSON = Base.require(Base.PkgId(Base.UUID("682c06a0-de6a-54ab-a142-c8b1cf79cde6"), "JSON"))
const ZLIB = Base.require(Base.PkgId(Base.UUID("83775a58-1f1d-513f-b197-d71354ab007a"), "Zlib_jll"))
const HERE = @__DIR__
const VECTOR_FIELDS = ["centre", "base", "tip", "major", "minor", "petiole_start", "petiole_end", "normal", "pedicel_base"]
const ORGAN_VALUE_COLUMNS = ["radius_m", "area_m2", "dry_mass_g", "carbon_g", "water_g", "age_days", "capacity", "source_id"]
const STEM_POOL_COLUMNS = ["stem_structural_c_g", "stem_sugar_c_g", "stem_starch_c_g", "stem_nsc_c_g"]
const STEM_GEOMETRY_COLUMNS = vcat(["stem_organ_id","stem_age_days"], STEM_POOL_COLUMNS)
const BASE_FRAME_SUMMARY_COLUMNS = ["leaf_count", "bud_count", "ovary_count", "flower_count", "fruit_count",
    "total_c_g", "total_dry_mass_g", "leaf_area_m2", "harvest_count", "nsc_c_g"]
const GEOMETRY_COLUMNS = vcat(["frame", "date", "kind", "id", "parent_id"],
    ["$(field)_$(axis)" for field in VECTOR_FIELDS for axis in ("x", "y", "z")],
    ORGAN_VALUE_COLUMNS, STEM_GEOMETRY_COLUMNS, ["record_json"])
const FRAME_COLUMNS = vcat(["frame", "source_index", "date", "time_h", "timestamp_kst"],
    BASE_FRAME_SUMMARY_COLUMNS, STEM_POOL_COLUMNS, ["stem_organ_count", "record_json"])
const WOOD_HISTORY_COLUMNS = vcat(["frame", "date", "time_h", "stem_organ_id", "shoot_id", "radius_m", "stem_age_days"],
    STEM_POOL_COLUMNS)
const FRUIT_HISTORY_COLUMNS = ["frame", "date", "time_h", "timestamp_kst", "id", "parent_id",
    "born_on", "dafb", "radius_m", "water_g", "dry_mass_g", "carbon_g", "maturity_stage", "ripeness_stage", "shoot_id", "node_rank"]
const StemPools = NTuple{3,Float64} # structural carbon, soluble sugar carbon, starch carbon
struct StemRecord
    pools::StemPools
    age_days::Union{Nothing,Float64}
end
const MissingStemValues = (nothing, nothing, nothing, nothing)

digest(path) = open(path) do io; bytes2hex(sha256(io)); end
jsontext(value) = sprint(io -> JSON.print(io, value))
csvcell(value) = isnothing(value) ? "" : "\"" * replace(string(value), "\"" => "\"\"") * "\""
csvrow(io, values) = println(io, join(csvcell.(values), ','))

"Read one simple source CSV record; multiline fields are unsupported."
function csvfields(line)
    fields=String[]; value=IOBuffer(); quoted=false; chars=collect(line); i=1
    while i <= length(chars)
        c=chars[i]
        if c=='"'
            if quoted && i<length(chars) && chars[i+1]=='"'; print(value,'"'); i+=1
            else; quoted=!quoted; end
        elseif c==',' && !quoted
            push!(fields,String(take!(value)))
        else
            print(value,c)
        end
        i+=1
    end
    quoted && error("Multiline fields are unsupported in viewer source CSVs")
    push!(fields,String(take!(value))); fields
end

"""Export one compact, on-demand hourly table per attached fruit."""
function export_canopy_rind(source, output_dir, frames)
    timestamp(frame) = something(frame["timestamp_kst"], frame["date"] * "T00:00:00")
    first_hour, last_hour = timestamp(first(frames)), timestamp(last(frames))
    columns = ["interval_end_kst", "fruit_id", "radius_mm", "water_g", "vascular_water_g",
               "surface_loss_g", "rind_C", "core_C", "local_vascular_psi_mpa"]
    for tissue in ("albedo", "flavedo"), hours in (24, 48, 72)
        push!(columns, "$(tissue)_strain_pct_$(hours)h", "$(tissue)_crossed_$(hours)h")
    end
    tables = Dict{String,IOBuffer}()
    open(source) do io
        eof(io) && return
        header = csvfields(readline(io))
        index = [something(findfirst(==(col), header)) for col in columns]
        for line in eachline(io)
            fields = csvfields(line)
            stamp, id = fields[index[1]], fields[index[2]]
            first_hour <= stamp <= last_hour || continue
            all(isdigit, id) && !isempty(id) || error("Invalid attached fruit ID: $id")
            part = get!(tables, id) do
                buf = IOBuffer()
                csvrow(buf, columns)
                buf
            end
            csvrow(part, (fields[i] for i in index))
        end
    end
    chunks = Dict{String,Any}()
    for (id, buf) in tables
        bytes = take!(buf)
        name = "csv/rind_fruit_$id.csv"
        dest = joinpath(output_dir, name)
        write(dest, bytes)
        chunks[id] = Dict("csv"=>name, "sha256"=>digest(dest),
                         "deflate_base64"=>compressed_base64(bytes))
    end
    chunks
end

"Split large hourly leaf output into date chunks without loading the full table."
function export_hourly_chunks(source, output_dir, prefix, date_field)
    chunks=Any[]; buffer=IOBuffer(); current_date=nothing; header=""; rows=0; seen=Set{String}()
    function save!()
        isnothing(current_date) && return
        bytes=take!(buffer); filename=prefix*replace(current_date,"-"=>"")*".csv"
        path=joinpath(output_dir,"csv",filename); write(path,bytes)
        push!(chunks,Dict("date"=>current_date,"rows"=>rows,"csv"=>"csv/"*filename,
            "sha256"=>digest(path),"deflate_base64"=>compressed_base64(bytes)))
    end
    open(source) do io
        eof(io) && error("Missing header in $(basename(source))")
        header=readline(io); names=csvfields(header); date_column=findfirst(==(date_field),names)
        isnothing(date_column) && error("$(basename(source)) requires a $date_field column")
        for line in eachline(io)
            isempty(line) && continue
            fields=csvfields(line); length(fields)==length(names) || error("Malformed row in $(basename(source))")
            # Normalize dates before forming their filenames. Temperature is
            # recorded at the start of each whole hour in KST.
            date=if date_field == "timestamp_kst"
                timestamp=DateTime(replace(fields[date_column],' '=>'T'))
                timestamp == floor(timestamp,Hour) || error("Leaf temperature requires whole-hour timestamps")
                string(Date(timestamp))
            else
                string(Date(fields[date_column]))
            end
            if date != current_date
                save!(); date in seen && error("Dates in $(basename(source)) must be contiguous")
                push!(seen,date); current_date=date; rows=0; println(buffer,header)
            end
            println(buffer,line); rows+=1
        end
    end
    save!(); chunks
end

"Compress bytes with the pinned zlib library; browser DecompressionStream uses deflate."
function compressed_base64(bytes::Vector{UInt8})
    bound = ccall((:compressBound, ZLIB.libz), Culong, (Culong,), length(bytes))
    output = Vector{UInt8}(undef, bound)
    count = Ref{Culong}(bound)
    status = ccall((:compress2, ZLIB.libz), Cint,
        (Ptr{UInt8}, Ref{Culong}, Ptr{UInt8}, Culong, Cint), output, count, bytes, length(bytes), 6)
    status == 0 || error("zlib compression failed: $status")
    resize!(output, count[])
    base64encode(output)
end

"Load the modeled stem pools keyed by saved date and elapsed time, including partial-day snapshots."
function read_stem_pools(path)
    snapshots = Dict{Tuple{String,Float64},Dict{Int,StemRecord}}()
    isfile(path) || return snapshots
    open(path) do io
        eof(io) && return
        columns = csvfields(readline(io))
        required = ("date", "time_h", "id", "kind", "structural_c_g", "sugar_c_g", "starch_c_g")
        all(name -> name in columns, required) || return
        date_col, time_col, id_col, kind_col, structural_col, sugar_col, starch_col =
            map(name -> findfirst(==(name), columns), required)
        age_col = findfirst(==("age_days"), columns)
        for line in eachline(io)
            # The simulation writes this literal field. Most records are leaves;
            # avoid decoding their unneeded coordinates and state fields.
            (occursin(",\"stem\",", line) || occursin(",stem,", line)) || continue
            fields = csvfields(line)
            length(fields) == length(columns) || error("Malformed stem row in organ_daily.csv")
            fields[kind_col] == "stem" || continue
            snapshot = (fields[date_col], parse(Float64, fields[time_col]))
            id = parse(Int, fields[id_col])
            pools = map(i -> parse(Float64, fields[i]), (structural_col, sugar_col, starch_col))
            all(x -> isfinite(x) && x >= 0, pools) || error("Invalid stem carbon pool in organ_daily.csv")
            age = isnothing(age_col) ? nothing : tryparse(Float64, fields[age_col])
            if !isnothing(age) && (!isfinite(age) || age < 0)
                age = nothing
            end
            organs = get!(() -> Dict{Int,StemRecord}(), snapshots, snapshot)
            haskey(organs, id) && error("Duplicate organ_daily.csv stem ID $id at $snapshot")
            organs[id] = StemRecord(pools, age)
        end
    end
    snapshots
end

"Resolve the Phase1 stem account behind one or more rendered internodes."
function wood_stem_id(wood)
    shoot = get(wood, "shoot_id", nothing)
    id = get(wood, "id", "")
    # The drawn rootstock is driven by the trunk (3); the root crown (2)
    # contributes to stem-wide totals but has no independently drawn segment.
    shoot == 0 && id == "rootstock" && return 3
    shoot isa Integer && shoot >= 1 && startswith(id, "axis$(shoot)/node") || return nothing
    shoot == 1 ? 4 : 100 + shoot
end

include("frost_records.jl")

stem_values(pools::StemPools) = (pools..., pools[2] + pools[3])
stem_values(record::StemRecord) = stem_values(record.pools)
stem_values(::Nothing) = MissingStemValues
stem_age(record::StemRecord) = record.age_days
stem_age(::Nothing) = nothing

"Return stem-wide carbon pools only when the saved snapshot covers the drawn accounts."
function frame_stem_values(ledger, wood)
    isnothing(ledger) && return (MissingStemValues..., nothing)
    for segment in wood
        id = wood_stem_id(segment)
        isnothing(id) || haskey(ledger, id) || return (MissingStemValues..., nothing)
    end
    # Each recorded stem organ contributes once even if it owns several internodes.
    pools = foldl((sum_pools, record) -> map(+, sum_pools, record.pools),
        values(ledger); init=(0.0, 0.0, 0.0))
    (stem_values(pools)..., length(ledger))
end

"Write an original organ record as flat CSV coordinates plus lossless source JSON."
function organ_values(frame_index, date, kind, organ, stem_id, stem_record)
    values = Any[frame_index, date, kind, organ["id"], get(organ, "parent_wood_id", get(organ, "parent_id", ""))]
    for field in VECTOR_FIELDS
        value = field == "normal" ? get(organ, "flower_normal", get(organ, "normal", nothing)) : get(organ, field, nothing)
        if value isa AbstractVector && length(value) == 3
            all(x -> x isa Real && isfinite(x), value) || error("Nonfinite source coordinate")
            append!(values, value)
        else
            append!(values, (nothing, nothing, nothing))
        end
    end
    append!(values, [get(organ, key, nothing) for key in ORGAN_VALUE_COLUMNS])
    push!(values, stem_id, stem_age(stem_record))
    append!(values, stem_values(stem_record))
    push!(values, jsontext(organ))
    values
end

"""
    generate_viewer(output_dir; run_dir=output_dir, frame_indices=nothing,
                    chunk_size=24, title="CitrusFSPM", preview_label="")

Export source geometry and state CSVs, then produce a self-contained index.html.
`frame_indices` uses zero-based source indices; `nothing` keeps every frame.
Any subset must carry a nonempty preview_label so it cannot resemble a new run.
The output directory may contain simulation results, but existing viewer outputs
are never overwritten. CSV files remain editable/exportable independent artifacts.
"""
function generate_viewer(output_dir; run_dir=output_dir, frame_indices=nothing,
        chunk_size=24, title="CitrusFSPM", preview_label="", fruit_cracking_csv=nothing)
    chunk_size > 0 || error("chunk_size must be positive")
    !isnothing(frame_indices) && isempty(preview_label) && error("A frame subset needs an explicit preview label")
    output_dir, run_dir = abspath(output_dir), abspath(run_dir)
    source = joinpath(run_dir, "scene_frames.jsonl")
    isfile(source) || error("Missing existing scene_frames.jsonl")
    cracking_source = isnothing(fruit_cracking_csv) ? joinpath(run_dir,"fruit_cracking_demo.csv") :
        abspath(fruit_cracking_csv)
    canopy_rind_path = joinpath(run_dir, "canopy_rind_hourly.csv")
    coupled_rind = isnothing(fruit_cracking_csv) && isfile(canopy_rind_path) && filesize(canopy_rind_path)>0
    if coupled_rind
        cracking_source = canopy_rind_path
    end
    !isnothing(fruit_cracking_csv) && !isfile(cracking_source) &&
        error("Missing fruit cracking CSV: $cracking_source")
    target = joinpath(output_dir, "index.html")
    (isfile(target) || isfile(joinpath(output_dir,"frost.html")) || isdir(joinpath(output_dir, "csv"))) && error("Refusing to overwrite generated viewer/CSV outputs")
    mkpath(joinpath(output_dir, "csv"))
    wanted = isnothing(frame_indices) ? nothing : Set(Int.(frame_indices))
    stem_path = joinpath(run_dir, "organ_daily.csv")
    stem_snapshots = read_stem_pools(stem_path)
    frames_io = IOBuffer(); csvrow(frames_io, FRAME_COLUMNS)
    chunk_io = IOBuffer(); csvrow(chunk_io, GEOMETRY_COLUMNS)
    wood_history_io = IOBuffer(); csvrow(wood_history_io, WOOD_HISTORY_COLUMNS)
    fruit_history_io = IOBuffer(); csvrow(fruit_history_io, FRUIT_HISTORY_COLUMNS)
    fruit_history_rows = 0
    history_rows = 0
    chunks = Any[]; chunk_frames = Int[]; count = 0; source_count = 0
    frame_counts = Any[]; output_hashes = Dict{String,String}()
    function finish_chunk!()
        isempty(chunk_frames) && return
        bytes = take!(chunk_io)
        name = "geometry_" * lpad(length(chunks)+1, 4, '0') * ".csv"
        path = joinpath(output_dir, "csv", name); write(path, bytes)
        output_hashes["csv/" * name] = digest(path)
        push!(chunks, Dict("frames" => copy(chunk_frames), "csv" => "csv/"*name,
            "sha256" => output_hashes["csv/"*name], "deflate_base64" => compressed_base64(bytes)))
        empty!(chunk_frames); csvrow(chunk_io, GEOMETRY_COLUMNS)
    end
    # The JSONL input is streamed once; no full-run scene bank is held in Julia.
    open(source) do io
        for (line_number, line) in enumerate(eachline(io))
            isempty(strip(line)) && continue
            source_index = source_count; source_count += 1
            !isnothing(wanted) && !(source_index in wanted) && continue
            frame = JSON.parse(line); summary = frame["summary"]
            local_index = count; count += 1
            # Keep the calendar date as a daily-table join key. Exact timestamps
            # are optional source facts, never inferred from an elapsed clock.
            timestamp = get(frame,"timestamp_kst",nothing)
            if !isnothing(timestamp) && !isempty(timestamp)
                Date(DateTime(replace(timestamp,' '=>'T')))==Date(frame["date"]) ||
                    error("Frame timestamp_kst calendar date must match its date join key")
            else
                timestamp=nothing
            end
            date, elapsed_hours = frame["date"], frame["time_h"]
            stem_ledger = get(stem_snapshots, (date, Float64(elapsed_hours)), nothing)
            wood = get(frame, "wood", Any[])
            values = Any[local_index, source_index, date, elapsed_hours, timestamp]
            append!(values, [get(summary, key, nothing) for key in BASE_FRAME_SUMMARY_COLUMNS])
            append!(values, frame_stem_values(stem_ledger, wood))
            push!(values, jsontext(summary)); csvrow(frames_io, values)
            # The axis history uses its first internode (lowest node rank).
            # Distal segment diameters remain available in the geometry CSV.
            axis_bases = Dict{Int,Any}()
            organ_count = Dict{String,Int}()
            fruit_by_shoot = Dict{String,Int}()
            for (kind, field) in (("wood","wood"),("leaf","leaves"),("bud","buds"),("flower","flowers"),("ovary","ovaries"),("fruit","fruits"))
                records = get(frame, field, Any[]); organ_count[kind] = length(records)
                for organ in records
                    stem_id = kind == "wood" ? wood_stem_id(organ) : nothing
                    stem_record = isnothing(stem_ledger) || isnothing(stem_id) ? nothing : get(stem_ledger, stem_id, nothing)
                    csvrow(chunk_io, organ_values(local_index, date, kind, organ, stem_id, stem_record))
                    if kind == "fruit"
                        csvrow(fruit_history_io, (local_index,date,elapsed_hours,timestamp,get(organ,"id",nothing),
                            get(organ,"parent_wood_id",get(organ,"parent_id",nothing)),
                            (get(organ,key,nothing) for key in FRUIT_HISTORY_COLUMNS[7:end])...))
                        fruit_history_rows += 1
                        shoot = get(organ, "shoot_id", nothing)
                        if !isnothing(shoot) && !isempty(string(shoot))
                            key = string(shoot)
                            fruit_by_shoot[key] = get(fruit_by_shoot, key, 0) + 1
                        end
                    end
                    if !isnothing(stem_id)
                        base = get(axis_bases, stem_id, nothing)
                        if isnothing(base) || get(organ, "node_rank", 0) < get(base, "node_rank", 0)
                            axis_bases[stem_id] = organ
                        end
                    end
                end
            end
            for id in sort!(collect(keys(axis_bases)))
                base = axis_bases[id]
                stem_record = isnothing(stem_ledger) ? nothing : get(stem_ledger, id, nothing)
                csvrow(wood_history_io, (local_index, date, elapsed_hours, id, base["shoot_id"],
                    get(base, "radius_m", nothing), stem_age(stem_record), stem_values(stem_record)...))
                history_rows += 1
            end
            push!(frame_counts, merge(Dict("frame"=>local_index,"source_index"=>source_index,"date"=>frame["date"],"timestamp_kst"=>timestamp,
                "fruit_by_shoot"=>fruit_by_shoot,"fruit_bearing_branch_count"=>length(fruit_by_shoot)), organ_count))
            push!(chunk_frames, local_index)
            length(chunk_frames) >= chunk_size && finish_chunk!()
        end
    end
    count > 0 || error("No source frames selected")
    !isnothing(wanted) && count != length(wanted) && error("Some requested frame indices do not exist")
    finish_chunk!()
    frame_bytes = take!(frames_io); frame_path=joinpath(output_dir,"csv","frames.csv"); write(frame_path,frame_bytes)
    output_hashes["csv/frames.csv"] = digest(frame_path)
    source_hashes = Dict("scene_frames.jsonl"=>digest(source))
    !isempty(stem_snapshots) && (source_hashes["organ_daily.csv"] = digest(stem_path))
    metadata_path = joinpath(run_dir,"scene_meta.json")
    metadata = isfile(metadata_path) ? JSON.parsefile(metadata_path) : Dict()
    isfile(metadata_path) && (source_hashes["scene_meta.json"]=digest(metadata_path))
    # Optional input/output tables remain source-labelled; absent radiation is not invented.
    optional = Dict{String,Any}()
    if fruit_history_rows > 0
        name="fruit_history.csv"; relative_path="csv/"*name
        bytes=take!(fruit_history_io); path=joinpath(output_dir,relative_path); write(path,bytes)
        output_hashes[relative_path]=digest(path)
        optional[name]=Dict("csv"=>relative_path,"sha256"=>output_hashes[relative_path],
            "deflate_base64"=>compressed_base64(bytes))
    end
    if history_rows > 0
        name = "wood_history.csv"; relative_path = "csv/" * name
        bytes = take!(wood_history_io); path = joinpath(output_dir, relative_path); write(path, bytes)
        output_hashes[relative_path] = digest(path)
        optional[name] = Dict("csv"=>relative_path, "sha256"=>output_hashes[relative_path],
            "deflate_base64"=>compressed_base64(bytes))
    end
    if coupled_rind
        name = "canopy_rind_hourly.csv"
        rind_chunks = export_canopy_rind(canopy_rind_path, output_dir, frame_counts)
        sha = digest(canopy_rind_path)
        source_hashes[name] = sha
        cp(canopy_rind_path, joinpath(output_dir, "csv", name))
        output_hashes["csv/"*name] = sha
        for chunk in values(rind_chunks)
            output_hashes[chunk["csv"]] = chunk["sha256"]
        end
        optional[name] = Dict("csv"=>"csv/"*name, "sha256"=>sha, "by_fruit"=>rind_chunks)
    end
    for name in ("daily.csv", "annual_summary.csv", "allocation_daily.csv", "forcing.csv",
            "leaf_light_hourly.csv", "leaf_temperature_hourly.csv", "fruit_daily.csv", "fruit_cracking_demo.csv")
        coupled_rind && name == "fruit_cracking_demo.csv" && continue
        path = name == "fruit_cracking_demo.csv" ? cracking_source : joinpath(run_dir,name)
        isfile(path) || continue
        if name in ("leaf_light_hourly.csv", "leaf_temperature_hourly.csv")
            # Keep the source CSV intact, but decode only the selected date in the browser.
            cp(path,joinpath(output_dir,"csv",name)); source_hashes[name]=digest(path)
            output_hashes["csv/"*name]=source_hashes[name]
            prefix,date_field = name == "leaf_light_hourly.csv" ? ("leaf_light_", "date") :
                ("leaf_temperature_", "timestamp_kst")
            hourly_chunks=export_hourly_chunks(path,output_dir,prefix,date_field)
            for chunk in hourly_chunks; output_hashes[chunk["csv"]]=chunk["sha256"]; end
            optional[name]=Dict("csv"=>"csv/"*name,"sha256"=>source_hashes[name],"chunks"=>hourly_chunks)
            continue
        end
        bytes=read(path); destination=joinpath(output_dir,"csv",name); write(destination,bytes)
        source_hashes[name]=digest(path); output_hashes["csv/"*name]=source_hashes[name]
        optional[name]=Dict("csv"=>"csv/"*name,"sha256"=>source_hashes[name],"deflate_base64"=>compressed_base64(bytes))
    end
    reproduction_events=Any[]
    events_path=joinpath(run_dir,"reproduction_events.json")
    if isfile(events_path)
        reproduction_events=JSON.parsefile(events_path)
        reproduction_events isa AbstractVector || error("Reproduction events must be a JSON array")
        source_hashes["reproduction_events.json"]=digest(events_path)
        cp(events_path,joinpath(output_dir,"csv","reproduction_events.json"))
        output_hashes["csv/reproduction_events.json"]=source_hashes["reproduction_events.json"]
    end
    flower_path=joinpath(HERE, "../../data/plant/flower_geometry.json")
    flower_geometry=JSON.parsefile(flower_path)
    payload=Dict("schema"=>"citrus-csv-webgl-v1","ui_language"=>"en","title"=>title,"preview_label"=>preview_label,
        "source_run"=>run_dir,"source_frames"=>source_count,"frames"=>count,"chunks"=>chunks,
        "source_sha256"=>source_hashes,
        "frames_csv"=>Dict("csv"=>"csv/frames.csv","sha256"=>output_hashes["csv/frames.csv"],"deflate_base64"=>compressed_base64(frame_bytes)),
        "metadata"=>metadata,"optional_csv"=>optional,"flower_geometry"=>flower_geometry,
        "peel_profile"=>TOML.parsefile(joinpath(HERE,"../../config/aoshima_dafb.toml")),
        "reproduction_events"=>reproduction_events,
        "fruit_cracking_source"=>isfile(cracking_source) ? cracking_source : nothing,
        "geometry_role"=>"Saved organ centres, axes and model dimensions are used for placement. Mandarin flattening, veins and peel are display conventions.")
    template=read(joinpath(HERE, "canopy.html.in"),String)
    bundle_path=joinpath(HERE, "assets/three-r180.bundle.js")
    bundle=read(bundle_path,String)
    script_path=joinpath(HERE, "assets/viewer.js")
    playback_clock_path=joinpath(HERE, "assets/playback_clock.js")
    citrus_materials_path=joinpath(HERE, "assets/citrus_materials.js")
    solar_view_path=joinpath(HERE, "assets/solar_view.js")
    fruit_explorer_path=joinpath(HERE, "assets/fruit_explorer.js")
    # JSON is in a script block: escape closing tags without changing parsed strings.
    embedded=replace(jsontext(payload),"</"=>"<\\/")
    has_frost = isnothing(frame_indices) && isfile(joinpath(run_dir,"run_receipt.toml")) &&
        has_frost_records(joinpath(run_dir,"organ_frost_hourly.csv"))
    sections = has_frost ? frost_section([frost_case(run_dir)]) : ""
    html=replace(template,"__THREE_BUNDLE__"=>bundle,"__CSV_PAYLOAD__"=>embedded,"__VIEWER_SECTIONS__"=>sections,
        "__VIEWER_TIMELINE__"=>read(playback_clock_path,String),
        "__CITRUS_MATERIALS__"=>read(joinpath(HERE,"assets/peel_appearance.js"),String)*"
"*read(citrus_materials_path,String),
        "__SOLAR_VIEW__"=>read(solar_view_path,String),
        "__FRUIT_EXPLORER__"=>read(fruit_explorer_path,String),
        "__VIEWER_SCRIPT__"=>read(script_path,String))
    write(target,html)
    cp(joinpath(HERE, "assets/THREE_LICENSE.txt"),joinpath(output_dir,"THREE_LICENSE.txt"))
    receipt=Dict("status"=>"GENERATED_NOT_YET_BROWSER_VERIFIED","scope"=>"CSV-driven visualization; not biological/sim-to-real validation",
        "julia_version"=>string(VERSION),"ui_language"=>"en","source_run"=>run_dir,"preview_label"=>preview_label,
        "source_frames"=>source_count,"exported_frames"=>count,"source_sha256"=>source_hashes,
        "csv_sha256"=>output_hashes,"frame_counts"=>frame_counts,"html_sha256"=>digest(target),
        "generator_sha256"=>digest(@__FILE__),"template_sha256"=>digest(joinpath(HERE, "canopy.html.in")),
        "viewer_script_sha256"=>digest(script_path),
        "playback_clock_sha256"=>digest(playback_clock_path),
        "citrus_materials_sha256"=>digest(citrus_materials_path),
        "peel_profile_sha256"=>digest(joinpath(HERE,"../../config/aoshima_dafb.toml")),
        "peel_script_sha256"=>digest(joinpath(HERE,"assets/peel_appearance.js")),
        "solar_view_sha256"=>digest(solar_view_path),
        "fruit_explorer_sha256"=>digest(fruit_explorer_path),
        "fruit_cracking_source"=>isfile(cracking_source) ? cracking_source : nothing,
        "three_bundle_sha256"=>digest(bundle_path),"flower_geometry_sha256"=>digest(flower_path),
        "three_version"=>"0.180.0","offline"=>true,"csv_encoding"=>"UTF-8, RFC4180 quoted fields; exact bytes embedded as deflate/base64")
    if has_frost
        receipt["frost_section"]="index.html#frost"
        source_hashes["organ_frost_hourly.csv"]=digest(joinpath(run_dir,"organ_frost_hourly.csv"))
    end
    open(joinpath(output_dir,"viewer_receipt.json"),"w") do io; JSON.print(io,receipt,2); end
    println("Generated ",target," from ",count," existing source frames")
    receipt
end
end
