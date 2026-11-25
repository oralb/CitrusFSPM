"""Explicit origin of a healed grafted nursery tree planted in the field.

Elapsed simulation time is zero at `planted_at`; it is NOT the biological age
of the rootstock, donor scion, graft union, or existing organs. Unknown ages and
grafting dates remain `nothing`. Labels and age definitions carry provenance;
this record selects no rootstock coefficient, juvenile phase, or healing law.
"""
struct PlantingOrigin
    planted_at::DateTime
    grafted_at::Union{Nothing,DateTime}
    graft_status::Symbol
    rootstock_label::String
    scion_label::String
    rootstock_age_days::Union{Nothing,Float64}
    scion_age_days::Union{Nothing,Float64}
    graft_age_days::Union{Nothing,Float64}
    age_note::String
    function PlantingOrigin(;planted_at,grafted_at,graft_status,rootstock_label,
            scion_label,rootstock_age_days,scion_age_days,graft_age_days,age_note)
        planted_at isa DateTime || throw(ArgumentError("planted_at requires an explicit DateTime"))
        isnothing(grafted_at) || grafted_at isa DateTime || throw(ArgumentError("grafted_at must be DateTime or nothing"))
        isnothing(grafted_at) || grafted_at<=planted_at || throw(ArgumentError("grafting cannot follow this planting origin"))
        graft_status in (:healed,:fresh,:healing,:unknown) || throw(ArgumentError("unknown graft status"))
        rootstock=_planting_text(rootstock_label,"rootstock label")
        scion=_planting_text(scion_label,"scion label")
        note=_planting_text(age_note,"age definition/provenance")
        root_age=_optional_planting_age(rootstock_age_days,"rootstock age")
        scion_age=_optional_planting_age(scion_age_days,"scion age")
        graft_age=_optional_planting_age(graft_age_days,"graft age")
        if !isnothing(grafted_at) && !isnothing(graft_age)
            elapsed=Dates.value(planted_at-grafted_at)/86_400_000
            isapprox(elapsed,graft_age;atol=1/86_400_000,rtol=1e-12) ||
                throw(ArgumentError("explicit graft date and age disagree"))
        end
        new(planted_at,grafted_at,graft_status,rootstock,scion,root_age,scion_age,graft_age,note)
    end
end

_planting_text(x,name)=x isa AbstractString && !isempty(strip(x)) ? String(x) :
    throw(ArgumentError("$name requires nonempty explicit text"))
_optional_planting_age(x,name)=isnothing(x) ? nothing : scalar(x,name)

"""Convert an explicitly partitioned whole-plant dry-mass inventory to g C.

Each NamedTuple partition supplies `organ_id`, `structural_dry_mass_g`,
`soluble_sugar_dry_mass_g`, `starch_dry_mass_g`, and the respective
`structural_carbon_fraction`, `soluble_sugar_carbon_fraction`, and
`starch_carbon_fraction`. Fractions are explicit g C per g of that dry pool.
All three dry pools, across all supplied organs, must sum to the declared
`expected_whole_dry_mass_g`. They are components of that inventory, never NSC
added on top of an already fully allocated structural dry mass.

No partition, fraction, concentration, or organ identity is inferred. Unknown
inputs are rejected. The absolute tolerance handles floating-point roundoff,
not source uncertainty or permission to add unaccounted dry mass. Returned
pools remain caller-labelled inventory; this helper creates no organs/events.
"""
function initial_carbon_from_dry_mass(partitions;expected_whole_dry_mass_g,
        mass_tolerance_g=1e-9)
    expected=scalar(expected_whole_dry_mass_g,"expected whole dry mass")
    tolerance=scalar(mass_tolerance_g,"dry-mass arithmetic tolerance")
    input=collect(partitions)
    !isempty(input) || throw(ArgumentError("supply explicit dry-mass partitions"))
    required=(:organ_id,:structural_dry_mass_g,:soluble_sugar_dry_mass_g,
        :starch_dry_mass_g,:structural_carbon_fraction,
        :soluble_sugar_carbon_fraction,:starch_carbon_fraction)
    ids=Set{Int}();pools=NamedTuple[];checked=NamedTuple[]
    for r in input
        r isa NamedTuple && all(k->haskey(r,k),required) ||
            throw(ArgumentError("each dry-mass partition requires every explicit pool and carbon fraction"))
        id=r.organ_id
        id isa Integer && !(id isa Bool) && id>0 || throw(ArgumentError("positive stable partition organ ID required"))
        id in ids && throw(ArgumentError("duplicate dry-mass partition organ ID"))
        push!(ids,Int(id))
        structure=scalar(r.structural_dry_mass_g,"structural dry mass")
        sugar=scalar(r.soluble_sugar_dry_mass_g,"soluble sugar dry mass")
        starch=scalar(r.starch_dry_mass_g,"starch dry mass")
        cf_structure=scalar(r.structural_carbon_fraction,"structural carbon fraction";positive=true,upper=1.)
        cf_sugar=scalar(r.soluble_sugar_carbon_fraction,"soluble sugar carbon fraction";positive=true,upper=1.)
        cf_starch=scalar(r.starch_carbon_fraction,"starch carbon fraction";positive=true,upper=1.)
        push!(checked,(organ_id=Int(id),structural_dry_mass_g=structure,
            soluble_sugar_dry_mass_g=sugar,starch_dry_mass_g=starch,
            structural_carbon_fraction=cf_structure,soluble_sugar_carbon_fraction=cf_sugar,
            starch_carbon_fraction=cf_starch))
        push!(pools,(id=Int(id),structural_c_g=structure*cf_structure,
            sugar_c_g=sugar*cf_sugar,starch_c_g=starch*cf_starch))
    end
    total=sum(r.structural_dry_mass_g+r.soluble_sugar_dry_mass_g+r.starch_dry_mass_g for r in checked)
    isfinite(total) || throw(ArgumentError("summed dry mass is nonfinite"))
    residual=total-expected
    abs(residual)<=tolerance || throw(DomainError(residual,
        "partitioned structure + soluble sugar + starch must close the declared whole dry mass; do not add NSC twice"))
    carbon=sum(r.structural_c_g+r.sugar_c_g+r.starch_c_g for r in pools)
    isfinite(carbon) || throw(ArgumentError("summed inventory carbon is nonfinite"))
    (organ_pools=pools,partitions=checked,expected_whole_dry_mass_g=expected,
     partitioned_dry_mass_g=total,dry_mass_residual_g=residual,total_carbon_c_g=carbon,
     mass_tolerance_g=tolerance)
end

"""Identity, anatomical parent and age provenance, separate from hydraulic nodes.

`established_at_h=nothing` leaves the actual birth time of an existing organ
unknown. A supplied negative value describes birth before planting; zero is
never automatically assigned to pre-existing tissue. `age_at_planting_days`
may independently be known. When both are supplied they must agree. New model
births have a nonnegative establishment time and no pre-planting age.
"""
struct OrganProvenance
    organ_id::Int
    lineage::Symbol
    parent_id::Union{Nothing,Int}
    established_at_h::Union{Nothing,Float64}
    age_at_planting_days::Union{Nothing,Float64}
    age_origin::String
    evidence::String
    function OrganProvenance(;organ_id,lineage,parent_id,established_at_h,
            age_at_planting_days,age_origin,evidence)
        organ_id isa Integer && !(organ_id isa Bool) && organ_id>0 || throw(ArgumentError("positive stable organ ID required"))
        lineage in (:rootstock,:scion) || throw(ArgumentError("explicit rootstock/scion lineage required"))
        isnothing(parent_id) || (parent_id isa Integer && !(parent_id isa Bool) && parent_id>0 && parent_id!=organ_id) ||
            throw(ArgumentError("invalid anatomical parent ID"))
        birth=isnothing(established_at_h) ? nothing : scalar(established_at_h,"establishment time";lower=-Inf)
        age=_optional_planting_age(age_at_planting_days,"organ age at planting")
        if !isnothing(birth) && !isnothing(age)
            birth<=0 && isapprox(-birth/24,age;atol=1e-10,rtol=1e-12) ||
                throw(ArgumentError("establishment time and pre-existing age disagree"))
        end
        new(Int(organ_id),lineage,isnothing(parent_id) ? nothing : Int(parent_id),birth,age,
            _planting_text(age_origin,"organ age origin"),_planting_text(evidence,"organ evidence"))
    end
end

"""A copied functional snapshot plus origin, anatomical mapping and event history.
Use initialize_planting/update_planting_state/commit_organ_birth for validation.
No season, bud scheduler, fruit count, or growth coefficients are inferred.
"""
struct PlantingState
    origin::PlantingOrigin
    state::PlantState
    parameters::FunctionalParameters
    provenance::Dict{Int,OrganProvenance}
    events::Vector{NamedTuple}
end

function _planting_provenance(records)
    values=records isa AbstractDict ? collect(Base.values(records)) : collect(records)
    all(x->x isa OrganProvenance,values) || throw(ArgumentError("OrganProvenance records required"))
    ids=[x.organ_id for x in values]
    length(unique(ids))==length(ids) || throw(ArgumentError("duplicate provenance ID"))
    if records isa AbstractDict
        all(k==v.organ_id for (k,v) in records) || throw(ArgumentError("provenance dictionary key differs from organ ID"))
    end
    Dict(x.organ_id=>x for x in values)
end

function _validate_planting(origin,s,p,provenance)
    origin.graft_status==:healed || throw(ArgumentError(
        "this initializer supports explicitly healed grafts; graft healing physiology is not implemented"))
    all(isfinite,(s.time_h,)) && s.time_h>=0 || throw(ArgumentError("invalid elapsed planting time"))
    # Revalidate mutable network vectors; construction may have preceded edits.
    net=p.network
    HydraulicNetwork(net.parent,net.height_m,net.edge_k_g_h_mpa,net.root_k_g_h_mpa)
    ids=[o.id for o in s.organs];fruit_ids=[f.id for f in s.fruits]
    length(unique([ids;fruit_ids]))==length(ids)+length(fruit_ids) || throw(ArgumentError("duplicate state ID"))
    Set(keys(provenance))==Set([ids;fruit_ids]) || throw(ArgumentError("provenance must cover exactly the functional inventory"))
    Set(keys(p.organ_kinetics))==Set(ids) || throw(ArgumentError("kinetics must cover exactly vegetative organs"))
    all(o->1<=o.hydraulic_node<=length(net.parent),[s.organs;s.fruits]) || throw(ArgumentError("missing hydraulic node"))
    kinds=Dict(o.id=>o.kind for o in s.organs)
    for f in s.fruits;kinds[f.id]=:fruit;end
    any(o->o.kind==:root && provenance[o.id].lineage==:rootstock,s.organs) ||
        throw(ArgumentError("explicit rootstock root inventory required"))
    for lineage in (:rootstock,:scion)
        any(o->o.kind==:stem && provenance[o.id].lineage==lineage,s.organs) ||
            throw(ArgumentError("separate rootstock and scion stem accounts required"))
    end
    graft_edges=Tuple{Int,Int}[]
    for (id,r) in provenance
        isnothing(r.established_at_h) || r.established_at_h<=s.time_h || throw(ArgumentError("organ established after snapshot time"))
        isnothing(r.parent_id) || haskey(provenance,r.parent_id) || throw(ArgumentError("anatomical parent is absent"))
        if kinds[id]==:root
            r.lineage==:rootstock || throw(ArgumentError("root accounts require explicit rootstock lineage in this scope"))
            isnothing(r.parent_id) || kinds[r.parent_id]==:root || throw(ArgumentError("root parent must be another root or nothing"))
        elseif isnothing(r.parent_id)
            throw(ArgumentError("aboveground organ requires an anatomical parent"))
        end
        if !isnothing(r.parent_id)
            haskey(provenance,r.parent_id) || throw(ArgumentError("anatomical parent is absent"))
            parent=provenance[r.parent_id]
            if !isnothing(r.established_at_h) && !isnothing(parent.established_at_h)
                parent.established_at_h<=r.established_at_h ||
                    throw(ArgumentError("supporting parent cannot be established after its child"))
            end
            if kinds[id] in (:leaf,:fruit)
                kinds[r.parent_id]==:stem || throw(ArgumentError("leaf/fruit support must be a stem account"))
            elseif kinds[id]==:stem
                kinds[r.parent_id] in (:root,:stem) || throw(ArgumentError("stem support must be root or stem"))
            end
            if r.lineage!=parent.lineage
                kinds[id]==:stem && kinds[r.parent_id]==:stem && r.lineage==:scion && parent.lineage==:rootstock ||
                    throw(ArgumentError("cross-lineage boundary must join rootstock stem to scion stem"))
                push!(graft_edges,(r.parent_id,id))
            end
        end
        visited=Set{Int}();cursor=id
        while true
            cursor in visited && throw(ArgumentError("cycle in anatomical provenance parents"))
            push!(visited,cursor)
            parent=provenance[cursor].parent_id
            isnothing(parent) && break
            haskey(provenance,parent) || throw(ArgumentError("anatomical parent is absent"))
            cursor=parent
        end
        kinds[cursor]==:root || throw(ArgumentError("anatomical path must reach a root account"))
    end
    isempty(graft_edges) && throw(ArgumentError("explicit rootstock-to-scion graft boundary required"))
    nothing
end

"""Inventory the caller's nursery tree at planting, without importing new carbon.
There is no mature-canopy scaling, implicit fruit count, age reset or default
coefficient. Pre-existing stocks are the initial condition, not a birth flux.
"""
function initialize_planting(origin::PlantingOrigin,s::PlantState,p::FunctionalParameters,records)
    s.time_h==0. || throw(ArgumentError("initial planting snapshot must have elapsed time zero"))
    provenance=_planting_provenance(records)
    _validate_planting(origin,s,p,provenance)
    all(r->isnothing(r.established_at_h) || r.established_at_h<=0,values(provenance)) ||
        throw(ArgumentError("initial inventory cannot contain future births"))
    event=(event_id="planting_inventory",event=:initial_inventory,time_h=0.,
        inventory_c_g=carbon_stock(s,p),inventory_fruit_water_g=water_stock(s),
        external_carbon_c_g=0.,external_water_g=0.,growth_respiration_c_g=0.)
    PlantingState(origin,deepcopy(s),deepcopy(p),copy(provenance),NamedTuple[event])
end

"""Wrap an accepted fixed-topology integration result at an interval boundary.
It may not add/remove organs or run the clock backward. New organs go through
commit_organ_birth, where their carbon cost and metadata are checked together.
"""
function update_planting_state(plant::PlantingState,s::PlantState,p::FunctionalParameters)
    s.time_h>=plant.state.time_h || throw(ArgumentError("planting clock cannot run backward"))
    Set(o.id for o in s.organs)==Set(o.id for o in plant.state.organs) &&
        Set(f.id for f in s.fruits)==Set(f.id for f in plant.state.fruits) ||
        throw(ArgumentError("fixed-topology update cannot add or remove organs"))
    previous=Dict(o.id=>o for o in plant.state.organs)
    all(o->o.kind==previous[o.id].kind,s.organs) || throw(ArgumentError("fixed-topology update cannot change organ kinds"))
    previous_fruits=Dict(f.id=>f for f in plant.state.fruits)
    all(f->f.count==previous_fruits[f.id].count,s.fruits) || throw(ArgumentError("fixed-topology update cannot change fruit multiplicity"))
    all(f->f.time_origin_h==previous_fruits[f.id].time_origin_h &&
        f.age_offset_h==previous_fruits[f.id].age_offset_h,s.fruits) ||
        throw(ArgumentError("fixed-topology update cannot reset fruit age"))
    p.fruit_carbon_fraction==plant.parameters.fruit_carbon_fraction ||
        throw(ArgumentError("fixed-topology update cannot redefine existing fruit carbon"))
    _validate_planting(plant.origin,s,p,plant.provenance)
    PlantingState(plant.origin,deepcopy(s),deepcopy(p),copy(plant.provenance),deepcopy(plant.events))
end

function calendar_time(plant::PlantingState;time_h=plant.state.time_h)
    t=scalar(time_h,"elapsed time")
    t<=typemax(Int)/3_600_000 || throw(ArgumentError("calendar conversion overflows millisecond clock"))
    plant.origin.planted_at+Millisecond(round(Int,t*3_600_000))
end

elapsed_days(plant::PlantingState)=plant.state.time_h/24

"""Known age since the caller's explicit organ-age origin, or nothing.
Querying before a known birth is an error, not an invented negative/zero age.
"""
function organ_age_days(plant::PlantingState,organ_id::Integer;time_h=plant.state.time_h)
    t=scalar(time_h,"age query time")
    haskey(plant.provenance,organ_id) || throw(ArgumentError("unknown organ ID"))
    r=plant.provenance[organ_id]
    if !isnothing(r.established_at_h)
        t>=r.established_at_h || throw(DomainError(t,"organ did not yet exist at queried time"))
        return (t-r.established_at_h)/24
    end
    isnothing(r.age_at_planting_days) ? nothing : r.age_at_planting_days+t/24
end

"""Separate rootstock, scion and graft ages; unknown starting ages stay unknown.
Scion chronological age is never converted to a reproductive-maturity flag.
This helper uses explicit age metadata; it does not fill an unknown age from
dates or substitute the elapsed simulation clock for a biological age origin.
"""
function origin_ages(plant::PlantingState;time_h=plant.state.time_h)
    days=scalar(time_h,"age query time")/24
    age(x)=isnothing(x) ? nothing : x+days
    (rootstock_days=age(plant.origin.rootstock_age_days),
     scion_days=age(plant.origin.scion_age_days),graft_days=age(plant.origin.graft_age_days))
end

"""Atomically create explicitly supplied leaf/stem accounts at a time boundary.

Caller supplies the donor, all new pools, anatomical provenance, complete updated
kinetics/network and growth-respiration cost. Cost is all retained new carbon plus
respiration. No bud activation, retry schedule, growth rate, graft law or new
vegetative water storage is inferred. Initial NSC in new organs is paid too.
Insufficient donor sugar returns an unchanged copied snapshot and a diagnostic;
it neither creates organs nor schedules another attempt. Invalid requests throw.
"""
function commit_organ_birth(plant::PlantingState;donor_id,new_organs,new_provenance,
        parameters::FunctionalParameters,growth_respiration_c_g,event_id)
    idtext=_planting_text(event_id,"birth event ID")
    any(e->e.event_id==idtext,plant.events) && throw(ArgumentError("duplicate birth event ID"))
    donor_id isa Integer && !(donor_id isa Bool) || throw(ArgumentError("explicit donor ID required"))
    organs=collect(VegetativeOrgan,new_organs)
    !isempty(organs) && all(o->o.kind in (:leaf,:stem),organs) || throw(ArgumentError("birth supplies at least one leaf/stem organ"))
    ids=[o.id for o in organs]
    length(unique(ids))==length(ids) || throw(ArgumentError("duplicate new organ ID"))
    isempty(intersect(Set(ids),Set(keys(plant.provenance)))) || throw(ArgumentError("birth ID already exists"))
    any(e->hasproperty(e,:removed_organ_ids) && !isempty(intersect(ids,e.removed_organ_ids)),plant.events) &&
        throw(ArgumentError("birth ID belongs to a removed historical organ"))
    donor_index=findfirst(o->o.id==donor_id,plant.state.organs)
    isnothing(donor_index) && throw(ArgumentError("donor must be an existing vegetative organ"))
    records=_planting_provenance(new_provenance)
    Set(keys(records))==Set(ids) || throw(ArgumentError("new provenance must match new organs exactly"))
    for r in values(records)
        !isnothing(r.established_at_h) && r.established_at_h==plant.state.time_h ||
            throw(ArgumentError("new birth must occur at the current accepted time boundary"))
        isnothing(r.age_at_planting_days) || throw(ArgumentError("new organs cannot have a pre-existing age at planting"))
    end
    parameters.fruit_carbon_fraction==plant.parameters.fruit_carbon_fraction ||
        throw(ArgumentError("birth transaction cannot change the existing fruit carbon definition"))
    provenance=merge(plant.provenance,records)
    candidate=PlantState(plant.state.time_h,[plant.state.organs;organs],plant.state.fruits)
    _validate_planting(plant.origin,candidate,parameters,provenance)
    respiration=scalar(growth_respiration_c_g,"explicit birth growth respiration")
    structural=sum(o.structural_c_g for o in organs)
    soluble=sum(o.sugar_c_g for o in organs);starch=sum(o.starch_c_g for o in organs)
    cost=structural+soluble+starch+respiration
    isfinite(cost) || throw(ArgumentError("birth carbon cost is nonfinite"))
    donor=plant.state.organs[donor_index]
    if donor.sugar_c_g<cost
        return (committed=false,reason=:insufficient_soluble_carbon,state=deepcopy(plant),
            ledger=nothing,requested_carbon_c_g=cost,available_soluble_c_g=donor.sugar_c_g,
            automatic_retry_scheduled=false)
    end
    replacement=VegetativeOrgan(id=donor.id,kind=donor.kind,hydraulic_node=donor.hydraulic_node,
        structural_c_g=donor.structural_c_g,sugar_c_g=donor.sugar_c_g-cost,
        starch_c_g=donor.starch_c_g,effective_water_g=donor.effective_water_g,
        area_m2=donor.area_m2,capacity=donor.capacity)
    updated_organs=copy(candidate.organs);updated_organs[donor_index]=replacement
    updated=PlantState(plant.state.time_h,updated_organs,plant.state.fruits)
    residual=carbon_stock(updated,parameters)-carbon_stock(plant.state,plant.parameters)+respiration
    abs(residual)<=1e-10*max(1.,carbon_stock(plant.state,plant.parameters),cost) ||
        throw(DomainError(residual,"birth carbon ledger does not close"))
    water_stock(updated)==water_stock(plant.state) || error("vegetative birth must not create fruit water")
    ledger=(paid_soluble_c_g=cost,retained_structural_c_g=structural,
        retained_soluble_c_g=soluble,retained_starch_c_g=starch,growth_respiration_c_g=respiration,
        external_carbon_c_g=0.,water_change_g=0.,carbon_residual_g=residual)
    event=(event_id=idtext,event=:paid_organ_birth,time_h=plant.state.time_h,
        donor_id=Int(donor_id),new_organ_ids=copy(ids),ledger=ledger,automatic_retry_scheduled=false)
    result=PlantingState(plant.origin,deepcopy(updated),deepcopy(parameters),copy(provenance),
        [deepcopy(plant.events);event])
    (committed=true,reason=:committed,state=result,ledger=ledger,
     requested_carbon_c_g=cost,available_soluble_c_g=donor.sugar_c_g,automatic_retry_scheduled=false)
end
