module AnnualCycle

using Dates

export LeafSchedule, ActivityRule, SeasonalThermalRule, ThermalIntervalRule,
       ThermalClock, advance_thermal!, thermal_ready, AnnualParameters, BudSpec, LeafRecord,
       PerennialRecord, LifecycleEvent, AnnualState, DayResult,
       add_bud!, step_day!, commit_event!, snapshot, leaf_status, fruit_dafb

const MODES = (:lifecycle_only, :requests_only)
const SEASONS = (:spring, :summer, :autumn)

function explicit_text(x, name)
    x isa AbstractString && !isempty(strip(x)) || throw(ArgumentError("$name requires explicit nonempty text"))
    String(x)
end
function finite_number(x, name; lower=-Inf)
    x isa Real && !(x isa Bool) && isfinite(x) && x >= lower ||
        throw(ArgumentError("$name requires a finite number >= $lower"))
    Float64(x)
end
function integer_count(x, name; lower=0)
    x isa Integer && !(x isa Bool) && x >= lower || throw(ArgumentError("$name requires integer >= $lower"))
    Int(x)
end
function month_day(x, name)
    length(x)==2 || throw(ArgumentError("$name requires (month, day)"))
    m=integer_count(x[1], name;lower=1); d=integer_count(x[2],name;lower=1)
    # February 29 would need an explicit non-leap-year policy, not silent coercion.
    Date(2001,m,d)
    (m,d)
end
calendar_date(y, md)=Date(y,md[1],md[2])

"""Explicit phenomenological leaf development. No biological values are defaults.

Area expands to one; photosynthetic capacity expands and then declines during
the independently supplied senescence window. Curves must explicitly be
`:linear` or `:smoothstep`. These are scenario rules, not measured kinetics.
The abscission endpoint is a removal request; resorption is NOT inferred.
"""
struct LeafSchedule
    expansion_days::Float64
    senescence_start_days::Float64
    abscission_days::Float64
    expansion_curve::Symbol
    senescence_curve::Symbol
    provenance::String
    function LeafSchedule(;expansion_days,senescence_start_days,abscission_days,
            expansion_curve,senescence_curve,provenance)
        e=finite_number(expansion_days,"leaf expansion days";lower=0)
        s=finite_number(senescence_start_days,"senescence start days";lower=0)
        a=finite_number(abscission_days,"abscission days";lower=0)
        0 < e <= s < a || throw(ArgumentError("require 0 < expansion <= senescence start < abscission"))
        expansion_curve in (:linear,:smoothstep) || throw(ArgumentError("explicit expansion curve required"))
        senescence_curve in (:linear,:smoothstep) || throw(ArgumentError("explicit senescence curve required"))
        new(e,s,a,expansion_curve,senescence_curve,explicit_text(provenance,"leaf schedule provenance"))
    end
end

"""Calendar/temperature activity scenario for perennial stem or root stocks.

`windows` is an explicit list of ((month,day),(month,day)); endpoints included.
Wrapping across New Year is supported. An empty list means no active dates.
This governs activity labels only: it creates no wood/root biomass or turnover.
"""
struct ActivityRule
    windows::Vector{Tuple{Tuple{Int,Int},Tuple{Int,Int}}}
    minimum_temperature_C::Float64
    provenance::String
    function ActivityRule(;windows,minimum_temperature_C,provenance)
        parsed=Tuple{Tuple{Int,Int},Tuple{Int,Int}}[]
        for (a,b) in windows
            push!(parsed,(month_day(a,"activity start"),month_day(b,"activity end")))
        end
        new(parsed,finite_number(minimum_temperature_C,"activity minimum temperature"),
            explicit_text(provenance,"activity rule provenance"))
    end
end

"""Explicit annual thermal opportunity for one flush season.

The counter adds max(Tmean-base_C, 0) on and after `clock_origin` in each
calendar year. The same rule is repeated annually, with no temperature cap,
pre-simulation backfill, inferred chilling or probability. It is an opportunity
gate only: each bud still requires its own target year, availability and an
existing structural parent. All coefficients and their provenance are required.
This rule does not alter the separate full-bloom or day-based leaf-age clocks.
"""
struct SeasonalThermalRule
    base_C::Float64
    threshold::Float64
    clock_origin::Tuple{Int,Int}
    provenance::String
    function SeasonalThermalRule(;base_C,threshold,clock_origin,provenance)
        new(finite_number(base_C,"seasonal thermal base"),
            finite_number(threshold,"seasonal thermal threshold";lower=0),
            month_day(clock_origin,"seasonal thermal clock origin"),
            explicit_text(provenance,"seasonal thermal provenance"))
    end
end

"""Thermal interval with a caller-defined event origin, independent of years.

Coefficients are required. This reusable rule supplies no flush length, phase
classification or event origin; those are separate source-labelled choices.
"""
struct ThermalIntervalRule
    base_C::Float64
    threshold::Float64
    provenance::String
    function ThermalIntervalRule(;base_C,threshold,provenance)
        new(finite_number(base_C,"interval thermal base"),
            finite_number(threshold,"interval thermal threshold";lower=0),
            explicit_text(provenance,"interval thermal provenance"))
    end
end

"""Caller-owned thermal counter starting at an explicit Date.

The origin day is included when advanced. `initial_gdd` is required; normally
zero before the first origin-day update. To resume a pre-existing counter,
supply the last completed date and an explicitly accounted accumulated value.
No missing-temperature history is reconstructed. Years do not reset this clock.
It does not create buds or override AnnualState's opportunity/availability gates.
"""
mutable struct ThermalClock
    rule::ThermalIntervalRule
    origin::Date
    last_date::Date
    accumulated_gdd::Float64
    function ThermalClock(rule::ThermalIntervalRule;origin,initial_gdd,
            last_completed_date=nothing)
        origin isa Date || throw(ArgumentError("thermal clock origin requires Date"))
        last_completed_date=isnothing(last_completed_date) ? origin-Day(1) : last_completed_date
        last_completed_date isa Date ||
            throw(ArgumentError("thermal clock origin and last completed date require Date"))
        last_completed_date>=origin-Day(1) || throw(ArgumentError("clock cannot finish before its origin sentinel"))
        accumulated=finite_number(initial_gdd,"initial thermal accumulation";lower=0)
        last_completed_date<origin && accumulated!=0. &&
            throw(ArgumentError("a new clock cannot contain unaccounted pre-origin heat"))
        new(rule,origin,last_completed_date,accumulated)
    end
end

thermal_ready(clock::ThermalClock)=clock.last_date>=clock.origin &&
    clock.accumulated_gdd>=clock.rule.threshold

"""Advance one observed day; below-base temperature contributes zero heat."""
function advance_thermal!(clock::ThermalClock,date::Date,temperature_C::Real)
    date==clock.last_date+Day(1) || throw(ArgumentError("thermal clock forcing must be contiguous"))
    T=finite_number(temperature_C,"thermal clock temperature")
    updated=clock.accumulated_gdd+max(T-clock.rule.base_C,0.)
    isfinite(updated) || throw(ArgumentError("thermal accumulation overflow"))
    clock.accumulated_gdd=updated
    clock.last_date=date
    (date=date,origin=clock.origin,accumulated_gdd=updated,ready=thermal_ready(clock))
end

"""All scalar biological choices are caller supplied and source labelled.

Spring GDD is accumulated from `forcing_start` in each calendar year, with
max(Tmean-base,0) and no upper cap. Budburst/full bloom have independent bases
and counters; both use the explicitly supplied calendar origin.
Summer/autumn default to explicit calendar opportunities. A supplied
`seasonal_thermal_rules` entry replaces that season's opportunity gate; a spring
entry replaces only spring budburst, leaving full bloom independent. The two
summer/autumn calendar entries may be omitted only when covered by thermal
rules. No seasonal coefficient is chosen by the default empty rule dictionary.
No floral induction, bud-fate inference, juvenile age, or bud-number generator
is hidden here: caller-supplied BudSpec records own those choices.
"""
struct AnnualParameters
    forcing_start::Tuple{Int,Int}
    budburst_base_C::Float64
    full_bloom_base_C::Float64
    spring_budburst_gdd::Float64
    spring_full_bloom_gdd::Float64
    seasonal_opportunities::Dict{Symbol,Tuple{Int,Int}}
    seasonal_thermal_rules::Dict{Symbol,SeasonalThermalRule}
    fruit_set_days_after_bloom::Int
    harvest_dafb::Int
    leaf_schedules::Dict{Symbol,LeafSchedule}
    stem_activity::ActivityRule
    root_activity::ActivityRule
    provenance::String
    function AnnualParameters(;forcing_start,budburst_base_C,full_bloom_base_C,spring_budburst_gdd,
            spring_full_bloom_gdd,seasonal_opportunities,fruit_set_days_after_bloom,
            harvest_dafb,leaf_schedules,stem_activity,root_activity,provenance,
            seasonal_thermal_rules=Dict{Symbol,SeasonalThermalRule}())
        b=finite_number(spring_budburst_gdd,"spring budburst GDD";lower=0)
        f=finite_number(spring_full_bloom_gdd,"spring full-bloom GDD";lower=0)
        opportunities=Dict{Symbol,Tuple{Int,Int}}()
        seasonal_thermal_rules isa AbstractDict || throw(ArgumentError("seasonal thermal rules require a dictionary"))
        thermal=Dict{Symbol,SeasonalThermalRule}()
        for (season,rule) in seasonal_thermal_rules
            season in SEASONS && rule isa SeasonalThermalRule ||
                throw(ArgumentError("thermal entries require a spring/summer/autumn Symbol and SeasonalThermalRule"))
            thermal[season]=rule
        end
        Set(keys(seasonal_opportunities)) ⊆ Set((:summer,:autumn)) ||
            throw(ArgumentError("calendar opportunities may contain only summer and autumn"))
        all(season->haskey(seasonal_opportunities,season) || haskey(thermal,season),(:summer,:autumn)) ||
            throw(ArgumentError("supply a calendar opportunity or thermal rule for both summer and autumn"))
        for (season,md) in seasonal_opportunities
            opportunities[season]=month_day(md,"$season opportunity")
        end
        Set(keys(leaf_schedules))==Set(SEASONS) || throw(ArgumentError("supply all three flush leaf schedules"))
        setdays=integer_count(fruit_set_days_after_bloom,"fruit-set delay")
        harvest=integer_count(harvest_dafb,"harvest DAFB";lower=1)
        harvest>setdays || throw(ArgumentError("harvest must follow fruit set"))
        new(month_day(forcing_start,"forcing start"),finite_number(budburst_base_C,"budburst GDD base"),
            finite_number(full_bloom_base_C,"full-bloom GDD base"),b,f,
            opportunities,thermal,setdays,harvest,Dict{Symbol,LeafSchedule}(leaf_schedules),
            stem_activity,root_activity,explicit_text(provenance,"annual scenario provenance"))
    end
end

"""An explicit bud plan, not an estimate of the number of real buds.

`kind` is :vegetative, :leafy_inflorescence, or :leafless_inflorescence.
The old shorthand :mixed/:floral is normalized to the corresponding explicit
inflorescence type. A vegetative/leafy bud creates one shoot carrying explicit
`leaves_per_bud`; a leafless inflorescence creates a separate flower-bearing
axis without leaves. Every declared floral primordium becomes one flower/fruit.
Reproductive buds are currently spring only; no unapproved off-season floral
clock is invented. `available_on` is an explicit readiness/maturity input.
"""
struct BudSpec
    id::String
    parent_id::String
    kind::Symbol
    target_year::Int
    season::Symbol
    available_on::Date
    leaves_per_bud::Int
    flowers_per_bud::Int
    anthesis_start_on::Union{Nothing,Date}
    flower_open_offsets_days::Vector{Int}
    provenance::String
    function BudSpec(;id,parent_id,kind,target_year,season,available_on,
            leaves_per_bud,flowers_per_bud,anthesis_start_on,flower_open_offsets_days,provenance)
        kind=kind==:mixed ? :leafy_inflorescence : kind==:floral ? :leafless_inflorescence : kind
        kind in (:vegetative,:leafy_inflorescence,:leafless_inflorescence) || throw(ArgumentError("unknown bud kind"))
        season in SEASONS || throw(ArgumentError("unknown flush season"))
        y=integer_count(target_year,"target year";lower=1)
        available_on isa Date || throw(ArgumentError("available_on requires Date"))
        year(available_on)<=y || throw(ArgumentError("bud readiness cannot be after target year"))
        nleaf=integer_count(leaves_per_bud,"leaves per bud")
        nflower=integer_count(flowers_per_bud,"floral primordia per bud")
        kind==:vegetative && (nleaf>0 && nflower==0 || throw(ArgumentError("vegetative bud requires leaves > 0, flowers = 0")))
        kind==:leafless_inflorescence && (nleaf==0 && nflower>0 || throw(ArgumentError("leafless inflorescence requires leaves = 0, flowers > 0")))
        kind==:leafy_inflorescence && (nleaf>0 && nflower>0 || throw(ArgumentError("leafy inflorescence requires leaves and flowers > 0")))
        kind!=:vegetative && season!=:spring && throw(ArgumentError("non-spring floral timing requires a new explicit policy"))
        offsets=[integer_count(x,"individual flower opening offset") for x in flower_open_offsets_days]
        length(offsets)==nflower || throw(ArgumentError("one anthesis offset per floral primordium required"))
        if nflower==0
            isnothing(anthesis_start_on) || throw(ArgumentError("vegetative buds require explicit nothing for anthesis start"))
        else
            anthesis_start_on isa Date && year(anthesis_start_on)==y ||
                throw(ArgumentError("reproductive bud requires an explicit anthesis start Date in target year"))
            anthesis_start_on>=available_on || throw(ArgumentError("anthesis start cannot precede bud readiness"))
        end
        new(explicit_text(id,"bud id"),explicit_text(parent_id,"bud parent id"),kind,y,season,
            available_on,nleaf,nflower,anthesis_start_on,offsets,explicit_text(provenance,"bud provenance"))
    end
end

mutable struct BudRecord
    spec::BudSpec
    status::Symbol
    burst_on::Union{Nothing,Date}
end

mutable struct LeafRecord
    id::String
    parent_id::String
    source_bud_id::Union{Nothing,String}
    born_on::Union{Nothing,Date}
    season::Symbol
    status::Symbol
    area_fraction::Union{Nothing,Float64}
    capacity::Union{Nothing,Float64}
    removed_on::Union{Nothing,Date}
    provenance::String
    function LeafRecord(;id,parent_id,source_bud_id,born_on,season,provenance)
        born_on isa Date || isnothing(born_on) || throw(ArgumentError("leaf birth date requires Date or explicit nothing"))
        source_bud_id isa AbstractString || isnothing(source_bud_id) || throw(ArgumentError("source bud id requires text or nothing"))
        season in SEASONS || throw(ArgumentError("leaf requires explicit flush schedule"))
        new(explicit_text(id,"leaf id"),explicit_text(parent_id,"leaf parent id"),
            isnothing(source_bud_id) ? nothing : explicit_text(source_bud_id,"source bud id"),
            born_on,season,isnothing(born_on) ? :unknown_age : :expanding,
            nothing,nothing,nothing,explicit_text(provenance,"leaf provenance"))
    end
end

mutable struct PerennialRecord
    id::String
    parent_id::Union{Nothing,String}
    kind::Symbol
    source_bud_id::Union{Nothing,String}
    born_on::Union{Nothing,Date}
    activity::Symbol
    provenance::String
    function PerennialRecord(;id,parent_id,kind,source_bud_id,born_on,provenance)
        kind in (:stem,:root) || throw(ArgumentError("perennial kind must be stem/root"))
        parent_id isa AbstractString || isnothing(parent_id) || throw(ArgumentError("parent id requires text or nothing"))
        source_bud_id isa AbstractString || isnothing(source_bud_id) || throw(ArgumentError("source bud id requires text or nothing"))
        born_on isa Date || isnothing(born_on) || throw(ArgumentError("perennial birth requires Date or nothing"))
        new(explicit_text(id,"perennial id"),isnothing(parent_id) ? nothing : String(parent_id),kind,
            isnothing(source_bud_id) ? nothing : String(source_bud_id),born_on,:unassessed,
            explicit_text(provenance,"perennial provenance"))
    end
end

"""Flower-bearing axis whose postharvest survival has not been specified.

It is not silently added to perennial wood, nor discarded without a removal
transaction. Its geometry and carbon/water pools belong to the coupling layer.
"""
mutable struct InflorescenceAxis
    id::String
    parent_id::String
    source_bud_id::String
    born_on::Date
    status::Symbol
end

mutable struct ReproductiveRecord
    id::String
    parent_id::String
    source_bud_id::String
    primordium_id::String
    flower_id::Union{Nothing,String}
    fruit_id::Union{Nothing,String}
    status::Symbol
    scheduled_anthesis_on::Date
    anthesis_on::Union{Nothing,Date}
    full_bloom_on::Union{Nothing,Date}
    fruit_set_on::Union{Nothing,Date}
    harvested_on::Union{Nothing,Date}
end

struct LifecycleEvent
    id::String
    date::Date
    kind::Symbol
    organ_id::String
    source_bud_id::Union{Nothing,String}
    parent_id::Union{Nothing,String}
    payload::NamedTuple
end

mutable struct AnnualState
    start_date::Date
    last_date::Date
    mode::Symbol
    parameters::AnnualParameters
    buds::Dict{String,BudRecord}
    leaves::Dict{String,LeafRecord}
    perennials::Dict{String,PerennialRecord}
    inflorescence_axes::Dict{String,InflorescenceAxis}
    reproductive::Dict{String,ReproductiveRecord}
    gdd::Dict{Int,NamedTuple{(:budburst,:full_bloom),Tuple{Float64,Float64}}}
    seasonal_gdd::Dict{Int,Dict{Symbol,Float64}}
    full_bloom_dates::Dict{Int,Date}
    requests::Vector{LifecycleEvent}
    accepted::Vector{NamedTuple}
    pending::Dict{String,LifecycleEvent}
    used_ids::Set{String}
    proposed_ids::Set{String}
    provenance::String
end

function AnnualState(;start_date,mode,parameters,initial_buds,initial_leaves,
        initial_perennials,provenance)
    start_date isa Date || throw(ArgumentError("start_date requires Date"))
    mode in MODES || throw(ArgumentError("explicit mode must be lifecycle_only or requests_only"))
    s=AnnualState(start_date,start_date-Day(1),mode,parameters,Dict{String,BudRecord}(),
        Dict{String,LeafRecord}(),Dict{String,PerennialRecord}(),Dict{String,InflorescenceAxis}(),Dict{String,ReproductiveRecord}(),
        Dict{Int,NamedTuple{(:budburst,:full_bloom),Tuple{Float64,Float64}}}(),
        Dict{Int,Dict{Symbol,Float64}}(),
        Dict{Int,Date}(),LifecycleEvent[],NamedTuple[],Dict{String,LifecycleEvent}(),
        Set{String}(),Set{String}(),explicit_text(provenance,"state provenance"))
    for organ in initial_perennials
        organ.id in s.used_ids && throw(ArgumentError("duplicate organ id $(organ.id)"))
        isnothing(organ.born_on) || organ.born_on<=start_date || throw(ArgumentError("initial organ is born in future"))
        s.perennials[organ.id]=deepcopy(organ); push!(s.used_ids,organ.id)
    end
    isempty(s.perennials) && throw(ArgumentError("at least one explicit structural parent required"))
    for organ in values(s.perennials)
        isnothing(organ.parent_id) || haskey(s.perennials,organ.parent_id) || throw(ArgumentError("missing parent of $(organ.id)"))
        ancestor=organ.parent_id; seen=Set([organ.id])
        while !isnothing(ancestor)
            ancestor in seen && throw(ArgumentError("cyclic perennial ancestry"))
            push!(seen,ancestor); ancestor=s.perennials[ancestor].parent_id
        end
    end
    for leaf in initial_leaves
        leaf.id in s.used_ids && throw(ArgumentError("duplicate leaf id $(leaf.id)"))
        valid_stem_parent(s,leaf.parent_id)
        isnothing(leaf.born_on) || leaf.born_on<=start_date || throw(ArgumentError("initial leaf is born in future"))
        s.leaves[leaf.id]=deepcopy(leaf); push!(s.used_ids,leaf.id)
        # Unknown age remains unknown: no zero-age imputation or guessed capacity.
        if !isnothing(leaf.born_on)
            values=leaf_status(parameters.leaf_schedules[leaf.season],Dates.value(start_date-leaf.born_on))
            s.leaves[leaf.id].status=values.status
            s.leaves[leaf.id].area_fraction=values.area_fraction
            s.leaves[leaf.id].capacity=values.capacity
            values.status==:abscised && throw(ArgumentError("initial leaf already exceeds the selected abscission age"))
        end
    end
    for bud in initial_buds
        add_bud!(s,bud)
    end
    s
end

function valid_stem_parent(s,parent)
    haskey(s.perennials,parent) && s.perennials[parent].kind==:stem ||
        throw(ArgumentError("parent $parent must be an existing stem"))
end

"""Add an explicitly supplied next-generation bud after its structural parent exists.

Caller renewal plans may store future parent references elsewhere, but actual
addition here validates the parent. There is no automatic buds-per-node rule.
This is an inventory action only; in requests_only the caller must account for
any physical bud construction in its own mass ledger.
"""
function add_bud!(s::AnnualState,bud::BudSpec)
    bud.id in s.used_ids && throw(ArgumentError("id $(bud.id) has already been used"))
    valid_stem_parent(s,bud.parent_id)
    bud.target_year>=year(s.last_date) || throw(ArgumentError("cannot add a bud targeted before current year"))
    s.buds[bud.id]=BudRecord(bud,:available,nothing); push!(s.used_ids,bud.id)
    s
end

curve_value(x,law)=law==:linear ? x : x*x*(3-2x)
function leaf_status(rule::LeafSchedule,age_days::Real)
    age=finite_number(age_days,"leaf age";lower=0)
    if age>=rule.abscission_days
        return (status=:abscised,area_fraction=1.0,capacity=0.0)
    end
    area=curve_value(clamp(age/rule.expansion_days,0,1),rule.expansion_curve)
    loss=curve_value(clamp((age-rule.senescence_start_days)/(rule.abscission_days-rule.senescence_start_days),0,1),rule.senescence_curve)
    status=age<rule.expansion_days ? :expanding : age<rule.senescence_start_days ? :mature : :senescing
    (status=status,area_fraction=area,capacity=area*(1-loss))
end

function activity(rule::ActivityRule,date,T)
    md=(month(date),day(date))
    in_window=any(a<=b ? a<=md<=b : md>=a || md<=b for (a,b) in rule.windows)
    in_window && T>=rule.minimum_temperature_C ? :active : :quiescent
end

function request!(s,event)
    event.id in s.proposed_ids && return nothing
    push!(s.proposed_ids,event.id); push!(s.requests,event); s.pending[event.id]=event
    if s.mode==:lifecycle_only
        commit_event!(s,event.id;resource_receipt=(reference="lifecycle only; no carbon/water accounting",))
    end
    event
end

function event(date,kind,organ,sourcebud,parent,payload)
    LifecycleEvent(string(date,"|",kind,"|",organ),date,kind,organ,sourcebud,parent,payload)
end

has_pending(s,kind,id)=any(e.kind==kind && e.organ_id==id for e in values(s.pending))

function birth_payload(bud)
    b=bud.spec
    shoot=b.leaves_per_bud>0 ? b.id*"/shoot" : nothing
    axis=b.kind==:leafless_inflorescence ? b.id*"/inflorescence_axis" : nothing
    parent=isnothing(shoot) ? axis : shoot
    leaves=[(id=b.id*"/leaf/"*string(i),parent_id=parent,source_bud_id=b.id,
        season=b.season,area_fraction=0.0,capacity=0.0) for i in 1:b.leaves_per_bud]
    primordia=[(id=b.id*"/primordium/"*string(i),parent_id=parent,source_bud_id=b.id,
        flower_id=b.id*"/flower/"*string(i),fruit_id=b.id*"/fruit/"*string(i),
        scheduled_anthesis_on=b.anthesis_start_on+Day(b.flower_open_offsets_days[i])) for i in 1:b.flowers_per_bud]
    (shoot_id=shoot,inflorescence_axis_id=axis,inflorescence_type=b.kind,
     leaf_births=leaves,floral_primordia=primordia,season=b.season,
     mechanism=:explicit_bud_inventory,carbon_water=:external_commit_required)
end

function validate_fresh_ids(s,ids)
    length(unique(ids))==length(ids) || throw(ArgumentError("event contains duplicate IDs"))
    any(id->id in s.used_ids,ids) && throw(ArgumentError("event reuses an existing/historical ID"))
end

"""Accept a previously requested event only after the external resource transaction.

In :requests_only, provide `(committed=true, reference="external ledger id")`.
This is a caller attestation, NOT a carbon/water verification by this module.
Masses, C/W fluxes, construction costs and export quantities remain exclusively
the coupled model's responsibility. Failure before calling leaves inventory
unchanged. This module does not reattempt a rejected resource transaction.
Delayed acceptance needs a new explicitly designed timing policy, so commits
are restricted to the event's original day.
"""
function commit_event!(s::AnnualState,event_id::AbstractString;resource_receipt)
    haskey(s.pending,event_id) || throw(ArgumentError("no pending event $event_id"))
    e=s.pending[event_id]
    e.date==s.last_date || throw(ArgumentError("event must commit on its requested day; delayed retry is not defined"))
    resource_receipt isa NamedTuple || throw(ArgumentError("resource receipt must be a named tuple"))
    haskey(resource_receipt,:reference) || throw(ArgumentError("receipt requires a reference"))
    explicit_text(resource_receipt.reference,"resource receipt reference")
    if s.mode==:requests_only
        get(resource_receipt,:committed,false)===true || throw(ArgumentError("external resource transaction must be committed first"))
    end
    p=e.payload
    if e.kind==:budburst
        b=s.buds[e.organ_id]; b.status==:available || throw(ArgumentError("bud is already consumed"))
        valid_stem_parent(s,b.spec.parent_id)
        ids=vcat(isnothing(p.shoot_id) ? String[] : [p.shoot_id],
            isnothing(p.inflorescence_axis_id) ? String[] : [p.inflorescence_axis_id],
            [x.id for x in p.leaf_births],[x.id for x in p.floral_primordia])
        validate_fresh_ids(s,ids)
        if !isnothing(p.shoot_id)
            s.perennials[p.shoot_id]=PerennialRecord(id=p.shoot_id,parent_id=b.spec.parent_id,
                kind=:stem,source_bud_id=b.spec.id,born_on=e.date,provenance=b.spec.provenance)
        end
        if !isnothing(p.inflorescence_axis_id)
            s.inflorescence_axes[p.inflorescence_axis_id]=InflorescenceAxis(
                p.inflorescence_axis_id,b.spec.parent_id,b.spec.id,e.date,:supporting_reproduction)
        end
        for x in p.leaf_births
            l=LeafRecord(id=x.id,parent_id=x.parent_id,source_bud_id=x.source_bud_id,
                born_on=e.date,season=x.season,provenance=b.spec.provenance)
            l.area_fraction=0.; l.capacity=0.; s.leaves[l.id]=l
        end
        for x in p.floral_primordia
            s.reproductive[x.id]=ReproductiveRecord(x.id,x.parent_id,x.source_bud_id,x.id,
                nothing,nothing,:primordium,x.scheduled_anthesis_on,nothing,nothing,nothing,nothing)
        end
        union!(s.used_ids,ids); b.status=:burst; b.burst_on=e.date
    elseif e.kind==:full_bloom
        r=s.reproductive[e.organ_id]
        isnothing(r.full_bloom_on) || throw(ArgumentError("cohort full-bloom reference already assigned"))
        r.full_bloom_on=p.full_bloom_on
    elseif e.kind==:anthesis
        r=s.reproductive[e.organ_id]
        r.status==:primordium || throw(ArgumentError("primordium already opened"))
        validate_fresh_ids(s,[p.flower_id]); push!(s.used_ids,p.flower_id)
        r.flower_id=p.flower_id; r.status=:flower; r.anthesis_on=e.date
    elseif e.kind==:fruit_set
        r=s.reproductive[e.organ_id]
        r.status==:flower || throw(ArgumentError("fruit set requires flower"))
        validate_fresh_ids(s,[p.fruit_id]); push!(s.used_ids,p.fruit_id)
        r.fruit_id=p.fruit_id; r.status=:fruit; r.fruit_set_on=e.date
    elseif e.kind==:harvest
        r=s.reproductive[e.organ_id]
        r.status==:fruit || throw(ArgumentError("harvest requires fruit"))
        r.status=:harvested; r.harvested_on=e.date
        if haskey(s.inflorescence_axes,r.parent_id) &&
                all(x.status==:harvested for x in values(s.reproductive) if x.parent_id==r.parent_id)
            s.inflorescence_axes[r.parent_id].status=:postharvest_fate_unresolved
        end
    elseif e.kind==:leaf_resize
        l=s.leaves[e.organ_id]
        isnothing(l.removed_on) || throw(ArgumentError("cannot resize an abscised leaf"))
        l.status=p.status; l.area_fraction=p.area_fraction; l.capacity=p.capacity
    elseif e.kind==:leaf_abscission
        l=s.leaves[e.organ_id]
        isnothing(l.removed_on) || throw(ArgumentError("leaf already abscised"))
        l.status=:abscised; l.capacity=0.; l.removed_on=e.date
    elseif e.kind==:perennial_activity
        s.perennials[e.organ_id].activity=p.activity
    else
        throw(ArgumentError("unknown lifecycle event $(e.kind)"))
    end
    push!(s.accepted,(event=e,accepted_on=s.last_date,mode=s.mode,resource_receipt=deepcopy(resource_receipt)))
    delete!(s.pending,e.id)
    e
end

struct DayResult
    date::Date
    requested::Vector{LifecycleEvent}
    accepted::Vector{NamedTuple}
    pending::Vector{LifecycleEvent}
    state::NamedTuple
end

"""Advance exactly one contiguous day and produce deterministic ordered requests.

Order: explicit budburst, cohort full-bloom reference, individual anthesis,
fruit set/harvest, leaf development/removal,
perennial activity. Birth followed by same-day bloom/set is allowed only when
the explicitly supplied thresholds/delay permit it. In requests_only, callers
may commit births after this returns; dependent events occur on subsequent
days, making resource timing observable. No implicit failed-event retry occurs.
"""
function step_day!(s::AnnualState,date::Date,temperature_C::Real)
    date==s.last_date+Day(1) || throw(ArgumentError("daily forcing must be contiguous, strictly increasing"))
    T=finite_number(temperature_C,"daily mean temperature")
    p=s.parameters; before_req=length(s.requests); before_accept=length(s.accepted)
    s.last_date=date
    y=year(date)
    prior=get(s.gdd,y,(budburst=0.,full_bloom=0.))
    in_forcing=date>=calendar_date(y,p.forcing_start)
    s.gdd[y]=(budburst=prior.budburst+(in_forcing ? max(T-p.budburst_base_C,0.) : 0.),
        full_bloom=prior.full_bloom+(in_forcing ? max(T-p.full_bloom_base_C,0.) : 0.))
    if !isempty(p.seasonal_thermal_rules)
        accumulated=get!(s.seasonal_gdd,y,Dict{Symbol,Float64}())
        for (season,rule) in p.seasonal_thermal_rules
            active=date>=calendar_date(y,rule.clock_origin)
            accumulated[season]=get(accumulated,season,0.)+(active ? max(T-rule.base_C,0.) : 0.)
        end
    end
    if in_forcing && !haskey(s.full_bloom_dates,y) && s.gdd[y].full_bloom>=p.spring_full_bloom_gdd
        s.full_bloom_dates[y]=date
    end
    for id in sort!(collect(keys(s.buds)))
        b=s.buds[id]; spec=b.spec
        b.status==:available && spec.target_year==y && date>=spec.available_on || continue
        eligible=if haskey(p.seasonal_thermal_rules,spec.season)
            rule=p.seasonal_thermal_rules[spec.season]
            date>=calendar_date(y,rule.clock_origin) && s.seasonal_gdd[y][spec.season]>=rule.threshold
        elseif spec.season==:spring
            s.gdd[y].budburst>=p.spring_budburst_gdd && date>=calendar_date(y,p.forcing_start)
        else
            date>=calendar_date(y,p.seasonal_opportunities[spec.season])
        end
        eligible && !has_pending(s,:budburst,id) &&
            request!(s,event(date,:budburst,id,id,spec.parent_id,birth_payload(b)))
    end
    for id in sort!(collect(keys(s.reproductive)))
        r=s.reproductive[id]; spec=s.buds[r.source_bud_id].spec
        if isnothing(r.full_bloom_on) && haskey(s.full_bloom_dates,spec.target_year) && !has_pending(s,:full_bloom,id)
            request!(s,event(date,:full_bloom,id,r.source_bud_id,r.parent_id,
                (primordium_id=id,full_bloom_on=s.full_bloom_dates[spec.target_year],
                 reference=:thermal_cohort_full_bloom,carbon_water=:no_direct_mass_change)))
        end
        if r.status==:primordium && date>=r.scheduled_anthesis_on && !has_pending(s,:anthesis,id)
            flower=r.source_bud_id*"/flower/"*last(split(r.primordium_id,"/"))
            request!(s,event(date,:anthesis,id,r.source_bud_id,r.parent_id,
                (primordium_id=id,flower_id=flower,scheduled_anthesis_on=r.scheduled_anthesis_on,
                 anthesis_on=date,source=:explicit_calendar_and_offset_scenario,carbon_water=:external_commit_required)))
        end
        if r.status==:flower && !isnothing(r.full_bloom_on) &&
                Dates.value(date-r.full_bloom_on)>=p.fruit_set_days_after_bloom && !has_pending(s,:fruit_set,id)
            fruit=r.source_bud_id*"/fruit/"*last(split(r.primordium_id,"/"))
            request!(s,event(date,:fruit_set,id,r.source_bud_id,r.parent_id,
                (primordium_id=id,flower_id=r.flower_id,fruit_id=fruit,full_bloom_on=r.full_bloom_on,anthesis_on=r.anthesis_on,
                 set_fraction=1.0,carbon_water=:external_transfer_and_export_required)))
        end
        if r.status==:fruit && Dates.value(date-r.full_bloom_on)>=p.harvest_dafb && !has_pending(s,:harvest,id)
            request!(s,event(date,:harvest,id,r.source_bud_id,r.parent_id,
                (fruit_id=r.fruit_id,full_bloom_on=r.full_bloom_on,dafb=Dates.value(date-r.full_bloom_on),
                 carbon_water=:external_export_required)))
        end
    end
    for id in sort!(collect(keys(s.leaves)))
        l=s.leaves[id]
        isnothing(l.removed_on) && !isnothing(l.born_on) || continue
        age=Dates.value(date-l.born_on); values=leaf_status(p.leaf_schedules[l.season],age)
        if values.status==:abscised
            !has_pending(s,:leaf_abscission,id) && request!(s,event(date,:leaf_abscission,id,l.source_bud_id,l.parent_id,
                (age_days=age,carbon_water=:external_export_required,destination=:litter,
                 exported_pool=:all_remaining_leaf_carbon_after_external_exchange,resorption=:not_modelled)))
        elseif !has_pending(s,:leaf_resize,id) &&
                (l.status!=values.status || l.area_fraction!=values.area_fraction || l.capacity!=values.capacity)
            request!(s,event(date,:leaf_resize,id,l.source_bud_id,l.parent_id,
                merge(values,(age_days=age,carbon_water=:external_growth_commit_required,area_unit=:fraction_of_explicit_mature_area))))
        end
    end
    for id in sort!(collect(keys(s.perennials)))
        o=s.perennials[id]; rule=o.kind==:stem ? p.stem_activity : p.root_activity
        a=activity(rule,date,T)
        if o.activity!=a && !has_pending(s,:perennial_activity,id)
            request!(s,event(date,:perennial_activity,id,o.source_bud_id,o.parent_id,
                (activity=a,kind=o.kind,temperature_C=T,biomass_change=:none,rule_provenance=rule.provenance)))
        end
    end
    DayResult(date,copy(s.requests[before_req+1:end]),copy(s.accepted[before_accept+1:end]),
        sort!(collect(values(s.pending));by=e->e.id),snapshot(s))
end

function fruit_dafb(s::AnnualState,reproductive_id::AbstractString,at::Date=s.last_date)
    haskey(s.reproductive,reproductive_id) || throw(ArgumentError("unknown reproductive id"))
    bloom=s.reproductive[reproductive_id].full_bloom_on
    isnothing(bloom) ? missing : Dates.value(at-bloom)
end

"""Stable serializable inventory: retained history is separate from living counts."""
function snapshot(s::AnnualState)
    # The initialized inventory belongs to the planting/start date. last_date
    # is start_date - 1 only as the sentinel for contiguous daily integration;
    # it must not shift an initial leaf's biological age back by one day.
    inventory_date=max(s.last_date,s.start_date)
    leaves=[(id=l.id,parent_id=l.parent_id,source_bud_id=l.source_bud_id,born_on=l.born_on,
        age_days=isnothing(l.born_on) ? missing : Dates.value(inventory_date-l.born_on),season=l.season,
        status=l.status,area_fraction=l.area_fraction,capacity=l.capacity,removed_on=l.removed_on)
        for l in sort!(collect(values(s.leaves));by=x->x.id)]
    reproductive=[(id=r.id,parent_id=r.parent_id,source_bud_id=r.source_bud_id,primordium_id=r.primordium_id,
        flower_id=r.flower_id,fruit_id=r.fruit_id,status=r.status,scheduled_anthesis_on=r.scheduled_anthesis_on,
        anthesis_on=r.anthesis_on,full_bloom_on=r.full_bloom_on,
        fruit_set_on=r.fruit_set_on,harvested_on=r.harvested_on,dafb=fruit_dafb(s,r.id))
        for r in sort!(collect(values(s.reproductive));by=x->x.id)]
    buds=[(id=b.spec.id,parent_id=b.spec.parent_id,kind=b.spec.kind,target_year=b.spec.target_year,
        season=b.spec.season,available_on=b.spec.available_on,leaves_per_bud=b.spec.leaves_per_bud,
        flowers_per_bud=b.spec.flowers_per_bud,anthesis_start_on=b.spec.anthesis_start_on,
        flower_open_offsets_days=copy(b.spec.flower_open_offsets_days),status=b.status,burst_on=b.burst_on)
        for b in sort!(collect(values(s.buds));by=x->x.spec.id)]
    perennials=[(id=o.id,parent_id=o.parent_id,source_bud_id=o.source_bud_id,kind=o.kind,
        born_on=o.born_on,activity=o.activity) for o in sort!(collect(values(s.perennials));by=x->x.id)]
    axes=[(id=a.id,parent_id=a.parent_id,source_bud_id=a.source_bud_id,born_on=a.born_on,
        status=a.status) for a in sort!(collect(values(s.inflorescence_axes));by=x->x.id)]
    (date=inventory_date,last_completed_forcing_date=s.last_date,mode=s.mode,carbon_water_coupled=false,
     interpretation=s.mode==:lifecycle_only ? "explicit lifecycle scenario; no biomass, carbon or water integration" :
        "organ requests accepted only by external receipt; this engine does not verify carbon/water",
     leaves=leaves,buds=buds,reproductive=reproductive,perennials=perennials,inflorescence_axes=axes,
     living_leaves=count(x->isnothing(x.removed_on),leaves),
     flowers=count(x->x.status==:flower,reproductive),fruits=count(x->x.status==:fruit,reproductive),
     harvested=count(x->x.status==:harvested,reproductive),
     pending_count=length(s.pending),requested_count=length(s.requests),accepted_count=length(s.accepted),
     gdd=sort!(collect(s.gdd);by=first),
     seasonal_gdd=[(year=y,values=sort!(collect(values);by=first)) for (y,values) in sort!(collect(s.seasonal_gdd);by=first)],
     full_bloom_dates=sort!(collect(s.full_bloom_dates);by=first),
     provenance=s.provenance)
end

end
