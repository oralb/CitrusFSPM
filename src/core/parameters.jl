const PACKAGE_ROOT = normpath(joinpath(@__DIR__, "../.."))
default_parameter_path() = joinpath(PACKAGE_ROOT, "config/parameters.toml")

"""Every parameter has a mandatory source record; assumptions require opt-in."""
struct Parameters
    entries::Dict{String,Dict{String,Any}}
    used::Set{String}
    path::String
    sha256::String
    allow_assumptions::Bool
end

function load_parameters(path=default_parameter_path(); allow_assumptions=false)
    raw = TOML.parsefile(path)
    entries = Dict{String,Dict{String,Any}}()
    for e in raw["parameter"]
        id = e["id"]
        haskey(entries, id) && error("Duplicate parameter ID: $id")
        for key in ("value", "unit", "status", "source_ids", "locator", "original_value",
                    "original_unit", "conversion", "notes", "role")
            haskey(e, key) || error("Missing evidence field $key for $id")
        end
        isempty(e["source_ids"]) && error("No source for $id")
        isempty(e["locator"]) && error("No source location for $id")
        isfinite(e["value"]) || error("Non-finite value for $id")
        entries[id] = e
    end
    Parameters(entries, Set{String}(), abspath(path), bytes2hex(sha256(read(path))), allow_assumptions)
end

function parameter(p::Parameters, id::String)
    haskey(p.entries, id) || error("Unregistered parameter $id; no hidden default allowed")
    e = p.entries[id]
    if e["status"] == "assumed" && !p.allow_assumptions
        error("Parameter $id is an explicit uncalibrated assumption. Supply evidence or opt in with allow_assumptions=true. See evidence/parameters.md")
    end
    push!(p.used, id)
    Float64(e["value"])
end
const par = parameter

function override!(p::Parameters,id::String,value::Real;reason::String)
    p.allow_assumptions || error("Overrides need explicit assumption opt-in")
    isempty(strip(reason)) && error("An override must have a documented reason")
    e=p.entries[id]
    haskey(e,"base_value") || (e["base_value"]=e["value"])
    haskey(e,"base_status") || (e["base_status"]=e["status"])
    e["value"]=Float64(value);e["status"]="assumed"
    e["runtime_override"]=reason
    "H01" in e["source_ids"] || push!(e["source_ids"],"H01")
    p
end

function effective_parameter_text(p::Parameters)
    io=IOBuffer()
    TOML.print(io,Dict("schema_version"=>1,"parameter"=>[p.entries[id] for id in sort(collect(keys(p.entries)))]);sorted=true)
    String(take!(io))
end
effective_parameter_hash(p::Parameters)=bytes2hex(sha256(effective_parameter_text(p)))

function evidence_report(p::Parameters)
    counts = Dict{String,Int}()
    for e in values(p.entries)
        e["role"] == "active" || continue
        status = e["status"]
        counts[status] = get(counts, status, 0) + 1
    end
    (active_counts=counts, total=length(p.entries), accessed=length(p.used),
     active_assumptions=sort([id for (id,e) in p.entries if e["status"]=="assumed" && e["role"]=="active"]),
     unused=sort(setdiff(collect(keys(p.entries)),collect(p.used))))
end

function write_evidence(p::Parameters, directory)
    mkpath(directory)
    cp(p.path, joinpath(directory,"base_parameter_file.toml"); force=true)
    write(joinpath(directory,"parameters_used.toml"),effective_parameter_text(p))
    for f in ("sources.json", "parameter_ledger.json", "references.bib", "extracted_facts.json")
        destination=f=="parameter_ledger.json" ? "base_parameter_ledger.json" : f
        cp(joinpath(PACKAGE_ROOT,"evidence",f),joinpath(directory,destination); force=true)
    end
    report = Dict("source_parameter_file_sha256"=>p.sha256,"effective_parameter_sha256"=>effective_parameter_hash(p),"allow_assumptions"=>p.allow_assumptions,
                  "used_parameter_ids"=>sort(collect(p.used)),
                  "used_assumptions"=>sort([id for id in p.used if p.entries[id]["status"]=="assumed"]),
                  "used_other_citrus"=>sort([id for id in p.used if p.entries[id]["status"]=="other_citrus"]),
                  "active_counts"=>evidence_report(p).active_counts)
    open(joinpath(directory,"evidence_audit.toml"),"w") do io; TOML.print(io, report); end
end
