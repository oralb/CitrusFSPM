function _turnover_ids(ids, name)
    values=collect(ids)
    all(x->x isa Integer && !(x isa Bool) && x>0,values) ||
        throw(ArgumentError("$name must contain positive integer IDs"))
    result=Int.(values)
    length(result)==length(unique(result)) || throw(ArgumentError("duplicate $name"))
    result
end

"""Remove explicitly selected leaves and whole fruit accounts at a time boundary.

This is a pure accounting transaction, not a senescence or harvest rule. It
selects no age, season, rate, resorption fraction or physiological coefficient.
Leaf carbon leaves the functional inventory as litter. Fruit carbon and water
leave as harvest by default. Frost loss records litter carbon and fruit water
separately. Each fruit account's full `count` is included.
Leaf effective water is only a concentration scale and is NOT a water flux.
No stem/root removal or partial fruit-cohort removal is supported.

The returned `state`, `parameters` and `event` are independent copies. Invalid
requests throw without changing inputs. A raw PlantState has no event history;
its caller must store the receipt and prevent replay. The PlantingState overload
does that check and preserves removed anatomical metadata in event tombstones.
Rebuild light forcing/cache for the returned live leaf IDs before integration.
"""
function commit_organ_removal(s::PlantState,p::FunctionalParameters;
        leaf_ids=Int[],fruit_ids=Int[],event_id,fruit_destination=:harvest)
    fruit_destination in (:harvest,:frost_litter) || throw(ArgumentError("unsupported fruit removal destination"))
    idtext=_planting_text(event_id,"removal event ID")
    leaves=_turnover_ids(leaf_ids,"leaf IDs")
    fruits=_turnover_ids(fruit_ids,"fruit IDs")
    isempty(leaves) && isempty(fruits) && throw(ArgumentError("removal requires at least one leaf or fruit"))
    isempty(intersect(leaves,fruits)) || throw(ArgumentError("leaf and fruit IDs overlap"))
    # Revalidate mutable vectors and maps before deriving any retained inventory.
    PlantState(s.time_h,s.organs,s.fruits)
    net=p.network
    HydraulicNetwork(net.parent,net.height_m,net.edge_k_g_h_mpa,net.root_k_g_h_mpa)
    Set(keys(p.organ_kinetics))==Set(o.id for o in s.organs) ||
        throw(ArgumentError("kinetics must cover exactly vegetative organs"))
    all(o->1<=o.hydraulic_node<=length(net.parent),[s.organs;s.fruits]) ||
        throw(ArgumentError("missing hydraulic node"))
    organmap=Dict(o.id=>o for o in s.organs)
    fruitmap=Dict(f.id=>f for f in s.fruits)
    all(id->haskey(organmap,id) && organmap[id].kind==:leaf,leaves) ||
        throw(ArgumentError("leaf removal requires existing leaf IDs; stems and roots cannot be removed"))
    all(id->haskey(fruitmap,id),fruits) || throw(ArgumentError("harvest requires existing fruit IDs"))
    organ_ledger=Dict(id=>(kind=:leaf,destination=:litter,
        structural_c_g=organmap[id].structural_c_g,sugar_c_g=organmap[id].sugar_c_g,
        starch_c_g=organmap[id].starch_c_g,
        removed_c_g=organmap[id].structural_c_g+organmap[id].sugar_c_g+organmap[id].starch_c_g)
        for id in leaves)
    fruit_ledger=Dict(id=>(kind=:fruit,destination=fruit_destination,count=fruitmap[id].count,
        removed_dry_mass_g=fruitmap[id].count*fruitmap[id].state.dry_mass_g,
        removed_c_g=fruitmap[id].count*fruitmap[id].state.dry_mass_g*p.fruit_carbon_fraction,
        removed_water_g=fruitmap[id].count*fruitmap[id].state.water_g) for id in fruits)
    litter_c=sum((r.removed_c_g for r in values(organ_ledger));init=0.)
    harvest_c=sum((r.removed_c_g for r in values(fruit_ledger));init=0.)
    harvest_water=sum((r.removed_water_g for r in values(fruit_ledger));init=0.)
    all(isfinite,(litter_c,harvest_c,harvest_water)) || throw(DomainError(
        (litter_c,harvest_c,harvest_water),"nonfinite removal ledger"))
    retained_organs=[o for o in s.organs if !(o.id in leaves)]
    retained_fruits=[f for f in s.fruits if !(f.id in fruits)]
    updated=deepcopy(PlantState(s.time_h,retained_organs,retained_fruits))
    parameters=deepcopy(FunctionalParameters(network=p.network,leaf_parameters=p.leaf_parameters,
        organ_kinetics=Dict(o.id=>p.organ_kinetics[o.id] for o in retained_organs),
        fruit_carbon_fraction=p.fruit_carbon_fraction,
        phloem_bracket_sugar_g_g_water=p.phloem_bracket_sugar_g_g_water,
        root_scan_points=p.root_scan_points))
    removed_c=litter_c+harvest_c
    cr=carbon_stock(updated,parameters)-carbon_stock(s,p)+removed_c
    wr=water_stock(updated)-water_stock(s)+harvest_water
    abs(cr)<=1e-10*max(1.,carbon_stock(s,p),removed_c) ||
        throw(DomainError(cr,"removal carbon ledger does not close"))
    abs(wr)<=1e-10*max(1.,water_stock(s),harvest_water) ||
        throw(DomainError(wr,"removal fruit-water ledger does not close"))
    ledger=(removed_c_g=removed_c,litter_c_g=litter_c,harvest_c_g=harvest_c,
        removed_fruit_water_g=harvest_water,external_carbon_c_g=0.,external_water_g=0.,
        respiration_c_g=0.,carbon_residual_g=cr,water_residual_g=wr,
        vegetative_water_storage_modelled=false)
    if fruit_destination==:frost_litter
        ledger=merge(ledger,(litter_c_g=removed_c,harvest_c_g=0.,frost_fruit_water_g=harvest_water))
    end
    event=(event_id=idtext,event=:explicit_organ_removal,time_h=s.time_h,
        leaf_ids=copy(leaves),fruit_ids=copy(fruits),removed_organ_ids=[leaves;fruits],
        ledger=ledger,organ_ledger=organ_ledger,fruit_ledger=fruit_ledger)
    (committed=true,reason=:committed,state=updated,parameters=parameters,
        ledger=ledger,organ_ledger=organ_ledger,fruit_ledger=fruit_ledger,event=deepcopy(event))
end

"""Commit explicit removal with persistent event IDs and anatomical tombstones.

Only live organs remain in provenance (its mapping contract stays exact).
Removed provenance is retained under the event's `removed_provenance`; removed
IDs are never available for reuse by a later `commit_organ_birth` transaction.
"""
function commit_organ_removal(plant::PlantingState;leaf_ids=Int[],fruit_ids=Int[],event_id,fruit_destination=:harvest)
    idtext=_planting_text(event_id,"removal event ID")
    any(e->e.event_id==idtext,plant.events) && throw(ArgumentError("duplicate removal event ID"))
    _validate_planting(plant.origin,plant.state,plant.parameters,plant.provenance)
    r=commit_organ_removal(plant.state,plant.parameters;leaf_ids,fruit_ids,event_id=idtext,fruit_destination)
    removed=Set(r.event.removed_organ_ids)
    provenance=Dict(id=>v for (id,v) in plant.provenance if !(id in removed))
    tombstones=Dict(id=>plant.provenance[id] for id in removed)
    _validate_planting(plant.origin,r.state,r.parameters,provenance)
    event=merge(r.event,(removed_provenance=tombstones,))
    updated=PlantingState(plant.origin,r.state,r.parameters,deepcopy(provenance),
        [deepcopy(plant.events);deepcopy(event)])
    merge(r,(state=updated,event=deepcopy(event)))
end
