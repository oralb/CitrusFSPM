module LeafProfiles

using TOML, SHA
using ..AnnualCycle: LeafSchedule

# JSON 1.13.4 is already pinned as a transitive dependency in the project
# Manifest. Load that exact installed package by UUID; do not add dependencies
# or mutate Project/Manifest merely to read the existing JSON authority ledger.
const LedgerJSON=Base.require(Base.PkgId(Base.UUID("682c06a0-de6a-54ab-a142-c8b1cf79cde6"),"JSON"))

export load_leaf_profile, load_assumed_leaf_profile

function text_field(record,key)
    value=get(record,key,nothing)
    value isa AbstractString && !isempty(strip(value)) ||
        throw(ArgumentError("leaf profile requires explicit nonempty $key"))
    String(value)
end

function checked_authority_record(parameters,ledger,id)
    p=filter(row->get(row,"id",nothing)==id,parameters)
    l=filter(row->get(row,"id",nothing)==id,ledger)
    length(p)==1 && length(l)==1 || throw(ArgumentError("authority/ledger must each contain exactly one $id"))
    Dict(only(p))==Dict(only(l)) || throw(ArgumentError("parameter authority and evidence ledger disagree for $id"))
    get(only(p),"unit",nothing)=="day" || throw(ArgumentError("authority $id must use day units"))
    only(p)
end

function finite_positive(value,label;allow_zero=false)
    value isa Real && !(value isa Bool) && isfinite(value) &&
        (allow_zero ? value>=0 : value>0) || throw(ArgumentError("$label must be finite and positive"))
    Float64(value)
end

"""Load source-specific leaf lifetimes without importing a hidden expansion age.

`AnnualCycle` must be loaded into the parent module first. All four caller
keywords are required. `authority_path` and `ledger_path` identify the existing
parameter authority and its evidence ledger; the referenced complete records
must agree. `expansion_days` is applied explicitly to all flushes;
`expansion_provenance` must identify its separate evidence/assumption. The source
profile supplies three unrounded observed means and a separately approved
senescence rule. Effective values are read from authority, checked against
profile observations/approval, never silently overridden by profile numbers.
Reported SD remains metadata only; this loader creates no RNG,
individual-leaf distribution, prior or initial leaf ages.

Returns `(schedules, metadata)`. `schedules` is the Dict expected by
AnnualParameters.leaf_schedules. Metadata retains the complete parsed profile,
its SHA-256, the separate expansion input, exact lifespan thresholds, and the
first integer-day abscission ages. The registry remains the parameter authority;
loading this explicit profile does not alter registry or existing scenarios.
"""
function load_leaf_profile(path::AbstractString;authority_path,ledger_path,expansion_days,expansion_provenance)
    expansion=finite_positive(expansion_days,"caller expansion_days")
    expansion_provenance isa AbstractString && !isempty(strip(expansion_provenance)) ||
        throw(ArgumentError("caller expansion_provenance must be explicit nonempty text"))
    raw=TOML.parsefile(path)
    authority=TOML.parsefile(authority_path)
    ledger=LedgerJSON.parsefile(ledger_path)
    parameters=get(authority,"parameter",nothing)
    parameters isa AbstractVector && ledger isa AbstractVector ||
        throw(ArgumentError("expected [[parameter]] TOML and JSON-array evidence ledger"))
    get(raw,"schema_version",nothing)==1 || throw(ArgumentError("unsupported leaf profile schema"))
    profile=get(raw,"profile",Dict()); source=get(raw,"source",Dict())
    app=get(raw,"application",Dict()); seasons=get(raw,"seasons",Dict())
    id=text_field(profile,"id"); source_id=text_field(source,"id")
    text_field(source,"doi"); text_field(source,"uncertainty_definition")
    for key in ("pdf_sha256","evidence_csv_sha256")
        occursin(r"^[a-f0-9]{64}$",text_field(source,key)) || throw(ArgumentError("invalid $key"))
    end
    Set(keys(seasons))==Set(("spring","summer","autumn")) ||
        throw(ArgumentError("profile must supply exactly spring, summer and autumn"))
    window_id=text_field(app,"senescence_authority_parameter_id")
    window_record=checked_authority_record(parameters,ledger,window_id)
    window=finite_positive(get(window_record,"value",nothing),"authority senescence window")
    window==finite_positive(get(app,"approved_senescence_window_days",nothing),"approved window") ||
        throw(ArgumentError("authority senescence window differs from this approved profile; use a new reviewed profile"))
    expansion_curve=Symbol(text_field(app,"expansion_curve"))
    senescence_curve=Symbol(text_field(app,"senescence_curve"))
    senescence_provenance=text_field(app,"senescence_provenance")
    text_field(app,"reported_sd_use"); text_field(app,"daily_event_policy")
    schedules=Dict{Symbol,LeafSchedule}()
    observations=Dict{Symbol,NamedTuple}()
    consumed=Dict{String,Any}(window_id=>deepcopy(window_record))
    for season in (:spring,:summer,:autumn)
        row=seasons[String(season)]
        parameter_id=text_field(row,"authority_parameter_id")
        record=checked_authority_record(parameters,ledger,parameter_id)
        lifespan=finite_positive(get(record,"value",nothing),"authority $season lifespan")
        printed_mean=finite_positive(get(row,"mean_days",nothing),"$season printed mean lifespan")
        lifespan==printed_mean || throw(ArgumentError("authority $season lifespan differs from this source-specific profile; use a new reviewed profile"))
        text_field(source,"authority_source_id") in get(record,"source_ids",String[]) ||
            throw(ArgumentError("authority $parameter_id does not reference the registered primary source"))
        consumed[parameter_id]=deepcopy(record)
        sd=finite_positive(get(row,"reported_sd_days",nothing),"$season reported SD";allow_zero=true)
        get(record,"reported_sd_days",nothing)==sd ||
            throw(ArgumentError("authority $season reported SD differs from the preserved source observation"))
        uncertainty=text_field(row,"uncertainty_type")
        uncertainty=="SD" || throw(ArgumentError("profile requires reported SD; other uncertainty needs explicit interpretation"))
        locator=text_field(row,"source_row")
        provenance="Profile $id; $source_id Table $(source["table"]), $locator; "*
            "unrounded printed mean used as deterministic cohort age; "*
            "senescence: $senescence_provenance; expansion: $(String(expansion_provenance)); "*
            "reported SD is metadata only, not a sampled distribution"
        schedules[season]=LeafSchedule(expansion_days=expansion,
            senescence_start_days=lifespan-window,abscission_days=lifespan,
            expansion_curve=expansion_curve,senescence_curve=senescence_curve,provenance=provenance)
        observations[season]=(printed_mean_days=printed_mean,reported_sd_days=sd,
            uncertainty_type=uncertainty,source_row=locator,
            daily_abscission_age_days=ceil(Int,lifespan),
            individual_distribution=nothing,uncertainty_propagated=false)
    end
    metadata=(profile=deepcopy(raw),profile_path=abspath(path),
        profile_sha256=bytes2hex(sha256(read(path))),observations=observations,
        authority_path=abspath(authority_path),authority_sha256=bytes2hex(sha256(read(authority_path))),
        ledger_path=abspath(ledger_path),ledger_sha256=bytes2hex(sha256(read(ledger_path))),
        consumed_authority_records=consumed,authority_ledger_match=true,
        expansion_input=(days=expansion,provenance=String(expansion_provenance),
            curve=expansion_curve,source=:caller_not_lifespan_paper),
        initial_leaf_ages_inferred=false,stochastic_sampling=false,
        biological_validation=false,authority_changed=false)
    (schedules=schedules,metadata=metadata)
end

"""Load an explicitly approved deterministic lifespan assumption.

This API is deliberately separate from `load_leaf_profile`, whose entries are
printed seasonal observations. No observed mean, SD, source measurement or
individual survival distribution is inferred here. All three day-valued inputs
must match both the complete authority/ledger records and the explicit profile;
the caller supplies the expansion age and its provenance separately. Initial
leaf ages remain unknown unless supplied through the lifecycle interface.
"""
function load_assumed_leaf_profile(path::AbstractString;authority_path,ledger_path,expansion_days,expansion_provenance)
    expansion=finite_positive(expansion_days,"caller expansion_days")
    expansion_provenance isa AbstractString && !isempty(strip(expansion_provenance)) ||
        throw(ArgumentError("caller expansion_provenance must be explicit nonempty text"))
    raw=TOML.parsefile(path)
    authority=TOML.parsefile(authority_path)
    ledger=LedgerJSON.parsefile(ledger_path)
    parameters=get(authority,"parameter",nothing)
    parameters isa AbstractVector && ledger isa AbstractVector ||
        throw(ArgumentError("expected [[parameter]] TOML and JSON-array evidence ledger"))
    get(raw,"schema_version",nothing)==1 || throw(ArgumentError("unsupported leaf profile schema"))
    profile=get(raw,"profile",Dict()); app=get(raw,"application",Dict())
    id=text_field(profile,"id"); decision=text_field(profile,"decision_id")
    text_field(profile,"kind")=="assumed_lifespan" || throw(ArgumentError("expected assumed_lifespan profile"))
    text_field(profile,"evidence_type")=="user_approved_assumption" ||
        throw(ArgumentError("assumed lifespan must be explicitly labelled user_approved_assumption"))
    get(profile,"biological_validation",nothing)===false ||
        throw(ArgumentError("this assumed profile cannot claim biological validation"))
    # An observed-source profile must use its own loader; reject ambiguous mixed
    # schemas instead of discarding a printed SD or reinterpreting a mean.
    any(haskey(raw,key) for key in ("source","seasons","observations")) &&
        throw(ArgumentError("assumed profile cannot contain source observations or seasonal measured means"))
    seasons=get(app,"seasons",nothing)
    seasons isa AbstractVector && length(seasons)==3 &&
        Set(seasons)==Set(("spring","summer","autumn")) ||
        throw(ArgumentError("assumed profile must explicitly apply to spring, summer and autumn"))
    text_field(app,"age_origin"); text_field(app,"daily_event_policy")
    text_field(app,"uncertainty_policy"); provenance=text_field(app,"provenance")
    source_id=text_field(app,"authority_source_id")
    consumed=Dict{String,Any}()
    effective=Dict{String,Float64}()
    for name in ("lifespan","senescence","expansion")
        parameter_id=text_field(app,name*"_authority_parameter_id")
        record=checked_authority_record(parameters,ledger,parameter_id)
        source_id in get(record,"source_ids",String[]) ||
            throw(ArgumentError("authority $parameter_id does not reference the declared assumption source"))
        get(record,"status",nothing)=="assumed" ||
            throw(ArgumentError("authority $parameter_id is not labelled assumed"))
        value=finite_positive(get(record,"value",nothing),"authority $name days")
        approved_key=name=="senescence" ? "approved_senescence_window_days" : "approved_"*name*"_days"
        value==finite_positive(get(app,approved_key,nothing),"approved $name days") ||
            throw(ArgumentError("authority $name differs from this approved profile; use a new reviewed profile"))
        consumed[parameter_id]=deepcopy(record)
        effective[name]=value
    end
    expansion==effective["expansion"] ||
        throw(ArgumentError("caller expansion differs from the approved assumed profile and authority"))
    lifespan=effective["lifespan"]; window=effective["senescence"]
    expansion_curve=Symbol(text_field(app,"expansion_curve"))
    senescence_curve=Symbol(text_field(app,"senescence_curve"))
    schedules=Dict{Symbol,LeafSchedule}()
    thresholds=Dict{Symbol,NamedTuple}()
    for season in (:spring,:summer,:autumn)
        schedules[season]=LeafSchedule(expansion_days=expansion,
            senescence_start_days=lifespan-window,abscission_days=lifespan,
            expansion_curve=expansion_curve,senescence_curve=senescence_curve,
            provenance="Profile $id; $decision; $source_id assumed, not a cultivar measurement; "*
                provenance*"; expansion: "*String(expansion_provenance))
        thresholds[season]=(assumed_lifespan_days=lifespan,
            daily_abscission_age_days=ceil(Int,lifespan),
            individual_distribution=nothing,uncertainty_propagated=false)
    end
    metadata=(profile=deepcopy(raw),profile_path=abspath(path),
        profile_sha256=bytes2hex(sha256(read(path))),profile_kind=:assumed_lifespan,
        evidence_type=:user_approved_assumption,observations=nothing,
        effective_thresholds=thresholds,
        authority_path=abspath(authority_path),authority_sha256=bytes2hex(sha256(read(authority_path))),
        ledger_path=abspath(ledger_path),ledger_sha256=bytes2hex(sha256(read(ledger_path))),
        consumed_authority_records=consumed,authority_ledger_match=true,
        expansion_input=(days=expansion,provenance=String(expansion_provenance),
            curve=expansion_curve,source=:caller_and_assumed_authority),
        initial_leaf_ages_inferred=false,stochastic_sampling=false,
        biological_validation=false,authority_changed=false)
    (schedules=schedules,metadata=metadata)
end

end
