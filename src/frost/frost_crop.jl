module FrostCrop

using Dates
import ..OrganFrost as F
import ..FrostInput as I
import ..FP
import ..Baseline

function initialize(driver,t)
    state=F.State(driver.mode,driver.seed)
    I.prime!(state,driver.prehistory,t)
    state
end

function supported(plant, state, id)
    while !isnothing(id)
        ((:shoot,id) in state.dead || (:root,id) in state.dead || id in state.disconnected) && return false
        id=plant.provenance[id].parent_id
    end
    true
end

can_break(plant,state,parent,rank) = !((parent,rank) in state.dead_buds) &&
    rank<=get(state.last_nodes,parent,typemax(Int)) && supported(plant,state,parent)

function green_fraction(plant,state,id)
    ((:leaf,id) in state.dead || !supported(plant,state,id)) && return 0.0
    get(state.green,id,1.0)
end

struct LivingLeafExchange{T} <: FP.AbstractLeafExchangeCache
    cache::T
    fractions::Dict{Int,Float64}
end
FP.check_leaf_cache(m::LivingLeafExchange,state,forcing,p)=FP.check_leaf_cache(m.cache,state,forcing,p)
function FP.cached_leaf_exchange(m::LivingLeafExchange,id::Int,potential::Real)
    f=get(m.fractions,id,1.0)
    f==0 && return (agross=0.,resp=0.,gs=0.,E=0.)
    gas=FP.cached_leaf_exchange(m.cache,id,potential)
    f==1 && return gas
    (;agross=f*gas.agross,resp=f*gas.resp,gs=f*gas.gs,E=f*gas.E)
end

function parameters(plant,p,state)
    isempty(state.dead) && isempty(state.wood) && isempty(state.disconnected) && return p
    ks=copy(p.organ_kinetics)
    for o in plant.state.organs
        dead=(o.kind==:leaf && (:leaf,o.id) in state.dead) || !supported(plant,state,o.id)
        f=dead ? 0.0 : o.kind==:stem ? get(state.wood,o.id,1.0) : 1.0
        f==1 && continue
        k=ks[o.id]
        ks[o.id]=FP.OrganKinetics(sugar_target_per_structural_c=k.sugar_target_per_structural_c,
            storage_per_h=f*k.storage_per_h,mobilization_per_h=f*k.mobilization_per_h,
            exchange_g_water_h=f*k.exchange_g_water_h,maintenance_per_h=f*k.maintenance_per_h,
            maintenance_q10=k.maintenance_q10,maintenance_reference_C=k.maintenance_reference_C,
            potential_growth_c_g_h=f*k.potential_growth_c_g_h,growth_respiration_per_structural_c=k.growth_respiration_per_structural_c)
    end
    Baseline.parameters(p,ks)
end

function leaf_cache(plant,cache,state)
    isempty(state.dead) && isempty(state.green) && isempty(state.disconnected) && return cache
    fractions=Dict(o.id=>green_fraction(plant,state,o.id) for o in plant.state.organs if o.kind==:leaf)
    LivingLeafExchange(cache,fractions)
end

function exposures!(io,state,driver,t,plant,meta,shoots,thermal_rows,air; flowers=(), sites=(), complete_log=false)
    # A warm hour still enters the 500 h conditioning history. Any open freeze
    # episode needs an explicit closing assessment before this shortcut is safe.
    supplied=get(driver.exposures,t,nothing)
    if get(driver,:sparse,false) && isnothing(supplied) && isempty(state.episodes) &&
            air >= 0 && all(row -> row.leaf_temperature_C >= 0, thermal_rows)
        # Preserve the sparse solver's state transition exactly. The readout uses
        # the same assay routine on its pre-hour state, including missing root data.
        observation_state = complete_log ? deepcopy(state) : nothing
        F.record_air!(state,t,air)
        complete_log || return
        state = observation_state
    end
    remaining=isnothing(supplied) ? Set{F.Key}() : Set(keys(supplied))
    leaf_T=Dict(row.leaf_id=>row.leaf_temperature_C for row in thermal_rows)
    records=NamedTuple[]
    cycle_year=year(t)-(month(t)<=3)
    for o in plant.state.organs
        m=meta[o.id]
        # The reference studies tested shoots. A graft union and a trunk are different tissues.
        kind=o.kind==:stem && m.shoot_id>0 ? :shoot : o.kind
        kind in (:leaf,:shoot,:root) || continue
        key=(kind,o.id)
        age=FP.organ_age_days(plant,o.id)
        item=isnothing(supplied) ? nothing : get(supplied,key,nothing)
        delete!(remaining,key)
        in_winter=month(t) in (11,12,1,2,3)
        flush=hasproperty(m,:season) ? string(m.season) : ""
        cohort=""
        if hasproperty(m,:season) && !isnothing(age) && in_winter
            birth=Date(plant.origin.planted_at)+Day(m.born_day)
            cohort=year(birth)==cycle_year ? "new" : "old"
            year(birth)==cycle_year || (flush="") # Sugiyama measured a single year's flushes
        end
        source=haskey(leaf_T,o.id) && kind==:leaf ? "modeled_leaf_energy_balance" : ""
        temperature=kind==:leaf ? get(leaf_T,o.id,nothing) : nothing
        if kind==:shoot
            temperature=air
            source="air_temperature_proxy"
        end
        depth=nothing
        if !isnothing(item)
            if !isnothing(item.temperature)
                temperature=item.temperature; source=item.source
            end
            isempty(item.cohort) || (cohort=item.cohort)
            isempty(item.flush) || (flush=item.flush)
            if !isnothing(item.age)
                # External organ aging is compared to the start of the accepted hour.
                isnothing(age) || abs(item.age-age)<=1 || error("conflicting organ age at $t for $key")
                age=item.age
            end
            depth=item.depth
            kind==:root && !isempty(cohort) && cohort!="aggregate" &&
                error("crop root ID is an aggregate account; individually identified fine roots use --frost-replay")
        end
        last_node=isnothing(item) ? nothing : item.last_live_node
        if !isnothing(last_node)
            kind==:shoot && last_node<=shoots[m.shoot_id].node_count || error("invalid last living node for $key")
        end
        x=F.Exposure(;kind,id=o.id,temperature,source,age,cohort,flush,depth,last_live_node=last_node,
            fraction=isnothing(item) ? nothing : item.fraction,fraction_source=isnothing(item) ? "" : item.fraction_source)
        push!(records,F.assess!(state,t,x;root_profiles=driver.roots))
    end
    if !isempty(state.last_nodes)
        for o in plant.state.organs
            m=meta[o.id]
            if o.kind==:leaf
                parent=plant.provenance[o.id].parent_id
                m.node_rank>get(state.last_nodes,parent,typemax(Int)) && push!(state.disconnected,o.id)
            elseif o.kind==:stem && m.shoot_id>0
                sh=shoots[m.shoot_id]
                if sh.parent_id!=0
                    parent=shoots[sh.parent_id].stem_id
                    sh.node_rank>get(state.last_nodes,parent,typemax(Int)) && push!(state.disconnected,o.id)
                end
            end
        end
    end
    for record in records
        if record.vitality!="dead" && !supported(plant,state,record.organ_id)
            record=merge(record,(vitality="support_lost",))
        end
        I.write_row(io,record)
    end
    # Map observed stages/temperatures to the plant's registered attachment.
    # A recorded bud at the same node represents that bud once, even if the
    # observation file uses a different identifier from the crop's flower ID.
    observations=Dict{Tuple{Int,Int},F.Exposure}()
    for key in sort!(collect(remaining))
        x=supplied[key]
        x.kind==:bud || error("frost exposure references an absent or ineligible $key at $t")
        !isnothing(x.parent) || error("coupled bud input requires parent_id and node_rank")
        any(sh->sh.stem_id==x.parent && x.rank<=sh.node_count,values(shoots)) ||
            error("bud parent or node does not exist at $t")
        site=(x.parent,x.rank)
        haskey(observations,site) && error("duplicate bud observations at the same node at $t")
        observations[site]=x
    end
    function record_bud(id,site,age,floral,observation)
        measured=!isnothing(observation) && !isnothing(observation.temperature)
        exposure=F.Exposure(kind=:bud,id=id,parent=site[1],rank=site[2],
            age=isnothing(observation) || isnothing(observation.age) ? age : observation.age,
            cohort=floral ? "flower_bud_proxy" : observation.cohort,
            stage=isnothing(observation) ? "" : observation.stage,
            temperature=measured ? observation.temperature : air,
            source=measured ? observation.source : "air_temperature_proxy")
        row=F.assess!(state,t,exposure;root_profiles=driver.roots)
        if row.vitality!="dead" && (!supported(plant,state,site[1]) || site[2]>get(state.last_nodes,site[1],typemax(Int)))
            row=merge(row,(vitality="support_lost",))
        end
        I.write_row(io,row)
    end
    for flower in flowers
        flower.status==:bud || continue
        site=(flower.parent_id,flower.node_rank)
        age=isnothing(flower.bud_on) ? nothing : Dates.value(Date(t)-flower.bud_on)
        record_bud(flower.id,site,age,true,pop!(observations,site,nothing))
    end
    for planned in sites
        planned.status==:potential || continue
        site=(planned.parent_id,planned.node_rank)
        # A scheduled flowering site has a known attachment but no measured
        # biological age or flush length before BBCH 51.
        record_bud(planned.flower_id,site,nothing,true,pop!(observations,site,nothing))
    end
    for (site,x) in sort!(collect(observations);by=first)
        record_bud(x.id,site,x.age,false,x)
    end
    F.record_air!(state,t,air)
end

function leaf_summary(plant,state)
    leaves=filter(o->o.kind==:leaf,plant.state.organs)
    (;functional_leaf_area_m2=sum((o.area_m2*green_fraction(plant,state,o.id) for o in leaves);init=0.),
      functioning_leaves=count(o->green_fraction(plant,state,o.id)>0,leaves),
      frost_dead_leaves=count(k->first(k)==:leaf,state.dead),
      frost_dead_shoots=count(k->first(k)==:shoot,state.dead),
      frost_dead_buds=count(k->first(k)==:bud,state.dead))
end

function organ_summary(plant,meta,state,id)
    m=meta[id]
    kind=m.kind==:stem && m.shoot_id>0 ? :shoot : m.kind
    key=(kind,id)
    vitality = key in state.dead ? "dead" : !supported(plant,state,id) ? "support_lost" :
        key in state.injured ? "injured" : "no_confirmed_injury"
    fraction=kind==:leaf ? green_fraction(plant,state,id) : supported(plant,state,id) ? get(state.wood,id,1.) : 0.
    age=FP.organ_age_days(plant,id)
    (;frost_vitality=vitality,frost_functional_fraction=fraction,
        frost_biological_age_days=isnothing(age) ? "" : age)
end

"Loss of a supporting shoot terminates existing reproductive accounts once, conserving C and water."
function lose_reproductive_support(plant,reproduction,state)
    loss_c=0.; loss_water=0.
    isempty(state.dead) && isempty(state.last_nodes) && isempty(state.dead_buds) && return (plant,loss_c,loss_water)
    for f in values(reproduction.flowers)
        f.status in (:bud,:flower,:ovary,:fruit) || continue
        supported(plant,state,f.parent_id) && f.node_rank<=get(state.last_nodes,f.parent_id,typemax(Int)) &&
            (f.status!=:bud || !((f.parent_id,f.node_rank) in state.dead_buds)) && continue
        event_id="frost_support_"*string(f.id)
        c=f.retained_c_g; water=0.
        if f.status==:fruit
            removal=FP.commit_organ_removal(plant;fruit_ids=[f.fruit_id],event_id,fruit_destination=:frost_litter)
            plant=removal.state
            c=removal.ledger.litter_c_g; water=removal.ledger.frost_fruit_water_g
        end
        f.status=:frost_support_lost
        push!(reproduction.events,(;event_id,event=:frost_support_lost,flower_id=f.id,fruit_id=f.fruit_id,
            time_h=plant.state.time_h,reproductive_litter_c_g=c,frost_fruit_water_g=water))
        loss_c+=c; loss_water+=water
    end
    plant,loss_c,loss_water
end

end
