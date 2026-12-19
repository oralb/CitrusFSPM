module Phase1Reproduction

using Dates

export FlowerRecord, ReproductionState, profile_expectations, plan_flower_sites, commit_flower_birth,
       commit_fruit_transition, commit_harvest, flower_carbon_stock,
       total_carbon_stock, reproduction_snapshot

"""A paid floral carbon account. Flower water is unmodelled, never asserted zero.
The parent is an existing FunctionalPlant stem. Stable flower and fruit IDs are
distinct; node_rank records the attachment without inventing a new stem account.
"""
mutable struct FlowerRecord
    id::Int
    parent_id::Int
    node_rank::Int
    flower_type::Symbol
    flower_dry_mass_g::Float64
    retained_c_g::Float64
    ovary_retained_c_g::Float64
    flowering_on::Union{Nothing,Date}
    full_bloom_on::Union{Nothing,Date}
    transition_on::Union{Nothing,Date}
    harvest_on::Date
    source_profile::String
    provenance::String
    status::Symbol
    fruit_id::Union{Nothing,Int}
    transitioned_on::Union{Nothing,Date}
    harvested_on::Union{Nothing,Date}
    bud_on::Union{Nothing,Date}
    bbch::Int
end

# Existing callers construct an already-open flower with the original inventory.
function FlowerRecord(id,parent,rank,kind,dw,c,ovary,opened,full,transition,harvest,
        source,evidence,status,fruit,transitioned,harvested)
    FlowerRecord(id,parent,rank,kind,dw,c,ovary,opened,full,transition,harvest,
        source,evidence,status,fruit,transitioned,harvested,nothing,60)
end

mutable struct ReproductionState
    flowers::Dict{Int,FlowerRecord}
    events::Vector{NamedTuple}
end
ReproductionState()=ReproductionState(Dict{Int,FlowerRecord}(),NamedTuple[])

function positive_id(x,name)
    x isa Integer && !(x isa Bool) && x>0 || throw(ArgumentError("$name must be a positive integer"))
    Int(x)
end
function amount(x,name;positive=false)
    x isa Real && !(x isa Bool) && isfinite(x) && (positive ? x>0 : x>=0) ||
        throw(ArgumentError("$name requires an explicit finite $(positive ? "positive" : "nonnegative") amount"))
    Float64(x)
end
function label(x,name)
    x isa AbstractString && !isempty(strip(x)) || throw(ArgumentError("$name requires explicit text"))
    String(x)
end
function event_available(plant,r,event_id)
    id=label(event_id,"event_id")
    any(e->e.event_id==id,plant.events) && throw(ArgumentError("duplicate plant event ID"))
    any(e->e.event_id==id,r.events) && throw(ArgumentError("duplicate reproduction event ID"))
    id
end
function id_available(plant,r,id)
    haskey(plant.provenance,id) && throw(ArgumentError("organ ID already exists"))
    haskey(r.flowers,id) && throw(ArgumentError("flower ID already exists"))
    any(f->f.fruit_id==id,values(r.flowers)) && throw(ArgumentError("fruit ID already used"))
    any(e->hasproperty(e,:removed_organ_ids) && id in e.removed_organ_ids,plant.events) &&
        throw(ArgumentError("organ ID belongs to removed history"))
    nothing
end
function parent_stem(plant,parent_id)
    parent=only(filter(o->o.id==parent_id,plant.state.organs))
    parent.kind==:stem || throw(ArgumentError("floral attachment parent must be a living stem"))
    plant.provenance[parent.id].lineage==:scion || throw(ArgumentError("flower parent must be scion tissue"))
    parent
end
function debit_sugar(FP,plant,donor_id,cost)
    donor_id=positive_id(donor_id,"donor_id")
    index=findfirst(o->o.id==donor_id,plant.state.organs)
    isnothing(index) && throw(ArgumentError("donor must be an existing vegetative organ"))
    donor=plant.state.organs[index]
    donor.sugar_c_g<cost && return (organs=nothing,available=donor.sugar_c_g)
    replacement=FP.VegetativeOrgan(id=donor.id,kind=donor.kind,hydraulic_node=donor.hydraulic_node,
        structural_c_g=donor.structural_c_g,sugar_c_g=donor.sugar_c_g-cost,
        starch_c_g=donor.starch_c_g,effective_water_g=donor.effective_water_g,
        area_m2=donor.area_m2,capacity=donor.capacity)
    organs=copy(plant.state.organs);organs[index]=replacement
    (organs=organs,available=donor.sugar_c_g)
end

flower_carbon_stock(r::ReproductionState)=sum((f.retained_c_g for f in values(r.flowers) if f.status in (:bud,:flower,:ovary));init=0.)
total_carbon_stock(FP,plant,r::ReproductionState)=FP.carbon_stock(plant.state,plant.parameters)+flower_carbon_stock(r)

"""Printed Yahata2006 Table6 expectations, not probabilities or a flowering law.
Only previous-year spring mother nodes match the source denominator. The caller
supplies eligibility and integer spatial allocation. No two-year cycling is inferred.
"""
function profile_expectations(profile, eligible_previous_spring_nodes)
    n = eligible_previous_spring_nodes
    n isa Integer && !(n isa Bool) && n >= 0 ||
        throw(ArgumentError("nonnegative explicit eligible node count required"))
    if profile == "reference" || profile == 2002
        year, treatment, harvest_date = 2002, "customary_harvest", Date(2001,11,15)
        rates = (budbreak_nodes=63.9, vegetative_axes=26.2, mixed_axes=29.9, leafless_axes=17.4, flowers=47.3)
    elseif profile == "low" || profile == 2004
        year, treatment, harvest_date = 2004, "customary_harvest", Date(2003,11,18)
        rates = (budbreak_nodes=55.0, vegetative_axes=54.1, mixed_axes=11.4, leafless_axes=3.5, flowers=14.9)
    elseif profile == "high"
        year, treatment, harvest_date = 2004, "early_harvest", Date(2003,10,15)
        rates = (budbreak_nodes=69.6, vegetative_axes=8.4, mixed_axes=42.7, leafless_axes=54.9, flowers=97.6)
    else
        throw(ArgumentError("available flowering profiles are reference, low, and high; legacy source years are 2002 and 2004"))
    end
    expectations = NamedTuple{keys(rates)}(Tuple(rate * n / 100 for rate in values(rates)))
    (source_year=year, source_treatment=treatment, source_harvest_date=harvest_date,
        eligible_nodes=n, rates_per100=rates, expectations=expectations, integer_allocation_selected=false,
        source="Yahata2006 Table6 $(replace(treatment,'_'=>' ')); DOI10.2503/jjshs.75.32")
end

function midpoint_first(ranks)
    isempty(ranks) && return ranks
    pending = [1:length(ranks)]
    ordered = Int[]
    for i in eachindex(ranks)
        lo, hi = first(pending[i]), last(pending[i])
        mid = (lo + hi) ÷ 2
        push!(ordered, ranks[mid])
        lo < mid && push!(pending, lo:(mid - 1))
        mid < hi && push!(pending, (mid + 1):hi)
    end
    ordered
end

"""Allocate the selected Table 6 density across the eligible mother shoots.

Retain the rounded cohort total. Use largest remainders across shoots and
even spacing across their nodes. Give each shoot a candidate when the total
permits it. Attempt births one site per shoot per round, so a limited common
donor does not pay every candidate on one shoot first. Node ranks, the order
of payment and the interleaving of flower types are scenario conventions.
"""
function plan_flower_sites(profile, mother_shoots)
    mothers = sort!(collect(mother_shoots); by=shoot->shoot.id)
    nodes = [shoot.node_count for shoot in mothers]
    expectation = profile_expectations(profile, sum(nodes; init=0))
    total = round(Int, expectation.expectations.flowers)
    sites = NamedTuple[]
    total == 0 && return (; expectation, sites)
    means = nodes .* (expectation.rates_per100.flowers / 100)
    counts = floor.(Int, means)
    order = sortperm(means - counts; rev=true)
    for i in order[1:(total - sum(counts))]
        counts[i] += 1
    end
    if total >= length(mothers)
        for i in findall(iszero, counts)
            donor = argmax([count > 1 ? count - mean : -Inf for (count, mean) in zip(counts, means)])
            counts[donor] -= 1
            counts[i] += 1
        end
    end

    ranks = [midpoint_first([1 + fld((2slot - 1) * n, 2count) for slot in 1:count])
        for (n, count) in zip(nodes, counts)]
    rates = expectation.rates_per100
    mixed = round(Int, total * rates.mixed_axes / (rates.mixed_axes + rates.leafless_axes))
    previous_mixed = 0
    for slot in 1:maximum(counts; init=0), offset in eachindex(mothers)
        i = mod1(offset + slot - 1, length(mothers))
        slot <= counts[i] || continue
        mixed_so_far = round(Int, (length(sites) + 1) * mixed / total)
        kind = mixed_so_far > previous_mixed ? :leafy_inflorescence : :leafless_inflorescence
        push!(sites, (shoot_id=mothers[i].id, parent_id=mothers[i].stem_id,
            node_rank=ranks[i][slot], flower_type=kind))
        previous_mixed = mixed_so_far
    end
    (; expectation, sites)
end

function rejected(plant,r,cost,available;reason=:insufficient_soluble_carbon)
    (committed=false,reason=reason,plant=deepcopy(plant),reproduction=deepcopy(r),ledger=nothing,
        requested_carbon_c_g=cost,available_soluble_c_g=available,
        automatic_retry_scheduled=false)
end
function check_residual(residual,scale,name)
    abs(residual)<=1e-10*max(1.,scale) || throw(DomainError(residual,"$name does not close"))
end

"""Pay a fully explicit flower inventory and integrated floral respiration once.
This transaction does not choose a flowering law or within-flower growth curve.
Costs must be in elemental g C; growth respiration must not also be counted in
retained C. An insufficient donor creates no flower and returns unchanged copies.
"""
function commit_flower_birth(FP,plant,r::ReproductionState;flower_id,parent_id,node_rank,
        donor_id,flower_type,flowering_on,full_bloom_on,transition_on,harvest_on,
        flower_dry_mass_g,retained_c_g,ovary_retained_c_g,
        construction_respiration_c_g,nongrowth_respiration_c_g,source_profile,provenance,event_id)
    event_id=event_available(plant,r,event_id)
    id=positive_id(flower_id,"flower_id");id_available(plant,r,id)
    parent=parent_stem(plant,positive_id(parent_id,"parent_id"))
    rank=positive_id(node_rank,"node_rank")
    flower_type in (:leafy_inflorescence,:leafless_inflorescence) || throw(ArgumentError("explicit reproductive axis type required"))
    all(d->d isa Date,(flowering_on,full_bloom_on,transition_on,harvest_on)) || throw(ArgumentError("explicit Dates required"))
    date=Date(FP.calendar_time(plant))
    flowering_on==date || throw(ArgumentError("birth must be at current accepted calendar boundary"))
    flowering_on<=transition_on<harvest_on || throw(ArgumentError("invalid flowering/transition/harvest order"))
    dw=amount(flower_dry_mass_g,"flower dry mass";positive=true)
    retained=amount(retained_c_g,"retained flower carbon";positive=true)
    ovary=amount(ovary_retained_c_g,"ovary carbon";positive=true)
    ovary<=retained<=dw || throw(ArgumentError("flower carbon must fit its DW and include ovary carbon"))
    growth=amount(construction_respiration_c_g,"flower construction respiration")
    other=amount(nongrowth_respiration_c_g,"flower nongrowth respiration")
    profile=label(source_profile,"source profile");evidence=label(provenance,"provenance")
    respiration=growth+other;cost=retained+respiration
    paid=debit_sugar(FP,plant,donor_id,cost)
    isnothing(paid.organs) && return rejected(plant,r,cost,paid.available)
    reproduction=deepcopy(r)
    reproduction.flowers[id]=FlowerRecord(id,parent.id,rank,flower_type,dw,retained,ovary,
        flowering_on,full_bloom_on,transition_on,harvest_on,profile,evidence,:flower,nothing,nothing,nothing,nothing,60)
    state=FP.PlantState(plant.state.time_h,paid.organs,plant.state.fruits)
    cr=FP.carbon_stock(state,plant.parameters)+flower_carbon_stock(reproduction)-
        total_carbon_stock(FP,plant,r)+respiration
    check_residual(cr,total_carbon_stock(FP,plant,r),"flower birth carbon")
    ledger=(paid_soluble_c_g=cost,retained_flower_c_g=retained,respiration_c_g=respiration,
        construction_respiration_c_g=growth,nongrowth_respiration_c_g=other,
        birth_respiration_c_g=respiration,litter_c_g=0.,reproductive_litter_c_g=0.,
        harvest_c_g=0.,harvest_water_g=0.,external_carbon_c_g=0.,external_water_g=0.,
        removed_fruit_water_g=0.,carbon_residual_g=cr,water_residual_g=0.,flower_water_modelled=false)
    event=(event_id=event_id,event=:paid_flower_birth,time_h=state.time_h,flower_id=id,
        parent_id=parent.id,node_rank=rank,donor_id=Int(donor_id),ledger=ledger,
        source_profile=profile,provenance=evidence)
    updated=FP.update_planting_state(plant,state,plant.parameters)
    updated=FP.PlantingState(updated.origin,updated.state,updated.parameters,updated.provenance,[updated.events;event])
    push!(reproduction.events,event)
    (committed=true,reason=:committed,plant=updated,reproduction=reproduction,ledger=ledger,
        requested_carbon_c_g=cost,available_soluble_c_g=paid.available,automatic_retry_scheduled=false)
end

"""Transfer paid ovary C to an individual Fishman fruit and pay additional C.
All non-ovary floral carbon leaves as explicitly recorded floral litter. The
initial physical fruit water must equal a separately declared external boundary
input; W_eff is never used as water. No sub-observation fruit growth is inferred.
An unpaid transaction preserves the floral inventory. The daily crop driver retries living ovaries inside its configured DAFB window.
"""
function commit_fruit_transition(FP,plant,r::ReproductionState;flower_id,fruit_id,donor_id,
        dry_mass_g,water_g,external_water_input_g,transition_respiration_c_g,
        fruit_parameters,bulk_density_g_cm3,fruit_elapsed_h,provenance,event_id,reserve_c_g=0.,
        start_cell_clock=false)
    event_id=event_available(plant,r,event_id)
    haskey(r.flowers,flower_id) || throw(ArgumentError("unknown flower ID"))
    flower=r.flowers[flower_id]
    flower.status in (:flower,:ovary) || throw(ArgumentError("transition requires a living floral or ovary account"))
    date=Date(FP.calendar_time(plant))
    year(date)>year(Date(plant.origin.planted_at)) || throw(ArgumentError("first model calendar year remains fruit-free"))
    date>=flower.transition_on || throw(ArgumentError("fruit transition is before its explicit date"))
    date<flower.harvest_on || throw(ArgumentError("transition cannot occur at/after harvest"))
    id=positive_id(fruit_id,"fruit_id");id_available(plant,r,id)
    parent=parent_stem(plant,flower.parent_id)
    dw=amount(dry_mass_g,"initial fruit dry mass";positive=true)
    water=amount(water_g,"initial fruit water";positive=true)
    incoming=amount(external_water_input_g,"explicit external water input";positive=true)
    incoming==water || throw(ArgumentError("initial fruit water requires equal explicit external input; flower water is not modelled"))
    respiration=amount(transition_respiration_c_g,"transition respiration")
    age=amount(fruit_elapsed_h,"fruit physiological elapsed age")
    density=amount(bulk_density_g_cm3,"fruit bulk density";positive=true)
    evidence=label(provenance,"transition provenance")
    target_c=dw*plant.parameters.fruit_carbon_fraction
    target_c>=flower.ovary_retained_c_g || throw(ArgumentError("target fruit C is less than retained ovary C; explicit different allocation is required"))
    increment=target_c-flower.ovary_retained_c_g
    litter=flower.retained_c_g-flower.ovary_retained_c_g
    cost=increment+respiration
    if reserve_c_g>0.
        donor=only(o for o in plant.state.organs if o.id==donor_id)
        spendable=max(0.,donor.sugar_c_g-reserve_c_g)
        spendable>=cost || return rejected(plant,r,cost,spendable)
    end
    paid=debit_sugar(FP,plant,donor_id,cost)
    isnothing(paid.organs) && return rejected(plant,r,cost,paid.available)
    fruit=FP.FruitUnit(id=id,hydraulic_node=parent.hydraulic_node,count=1,
        state=FP.SingleFruit.MassState(water,dw),bulk_density_g_cm3=density,
        parameters=fruit_parameters,age_offset_h=age,time_origin_h=plant.state.time_h,
        # The cell clock of the cell-number sink limit starts at this fruit account.
        cells=start_cell_clock ? FP.SingleFruit.CellState(initial_fresh_mass_g=water+dw) : nothing)
    state=FP.PlantState(plant.state.time_h,paid.organs,[plant.state.fruits;fruit])
    records=copy(plant.provenance)
    records[id]=FP.OrganProvenance(organ_id=id,lineage=:scion,parent_id=parent.id,
        established_at_h=state.time_h,age_at_planting_days=nothing,
        age_origin="Phase1 fruit account begins at documented post-anthesis source stage",evidence=evidence)
    FP._validate_planting(plant.origin,state,plant.parameters,records)
    reproduction=deepcopy(r);f=reproduction.flowers[flower_id]
    f.status=:fruit;f.fruit_id=id;f.transitioned_on=date
    cr=FP.carbon_stock(state,plant.parameters)+flower_carbon_stock(reproduction)-
        total_carbon_stock(FP,plant,r)+respiration+litter
    wr=FP.water_stock(state)-FP.water_stock(plant.state)-incoming
    check_residual(cr,total_carbon_stock(FP,plant,r),"flower-to-fruit carbon")
    check_residual(wr,water,"flower-to-fruit water")
    ledger=(paid_soluble_c_g=cost,retained_flower_c_g=-flower.retained_c_g,
        transferred_ovary_c_g=flower.ovary_retained_c_g,added_fruit_c_g=target_c,
        additional_fruit_c_g=increment,respiration_c_g=respiration,birth_respiration_c_g=respiration,
        litter_c_g=litter,reproductive_litter_c_g=litter,
        harvest_c_g=0.,harvest_water_g=0.,external_carbon_c_g=0.,external_water_g=incoming,
        removed_fruit_water_g=0.,carbon_residual_g=cr,water_residual_g=wr,flower_water_modelled=false)
    event=(event_id=event_id,event=:paid_flower_to_fruit,time_h=state.time_h,
        flower_id=Int(flower_id),fruit_id=id,parent_id=parent.id,node_rank=flower.node_rank,
        donor_id=Int(donor_id),ledger=ledger,fruit_elapsed_h=age,provenance=evidence)
    updated=FP.PlantingState(plant.origin,deepcopy(state),deepcopy(plant.parameters),records,[deepcopy(plant.events);event])
    push!(reproduction.events,event)
    (committed=true,reason=:committed,plant=updated,reproduction=reproduction,ledger=ledger,
        requested_carbon_c_g=cost,available_soluble_c_g=paid.available,automatic_retry_scheduled=false)
end

"""Remove a live fruit on/after its explicitly supplied harvest date.
The existing FunctionalPlant transaction exports all actual fruit C and water.
This is a harvest event, not a physiological fruit-abscission law.
"""
function commit_harvest(FP,plant,r::ReproductionState;flower_id,event_id)
    event_id=event_available(plant,r,event_id)
    haskey(r.flowers,flower_id) || throw(ArgumentError("unknown flower ID"))
    flower=r.flowers[flower_id]
    flower.status==:fruit || throw(ArgumentError("harvest requires a live fruit"))
    date=Date(FP.calendar_time(plant))
    date>=flower.harvest_on || throw(ArgumentError("harvest is before the explicit harvest date"))
    result=FP.commit_organ_removal(plant;fruit_ids=[flower.fruit_id],event_id=event_id)
    reproduction=deepcopy(r);f=reproduction.flowers[flower_id]
    f.status=:harvested;f.harvested_on=date
    ledger=merge(result.ledger,(paid_soluble_c_g=0.,retained_flower_c_g=0.,external_water_g=0.,
        birth_respiration_c_g=0.,reproductive_litter_c_g=0.,harvest_water_g=result.ledger.removed_fruit_water_g))
    event=(event_id=event_id,event=:harvest,time_h=plant.state.time_h,flower_id=Int(flower_id),
        fruit_id=flower.fruit_id,parent_id=flower.parent_id,node_rank=flower.node_rank,ledger=ledger)
    push!(reproduction.events,event)
    (committed=true,reason=:committed,plant=result.state,reproduction=reproduction,ledger=ledger,
        requested_carbon_c_g=0.,available_soluble_c_g=0.,automatic_retry_scheduled=false)
end

"""Book non-ovarian floral tissue to litter in one transaction at petal fall.
The surviving ovary can initiate the individual fruit account at its funding date.
"""
function shed_corolla!(r,f,date,time_h,ovary_dw)
    f.status==:flower || throw(ArgumentError("petal fall requires an open flower"))
    amount(ovary_dw,"ovary dry mass";positive=true)
    f.ovary_retained_c_g<=ovary_dw<=f.flower_dry_mass_g || throw(ArgumentError("ovary mass exceeds floral inventory"))
    litter=f.retained_c_g-f.ovary_retained_c_g
    f.status=:ovary
    f.retained_c_g=f.ovary_retained_c_g; f.flower_dry_mass_g=ovary_dw
    push!(r.events,(event_id="petal_fall_$(f.id)",event=:petal_fall,flower_id=f.id,
        date=string(date),time_h=time_h,reproductive_litter_c_g=litter,ovary_retained_c_g=f.retained_c_g))
    litter
end

function expire_unfunded!(r,f,date,time_h)
    f.status in (:ovary,:flower) || throw(ArgumentError("expiry requires a living floral account"))
    litter=f.retained_c_g
    f.status=:set_expired
    push!(r.events,(event_id="set_expired_$(f.id)",event=:set_expired,flower_id=f.id,
        date=string(date),time_h=time_h,dafb=dafb(f,date),reproductive_litter_c_g=litter))
    litter
end

calendar_label(d)=isnothing(d) ? nothing : string(d)
dafb(f,date)=isnothing(f.full_bloom_on) ? nothing : Dates.value(date-f.full_bloom_on)

function reproduction_snapshot(r::ReproductionState;date::Date)
    rows=[(flower_id=f.id,fruit_id=f.fruit_id,parent_id=f.parent_id,node_rank=f.node_rank,
        flower_type=string(f.flower_type),status=string(f.status),flowering_on=calendar_label(f.flowering_on),bud_on=calendar_label(f.bud_on),bbch=f.bbch,
        full_bloom_on=calendar_label(f.full_bloom_on),scheduled_transition_on=calendar_label(f.transition_on),
        transitioned_on=isnothing(f.transitioned_on) ? nothing : string(f.transitioned_on),
        harvest_on=string(f.harvest_on),harvested_on=isnothing(f.harvested_on) ? nothing : string(f.harvested_on),
        dafb=dafb(f,date),flower_dry_mass_g=f.flower_dry_mass_g,
        living_flower_c_g=f.status in (:bud,:flower,:ovary) ? f.retained_c_g : 0.,flower_water_g=nothing,
        flower_water_modelled=false,source_profile=f.source_profile,provenance=f.provenance)
        for f in sort!(collect(values(r.flowers));by=x->x.id)]
    (flowers=count(f->f.status==:flower,values(r.flowers)),ovaries=count(f->f.status==:ovary,values(r.flowers)),
        fruits=count(f->f.status==:fruit,values(r.flowers)),
        harvested=count(f->f.status==:harvested,values(r.flowers)),
        flower_carbon_c_g=flower_carbon_stock(r),organs=rows)
end

end
