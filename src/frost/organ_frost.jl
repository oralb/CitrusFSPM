module OrganFrost

using Dates, SHA, TOML

const TABLE_FILE = normpath(joinpath(@__DIR__, "../../evidence/frost_response.toml"))
const TABLE = TOML.parsefile(TABLE_FILE)
const MODES = ("history", "november", "december", "january", "sugiyama-winter")
const DEFAULT_SEED = 20261121
const Key = Tuple{Symbol,Int}
const COLUMNS = (:timestamp_kst, :kind, :organ_id, :age_days, :cohort, :flush, :bud_stage,
    :temperature_C, :temperature_source, :soil_depth_m, :mode, :event_start_kst, :cold_hours,
    :prior_cool_hours_500, :conditioning_cool_hours, :conditioning_window_h, :conditioning_threshold_C,
    :sustained_temperature_C, :november_p, :december_p, :january_p,
    :death_probability, :episode_peak_probability, :susceptibility_draw, :injury_grade, :living_fraction, :fraction_source,
    :last_live_node, :vitality, :assessment, :reference)

Base.@kwdef struct Exposure
    kind::Symbol
    id::Int
    temperature::Union{Nothing,Float64}
    source::String
    age::Union{Nothing,Float64} = nothing
    cohort::String = ""
    flush::String = ""
    stage::String = ""
    depth::Union{Nothing,Float64} = nothing
    parent::Union{Nothing,Int} = nothing
    rank::Union{Nothing,Int} = nothing
    fraction::Union{Nothing,Float64} = nothing
    fraction_source::String = ""
    last_live_node::Union{Nothing,Int} = nothing
end

mutable struct Episode
    start::DateTime
    last::DateTime
    recent::Vector{Float64}
    hours::Int
    prior::Union{Nothing,Int}
    draw::Float64
    max_probability::Union{Nothing,Float64}
    classification::Tuple{String,String,String}
end

mutable struct ThermalHistory
    readings::Vector{Union{Nothing,Float64}}
    cool::Int
    known::Int
    last::Union{Nothing,DateTime}
end
ThermalHistory() = ThermalHistory(Union{Nothing,Float64}[],0,0,nothing)

mutable struct State
    mode::String
    seed::Int
    episodes::Dict{Key,Episode}
    dead::Set{Key}
    injured::Set{Key}
    green::Dict{Int,Float64}
    wood::Dict{Int,Float64}
    fraction_sources::Dict{Key,String}
    last_nodes::Dict{Int,Int}
    disconnected::Set{Int}
    dead_buds::Set{Tuple{Int,Int}}
    # Thermal forcing is recorded once per tree-hour, separately from organ exposure.
    air::ThermalHistory
    roots::Dict{Key,ThermalHistory}
end

function State(mode, seed=DEFAULT_SEED)
    mode in MODES || throw(ArgumentError("unknown frost mode: $mode"))
    State(mode, seed, Dict{Key,Episode}(), Set{Key}(), Set{Key}(), Dict{Int,Float64}(), Dict{Int,Float64}(),
        Dict{Key,String}(), Dict{Int,Int}(), Set{Int}(), Set{Tuple{Int,Int}}(),
        ThermalHistory(), Dict{Key,ThermalHistory}())
end

function record_temperature!(history, t, temperature; window=500, cutoff=10.0)
    if !isnothing(history.last)
        t > history.last || error("frost history must be strictly chronological")
        if t != history.last + Hour(1)
            empty!(history.readings); history.cool=0; history.known=0
        end
    end
    isnothing(temperature) || isfinite(temperature) || error("nonfinite frost temperature")
    if length(history.readings)==window
        old=popfirst!(history.readings)
        history.known -= !isnothing(old)
        history.cool -= !isnothing(old) && old<=cutoff
    end
    push!(history.readings,temperature)
    history.known += !isnothing(temperature)
    history.cool += !isnothing(temperature) && temperature<=cutoff
    history.last=t
end

record_air!(state,t,temperature)=record_temperature!(state.air,t,temperature)
prior_chill(history::ThermalHistory,t,window=500) = history.last==t-Hour(1) && history.known==window ? history.cool : nothing

# A percentile belongs to a freeze episode and an organ. A colder hour in the same
# event tests the same percentile. Thread scheduling and traversal cannot change it.
function susceptibility(seed, key, start)
    hash = sha256(join(("CitrusFSPM/frost/v1",seed,key[1],key[2],start),"|"))
    bits = foldl((n,b) -> (n << 8) | UInt64(b), hash[1:8]; init=UInt64(0))
    Float64(bits >> 11) / 2.0^53
end

"Linear interpolation between printed mortality fractions. Only terminal 0/1 plateaus extend."
function probability(grid, values, temperature)
    temperature < first(grid) && return first(values) == 1 ? 1.0 : nothing
    temperature > last(grid) && return last(values) == 0 ? 0.0 : nothing
    i = searchsortedfirst(grid, temperature)
    grid[i] == temperature && return Float64(values[i])
    w = (temperature - grid[i-1]) / (grid[i] - grid[i-1])
    (1-w)*values[i-1] + w*values[i]
end

function mix_probability(nov, jan, n, window=500)
    isnothing(n) && return nothing
    n == 0 && return nov
    n == window && return jan
    (isnothing(nov) || isnothing(jan)) && return nothing
    (1-n/window)*nov + (n/window)*jan
end

function winter_key(x)
    x.kind == :shoot && return "shoot"
    x.kind == :leaf && x.cohort in ("old","new") && return "leaf_" * x.cohort
    nothing
end

function winter_probabilities(x, temperature)
    k = winter_key(x)
    isnothing(k) && return (nothing,nothing,nothing)
    map(("november","december","january")) do month
        curve = TABLE["winter"][month]
        probability(curve["temperature"],curve[k],temperature)
    end
end

# Age is relative to the biological flush, not the planting date. A bud stage is
# supplied explicitly because 10 mm occurs in two different published experiments.
function bud_stage(length_mm)
    isnothing(length_mm) && return ""
    length_mm == 10 && return ""
    for name in ("short","long","late")
        lo, hi = TABLE["bud"][name]["length_mm"]
        lo <= length_mm <= hi && return name
    end
    ""
end

"Optional root evidence must describe root mortality at root-zone temperature for a specific age band."
function read_root_profiles(path)
    isnothing(path) && return Dict[]
    rows = TOML.parsefile(path)["profile"]
    for p in rows
        p["endpoint"] == "root_mortality" || error("root evidence must measure root mortality")
        p["thermal_basis"] == "root_zone" || error("root evidence must use root-zone temperature")
        for k in ("taxon","tissue","source","locator")
            isempty(strip(p[k])) && error("root profile requires $k")
        end
        lo, hi = p["age_days"]
        all(isfinite, (lo,hi)) && 0 <= lo < hi || error("root profile needs an age interval [lo, hi)")
        p["duration_h"] isa Int && p["duration_h"] > 0 || error("invalid root exposure duration")
        g = p["temperature"]
        !isempty(g) && all(isfinite,g) && issorted(g) && allunique(g) || error("invalid root temperature grid")
        for name in ("november","january")
            a = p[name]
            length(a)==length(g) && all(v -> isfinite(v) && 0<=v<=1,a) && issorted(a;rev=true) ||
                error("invalid $name root mortality probabilities")
        end
        if haskey(p,"december")
            a=p["december"]
            length(a)==length(g) && all(v -> isfinite(v) && 0<=v<=1,a) && issorted(a;rev=true) ||
                error("invalid december root mortality probabilities")
        end
        if haskey(p,"conditioning_window_h") || haskey(p,"conditioning_threshold_C") || haskey(p,"conditioning_source")
            p["conditioning_window_h"] isa Int && p["conditioning_window_h"]>0 &&
                isfinite(p["conditioning_threshold_C"]) && !isempty(strip(p["conditioning_source"])) ||
                error("root history requires a sourced root-specific conditioning window and threshold")
        end
    end
    for p in rows, q in rows
        p===q && continue
        # A changing age band must not reinterpret old hours using a new temperature convention.
        if p["tissue"]==q["tissue"]
            (get(p,"conditioning_window_h",nothing),get(p,"conditioning_threshold_C",nothing)) ==
                (get(q,"conditioning_window_h",nothing),get(q,"conditioning_threshold_C",nothing)) ||
                error("root age bands for one tissue must share the same history definition")
        end
    end
    rows
end

function root_profile(x, profiles)
    isnothing(x.age) && return nothing
    eligible = filter(p -> p["tissue"] == x.cohort && first(p["age_days"]) <= x.age < last(p["age_days"]), profiles)
    length(eligible) <= 1 || error("ambiguous age-specific root evidence")
    isempty(eligible) ? nothing : only(eligible)
end

function assess!(state, t, x::Exposure; root_profiles=Dict[])
    x.kind in (:leaf,:shoot,:bud,:root) && x.id > 0 || error("invalid frost organ")
    isnothing(x.age) || isfinite(x.age) && x.age >= 0 || error("invalid biological age")
    isnothing(x.temperature) || isfinite(x.temperature) || error("nonfinite tissue temperature")
    if x.kind==:root && !isnothing(x.temperature)
        !isnothing(x.depth) && isfinite(x.depth) && x.depth>0 || error("root temperature requires depth (m)")
    end
    key = (x.kind,x.id)
    was_dead = key in state.dead
    if !isnothing(x.last_live_node)
        x.kind==:shoot && x.last_live_node>=0 && !isempty(strip(x.fraction_source)) ||
            error("distal dieback requires a shoot, a last living node rank and measurement source")
        x.fraction==0 && x.last_live_node>0 && error("zero living shoot length contradicts a living distal node")
    end
    if !isnothing(x.fraction)
        x.kind in (:leaf,:shoot) && isfinite(x.fraction) && 0<=x.fraction<=1 && !isempty(strip(x.fraction_source)) ||
            error("measured living fraction requires a leaf/shoot, [0,1] value and its source")
        if !was_dead
            fractions=x.kind==:leaf ? state.green : state.wood
            fractions[x.id]=x.fraction
            state.fraction_sources[key]=x.fraction_source
            x.fraction<1 && push!(state.injured,key)
            x.kind==:shoot && x.fraction==0 && (state.last_nodes[x.id]=0)
        end
    end
    if !isnothing(x.last_live_node)
        state.last_nodes[x.id]=min(get(state.last_nodes,x.id,typemax(Int)),x.last_live_node)
        state.fraction_sources[key]=x.fraction_source
    end
    profile=x.kind==:root ? root_profile(x,root_profiles) : nothing
    window=x.kind==:root ? (isnothing(profile) ? nothing : get(profile,"conditioning_window_h",nothing)) : 500
    cutoff=x.kind==:root ? (isnothing(profile) ? nothing : get(profile,"conditioning_threshold_C",nothing)) : 10.0
    history=x.kind==:root ? get!(ThermalHistory,state.roots,key) : state.air
    air_count=isnothing(window) ? nothing : prior_chill(history,t,window)
    if x.kind==:root && !isnothing(window)
        record_temperature!(history,t,x.temperature;window,cutoff)
    end
    reference = ""; reason = ""; grade = nothing; p = nothing; held = nothing
    nov, dec, jan = nothing, nothing, nothing
    event = get(state.episodes,key,nothing)
    !isnothing(event) && event.last >= t && error("duplicate or nonchronological frost exposure for $key")
    if was_dead || isnothing(x.temperature) || x.temperature >= 0
        delete!(state.episodes,key)
        event = nothing
        reason = was_dead ? "already_dead" : isnothing(x.temperature) ? "missing_tissue_temperature" : "above_freezing"
    else
        isfinite(x.temperature) || error("nonfinite tissue temperature")
        hours = x.kind==:bud ? TABLE["bud"]["duration_h"] :
            x.kind==:root && !isnothing(profile) ? profile["duration_h"] :
            state.mode=="sugiyama-winter" ? TABLE["sugiyama"]["duration_h"] : TABLE["winter"]["duration_h"]
        stage = isnothing(profile) ? x.stage : string(profile["tissue"],"/",join(profile["age_days"],"/"))
        cls = (x.cohort,x.flush,stage)
        if isnothing(event) || event.last + Hour(1) != t
            event = Episode(t,t,Float64[],0,air_count,susceptibility(state.seed,key,t),nothing,cls)
            state.episodes[key] = event
        elseif event.classification != cls
            # A new developmental class needs its own complete exposure window.
            empty!(event.recent)
            event.classification = cls
        end
        event.last = t
        event.hours += 1
        push!(event.recent,x.temperature)
        length(event.recent)>hours && deleteat!(event.recent,1:length(event.recent)-hours)
        if x.kind==:root && isnothing(profile)
            reason = "root_mortality_evidence_unavailable"
        elseif x.kind==:bud && !(x.stage in ("short","long","late"))
            reason = "bud_stage_unresolved"
        elseif x.kind==:leaf && state.mode!="sugiyama-winter" && isnothing(winter_key(x))
            reason = "leaf_cohort_unresolved"
        elseif length(event.recent)<hours
            reason = "shorter_than_assay"
        else
            # Every hour in the assay-length window reached this temperature or colder.
            held = maximum(event.recent)
            if x.kind==:bud
                curve = TABLE["bud"][x.stage]
                reference = "Nakagawa1975_" * x.stage
                if x.cohort == "flower_bud_proxy"
                    reference *= "_assumed_for_floral_bud"
                end
                p = probability(curve["temperature"],curve["probability"],held)
            elseif state.mode=="sugiyama-winter" && x.kind in (:leaf,:shoot)
                reference = "Konakahara1967_Table1_Sugiyama_transfer"
                table = TABLE["sugiyama"]
                name = string(x.kind,"_",x.flush)
                if haskey(table,name)
                    # Ordinal ratings are not percentages. Use only a printed level
                    # reached for three hours; do not interpolate an ordinal scale.
                    i = searchsortedfirst(table["temperature"],held)
                    if i<=length(table["temperature"])
                        grade = table[name][i]
                        if grade==6
                            p=1.0
                        elseif grade>1
                            push!(state.injured,key)
                        end
                    end
                    reason = isnothing(grade) ? "outside_ordinal_range" :
                        held in table["temperature"] ? "observed_ordinal_grade" : "ordinal_lower_bound"
                else
                    reason = "flush_cohort_unresolved"
                end
            else
                if x.kind == :root
                    reference = string(profile["source"], " ", profile["locator"], " ", profile["taxon"])
                    nov = probability(profile["temperature"],profile["november"],held)
                    jan = probability(profile["temperature"],profile["january"],held)
                    dec = haskey(profile,"december") ? probability(profile["temperature"],profile["december"],held) : nothing
                else
                    reference = "Yamada1987_Table3_irrigated_control"
                    nov,dec,jan = winter_probabilities(x,held)
                end
                p = state.mode=="history" ? mix_probability(nov,jan,event.prior,window) :
                    state.mode=="november" ? nov : state.mode=="december" ? dec : state.mode=="january" ? jan : nothing
                if state.mode=="history" && isnothing(event.prior)
                    reason=isnothing(window) ? "root_conditioning_unavailable" :
                        x.kind==:root ? "incomplete_root_temperature_history" : "incomplete_500h_history"
                end
            end
            if !isnothing(p)
                event.max_probability = isnothing(event.max_probability) ? p : max(event.max_probability,p)
                if event.draw < event.max_probability
                    push!(state.dead,key)
                    if x.kind==:bud && !isnothing(x.parent) && !isnothing(x.rank)
                        push!(state.dead_buds,(x.parent,x.rank))
                    end
                end
                isempty(reason) && (reason="mortality_assessed")
            elseif isempty(reason)
                reason="outside_supported_response"
            end
        end
    end
    vitality = key in state.dead ? "dead" : x.id in state.disconnected && x.kind in (:leaf,:shoot) ? "support_lost" :
        key in state.injured ? "injured" : "no_confirmed_injury"
    fraction=key in state.dead ? 0.0 : x.kind==:leaf ? get(state.green,x.id,nothing) :
        x.kind==:shoot ? get(state.wood,x.id,nothing) : nothing
    count_before=isnothing(event) ? air_count : event.prior
    (;timestamp_kst=t,kind=x.kind,organ_id=x.id,age_days=x.age,cohort=x.cohort,flush=x.flush,
      bud_stage=x.stage,temperature_C=x.temperature,temperature_source=x.source,soil_depth_m=x.depth,
      mode=state.mode,event_start_kst=isnothing(event) ? nothing : event.start,
      cold_hours=isnothing(event) ? 0 : event.hours,prior_cool_hours_500=x.kind==:root ? nothing : count_before,
      conditioning_cool_hours=count_before,conditioning_window_h=window,conditioning_threshold_C=cutoff,
      sustained_temperature_C=held,november_p=nov,december_p=dec,january_p=jan,death_probability=p,
      episode_peak_probability=isnothing(event) ? nothing : event.max_probability,
      susceptibility_draw=isnothing(event) ? nothing : event.draw,injury_grade=grade,living_fraction=fraction,
      fraction_source=get(state.fraction_sources,key,""),last_live_node=x.kind==:shoot ? get(state.last_nodes,x.id,nothing) : nothing,vitality,
      assessment=reason,reference)
end

end
