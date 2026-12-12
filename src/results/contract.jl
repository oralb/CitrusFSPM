# The solver labels each hour by its end time. Events may occur between hourly
# boundaries, so keep the full microsecond label and join only exact starts.
function reproductive_events(db, run_dir, times, starts, clock_by_elapsed)
    execsql(db, """CREATE TABLE reproduction_events (event_key INTEGER PRIMARY KEY, hour_id INTEGER REFERENCES hours(hour_id),
        timestamp_kst TEXT, date TEXT, event TEXT, event_id TEXT, flower_id INTEGER, fruit_id INTEGER, event_json TEXT)""")
    path = joinpath(run_dir, "reproduction_events.json")
    (!isfile(path) || isempty(times) || isempty(clock_by_elapsed)) && return 0
    lower, upper = first(times)[1], last(times)[2]
    epoch = DateTime(first(times)[2])
    elapsed_us(h) = round(Int64, h * 3_600_000_000)
    initial_us = elapsed_us(minimum(keys(clock_by_elapsed)))
    count = 0
    for event in jread(path)
        t = get(event, "time_h", nothing)
        exact = nothing
        if !isnothing(t)
            seconds, us = fldmod(elapsed_us(t) - initial_us, 1_000_000)
            exact = string(epoch + Second(seconds))
            iszero(us) || (exact *= "." * lpad(string(us), 6, '0'))
            lower <= exact <= upper || continue
        else
            lower[1:10] <= get(event, "date", "") <= upper[1:10] || continue
        end
        count += 1
        execsql(db, "INSERT INTO reproduction_events VALUES (?,?,?,?,?,?,?,?,?)",
            (count, get(starts, exact, nothing), exact, get(event, "date", nothing),
             get(event, "event", nothing), get(event, "event_id", nothing),
             get(event, "flower_id", nothing), get(event, "fruit_id", nothing), packed(event)))
    end
    count
end

"One record per accepted fruit or leaf per hour, even when optional modules are absent."
function add_organ_views(db, catalog, tables)
    function projection(sources)
        known = Set{String}()
        expressions = String[]
        for (alias, table, prefix, skip) in sources
            for row in query(db, "PRAGMA table_info(" * ident(table) * ")")
                name = row[2]
                label = prefix * name
                (name in skip || lowercase(label) in known) && continue
                push!(known, lowercase(label))
                push!(expressions, alias * "." * ident(name) * " AS " * ident(label))
            end
        end
        join(expressions, ",")
    end

    fruit = projection((("h","hours","",()), ("e","fruit_exchange_hourly","",()),
                        ("r","canopy_rind_hourly","",()), ("w","fruit_water_hourly","",()),
                        ("s","fruit_surface_hourly","",())))
    execsql(db, """CREATE VIEW fruit_hourly AS SELECT $fruit FROM fruit_exchange_hourly e
        JOIN hours h USING(hour_id) LEFT JOIN canopy_rind_hourly r USING(hour_id,fruit_id)
        LEFT JOIN fruit_water_hourly w USING(hour_id,fruit_id)
        LEFT JOIN fruit_surface_hourly s USING(hour_id,fruit_id)""")
    catalog("fruit_hourly", "hour", tables["fruit_exchange_hourly"],
            "joined fruit carbon, water, heat, surface cells and cracking")

    leaf = projection((("h","hours","",()), ("o","organ_hourly","",()),
                       ("l","leaf_temperature_hourly","",("timestamp_kst","leaf_id")),
                       ("f","organ_frost_hourly","frost_",("hour_id","organ_id","kind","timestamp_kst"))))
    execsql(db, """CREATE VIEW leaf_hourly AS SELECT o.organ_id AS leaf_id,$leaf FROM organ_hourly o JOIN hours h USING(hour_id)
        LEFT JOIN leaf_temperature_hourly l ON l.hour_id=o.hour_id AND l.leaf_id=o.organ_id
        LEFT JOIN organ_frost_hourly f ON f.hour_id=o.hour_id AND f.organ_id=o.organ_id AND f.kind='leaf'
        WHERE o.kind='leaf'""")
    count = scalar(db, "SELECT count(*) FROM organ_hourly WHERE kind='leaf'")
    catalog("leaf_hourly", "hour", count, "joined leaf stocks, carbon exchange, temperature and frost assessment")
end

"Document unambiguous units and the sampling basis. Leave other units unspecified."
function describe_fields(db)
    execsql(db, "CREATE TABLE fields (table_name TEXT, column_name TEXT, storage_affinity TEXT, units TEXT, timing TEXT, PRIMARY KEY(table_name,column_name)) WITHOUT ROWID")
    # Specific suffixes must precede shorter matches, e.g. _c_g_h before _g_h.
    suffixes = [("_umol_m2_s","µmol m⁻² s⁻¹"),("_mol_m2_s","mol m⁻² s⁻¹"),
                ("_g_gdw_h","g gDW⁻¹ h⁻¹"),("_umol_co2_mol_water","µmol CO₂ mol⁻¹ H₂O"),
                ("_w_m2","W m⁻²"),("_c_g_h","g C h⁻¹"),("_c_g","g C"),("_g_h_mpa","g h⁻¹ MPa⁻¹"),
                ("_g_h_bar","g h⁻¹ bar⁻¹"),("_g_h","g h⁻¹"),("_per_h","h⁻¹"),("_mpa","MPa"),
                ("_kpa","kPa"),("_bar","bar"),("_m2","m²"),("_cm2","cm²"),("_cm3","cm³"),
                ("_days","d"),("_h","h"),("_mm","mm"),("_m","m"),("_g","g"),("_j","J"),("_sr","sr")]
    exact = Dict{String,Union{String,Nothing}}(
        "temperature_C_by_cell"=>"°C", "rind_C"=>"°C", "core_C"=>"°C", "last_live_node"=>nothing,
        "age_fraction"=>"1", "maintenance_q10"=>"1", "prior_cool_hours_500"=>"h", "cold_hours"=>"h",
        "death_probability"=>"1", "living_fraction"=>"1", "hour_id"=>nothing, "end_turgor_bar"=>"bar",
        "net_sugar_c_g"=>"g C", "maintenance_c_g"=>"g C", "growth_respiration_c_g"=>"g C")

    function units(col, affinity)
        haskey(exact, col) && return exact[col]
        lower = lowercase(col)
        endswith(col, "_C") && return "°C"
        occursin("_strain_pct_", lower) && return "%"
        startswith(lower, "reference_radius_mm_") && return "mm"
        (endswith(lower, "_per_structural_c") || endswith(lower, "_fraction")) && return "1"
        if affinity != "TEXT"
            for (suffix, unit) in suffixes
                endswith(lower, suffix) && return unit
            end
        end
        nothing
    end

    function timing(name, col, cadence)
        if name == "fruit_exchange_hourly"
            startswith(col, "parameter_") && return "applied fruit parameter"
            startswith(col, "last_") && return "last accepted rate evaluation"
        elseif name == "organ_hourly"
            endswith(col, "_c_g_h") && return "last accepted rate evaluation"
            col in ("gross_c_g", "respiration_c_g", "loading_c_g", "storage_c_g", "mobilization_c_g",
                    "structural_growth_c_g", "growth_respiration_c_g") && return "integral over accepted substeps"
        elseif name == "fruit_water_hourly"
            col in ("xylem_water_g", "phloem_water_approx_g", "surface_water_loss_g") &&
                return "integral over accepted substeps"
        end
        cadence
    end

    for (name, cadence) in query(db, "SELECT name,cadence FROM catalog")
        for row in query(db, "PRAGMA table_info(" * ident(name) * ")")
            col, affinity = row[2], row[3]
            execsql(db, "INSERT INTO fields VALUES (?,?,?,?,?)",
                    (name, col, affinity, units(col, affinity), timing(name, col, cadence)))
        end
    end
    scalar(db, "SELECT count(*) FROM fields")
end
