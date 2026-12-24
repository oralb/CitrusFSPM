module Phase1Architecture

import ..Baseline
using Dates
using SHA: sha256
const B = Baseline

export seasonal_reference, create_shoot_phase1, sizes_phase1, synchronize_phase1,
       successor_requests, reference_config, shoot_dimensions, branch_insertion_angle

const BRANCH_INSERTION = (lower_deg=35.0, upper_deg=75.0, alpha=3, beta=2, seed=20261116)

"""Sample one parent-relative insertion angle for a scheduled shoot ID.

The third-smallest of four independent uniform draws follows Beta(3, 2).
Four disjoint 32-bit blocks of the digest supply the uniform draws. The
release seed and shoot ID fully determine the angle, including after a
checkpoint resume or a change in thread count.
"""
function branch_insertion_angle(shoot_id::Integer)
    rule = BRANCH_INSERTION
    digest = sha256("CitrusFSPM:branch-insertion:$(rule.seed):$shoot_id")
    uniforms = map(0:3) do block
        bits = UInt32(0)
        for offset in 1:4
            bits = (bits << 8) | UInt32(digest[4block + offset])
        end
        Float64(bits) / 2.0^32
    end
    sort!(uniforms)
    rule.lower_deg + (rule.upper_deg - rule.lower_deg) * uniforms[3]
end

"""Replaceable source means, with construction choices separately identified.

Lengths/node means are Mizuta & Nisitani (1998), Kuno-unshu untreated orchard
Tables 2–3. Rounding is deterministic, not a sampled organ distribution. The
season boundaries, expansion schedule, radius and taper remain inherited
prototype assumptions; this module does not infer their biological validity.
"""
function reference_config()
    Dict{String,Any}(
        "spring"=>Dict("length_m"=>0.195,"mean_nodes"=>10.8,"mean_internode_m"=>0.019),
        "summer"=>Dict("length_m"=>0.246,"mean_nodes"=>13.1,"mean_internode_m"=>0.019),
        "autumn"=>Dict("length_m"=>0.126,"mean_nodes"=>9.0,"mean_internode_m"=>0.014),
        "integer_rule"=>"round nearest, ties to even; explicit construction, not observed individual count",
        "internode_profile"=>"inherited normalized exp(-2.64*i/(n-1)); provisional V-Mango profile",
        "source"=>"Mizuta & Nisitani 1998 Tables2–3; Kuno-unshu untreated 8-year orchard",
        "branch_insertion_angle"=>Dict(string(key)=>value for (key,value) in pairs(BRANCH_INSERTION)),
        "renewal_azimuth_deg"=>180.0,
        "angle_source"=>"Tsunokaori scaffold range and mean (USPP8559); exploratory transfer to all Phase1 new shoots; Beta shape is assumed",
        "angle_sampling"=>"Parent-local polar angle; fixed seed and shoot ID; SHA-256 four big-endian 32-bit uniform draws; third-smallest draw scaled to degrees",
        "renewal_azimuth_source"=>"180-degree deterministic in-plane zigzag layout convention for sympodial axillary renewal; not a measured azimuth or tropism law",
    )
end

function seasonal_reference(date::Date,cfg)
    labels=cfg["season_labels"]
    summer=Int(labels["summer_start_doy"]);autumn=Int(labels["autumn_start_doy"])
    1<=summer<autumn<=366 || throw(ArgumentError("ordered seasonal day-of-year labels required"))
    season=dayofyear(date)>=autumn ? :autumn : dayofyear(date)>=summer ? :summer : :spring
    refs=get(cfg,"phase1_architecture",reference_config())
    ref=refs[string(season)]
    len=Float64(ref["length_m"]);mean_nodes=Float64(ref["mean_nodes"])
    mean_internode=Float64(ref["mean_internode_m"])
    all(isfinite,(len,mean_nodes,mean_internode)) && len>0 && mean_nodes>=2 && mean_internode>0 ||
        throw(ArgumentError("finite positive source dimensions and at least two nodes required"))
    n=round(Int,mean_nodes)
    2<=n<100 || throw(ArgumentError("node count must fit the explicit 100-ID shoot allocation"))
    weights=exp.(-2.64 .* (0:n-1) ./ (n-1))
    (season=season,length_m=len,reported_mean_nodes=mean_nodes,node_count=n,
        reported_mean_internode_m=mean_internode,internode_weights=weights,
        integer_rule="nearest integer (ties to even)",
        source=String(refs["source"]))
end

"""Map paid shoot carbon to dimensions without changing its volume proxy.

`axial_fraction` is an optional sensitivity setting for new shoots. It scales
both the length cap and the structural carbon required to reach that cap. The
original target remains the carbon demand reference. The inherited radius
rule then allocates the remainder of paid structure to cross-sectional area.
"""
function shoot_dimensions(shoot, structural_c_g, axial_fraction)
    stem_ratio=structural_c_g/shoot.target_B
    if shoot.id==1
        return (length_m=shoot.length_ref,radius_m=shoot.radius_ref*sqrt(stem_ratio))
    end
    axial_ratio=stem_ratio/axial_fraction
    (length_m=(shoot.length_ref*axial_fraction)*min(axial_ratio,1.),
        radius_m=shoot.radius_ref*sqrt(max(1.,axial_ratio)))
end

"""Current paid geometry, supporting each shoot's own node count and profile.

Length grows with accepted structural C until the source-labelled target;
subsequent accepted C increases radius as in P074. Initial NSC is never turned
into geometry, and this adapter spends no additional carbon.
"""
function sizes_phase1(plant,meta,shoots,cfg,day)
    by=Dict(o.id=>o for o in plant.state.organs)
    axial_fraction=get(get(cfg,"phase1_architecture",Dict()),"new_shoot_axial_fraction",1.)
    axes=NamedTuple[]
    for sh in sort(collect(values(shoots));by=x->x.id)
        dimensions=shoot_dimensions(sh,by[sh.stem_id].structural_c_g,axial_fraction)
        weights=hasproperty(sh,:internode_weights) ? sh.internode_weights :
            sh.parent_id==0 ? ones(sh.node_count) : B.AnnualGeometry.LEGACY_WEIGHTS
        length(weights)==sh.node_count || throw(ArgumentError("missing explicit internode profile"))
        push!(axes,(id=sh.id,parent_id=sh.parent_id,node_rank=sh.node_rank,length_m=dimensions.length_m,
            radius_m=dimensions.radius_m,polar_deg=sh.polar_deg,azimuth_deg=sh.azimuth_deg,
            node_count=sh.node_count,internode_weights=weights))
    end
    leaves=[(id=o.id,shoot_id=meta[o.id].shoot_id,node_rank=meta[o.id].node_rank,
        area_m2=o.area_m2,capacity=o.capacity,age_days=Float64(day-meta[o.id].born_day),
        born_on=string(Date(cfg["scope"]["start_date"])+Day(meta[o.id].born_day)),
        season=hasproperty(meta[o.id],:season) ? string(meta[o.id].season) :
            meta[o.id].born_day<0 ? "initial_proxy" : "new_flush")
        for o in plant.state.organs if o.kind==:leaf]
    leaf_shape=B.AnnualGeometry.blade_shape(get(get(cfg,"phase1_architecture",Dict()),"curved_leaves",nothing))
    B.AnnualGeometry.build_connected_geometry(axes,leaves;leaf_shape,
        rootstock_radius_m=.006sqrt(by[3].structural_c_g/meta[3].initial_B))
end

"""Create a seasonal shoot using the existing finite-carbon birth transaction.

The target stem C is rescaled with length and radius from the INITIAL reference
axis, never the current growing donor. New leaf counts change birth costs.
The caller supplies the parent-relative insertion angle and azimuth.
Failed carbon payment leaves both state and geometry metadata unchanged.
"""
function create_shoot_phase1(plant,meta,shoots,cfg,base,bk,leaf_ref,day,sid,parent,rank,polar,azimuth;
        settings=B.SETTINGS,start_hour::Int=0)
    0<=start_hour<=23 || throw(ArgumentError("start hour must be in 0:23"))
    expected_time_h=day==0 ? 0 : 24day-start_hour
    day isa Integer && day>=0 && isapprox(plant.state.time_h,expected_time_h;atol=1e-8,rtol=0.) ||
        throw(ArgumentError("birth day must match the accepted state boundary"))
    sid isa Integer && sid>1 && !haskey(shoots,sid) || throw(ArgumentError("unused positive shoot ID required"))
    haskey(shoots,parent) && rank isa Integer && 1<=rank<=shoots[parent].node_count ||
        throw(ArgumentError("parent and attachment node must exist"))
    all(isfinite,(polar,azimuth)) && 0<=polar<=180 || throw(ArgumentError("explicit valid parent-relative angles required"))
    ref=seasonal_reference(Date(cfg["scope"]["start_date"])+Day(day),cfg)
    target_leaf=cfg["new_leaf_geometry"]["leaf_area_m2"]*leaf_ref
    radius=Float64(cfg["new_leaf_geometry"]["radius_m"])
    isfinite(radius) && radius>0 || throw(ArgumentError("positive inherited radius required"))
    initial=shoots[1]
    target_stem=meta[initial.stem_id].initial_B*(ref.length_m/initial.length_ref)*(radius/initial.radius_ref)^2
    seed=Float64(settings["birth_seed_fraction"])
    isfinite(seed) && 0<seed<=1 || throw(ArgumentError("birth seed fraction must lie in (0,1]"))
    stem_id=100+sid;new=B.VegetativeOrgan[];prov=B.OrganProvenance[];newmeta=Dict{Int,Any}()
    for (id,kind,rank_local,target,parent_id) in
        [(stem_id,:stem,0,target_stem,shoots[parent].stem_id);
         [(10000+100sid+i,:leaf,i,target_leaf,stem_id) for i in 1:ref.node_count]]
        haskey(meta,id) && throw(ArgumentError("new organ ID collides with historical metadata"))
        structure=target*seed;old=base[kind];scale=structure/old.structural_c_g
        sugar=structure*old.sugar_c_g/old.structural_c_g
        starch=structure*old.starch_c_g/old.structural_c_g
        push!(new,B.VegetativeOrgan(id=id,kind=kind,hydraulic_node=2,structural_c_g=structure,
            sugar_c_g=sugar,starch_c_g=starch,effective_water_g=old.effective_water_g*scale,
            area_m2=kind==:leaf ? structure/leaf_ref : 0.,capacity=kind==:leaf ? 1. : 0.))
        push!(prov,B.OrganProvenance(organ_id=id,lineage=:scion,parent_id=parent_id,
            established_at_h=plant.state.time_h,age_at_planting_days=nothing,
            age_origin="Phase1 paid seasonal shoot birth at accepted simulation boundary",
            evidence=ref.source*"; seasonal means are borrowed; integer nodes/taper/radius and carbon-volume mapping are explicit prototype choices"))
        newmeta[id]=(label=kind==:leaf ? "new_leaf" : "new_shoot",born_day=day,shoot_id=sid,
            node_rank=rank_local,initial_B=structure,target_B=target,
            carbon_fraction=kind==:leaf ? meta[10001].carbon_fraction : meta[initial.stem_id].carbon_fraction,
            kind=kind,season=ref.season)
    end
    ks=copy(plant.parameters.organ_kinetics)
    for o in new;ks[o.id]=B.kinetics(bk[o.kind],o.structural_c_g/base[o.kind].structural_c_g);end
    p=B.parameters(plant.parameters,ks)
    resp=sum(o.structural_c_g*bk[o.kind].growth_respiration_per_structural_c for o in new)
    r=B.commit_organ_birth(plant;donor_id=settings["birth_donor_id"],new_organs=new,new_provenance=prov,parameters=p,
        growth_respiration_c_g=resp,event_id="phase1_shoot_$sid")
    row=(day=day,time_h=plant.state.time_h,shoot_id=sid,parent_shoot_id=parent,node_rank=rank,
        season=string(ref.season),target_length_m=ref.length_m,reported_mean_nodes=ref.reported_mean_nodes,
        realized_nodes=ref.node_count,target_stem_c_g=target_stem,polar_deg=Float64(polar),azimuth_deg=Float64(azimuth),
        accepted=r.committed,donor_id=settings["birth_donor_id"],requested_carbon_c_g=r.requested_carbon_c_g,
        paid_soluble_c_g=r.committed ? r.ledger.paid_soluble_c_g : 0.,
        retained_structural_c_g=r.committed ? r.ledger.retained_structural_c_g : 0.,
        retained_soluble_c_g=r.committed ? r.ledger.retained_soluble_c_g : 0.,
        retained_starch_c_g=r.committed ? r.ledger.retained_starch_c_g : 0.,
        growth_respiration_c_g=r.committed ? resp : 0.,carbon_residual_g=r.committed ? r.ledger.carbon_residual_g : 0.)
    if r.committed
        merge!(meta,newmeta)
        shoots[sid]=(id=sid,parent_id=parent,node_rank=rank,stem_id=stem_id,born_day=day,
            target_B=target_stem,length_ref=ref.length_m,radius_ref=radius,
            polar_deg=Float64(polar),azimuth_deg=Float64(azimuth),node_count=ref.node_count,
            internode_weights=ref.internode_weights,season=ref.season,
            reported_mean_nodes=ref.reported_mean_nodes,source=ref.source)
    end
    r.state,row
end

"""P062 successor policy with ranks relative to the parent's ACTUAL node count.

The caller schedules each parent opportunity, applies the existing no-retry
policy, and samples insertion angles when it assigns shoot IDs.
"""
function successor_requests(shoot,date::Date,start::Date,cfg)
    br=cfg["branching"]
    refs=get(cfg,"phase1_architecture",reference_config())
    result=[(parent=shoot.id,rank=shoot.node_count,
        azimuth=Float64(refs["renewal_azimuth_deg"]))]
    if year(date)>year(start+Day(shoot.born_day))
        shoot.node_count>=2 || throw(ArgumentError("lateral successor requires two nodes"))
        push!(result,(parent=shoot.id,rank=shoot.node_count-1,
            azimuth=Float64(br["extra_azimuth_deg"])))
    end
    result
end

"""MultiYearSupport synchronization with seasonal paid geometry.

Preserves its exact-once leaf-litter accounting and leafless-network behavior.
Fruit states pass through unchanged; real fruit water is not confused with
vegetative effective concentration volumes.
"""
function synchronize_phase1(plant,meta,shoots,cfg,day,leaf_ref,base,bk,schedule;start_hour::Int=0)
    day isa Integer && day>=0 || throw(ArgumentError("nonnegative integer simulation day required"))
    0<=start_hour<=23 || throw(ArgumentError("start hour must be in 0:23"))
    expected_time_h=day==0 ? 0 : 24day-start_hour
    isapprox(plant.state.time_h,expected_time_h;atol=1e-8,rtol=0.) ||
        throw(ArgumentError("synchronization day must match accepted functional time"))
    alive=plant;litter=0.;removals=NamedTuple[]
    drop=[o.id for o in alive.state.organs if o.kind==:leaf &&
        B.leaf_status(schedule,day-meta[o.id].born_day).status==:abscised]
    if !isempty(drop)
        before=Dict(o.id=>o for o in alive.state.organs)
        removal=B.commit_organ_removal(alive;leaf_ids=drop,event_id="phase1_litter_day_$day")
        alive=removal.state;litter=removal.ledger.litter_c_g
        for id in sort(drop)
            o=before[id]
            push!(removals,(day=Int(day),date=string(Date(cfg["scope"]["start_date"])+Day(day)),
                time_h=plant.state.time_h,id=id,age_days=day-meta[id].born_day,
                structural_c_g=o.structural_c_g,sugar_c_g=o.sugar_c_g,
                starch_c_g=o.starch_c_g,litter_c_g=o.structural_c_g+o.sugar_c_g+o.starch_c_g))
        end
        isapprox(sum(r.litter_c_g for r in removals),litter;atol=1e-10,rtol=1e-12) ||
            error("per-leaf litter rows do not equal the committed removal ledger")
    end
    organs=B.VegetativeOrgan[];ks=Dict{Int,B.OrganKinetics}()
    for o in alive.state.organs
        scale=o.structural_c_g/base[o.kind].structural_c_g
        if o.kind==:leaf
            age=day-meta[o.id].born_day
            loss=clamp((age-schedule.senescence_start_days)/
                (schedule.abscission_days-schedule.senescence_start_days),0.,1.)
            push!(organs,B.replace_organ(o;A=o.structural_c_g/leaf_ref,capacity=1-loss,
                W=base[o.kind].effective_water_g*scale))
        else
            push!(organs,B.replace_organ(o;W=base[o.kind].effective_water_g*scale))
        end
        ks[o.id]=B.kinetics(bk[o.kind],scale)
    end
    s=B.PlantState(alive.state.time_h,organs,alive.state.fruits)
    p=B.parameters(alive.parameters,ks)
    alive=B.update_planting_state(alive,s,p)
    g=sizes_phase1(alive,meta,shoots,cfg,day)
    area=sum((o.area_m2 for o in organs if o.kind==:leaf);init=0.)
    net=if area>0.
        K=500area/.06
        height=sum(l.area_m2*l.centre[3] for l in g.leaves)/area
        B.HydraulicNetwork([0,1],[0.,height],[0.,K],K)
    else
        isempty(g.leaves) && isnothing(g.mesh) || error("zero leaf area has a nonempty optical scene")
        p.network
    end
    p=B.parameters(p,ks;network=net)
    (B.update_planting_state(alive,s,p),g,litter,removals)
end

end
