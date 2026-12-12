"""SQLite result archive and offline reader for accepted CitrusFSPM intervals."""
module CitrusResults

using Base64, Dates, SHA, TOML
const ROOT = dirname(dirname(@__DIR__))
const APP = 0x4353504d
const SCHEMA_VERSION = 1
# JSON is already locked in the solver's Manifest, as in the original CSV viewer.
const JSON = Base.require(Base.PkgId(Base.UUID("682c06a0-de6a-54ab-a142-c8b1cf79cde6"), "JSON"))
packed(x) = JSON.json(x)
jread(path) = JSON.parsefile(path)
optional(path) = isfile(path) ? TOML.parsefile(path) : Dict{String,Any}()
include("../pipeline/weather_input.jl")
include("sqlite.jl")
include("reader.jl")
include("streams.jl")
include("metadata.jl")
include("contract.jl")
include("retention.jl")

function check_runtime()
    withdb(":memory:") do db
        scalar(db, "SELECT sqlite_version()")
    end
end

function csvheader(path)
    open(path) do io
        eof(io) ? String[] : HourlyWeatherInput.parse_csv_line(readline(io))
    end
end

# Read one record at a time, including CSV fields with embedded newlines.
function csvrows(f, path)
    open(path) do io
        eof(io) || readline(io)
        while !eof(io)
            line = readline(io)
            isempty(line) && continue
            while isodd(count(==('"'), line))
                eof(io) && error("Unterminated CSV record in $path")
                line *= "\n" * readline(io)
            end
            f(HourlyWeatherInput.parse_csv_line(line))
        end
    end
end

function read_clock(path, replay)
    times = Tuple{String,String}[]
    elapsed = Dict{Float64,Int}()
    if isfile(path)
        names = csvheader(path)
        pos = Dict(n=>i for (i,n) in enumerate(names))
        csvrows(path) do row
            stamp(key) = string(floor(DateTime(replace(row[pos[key]],' '=>'T')), Second))
            push!(times,(stamp("interval_start_kst"), stamp("interval_end_kst")))
            elapsed[parse(Float64,row[pos["time_h"]])] = length(times)
        end
    elseif !isempty(replay)
        for t in DateTime(replay["start_kst"]):Hour(1):DateTime(replay["last_kst"])
            push!(times,(string(t), string(t+Hour(1))))
        end
    else
        error("This run has no accepted-hour recorder. Use the historical viewer for older runs.")
    end
    for (i,(t,e)) in enumerate(times)
        DateTime(t)+Hour(1) == DateTime(e) && (i==1 || t==times[i-1][2]) ||
            error("Discontinuous or duplicated accepted clock at hour $i")
    end
    times, elapsed
end

function record_geometry(db, directory, times, starts, start, catalog)
    for (name,cadence) in (("geometry_intervals","geometry at interval start"),
                           ("scene_frames","saved scene boundary"))
        execsql(db,"CREATE TABLE $name (timestamp_kst TEXT PRIMARY KEY, time_h REAL, frame_json TEXT)")
        file = joinpath(directory, name * ".jsonl")
        n = 0
        if isfile(file) && !isempty(times)
            withstatement(db,"INSERT INTO $name VALUES (?,?,?)") do stmt
                open(file) do source
                    for line in eachline(source)
                        frame = JSON.parse(line)
                        h = frame["time_h"]
                        stamp = get(frame,"timestamp_kst",nothing)
                        if isnothing(stamp) || isempty(stamp)
                            stamp = string(start + Millisecond(round(Int, h*3_600_000)))
                        end
                        first(times)[1] <= stamp <= last(times)[2] || continue
                        name=="geometry_intervals" && !haskey(starts,stamp) && continue
                        apply!(stmt,(stamp,h,strip(line)))
                        n += 1
                    end
                end
            end
        end
        catalog(name,cadence,n,basename(file))
    end
end

function validate_coverage(db, n)
    for (column,table) in (("organ_count","organ_hourly"),("fruit_count","fruit_exchange_hourly"),
                           ("fruit_count","fruit_water_hourly"))
        bad = query(db,"""SELECT c.hour_id FROM clock_hourly c LEFT JOIN
            (SELECT hour_id,count(*) n FROM $table GROUP BY hour_id) t USING(hour_id)
            WHERE c.$column != coalesce(t.n,0) LIMIT 1""")
        isempty(bad) || error("$table coverage differs from accepted solver at hour $(bad[1][1])")
    end
    scalar(db,"SELECT count(*) FROM clock_hourly") == n || error("Database clock differs from solver")
end

function populate(db, dir, receipt, replay, status, times, elapsed, portable)
    checkpoint = optional(joinpath(dir,"checkpoints","latest.toml"))
    options = optional(joinpath(dir,"requested_options.toml"))
    trial = optional(joinpath(dir,"trial_start.toml"))
    effective = optional(joinpath(dir,"pipeline_options.toml"))
    schema = jread(joinpath(@__DIR__,"tables.json"))
    start = DateTime(Date(first(string(get(effective,"start_date","2000-01-01")),10)))
    starts = Dict(t=>i for (i,(t,_)) in enumerate(times))
    ends = Dict(t=>i for (i,(_,t)) in enumerate(times))
    tables = Dict{String,Int}()
    function catalog(name,cadence,count,source)
        tables[name] = count
        execsql(db,"INSERT INTO catalog VALUES (?,?,?,?)",(name,cadence,count,source))
    end

    execsql(db,"CREATE TABLE run_info (key TEXT PRIMARY KEY,value TEXT)")
    execsql(db,"CREATE TABLE hours (hour_id INTEGER PRIMARY KEY,interval_start_kst TEXT UNIQUE,interval_end_kst TEXT UNIQUE)")
    execsql(db,"CREATE TABLE catalog (name TEXT PRIMARY KEY,cadence TEXT,row_count INTEGER,native_source TEXT)")
    withstatement(db,"INSERT INTO hours VALUES (?,?,?)") do stmt
        for (i,(t,e)) in enumerate(times)
            apply!(stmt,(i,t,e))
        end
    end
    catalog("hours", isempty(replay) ? "accepted interval" : "assay clock",length(times),"one-hour intervals, KST")
    info = (status=status, schema_version=SCHEMA_VERSION,run_kind=isempty(replay) ? "canopy" : "frost exposure replay",
            hours=length(times), first_kst=isempty(times) ? nothing : first(times)[1],
            end_exclusive_kst=isempty(times) ? nothing : last(times)[2],
            requested_start=get(effective,"start_datetime_kst",get(effective,"start_date",nothing)),
            requested_end_exclusive=get(effective,"end_datetime_exclusive_kst",get(effective,"end_date_exclusive",nothing)),
            light_backend_requested=get(effective,"light_backend_requested",nothing),
            light_backend_selected=get(effective,"light_backend_selected",nothing),
            threads=get(effective,"julia_threads",nothing),
            julia=get(receipt,"julia_version",get(get(checkpoint,"identity",Dict()),"julia_version",nothing)),
            metadata_paths=portable ? "package and trial relative" : "as recorded",
            branch_start_kst=get(trial,"start_kst",nothing),branch_tree_sha256=get(trial,"tree_sha256",nothing))
    for (key,value) in pairs(info)
        execsql(db,"INSERT INTO run_info VALUES (?,?)",(string(key),value))
    end
    configuration(db,dir,receipt,checkpoint,replay,options,portable ? example_paths(dir) : Tuple{String,String}[])
    days = Set(first(t,10) for t in keys(starts))
    final_day = isempty(times) ? "" : first(last(times)[2],10)
    import_native_tables(db,dir,schema,starts,ends,elapsed,days,final_day,start,catalog)
    record_geometry(db,dir,times,starts,start,catalog)
    isempty(replay) && !isempty(times) && validate_coverage(db,length(times))
    catalog("reproduction_events","event",reproductive_events(db,dir,times,starts,elapsed),"reproduction_events.json")
    add_organ_views(db,catalog,tables)
    for (name,cadence) in (("settings","parameter or option"),("documents","source or run record"),("run_info","run metadata"))
        catalog(name,cadence,scalar(db,"SELECT count(*) FROM $name"),name)
    end
    catalog("model_constants","run constant or verified source declaration",named_constants(db),"loaded module snapshot and exact model sources")
    catalog("fields","field dictionary",describe_fields(db),"column names, source cadence and available units")
end

function resolve_status(dir, target, receipt, replay)
    haskey(receipt,"status") && return receipt["status"]
    !isempty(replay) && return "FROST_EXPOSURE_REPLAY"
    isfile(joinpath(dir,"frost_terminal.toml")) && return "WHOLE_ROOT_SYSTEM_DEAD"
    isfile(joinpath(dir,"failure.txt")) && return "STOPPED_WITH_ERROR"
    previous = isfile(target) ? target : joinpath(dir,"results.sqlite")
    if isfile(previous)
        stopped = withdb(previous;readonly=true) do db
            query(db,"SELECT value FROM run_info WHERE key='status'") == [["STOPPED_AT_ACCEPTED_CHECKPOINT"]]
        end
        stopped && return "STOPPED_AT_ACCEPTED_CHECKPOINT"
    end
    error("No completed or stopped solver horizon has been published")
end

"""Build in a sibling temporary file. Publish only after clock and database checks pass."""
function build(directory, destination; status=nothing, public_example=false)
    dir, target = realpath(directory), abspath(destination)
    receipt = optional(joinpath(dir,"run_receipt.toml"))
    replay = optional(joinpath(dir,"frost_receipt.toml"))
    if ispath(target) || islink(target)
        !islink(target) && isfile(target) && !public_example || error("Choose a new output path")
        withdb(target;readonly=true) do db
            scalar(db,"PRAGMA application_id") == APP || error("Refusing to replace an unrelated file")
        end
    end
    isnothing(status) && (status=resolve_status(dir,target,receipt,replay))
    clock = joinpath(dir,"clock_hourly.csv")
    fingerprint() = isfile(clock) ? (mtime(clock),filesize(clock)) : nothing
    original = fingerprint()
    times,elapsed = read_clock(clock,replay)
    mktemp(dirname(target)) do tmp,io
        close(io)
        withdb(tmp) do db
            for option in ("application_id=$(Int(APP))","user_version=$SCHEMA_VERSION","journal_mode=OFF",
                           "synchronous=OFF","temp_store=FILE","foreign_keys=ON")
                execsql(db,"PRAGMA $option")
            end
            execsql(db,"BEGIN")
            populate(db,dir,receipt,replay,status,times,elapsed,public_example)
            execsql(db,"COMMIT")
            scalar(db,"PRAGMA quick_check")=="ok" || error("SQLite integrity check failed")
            isempty(query(db,"PRAGMA foreign_key_check")) || error("SQLite foreign key validation failed")
        end
        fingerprint() == original || error("The solver advanced during packaging. Retry after it stops.")
        Base.Filesystem.rename(tmp,target)
    end
    println("$target | $status | $(length(times)) hours")
    target
end
end
