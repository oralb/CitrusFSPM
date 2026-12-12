"""Prefer the most specific package, trial, or home prefix in portable example records."""
function example_paths(run_dir)
    trial = dirname(run_dir)
    prefixes = [(ROOT, "package"), (trial, "trial"), (homedir(), "user-home")]
    relative_trial = relpath(trial, ROOT)
    relative_trial == "." || push!(prefixes, (relative_trial, "trial"))
    return sort!(prefixes; by=pair -> length(first(pair)), rev=true)
end

"""Record source fingerprints, verified snapshots, run documents and JSON-pointer settings."""
function configuration(db, run_dir, receipt, checkpoint, replay, options, path_prefixes)
    function portable(text)
        for (source, label) in path_prefixes
            text = replace(text, source * "/" => label * "/")
            text == source && (text = label)
        end
        return text
    end

    snapshot_path = joinpath(run_dir, "source_inputs.json")
    snapshots = isfile(snapshot_path) ? jread(snapshot_path) : Dict{String,String}()
    identity_info = get(checkpoint, "identity", Dict())
    sources = get(receipt, "checkpoint_sources_sha256", get(identity_info, "source_sha256", Dict()))
    if !isempty(replay)
        sources = Dict("evidence/frost_response.toml" => replay["table_sha256"])
        for (option, key) in (("frost-replay", "source_sha256"), ("weather", "weather_sha256"),
                              ("frost-root-profile", "root_profile_sha256"))
            input, digest = get(options, option, nothing), get(replay, key, nothing)
            if input isa AbstractString && !isempty(input) && digest isa AbstractString && !isempty(digest)
                # Fingerprints can still be published when the original input is no longer present.
                path = abspath(input)
                sources[ispath(path) ? realpath(path) : path] = digest
            end
        end
    end
    execsql(db, "CREATE TABLE documents (path TEXT PRIMARY KEY, role TEXT, sha256 TEXT, content TEXT, content_sha256 TEXT)")
    execsql(db, "CREATE TABLE settings (document TEXT, path TEXT, value_json TEXT, PRIMARY KEY(document,path)) WITHOUT ROWID")

    function flat(doc, pointer, obj)
        if obj isa AbstractDict
            for (k, v) in pairs(obj)
                escaped = replace(string(k), "~" => "~0", "/" => "~1")
                flat(doc, pointer * "/" * escaped, v)
            end
        else
            # Arrays are single settings, including arrays of tables.
            execsql(db, "INSERT INTO settings VALUES (?,?,?)",
                    (doc, isempty(pointer) ? "/" : pointer, packed(obj)))
        end
    end

    function add(label, role, digest, raw=nothing, flatten=false)
        label = portable(label)
        if !isnothing(raw)
            isvalid(raw) || error("Document is not valid UTF-8: $label")
            role == "run document" && (raw = portable(raw))
        end
        # Keep both the original byte digest and the hash after any path substitution.
        content_hash = isnothing(raw) ? nothing : bytes2hex(sha256(raw))
        execsql(db, "INSERT INTO documents VALUES (?,?,?,?,?)", (label, role, digest, raw, content_hash))
        if flatten && !isnothing(raw)
            if endswith(label, ".toml")
                flat(label, "", TOML.parse(raw))
            elseif endswith(label, ".json")
                flat(label, "", JSON.parse(raw))
            end
        end
        return nothing
    end

    input_files = Set{String}()
    for key in ("soil-profile", "frost-root-profile", "frost-organs", "irrigation", "light-csv")
        input = get(options, key, nothing)
        input isa AbstractString && !isempty(input) && push!(input_files, basename(input))
    end
    for label in sort!(collect(keys(sources)))
        digest = sources[label]
        ext = splitext(label)[2]
        role = "source fingerprint"
        raw = nothing
        model_path = any(prefix -> startswith(label, prefix), ("config/", "evidence/", "data/plant/", "data/optics/", "src/"))
        if (model_path && ext in (".jl", ".json", ".toml", ".csv")) ||
           ext == ".toml" || basename(label) in input_files
            if haskey(snapshots, digest)
                saved = snapshots[digest]
                bytes2hex(sha256(saved)) == digest || error("Source snapshot failed its recorded SHA-256: $label")
                raw = saved
            else
                for base in (ROOT, run_dir)
                    candidate = joinpath(base, label)
                    isfile(candidate) || continue
                    data = read(candidate)
                    if bytes2hex(sha256(data)) == digest
                        raw = String(data)
                        break
                    end
                end
            end
            if !isnothing(raw)
                role = ext == ".jl" ? "model source" : "input snapshot"
            end
        end
        add(label, role, digest, raw, role == "input snapshot" && label != "Manifest.toml")
    end
    for name in ("LICENSE", "NOTICE.md", "CITATION.cff")
        data = read(joinpath(ROOT, name), String)
        add("release/" * name, "software distribution notice", bytes2hex(sha256(data)), data)
    end
    settings_files = ("requested_options.toml", "pipeline_options.toml", "model_constants.toml",
                      "scenario.toml", "effective_structure.json", "run_receipt.toml",
                      "trial_start.toml", "frost_receipt.toml", "frost_terminal.toml")
    for name in readdir(run_dir)
        name == "source_inputs.json" && continue
        (splitext(name)[2] in (".toml", ".json") || name == "failure.txt") || continue
        path = joinpath(run_dir, name)
        isfile(path) || continue
        data = read(path, String)
        add("run/" * name, "run document", bytes2hex(sha256(data)), data, name in settings_files)
    end
    return nothing
end

"""Separate evaluated run constants from declarations in hash-verified Julia sources."""
function named_constants(db)::Int
    execsql(db, """CREATE TABLE model_constants (source TEXT, name TEXT, value_json TEXT, basis TEXT,
        PRIMARY KEY(source,name,basis)) WITHOUT ROWID""")
    for (path, value) in query(db, "SELECT path,value_json FROM settings WHERE document='run/model_constants.toml'")
        fields = rsplit(chop(path; head=1, tail=0), '/'; limit=2)
        length(fields) == 2 || error("Missing module in model constant path: $path")
        execsql(db, "INSERT INTO model_constants VALUES (?,?,?,?)",
                (String(fields[1]), String(fields[2]), value, "loaded module"))
    end
    # Recognize only numeric literals, products of literals, and booleans. Never evaluate source.
    number = raw"[+-]?(?:\d+\.?\d*|\.\d+)(?:[eE][+-]?\d+)?"
    expression = number * raw"(?:[ \t]*\*[ \t]*" * number * raw")*"
    literal = Regex(raw"(?:^|;)\s*const\s+([A-Za-z_]\w*)\s*=\s*(true|false|" *
                    expression * raw")(?=[ \t]*(?:#|;|$))", "m")
    prefixes = ("src/core/", "src/components/", "src/thermal/", "src/frost/",
                "src/soil/", "src/tree/", "src/nursery/", "src/simulation/")
    rows = query(db, "SELECT path,content FROM documents WHERE role='model source' AND content IS NOT NULL")
    for (path, text) in rows
        any(prefix -> startswith(path, prefix), prefixes) || continue
        for found in eachmatch(literal, text)
            name, token = found.captures
            basis = "verified source literal"
            if occursin('*', token)
                factors = split(token, '*')
                val = parse(Float64, strip(first(factors)))
                for factor in Iterators.drop(factors, 1)
                    val *= parse(Float64, strip(factor))
                end
                basis = "product of verified source literals"
            elseif token == "true" || token == "false"
                val = token == "true"
            elseif occursin(r"[.eE]", token)
                val = parse(Float64, token)
            else
                val = tryparse(Int, token)
                isnothing(val) && (val = parse(BigInt, token))
            end
            val isa AbstractFloat && !isfinite(val) && error("Non-finite literal for $name in $path")
            execsql(db, "INSERT OR IGNORE INTO model_constants VALUES (?,?,?,?)",
                    (path, String(name), packed(val), basis))
        end
    end
    return scalar(db, "SELECT count(*) FROM model_constants")
end
