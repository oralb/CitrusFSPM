"""Apply caller-specified leaf functional capacities at an accepted boundary.

`capacity_by_id` is an explicit ID=>capacity mapping; each capacity is in [0,1].
Only live leaves can be selected. This transaction changes the existing gas-
exchange capacity input, without choosing an age-response law or coefficients.
It changes NO area, structural mass, NSC, fruit water, hydraulic topology, or
kinetics. In particular it cannot create free leaf biomass or enlarge a leaf.
Leaf expansion requires a separate paid-growth/geometry contract.

The current leaf model uses capacity in its biochemical response; this adapter
does not add another flux multiplier, alter respiration or convert capacity
loss into carbon export. Removal belongs to `commit_organ_removal`.
Existing caches reject changed capacities through their value signature. The
caller must prepare a new cache after a change. Inputs remain untouched on
success and failure. A raw PlantState caller owns event replay prevention.
"""
function commit_leaf_capacity(s::PlantState,p::FunctionalParameters;
        capacity_by_id,event_id)
    idtext=_planting_text(event_id,"leaf capacity event ID")
    capacity_by_id isa AbstractDict || throw(ArgumentError("capacity_by_id requires an explicit ID=>capacity dictionary"))
    ids=_turnover_ids(keys(capacity_by_id),"leaf capacity IDs")
    isempty(ids) && throw(ArgumentError("leaf capacity update requires at least one leaf"))
    targets=Dict(id=>scalar(capacity_by_id[id],"leaf capacity";upper=1.) for id in ids)
    PlantState(s.time_h,s.organs,s.fruits)
    net=p.network
    HydraulicNetwork(net.parent,net.height_m,net.edge_k_g_h_mpa,net.root_k_g_h_mpa)
    Set(keys(p.organ_kinetics))==Set(o.id for o in s.organs) ||
        throw(ArgumentError("kinetics must cover exactly vegetative organs"))
    all(o->1<=o.hydraulic_node<=length(net.parent),[s.organs;s.fruits]) ||
        throw(ArgumentError("missing hydraulic node"))
    organmap=Dict(o.id=>o for o in s.organs)
    all(id->haskey(organmap,id) && organmap[id].kind==:leaf,ids) ||
        throw(ArgumentError("capacity updates require existing leaf IDs"))
    organ_ledger=Dict(id=>(capacity_before=organmap[id].capacity,capacity_after=targets[id],
        area_before_m2=organmap[id].area_m2,area_after_m2=organmap[id].area_m2,
        carbon_change_c_g=0.) for id in ids)
    organs=VegetativeOrgan[]
    for o in s.organs
        push!(organs,VegetativeOrgan(id=o.id,kind=o.kind,hydraulic_node=o.hydraulic_node,
            structural_c_g=o.structural_c_g,sugar_c_g=o.sugar_c_g,starch_c_g=o.starch_c_g,
            effective_water_g=o.effective_water_g,area_m2=o.area_m2,
            capacity=get(targets,o.id,o.capacity)))
    end
    updated=deepcopy(PlantState(s.time_h,organs,s.fruits))
    parameters=deepcopy(p)
    cr=carbon_stock(updated,parameters)-carbon_stock(s,p)
    wr=water_stock(updated)-water_stock(s)
    cr==0. && wr==0. || throw(DomainError((cr,wr),"capacity update changed an inventory stock"))
    changed=any(id->!isequal(organmap[id].capacity,targets[id]),ids)
    ledger=(carbon_change_c_g=0.,fruit_water_change_g=0.,area_change_m2=0.,
        external_carbon_c_g=0.,external_water_g=0.,respiration_c_g=0.,
        carbon_residual_g=cr,water_residual_g=wr,leaf_exchange_cache_invalidated=changed)
    event=(event_id=idtext,event=:explicit_leaf_capacity,time_h=s.time_h,
        updated_leaf_ids=sort(ids),capacity_by_id=copy(targets),ledger=ledger,
        organ_ledger=deepcopy(organ_ledger))
    (committed=true,reason=:committed,state=updated,parameters=parameters,
        ledger=ledger,organ_ledger=organ_ledger,event=deepcopy(event))
end

"""Record an explicit capacity update without changing organ provenance/ages.

The event ID is checked against the entire planting history, including birth
and removal events. This wrapper never resets the clock or adds an organ.
"""
function commit_leaf_capacity(plant::PlantingState;capacity_by_id,event_id)
    idtext=_planting_text(event_id,"leaf capacity event ID")
    any(e->e.event_id==idtext,plant.events) && throw(ArgumentError("duplicate leaf capacity event ID"))
    _validate_planting(plant.origin,plant.state,plant.parameters,plant.provenance)
    r=commit_leaf_capacity(plant.state,plant.parameters;capacity_by_id,event_id=idtext)
    _validate_planting(plant.origin,r.state,r.parameters,plant.provenance)
    updated=PlantingState(plant.origin,r.state,r.parameters,deepcopy(plant.provenance),
        [deepcopy(plant.events);deepcopy(r.event)])
    merge(r,(state=updated,))
end
