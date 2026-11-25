# P074: explicitly borrowed one-year nursery integration. No fitted coefficients.
using Dates, TOML, SHA
const ROOT=normpath(joinpath(@__DIR__, "../.."))
include(joinpath(ROOT, "src/components/FunctionalPlant/FunctionalPlant.jl"))
using .FunctionalPlant
include(joinpath(ROOT, "src/components/AnnualCycle/AnnualCycle.jl"))
using .AnnualCycle
include(joinpath(ROOT, "src/components/AnnualCycle/LeafProfiles.jl"))
using .LeafProfiles
include("geometry.jl")
using .AnnualGeometry
const J=LeafProfiles.LedgerJSON
const C=FunctionalPlant.Citrus
const SETTINGS=TOML.parsefile(joinpath(@__DIR__, "../../config/nursery.toml"))
digest(p)=bytes2hex(sha256(read(p)))
plain(r::NamedTuple)=Dict(string(k)=>plain(v) for (k,v) in pairs(r))
plain(r::AbstractVector)=plain.(r)
plain(r::Symbol)=string(r)
plain(r::Date)=string(r)
plain(r)=r
function csv(path,rows)
    isempty(rows) && return
    names=collect(keys(first(rows)))
    esc(x)="\""*replace(string(x),"\""=>"\"\"")*"\""
    open(path,"w") do io
        println(io,join(string.(names),','))
        for r in rows;println(io,join((esc(r[k]) for k in names),','));end
    end
end
replace_organ(o;B=o.structural_c_g,S=o.sugar_c_g,T=o.starch_c_g,W=o.effective_water_g,A=o.area_m2,capacity=o.capacity)=
    VegetativeOrgan(id=o.id,kind=o.kind,hydraulic_node=o.hydraulic_node,
        structural_c_g=B,sugar_c_g=S,starch_c_g=T,effective_water_g=W,area_m2=A,capacity=capacity)
function kinetics(k,scale;potential=0.)
    OrganKinetics(sugar_target_per_structural_c=k.sugar_target_per_structural_c,
        storage_per_h=k.storage_per_h,mobilization_per_h=k.mobilization_per_h,
        exchange_g_water_h=k.exchange_g_water_h*scale,maintenance_per_h=k.maintenance_per_h,
        maintenance_q10=k.maintenance_q10,maintenance_reference_C=k.maintenance_reference_C,
        potential_growth_c_g_h=potential,growth_respiration_per_structural_c=k.growth_respiration_per_structural_c)
end
function parameters(p,ks;network=p.network)
    FunctionalParameters(network=network,leaf_parameters=p.leaf_parameters,organ_kinetics=ks,
        fruit_carbon_fraction=p.fruit_carbon_fraction,
        phloem_bracket_sugar_g_g_water=p.phloem_bracket_sugar_g_g_water,root_scan_points=p.root_scan_points)
end
function provenance(id,kind,parent;birth=nothing,age=nothing)
    OrganProvenance(organ_id=id,lineage=kind,parent_id=parent,established_at_h=birth,
        age_at_planting_days=age,age_origin="P074 explicit integrated nursery proxy",
        evidence="Source tissue totals retained; anatomical mapping/initial age explicitly borrowed for P074")
end

function initialize(cfg)
    src=load_scenario(joinpath(ROOT, "config/functional.toml");accept_assumptions=true)
    base=Dict(k=>only(filter(o->o.kind==k,src.state.organs)) for k in (:stem,:root))
    base[:leaf]=first(filter(o->o.kind==:leaf,src.state.organs))
    bk=Dict(k=>src.parameters.organ_kinetics[o.id] for (k,o) in base)
    inv=J.parsefile(joinpath(ROOT,cfg["initial_inventory"]))
    partitions=Dict(x["source_tissue"]=>x for x in inv["partitions"])
    oldarea=cfg["initial_geometry"]["leaf_area_m2"]
    leaf_ref=partitions["old_leaf"]["residual_structural_carbon_g"]/(25oldarea)
    organs=VegetativeOrgan[];records=OrganProvenance[];meta=Dict{Int,Any}();ks=Dict{Int,OrganKinetics}()
    for (id,label,kind,node,lineage,parent) in
        [(1,"roots",:root,1,:rootstock,nothing),(2,"root_crown",:stem,1,:rootstock,1),
         (3,"trunk",:stem,2,:scion,2),(4,"old_stem",:stem,2,:scion,3)]
        x=partitions[label];B=x["residual_structural_carbon_g"];scale=B/base[kind].structural_c_g
        push!(organs,VegetativeOrgan(id=id,kind=kind,hydraulic_node=node,structural_c_g=B,
            sugar_c_g=x["sugar_carbon_g"],starch_c_g=x["starch_carbon_g"],
            effective_water_g=base[kind].effective_water_g*scale,area_m2=0.,capacity=0.))
        push!(records,provenance(id,lineage,parent));ks[id]=kinetics(bk[kind],scale)
        meta[id]=(label=label,born_day=-35,shoot_id=id==4 ? 1 : 0,node_rank=0,
            initial_B=B,target_B=B,carbon_fraction=x["residual_carbon_fraction"],kind=kind)
    end
    x=partitions["old_leaf"]
    for i in 1:25
        id=10000+i;B=x["residual_structural_carbon_g"]/25;scale=B/base[:leaf].structural_c_g
        push!(organs,VegetativeOrgan(id=id,kind=:leaf,hydraulic_node=2,structural_c_g=B,
            sugar_c_g=x["sugar_carbon_g"]/25,starch_c_g=x["starch_carbon_g"]/25,
            effective_water_g=base[:leaf].effective_water_g*scale,area_m2=oldarea,capacity=1.))
        push!(records,provenance(id,:scion,4;age=Float64(SETTINGS["initial_leaf_age_days"])));ks[id]=kinetics(bk[:leaf],scale)
        meta[id]=(label="initial_leaf",born_day=-SETTINGS["initial_leaf_age_days"],shoot_id=1,node_rank=i,
            initial_B=B,target_B=B,carbon_fraction=x["residual_carbon_fraction"],kind=:leaf)
    end
    # Reuse the adult's explicitly effective area scaling; not measured seedling K.
    K=src.parameters.network.root_k_g_h_mpa*(25oldarea/.06)
    net=HydraulicNetwork([0,1],[0.,.3375],[0.,K],K)
    p=parameters(src.parameters,ks;network=net)
    state=PlantState(0.,organs,FruitUnit[])
    origin=PlantingOrigin(planted_at=DateTime(cfg["scope"]["start_date"]),grafted_at=nothing,
        graft_status=:healed,rootstock_label="Poncirus trifoliata",scion_label="Miyagawa-wase",
        rootstock_age_days=nothing,scion_age_days=nothing,graft_age_days=nothing,
        age_note="76g one-year nursery size proxy; initial leaf age35d is an explicit P074 scenario")
    plant=initialize_planting(origin,state,p,records)
    @assert isapprox(carbon_stock(state,p),inv["totals"]["total_carbon_g"];atol=1e-12)
    shoots=Dict{Int,Any}(1=>(id=1,parent_id=0,node_rank=0,stem_id=4,born_day=-35,
        target_B=meta[4].initial_B,length_ref=.475,radius_ref=.003,polar_deg=0.,azimuth_deg=0.,node_count=25))
    (;plant,meta,shoots,base,bk,leaf_ref,inventory=inv)
end

function sizes(plant,meta,shoots,cfg,day)
    by=Dict(o.id=>o for o in plant.state.organs)
    axes=NamedTuple[]
    for sh in sort(collect(values(shoots));by=x->x.id)
        ratio=by[sh.stem_id].structural_c_g/sh.target_B
        length=sh.id==1 ? sh.length_ref : sh.length_ref*min(ratio,1.)
        radius=sh.radius_ref*sqrt(sh.id==1 ? ratio : max(1.,ratio))
        push!(axes,(id=sh.id,parent_id=sh.parent_id,node_rank=sh.node_rank,length_m=length,
            radius_m=radius,polar_deg=sh.polar_deg,azimuth_deg=sh.azimuth_deg,node_count=sh.node_count))
    end
    leaves=[(id=o.id,shoot_id=meta[o.id].shoot_id,node_rank=meta[o.id].node_rank,
        area_m2=o.area_m2,capacity=o.capacity,age_days=Float64(day-meta[o.id].born_day),
        born_on=string(Date(cfg["scope"]["start_date"])+Day(meta[o.id].born_day)),
        season=meta[o.id].born_day<0 ? "initial_proxy" : "new_flush") for o in plant.state.organs if o.kind==:leaf]
    AnnualGeometry.build_connected_geometry(axes,leaves;
        rootstock_radius_m=.006sqrt(by[3].structural_c_g/meta[3].initial_B))
end

function synchronize(plant,meta,shoots,cfg,day,leaf_ref,base,bk,schedule)
    # Paid area once; leaf_status.capacity includes area, so use only its loss
    # factor here. No second area-development multiplier in per-area biochemistry.
    alive=plant; litter=0.
    drop=[o.id for o in alive.state.organs if o.kind==:leaf &&
        leaf_status(schedule,day-meta[o.id].born_day).status==:abscised]
    if !isempty(drop)
        removal=commit_organ_removal(alive;leaf_ids=drop,event_id="litter_day_$day")
        alive=removal.state;litter=removal.ledger.litter_c_g
    end
    organs=VegetativeOrgan[];ks=Dict{Int,OrganKinetics}()
    for o in alive.state.organs
        scale=o.structural_c_g/base[o.kind].structural_c_g
        if o.kind==:leaf
            age=day-meta[o.id].born_day
            loss=clamp((age-schedule.senescence_start_days)/(schedule.abscission_days-schedule.senescence_start_days),0.,1.)
            push!(organs,replace_organ(o;A=o.structural_c_g/leaf_ref,capacity=1-loss,
                W=base[o.kind].effective_water_g*scale))
        else
            push!(organs,replace_organ(o;W=base[o.kind].effective_water_g*scale))
        end
        ks[o.id]=kinetics(bk[o.kind],scale)
    end
    s=PlantState(alive.state.time_h,organs,alive.state.fruits)
    p=parameters(alive.parameters,ks)
    alive=update_planting_state(alive,s,p)
    g=sizes(alive,meta,shoots,cfg,day)
    area=sum(o.area_m2 for o in organs if o.kind==:leaf)
    K=500area/.06
    height=sum(l.area_m2*l.centre[3] for l in g.leaves)/area
    net=HydraulicNetwork([0,1],[0.,height],[0.,K],K)
    p=parameters(p,ks;network=net)
    update_planting_state(alive,s,p),g,litter
end

function demand_parameters(plant,meta,base,bk,date,Tmean,day,hour,activity_cfg; leaf_window=nothing)
    ks=Dict{Int,OrganKinetics}()
    for o in plant.state.organs
        m=meta[o.id];age=(24day+hour+1)/24-m.born_day
        scale=o.structural_c_g/base[o.kind].structural_c_g
        if o.kind==:leaf && !isnothing(leaf_window)
            potential=0.
            if m.born_day>=0
                origin=leaf_window.shoots[m.shoot_id].leaf_gdd_origin
                before=leaf_window.start_gdd-origin
                if before<leaf_window.duration && leaf_window.increment>0
                    fraction=clamp((before+leaf_window.increment)/leaf_window.duration,0.,1.)
                    ceiling=m.initial_B+(m.target_B-m.initial_B)*fraction
                    potential=max(0.,ceiling-o.structural_c_g)
                end
            end
        elseif m.born_day>=0 && o.structural_c_g<m.target_B
            target=m.target_B*clamp(max(1.,age)/35,0.,1.)
            potential=max(0.,target-o.structural_c_g) # deficit to next hourly target
        elseif o.kind==:leaf
            potential=0. # expanded area stays fixed; NSC remains independently dynamic
        else
            a=activity_cfg[o.kind==:root ? "root_activity_window" : "stem_activity_window"]
            active=(a[1],a[2])<=(month(date),Dates.day(date))<=(a[3],a[4]) && Tmean>=activity_cfg["minimum_activity_temperature_C"]
            potential=active ? bk[o.kind].potential_growth_c_g_h*scale : 0.
        end
        ks[o.id]=kinetics(bk[o.kind],scale;potential=potential)
    end
    parameters(plant.parameters,ks)
end

function create_shoot(plant,meta,shoots,cfg,base,bk,leaf_ref,day,sid,parent,rank,polar,azimuth)
    target_leaf=cfg["new_leaf_geometry"]["leaf_area_m2"]*leaf_ref
    # Effective volume reference derived from the conserved initial branch C.
    target_stem=meta[4].initial_B*(.195/.475)*(.0008/.003)^2
    stem_id=100+sid;new=VegetativeOrgan[];prov=OrganProvenance[];newmeta=Dict{Int,Any}()
    for (id,kind,rank_local,target,parent_id) in
        [(stem_id,:stem,0,target_stem,shoots[parent].stem_id);
         [(10000+100sid+i,:leaf,i,target_leaf,stem_id) for i in 1:11]]
        B=target*SETTINGS["birth_seed_fraction"];old=base[kind];scale=B/old.structural_c_g
        S=B*old.sugar_c_g/old.structural_c_g;T=B*old.starch_c_g/old.structural_c_g
        push!(new,VegetativeOrgan(id=id,kind=kind,hydraulic_node=2,structural_c_g=B,
            sugar_c_g=S,starch_c_g=T,effective_water_g=old.effective_water_g*scale,
            area_m2=kind==:leaf ? B/leaf_ref : 0.,capacity=kind==:leaf ? 1. : 0.))
        push!(prov,provenance(id,:scion,parent_id;birth=plant.state.time_h))
        newmeta[id]=(label=kind==:leaf ? "new_leaf" : "new_shoot",born_day=day,shoot_id=sid,
            node_rank=rank_local,initial_B=B,target_B=target,
            carbon_fraction=kind==:leaf ? meta[10001].carbon_fraction : meta[4].carbon_fraction,kind=kind)
    end
    ks=copy(plant.parameters.organ_kinetics)
    for o in new;ks[o.id]=kinetics(bk[o.kind],o.structural_c_g/base[o.kind].structural_c_g);end
    p=parameters(plant.parameters,ks)
    resp=sum(o.structural_c_g*bk[o.kind].growth_respiration_per_structural_c for o in new)
    r=commit_organ_birth(plant;donor_id=SETTINGS["birth_donor_id"],new_organs=new,new_provenance=prov,parameters=p,
        growth_respiration_c_g=resp,event_id="shoot_$sid")
    row=(day=day,time_h=plant.state.time_h,shoot_id=sid,parent_shoot_id=parent,node_rank=rank,
        accepted=r.committed,donor_id=SETTINGS["birth_donor_id"],requested_carbon_c_g=r.requested_carbon_c_g,
        paid_soluble_c_g=r.committed ? r.ledger.paid_soluble_c_g : 0.,
        retained_structural_c_g=r.committed ? r.ledger.retained_structural_c_g : 0.,
        retained_soluble_c_g=r.committed ? r.ledger.retained_soluble_c_g : 0.,
        retained_starch_c_g=r.committed ? r.ledger.retained_starch_c_g : 0.,
        growth_respiration_c_g=r.committed ? resp : 0.,
        carbon_residual_g=r.committed ? r.ledger.carbon_residual_g : 0.)
    if r.committed
        merge!(meta,newmeta)
        shoots[sid]=(id=sid,parent_id=parent,node_rank=rank,stem_id=stem_id,born_day=day,
            target_B=target_stem,length_ref=.195,radius_ref=.0008,polar_deg=polar,azimuth_deg=azimuth,node_count=11)
    end
    r.state,row
end

function trace_day(g,optics,nrays,day;parallel_bands=false)
    anchors=Dict{Int,Dict{Int,Float64}}();budgets=NamedTuple[]
    for hour in (9,12,15)
        phase=pi*(hour-6)/12;incident=SETTINGS["environment"]["peak_horizontal_ppfd"]*sin(phase)
        bands=[C.SpectralPARBand(id=Symbol(b["id"]),wavelength_min_nm=b["lower_nm"],wavelength_max_nm=b["upper_nm"],
            beams=[C.PARBeam(kind=:direct,direction=(-cos(phase),0.,-sin(phase)),horizontal_ppfd=incident/30,nrays=nrays)],
            optics=Dict((:leaf,l.id)=>C.PAROptics(reflectance=b["reflectance"],transmittance=b["transmittance"],scattering=:lambertian) for l in g.leaves),
            provenance="P074 reuses P025/P048 30-band optics and direct 06-18 synthetic solar path") for b in optics["bands"]]
        r=C.raytrace_spectral_par(g.mesh,bands;seed=20261114+hour,maxiter=16,pkill=.2,parallel_bands)
        anchors[hour]=Dict(id=>r.absorbed_ppfd[i]/incident for (i,id) in enumerate(r.leaf_ids))
        for b in r.bands
            push!(budgets,(day=day,hour=hour,band=string(b.id),input_sha256=b.result.metadata.input_sha256,
                emitted_umol_s=sum(x.emitted_umol_s for x in b.result.source_metadata),
                absorbed_umol_s=sum(b.result.absorbed_umol_s)))
        end
    end
    anchors,budgets
end
function hour_light(anchors,hour,ids)
    !(6<hour<18) && return Dict(id=>0. for id in ids)
    lo=hour<=9 ? 9 : hour<=12 ? 9 : hour<=15 ? 12 : 15
    hi=hour<=9 ? 9 : hour<=12 ? 12 : 15
    f=lo==hi ? 0. : (hour-lo)/(hi-lo)
    incident=SETTINGS["environment"]["peak_horizontal_ppfd"]*sin(pi*(hour-6)/12)
    Dict(id=>incident*((1-f)*anchors[lo][id]+f*anchors[hi][id]) for id in ids)
end

function summary(plant,meta,date,day,Tmean,flux,birthresp,litter,g,initialC,cumulative)
    s=plant.state
    B=sum(o.structural_c_g for o in s.organs);S=sum(o.sugar_c_g for o in s.organs);T=sum(o.starch_c_g for o in s.organs)
    dry=sum(o.structural_c_g/meta[o.id].carbon_fraction+o.sugar_c_g/.4+o.starch_c_g/(4/9) for o in s.organs)
    total=carbon_stock(s,plant.parameters)
    (date=string(date),day=day,time_h=s.time_h,total_c_g=total,total_dry_mass_g=dry,
        leaf_c_g=sum((o.structural_c_g+o.sugar_c_g+o.starch_c_g for o in s.organs if o.kind==:leaf);init=0.),
        stem_c_g=sum((o.structural_c_g+o.sugar_c_g+o.starch_c_g for o in s.organs if o.kind==:stem);init=0.),
        root_c_g=sum((o.structural_c_g+o.sugar_c_g+o.starch_c_g for o in s.organs if o.kind==:root);init=0.),
        structural_c_g=B,sugar_c_g=S,starch_c_g=T,leaf_area_m2=g.total_leaf_area_m2,
        leaf_count=count(o->o.kind==:leaf,s.organs),shoot_count=length(g.axes)-1,fruit_count=0,
        temperature_mean_C=Tmean,gross_c_g=flux[:gross_assimilation_c_g],respiration_c_g=flux[:respiration_c_g],
        birth_respiration_c_g=birthresp,litter_c_g=litter,root_uptake_g=flux[:root_uptake_g],
        leaf_transpiration_g=flux[:leaf_transpiration_g],
        carbon_residual_g=total-initialC-cumulative[:gross_assimilation_c_g]+cumulative[:respiration_c_g]+cumulative[:birth_respiration_c_g]+cumulative[:litter_c_g],
        water_residual_g=cumulative[:root_uptake_g]-cumulative[:leaf_transpiration_g],
        attachment_residual_m=g.attachment_residual_m)
end

function run_year(out;days=365,nrays=2000)
    started=time()
    ispath(out) && error("use a new output directory; historical runs are immutable")
    1<=days<=365 || error("this P074 runner covers the first fruit-free year only")
    nrays>0 || error("positive ray budget required")
    mkpath(out)
    cfg=J.parsefile(joinpath(ROOT, "config/structure.json"))
    x=initialize(cfg);plant=x.plant;meta=x.meta;shoots=x.shoots
    start=Date(cfg["scope"]["start_date"])
    profile=load_assumed_leaf_profile(joinpath(ROOT, "config/leaf_profile.toml");
        authority_path=joinpath(ROOT, "config/parameters.toml"),
        ledger_path=joinpath(ROOT, "evidence/parameter_ledger.json"),
        expansion_days=35.,expansion_provenance="P074 retains35-day legacy linear target")
    schedule=profile.schedules[:spring]
    ac=TOML.parsefile(joinpath(ROOT, "config/phenology.toml"))["development"]
    optical_path=joinpath(ROOT, "config/optics/spectral_inputs.toml")
    rawopt=TOML.parsefile(optical_path);optics=only(filter(o->o["id"]=="joint_high_reading_endpoints",rawopt["cases"]))
    @assert rawopt["source_csv_sha256"]==digest(joinpath(dirname(optical_path),"digitization/band_representatives_10nm.csv"))
    firstclock=ThermalClock(ThermalIntervalRule(base_C=7.6,threshold=109.,provenance="P060 existing first spring proxy");origin=start,initial_gdd=0.)
    recurrence=ThermalIntervalRule(base_C=9.,threshold=833.33,provenance="P061 transferred citrus GDD")
    clocks=Dict{Int,ThermalClock}();done=Set{Int}();firstdone=false;nextsid=2
    hourly=NamedTuple[];daily=NamedTuple[];pools=NamedTuple[];births=NamedTuple[];radiation=NamedTuple[];frames=Any[]
    keys_flux=(:gross_assimilation_c_g,:respiration_c_g,:root_uptake_g,:leaf_transpiration_g)
    cumulative=Dict(k=>0. for k in (keys_flux...,:birth_respiration_c_g,:litter_c_g))
    initialC=carbon_stock(plant.state,plant.parameters);steps=0;rejected=0;maxcr=0.;maxwr=0.;coldhours=0
    trace_cache=Dict{String,Any}();executed_band_traces=0
    function record(day,date,Tmean,flux,birthresp,litter,g)
        row=summary(plant,meta,date,day,Tmean,flux,birthresp,litter,g,initialC,cumulative)
        push!(daily,row);frame=geometry_frame(g;date=date,time_h=plant.state.time_h);frame["summary"]=plain(row);push!(frames,frame)
        for o in plant.state.organs
            push!(pools,(day=day,date=string(date),time_h=plant.state.time_h,id=o.id,kind=string(o.kind),label=meta[o.id].label,
                structural_c_g=o.structural_c_g,sugar_c_g=o.sugar_c_g,starch_c_g=o.starch_c_g,
                area_m2=o.area_m2,capacity=o.capacity,age_days=day-meta[o.id].born_day,
                effective_water_g=o.effective_water_g,carbon_fraction=meta[o.id].carbon_fraction))
        end
    end
    plant,g,_=synchronize(plant,meta,shoots,cfg,0,x.leaf_ref,x.base,x.bk,schedule)
    record(0,start,15+10sin(2pi*(dayofyear(start)-105)/365.2425),Dict(k=>0. for k in keys_flux),0.,0.,g)
    try
        for day in 0:days-1
            date=start+Day(day);w=cfg["weather"]
            Tmean=w["mean_C"]+w["amplitude_C"]*sin(2pi*(dayofyear(date)-w["phase_doy"])/w["period_days"])
            requests=NamedTuple[]
            if !firstdone
                advance_thermal!(firstclock,date,Tmean)
                if thermal_ready(firstclock)
                    firstdone=true
                    for (rank,azi) in zip((23,24,25),(0.,120.,240.))
                        push!(requests,(parent=1,rank=rank,polar=60.,azimuth=azi))
                    end
                end
            end
            for (id,clock) in sort(collect(clocks);by=first)
                (id in done || day<=shoots[id].born_day) && continue
                advance_thermal!(clock,date,Tmean)
                if thermal_ready(clock)
                    push!(done,id);push!(requests,(parent=id,rank=11,polar=0.,azimuth=0.))
                end
            end
            birthresp=0.
            for req in requests
                plant,event=create_shoot(plant,meta,shoots,cfg,x.base,x.bk,x.leaf_ref,day,nextsid,req.parent,req.rank,req.polar,req.azimuth)
                push!(births,event);birthresp+=event.growth_respiration_c_g
                if event.accepted;clocks[nextsid]=ThermalClock(recurrence;origin=date+Day(1),initial_gdd=0.);end
                nextsid+=1
            end
            plant,g,litter=synchronize(plant,meta,shoots,cfg,day,x.leaf_ref,x.base,x.bk,schedule)
            # Exact reuse only: age/capacity and wood radius do not affect this
            # leaf-only mesh. Every changed leaf mesh receives actual new rays.
            mesh_key=bytes2hex(sha256(string([(l.id,l.centre,l.major,l.minor) for l in g.leaves],optics,nrays)))
            executed=!haskey(trace_cache,mesh_key)
            if executed
                aa,bb=trace_day(g,optics,nrays,day)
                trace_cache[mesh_key]=(anchors=aa,budgets=bb,source_day=day)
                executed_band_traces+=length(bb)
            end
            traced=trace_cache[mesh_key];anchors=traced.anchors
            append!(radiation,[merge(b,(day=day,source_day=traced.source_day,
                ray_executed=executed,mesh_sha256=mesh_key)) for b in traced.budgets])
            # One daily geometry/light refresh, exactly as the previous adult loop.
            flux=Dict(k=>0. for k in keys_flux)
            for hour in 0:23
                env=SETTINGS["environment"]
                t=Tmean+env["diurnal_temperature_amplitude_C"]*sin(2pi*(hour-6)/24);daylight=max(0.,sin(pi*(hour-6)/12))
                rh=env["relative_humidity_max"]-(env["relative_humidity_max"]-env["relative_humidity_min"])*daylight
                vpd=.6108exp(17.27t/(t+237.3))*(1-rh)
                coldhours+=Int(t<9.85)
                light=hour_light(anchors,hour,[o.id for o in plant.state.organs if o.kind==:leaf])
                f=FunctionalForcing(temperature_C=t,ambient_rh=rh,vpd_kpa=vpd,co2_ppm=env["co2_ppm"],
                    pressure_kpa=env["pressure_kpa"],soil_psi_mpa=env["soil_psi_mpa"],absorbed_ppfd=light,
                    allow_temperature_extrapolation=env["temperature_extrapolation"])
                p=demand_parameters(plant,meta,x.base,x.bk,date,Tmean,day,hour,ac)
                cache=prepare_leaf_exchange(plant.state,f,p.leaf_parameters)
                r=advance_interval(plant.state,f,p,1.;max_step_h=SETTINGS["numerics"]["max_step_h"],min_step_h=SETTINGS["numerics"]["min_step_h"],
                    transport=:effective_gradient,leaf_cache=cache)
                plant=update_planting_state(plant,r.state,p)
                for k in keys_flux;flux[k]+=getproperty(r.ledger,k);cumulative[k]+=getproperty(r.ledger,k);end
                steps+=r.steps;rejected+=r.rejected_steps;maxcr=max(maxcr,r.max_carbon_residual_g);maxwr=max(maxwr,r.max_water_residual_g)
                push!(hourly,(date=string(date),time_h=plant.state.time_h,temperature_C=t,
                    low_temperature_extrapolation=t<9.85,total_c_g=carbon_stock(plant.state,p),
                    phloem_sugar_g_g_water=r.evaluation.phloem_sugar_g_g_water,
                    gross_assimilation_c_g=r.ledger.gross_assimilation_c_g,respiration_c_g=r.ledger.respiration_c_g,
                    root_uptake_g=r.ledger.root_uptake_g,leaf_transpiration_g=r.ledger.leaf_transpiration_g,
                    carbon_residual_g=r.carbon_residual_g,water_residual_g=r.water_residual_g,
                    accepted_steps=r.steps,rejected_steps=r.rejected_steps))
            end
            cumulative[:birth_respiration_c_g]+=birthresp;cumulative[:litter_c_g]+=litter
            plant,g,end_litter=synchronize(plant,meta,shoots,cfg,day+1,x.leaf_ref,x.base,x.bk,schedule)
            cumulative[:litter_c_g]+=end_litter;litter+=end_litter
            record(day+1,date+Day(1),Tmean,flux,birthresp,litter,g)
            mod(day+1,14)==0 && (println("Accepted ",day+1,"/",days," days; leaves=",daily[end].leaf_count,
                " DW=",round(daily[end].total_dry_mass_g;digits=3)," g; C residual=",daily[end].carbon_residual_g);flush(stdout))
        end
    catch err
        open(joinpath(out,"failure.txt"),"w") do io;showerror(io,err,catch_backtrace());end
        csv(joinpath(out,"partial_hourly.csv"),hourly)
        rethrow()
    end
    csv(joinpath(out,"hourly_balance.csv"),hourly);csv(joinpath(out,"daily.csv"),daily)
    csv(joinpath(out,"organ_daily.csv"),pools);csv(joinpath(out,"birth_events.csv"),births);csv(joinpath(out,"radiation.csv"),radiation)
    payload=Dict("meta"=>Dict("status"=>"P074 BORROWED ANNUAL PROTOTYPE — NOT BIOLOGICALLY VALIDATED",
        "decision"=>"P074","start_date"=>string(start),"end_date"=>string(start+Day(days)),"days"=>days,
        "initial_dry_mass_g"=>76.,"initial_leaf_age_proxy_days"=>35,"leaf_lifespan_days"=>730,
        "fruit_status"=>"first modeled year fruit-free by P065","light"=>"30-band ray tracing of each changed leaf mesh; exact reuse for identical inputs; synthetic direct12h sky",
        "notes"=>["This fruit-free first-year prototype starts with a planted Miyagawa seedling at 76 g dry mass. Cultivar calibration and independent biological validation are pending.",
            "Borrowed assumptions cover growing degree days, branch counts, 35-day leaf expansion, 730-day leaf lifespan, and 35-day initial leaf age.",
            "Ray tracing runs when leaf geometry changes and reuses results only for identical optical inputs. Weather is synthetic with a fixed 12-hour day.",
            "The existing equations are extrapolated at low temperatures. Soil water is a prescribed boundary, and the water network uses two effective hydraulic nodes.",
            "New organs draw their carbon cost from trunk soluble sugar. If available carbon is insufficient, organ initiation is rejected without a retry.",
            "Protein, nitrogen, ABA, and endogenous flower-bud counts are outside the model scope."],
        "limits"=>"Existing proxy branch counts/sizes; cold extrapolation; effective two-node water network; no N/ABA/floral-number prediction"),
        "frames"=>frames,"daily"=>plain.(daily))
    open(joinpath(out,"annual_scene.json"),"w") do io;J.print(io,payload);end
    receipt=Dict("status"=>"COMPLETE_BORROWED_FIRST_YEAR_CARBON_WATER_STRUCTURE_PROTOTYPE",
        "decision"=>"P074","duration_days"=>days,"duration_h"=>plant.state.time_h,
        "initial_dry_mass_g"=>76.,"final_dry_mass_g"=>daily[end].total_dry_mass_g,
        "initial_c_g"=>initialC,"final_c_g"=>daily[end].total_c_g,"initial_leaf_count"=>25,
        "final_leaf_count"=>daily[end].leaf_count,"accepted_shoots"=>count(b->b.accepted,births),
        "rejected_shoots"=>count(b->!b.accepted,births),"fruit_count"=>0,"low_temperature_hours"=>coldhours,
        "global_carbon_residual_g"=>daily[end].carbon_residual_g,"global_water_residual_g"=>daily[end].water_residual_g,
        "max_step_carbon_residual_g"=>maxcr,"max_step_water_residual_g"=>maxwr,
        "max_attachment_residual_m"=>maximum(r.attachment_residual_m for r in daily),
        "actual_spectral_traces"=>executed_band_traces,"ray_anchor_evaluations"=>3days,
        "actual_ray_anchor_count"=>executed_band_traces÷30,"unique_optical_meshes"=>length(trace_cache),"nrays_per_band"=>nrays,
        "accepted_steps"=>steps,"rejected_steps"=>rejected,"cumulative_fluxes"=>Dict(string(k)=>v for (k,v) in cumulative),
        "julia_version"=>string(VERSION),"manifest_sha256"=>digest(joinpath(ROOT, "Manifest.toml")),
        "production_parameter_sha256"=>digest(joinpath(ROOT, "config/parameters.toml")),
        "runner_sha256"=>digest(@__FILE__),"geometry_sha256"=>digest(joinpath(@__DIR__, "geometry.jl")),
        "source_inventory_sha256"=>digest(joinpath(ROOT,cfg["initial_inventory"])),
        "scenario_sha256"=>digest(joinpath(@__DIR__, "../../config/nursery.toml")),"elapsed_seconds"=>time()-started,
        "scene_sha256"=>digest(joinpath(out,"annual_scene.json")),"biological_validation"=>false,
        "calibration"=>false,"new_physiology_values_are_scenario_assumptions"=>true)
    open(joinpath(out,"run_receipt.toml"),"w") do io;TOML.print(io,receipt;sorted=true);end
    println("Completed ",days," days; DW ",receipt["final_dry_mass_g"]," g, C residual ",receipt["global_carbon_residual_g"])
    receipt
end
if abspath(PROGRAM_FILE)==abspath(@__FILE__)
    1<=length(ARGS)<=3 || error("run_year.jl NEW_OUTPUT [days=365] [rays_per_band=2000]")
    run_year(abspath(ARGS[1]);days=length(ARGS)>=2 ? parse(Int,ARGS[2]) : 365,nrays=length(ARGS)>=3 ? parse(Int,ARGS[3]) : 2000)
end
