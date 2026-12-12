# SQLite affinities and accepted-clock filtering for the solver's native CSVs.
const STREAM_TEXT_KEYS = Set((
    "date", "kind", "label", "status", "assessment", "mode", "band", "season",
    "cohort", "flush", "vitality", "metric", "reference", "value_json", "event",
    "source", "stage", "bud_stage",
))
const STREAM_TEXT_PARTS = ("sha256", "timestamp", "_kst", "_date", "_on", "source", "provenance", "_by_cell")
const STREAM_ID_KEYS = ("kind", "organ_id", "leaf_id", "fruit_id", "flower_id", "node", "cell_id", "band")
const STREAM_UNIQUE_TABLES = Set((
    "clock_hourly", "organ_hourly", "hydraulic_hourly", "fruit_exchange_hourly",
    "fruit_water_hourly", "canopy_rind_hourly", "fruit_surface_hourly", "flower_hourly",
    "organ_frost_hourly", "leaf_temperature_hourly", "leaf_light_hourly",
    "soil_water_hourly", "thermal_radiation_hourly", "forcing", "hourly_balance",
))

function key_type(name)
    name == "source_day" && return "NUMERIC"
    (name in STREAM_TEXT_KEYS || any(part -> occursin(part, name), STREAM_TEXT_PARTS)) ? "TEXT" : "NUMERIC"
end

function cell(value, affinity)
    isnothing(value) && return nothing
    s = strip(value)
    s in ("", "missing", "nothing") && return nothing
    affinity == "TEXT" && return value
    value == "true" && return 1
    value == "false" && return 0
    if occursin(r"\A[+-]?[0-9]+\z", value)
        n = tryparse(Int64, value)
        return isnothing(n) ? value : n
    end
    # Keep hexadecimal identifiers as text. Decimal literals may contain digit separators.
    (occursin('x', s) || occursin('X', s)) && return value
    if occursin('_', s)
        occursin(r"(?<![0-9])_|_(?![0-9])", s) && return value
        s = replace(s, "_" => "")
    end
    x = tryparse(Float64, s)
    isnothing(x) || return x
    # Julia's Float64 parser rejects decimal exponents outside its range.
    if occursin(r"\A[+-]?(?:[0-9]+\.?[0-9]*|\.[0-9]+)[eE][+-]?[0-9]+\z", s)
        extended = tryparse(BigFloat, s)
        isnothing(extended) || return Float64(extended)
    end
    value
end

function _stream_hour(fields, pos, cadence, starts, ends, clock_by_elapsed, name)
    if haskey(pos, "interval_start_kst")
        return get(starts, fields[pos["interval_start_kst"]], nothing)
    elseif haskey(pos, "timestamp_kst")
        return get(cadence == "hour end" ? ends : starts, fields[pos["timestamp_kst"]], nothing)
    elseif haskey(pos, "hour") && haskey(pos, "date")
        hour = parse(Int, fields[pos["hour"]])
        stamp = string(fields[pos["date"]], 'T', lpad(string(hour), 2, '0'), ":00:00")
        return get(starts, stamp, nothing)
    elseif haskey(pos, "time_h")
        return get(clock_by_elapsed, parse(Float64, fields[pos["time_h"]]), nothing)
    end
    error("No interval key for $name")
end

function _stream_rows(db, path, name, names, cadence, indexed, starts, ends,
                      clock_by_elapsed, day_set, last_date, start)
    pos = Dict(k => i for (i, k) in enumerate(names))
    types = key_type.(names)
    date_col = 0
    time_col = 0
    if !indexed && cadence in ("day", "event", "year")
        for key in ("interval_start_kst", "date", "timestamp_kst", "end_date")
            date_col = get(pos, key, 0)
            date_col > 0 && break
        end
        date_col == 0 && (time_col = get(pos, "time_h", 0))
    end
    columns = indexed ? vcat("hour_id", names) : names
    marks = join(fill("?", length(columns)), ",")
    sql = "INSERT INTO $(ident(name)) (" * join(ident.(columns), ",") * ") VALUES ($marks)"
    # Keep only the current record in memory. SQLite consumes the bound values before reuse.
    params = Vector{Any}(undef, length(columns))
    count = Ref(0)
    withstatement(db, sql) do stmt
        csvrows(path) do fields
            isempty(fields) && return
            length(fields) == length(names) ||
                error("$name: expected $(length(names)) fields, found $(length(fields))")
            if indexed
                hour_id = _stream_hour(fields, pos, cadence, starts, ends, clock_by_elapsed, name)
                isnothing(hour_id) && return
                params[1] = hour_id
            elseif date_col > 0 || time_col > 0
                day = if date_col > 0
                    first(fields[date_col], 10)
                else
                    # Round elapsed hours to microseconds before truncating to a calendar day.
                    us = round(Int64, parse(Float64, fields[time_col]) * 3_600_000_000)
                    string(Date(start + Millisecond(fld(us, 1000))))
                end
                day in day_set || day == last_date || return
            end
            for i in eachindex(fields)
                params[i + Int(indexed)] = cell(fields[i], types[i])
            end
            apply!(stmt, params)
            count[] += 1
        end
    end
    count[]
end

"""Stream native CSVs and include only rows belonging to the accepted simulation clock."""
function import_native_tables(db, run_dir, schema, starts, ends, clock_by_elapsed,
                              day_set, last_date, start, catalog)
    paths = Dict{String,String}(chop(file; tail=4) => joinpath(run_dir, file)
                 for file in readdir(run_dir) if endswith(file, ".csv"))
    for name in sort!(union(collect(keys(paths)), collect(keys(schema))))
        spec = get(schema, name, nothing)
        cadence = isnothing(spec) ? "run summary" : String(get(spec, "cadence", "run summary"))
        declared = isnothing(spec) ? String[] : String[k for k in get(spec, "columns", ())]
        path = get(paths, name, nothing)
        header = isnothing(path) || filesize(path) == 0 ? String[] : csvheader(path)
        if !isempty(header) && !occursin(r"^[A-Za-z_]", header[1])
            error("Missing CSV header in $(basename(path))")
        end
        names = isempty(header) ? declared : header
        isempty(names) && continue
        schema_names = union(names, declared)
        indexed = cadence in ("hour", "hour end")
        prefix = indexed ? "hour_id INTEGER NOT NULL REFERENCES hours(hour_id)," : ""
        definitions = join(("$(ident(k)) $(key_type(k))" for k in schema_names), ",")
        execsql(db, "CREATE TABLE $(ident(name)) ($prefix$definitions)")
        count = 0
        if !isnothing(path) && filesize(path) > 0
            count = _stream_rows(db, path, name, names, cadence, indexed, starts, ends,
                                 clock_by_elapsed, day_set, last_date, start)
        end
        if indexed
            ids = [k for k in STREAM_ID_KEYS if k in names]
            key = join(ident.(vcat("hour_id", ids)), ",")
            qualifier = name in STREAM_UNIQUE_TABLES ? "UNIQUE " : ""
            execsql(db, "CREATE $(qualifier)INDEX $(ident("ix_" * name)) ON $(ident(name)) ($key)")
            if !isempty(ids)
                series = join(ident.(vcat(ids, "hour_id")), ",")
                execsql(db, "CREATE INDEX $(ident("series_" * name)) ON $(ident(name)) ($series)")
            end
        end
        catalog(name, cadence, count, isnothing(path) ? "not recorded in this run" : basename(path))
    end
    nothing
end
