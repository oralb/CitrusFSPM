# Only the solver calls this after publishing a finished run and its optional viewer.
# Database rebuilds and viewer-only exports must never consume their source directory.
const CANOPY_COMPLETE = "COMPLETE_PHASE1_COUPLED_REFERENCE"
const FROST_COMPLETE = "FROST_EXPOSURE_REPLAY"

function verify_completion(db, dir)
    scalar(db, "PRAGMA application_id") == APP &&
        scalar(db, "PRAGMA user_version") == SCHEMA_VERSION || error("Unsupported database")
    scalar(db, "PRAGMA integrity_check") == "ok" || error("SQLite integrity check failed")
    isempty(query(db, "PRAGMA foreign_key_check")) || error("SQLite foreign key check failed")
    info = Dict(k => v for (k,v) in query(db, "SELECT key,value FROM run_info"))
    if info["status"] == CANOPY_COMPLETE
        receipt = TOML.parsefile(joinpath(dir, "run_receipt.toml"))
        receipt["status"] == CANOPY_COMPLETE || error("Incomplete crop receipt")
        start = DateTime(get(receipt, "start_datetime_kst", receipt["start_date"]))
        stop = DateTime(get(receipt, "end_datetime_exclusive_kst", receipt["end_date"]))
        n = Int(receipt["duration_h"])
        for table in ("clock_hourly", "hourly_balance", "forcing")
            scalar(db, "SELECT count(*) FROM $table") == n || error("Incomplete $table")
        end
    elseif info["status"] == FROST_COMPLETE
        receipt = TOML.parsefile(joinpath(dir, "frost_receipt.toml"))
        start = DateTime(receipt["start_kst"])
        stop = DateTime(receipt["last_kst"]) + Hour(1)
        n = Dates.value(convert(Hour, stop - start))
        scalar(db, "SELECT count(*) FROM organ_frost_hourly") == sum(values(receipt["assessments"])) ||
            error("Frost assessment count differs from receipt")
    else
        error("Run has not completed")
    end
    n > 0 && start + Hour(n) == stop && info["hours"] == string(n) &&
        info["first_kst"] == string(start) && info["end_exclusive_kst"] == string(stop) ||
        error("Run horizon differs from receipt")
    clock = query(db, "SELECT interval_start_kst,interval_end_kst FROM hours ORDER BY hour_id")
    length(clock) == n && all(i -> clock[i] == [string(start + Hour(i-1)), string(start + Hour(i))], 1:n) ||
        error("Database clock differs from receipt")
    info["status"]
end

# Compare one native record at a time, using the writer's type and NULL conventions.
# A filtered or unmatched row is reason to keep the entire original working set.
function verify_stream(db, path)
    file = basename(path)
    table, ext = splitext(file)
    count = scalar(db, "SELECT row_count FROM catalog WHERE name=? AND native_source=?", (table, file))
    if filesize(path) == 0
        count == 0 == scalar(db, "SELECT count(*) FROM $(ident(table))") || error("Nonempty $table")
        return
    end
    names = ext == ".csv" ? csvheader(path) : ["frame_json"]
    types = key_type.(names)
    # A qualified column prevents SQLite from interpreting a missing name as a string literal.
    columns = join(("t." * ident(k) for k in names), ",")
    sql = "SELECT $columns FROM $(ident(table)) AS t ORDER BY t.rowid"
    withstatement(db, sql) do stmt
        step() = ccall((:sqlite3_step, LIB), Cint, (Handle,), stmt.handle)
        checked = 0
        if ext == ".csv"
            csvrows(path) do fields
                step() == ROW && length(fields) == length(names) || error("Missing data in $table")
                for i in eachindex(fields)
                    cell(fields[i],types[i]) == column(stmt.handle,i-1) ||
                        error("Data mismatch in $table, row $(checked+1), column $(names[i])")
                end
                checked += 1
            end
        else
            open(path) do io
                for line in eachline(io)
                    step() == ROW && strip(line) == column(stmt.handle,0) || error("Unmatched $table frame")
                    checked += 1
                end
            end
        end
        step() == DONE && count == checked || error("Row count mismatch in $table")
    end
end

# Never remove a directory recursively or treat an arbitrary file as a solver product.
function working_files(dir, dest)
    dir == dest || dir == joinpath(dest, "work") || error("Unexpected output directory")
    !islink(dir) && !islink(dest) || error("Linked run directory")
    names = Set(readdir(dir))
    dir == dest && setdiff!(names, ("results.sqlite", "viewer"))
    delete!(names, ".DS_Store")
    allowed = Set(k * ".csv" for k in keys(jread(joinpath(@__DIR__, "tables.json"))))
    union!(allowed, ("geometry_intervals.jsonl","scene_frames.jsonl","source_inputs.json",
        "effective_structure.json","reproduction_events.json","reproduction_final.json","scene_meta.json",
        "requested_options.toml","pipeline_options.toml","light_timing.toml","model_constants.toml",
        "scenario.toml","run_receipt.toml","frost_receipt.toml","checkpoints"))
    issubset(names, allowed) || error("Extra files in the run directory")
    if "checkpoints" in names
        delete!(names,"checkpoints")
        folder = joinpath(dir,"checkpoints")
        isdir(folder) && !islink(folder) || error("Invalid checkpoint directory")
        pointers = Set(["latest.toml"])
        isfile(joinpath(folder,"previous.toml")) && push!(pointers,"previous.toml")
        states = Set{String}()
        for pointer in pointers
            path = joinpath(folder,pointer)
            !islink(path) || error("Linked checkpoint")
            record = TOML.parsefile(path)
            name = record["file"]
            occursin(r"^state_[0-9]+\.jls$", name) || error("Unexpected checkpoint name")
            state = joinpath(folder,name)
            isfile(state) && !islink(state) || error("Invalid checkpoint")
            push!(states,name)
        end
        setdiff(readdir(folder),[".DS_Store"]) == sort!(collect(union(pointers,states))) || error("Unrecognized checkpoint data")
        union!(names, (joinpath("checkpoints",n) for n in union(pointers,states)))
    end
    files = sort!(collect(names))
    all(p -> isfile(p) && !islink(p), joinpath.(dir,files)) || error("Missing or linked output")
    files
end

function verify_work(db, dir, files)
    status = verify_completion(db, dir)
    required = status == CANOPY_COMPLETE ?
        ("requested_options.toml","pipeline_options.toml","clock_hourly.csv","forcing.csv","hourly_balance.csv",
         "daily.csv","source_inputs.json","geometry_intervals.jsonl","scene_frames.jsonl") :
        ("requested_options.toml","organ_frost_hourly.csv")
    all(in(files),required) || error("Missing working files")
    for (name,) in query(db, "SELECT native_source FROM catalog WHERE native_source LIKE '%.csv'")
        name in files || error("Missing native stream $name")
    end
    for name in files
        path = joinpath(dir,name)
        if dirname(name) == "checkpoints"
            if endswith(name,".toml")
                record = TOML.parsefile(path)
                state = joinpath("checkpoints",record["file"])
                state in files && bytes2hex(open(sha256,joinpath(dir,state))) == record["sha256"] ||
                    error("Invalid checkpoint")
            end
            continue
        end
        if endswith(name,".csv") || endswith(name,".jsonl")
            verify_stream(db,path)
        elseif name == "source_inputs.json"
            stored = Set(bytes2hex(sha256(text)) for (text,) in
                         query(db, "SELECT content FROM documents WHERE role IN ('model source','input snapshot')"))
            for (digest,text) in jread(path)
                bytes2hex(sha256(text)) == digest && digest in stored || error("Missing input snapshot")
            end
        else
            text = scalar(db,"SELECT content FROM documents WHERE path=?", ("run/" * name,))
            text == read(path,String) || error("Missing or changed document $name")
        end
    end
end

"""Remove verified solver intermediates only. A failed check leaves all originals in place."""
function compact_run!(directory, destination; viewer=false)
    dir, dest = abspath(directory), abspath(destination)
    dbpath = joinpath(dest,"results.sqlite")
    try
        isfile(dbpath) && !islink(dbpath) || error("No regular results database")
        if viewer
            html = joinpath(dest,"viewer","index.html")
            !islink(dirname(html)) && !islink(html) && isfile(html) && filesize(html)>0 ||
                error("Missing viewer")
        end
        files = working_files(dir,dest)
        paths = joinpath.(dir,files)
        stamp(path) = (s=stat(path); (s.inode,s.size,s.mtime,s.ctime))
        before = stamp.([dbpath; paths])
        withdb(dbpath; readonly=true) do db
            verify_work(db,dir,files)
        end
        !islink(dbpath) && files == working_files(dir,dest) &&
            before == stamp.([dbpath; paths]) || error("Run changed during verification")
        for path in paths
            rm(path)
        end
        folder = joinpath(dir,"checkpoints")
        isdir(folder) && isempty(readdir(folder)) && rm(folder)
        dir != dest && isempty(readdir(dir)) && rm(dir)
        println("Verified SQLite results. Removed ",length(files)," intermediate files.")
        true
    catch err
        err isa InterruptException && rethrow()
        @warn "SQLite cleanup skipped or incomplete" directory reason=sprint(showerror,err)
        false
    end
end
