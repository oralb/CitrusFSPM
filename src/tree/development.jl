"""Elongation first at old radius; radial DM on the resulting length. Exact cylinder DM."""
function grow_wood!(w::Wood,elongation_dm,radial_dm,p::Parameters)
    min(elongation_dm,radial_dm)>=0 || error("Negative woody growth demand")
    rho=par(p,"wood_density")
    w.length+=elongation_dm/(rho*pi*w.radius^2)
    w.radius=sqrt(w.radius^2+radial_dm/(rho*pi*w.length))
    w.dm+=elongation_dm+radial_dm
    abs(w.dm-rho*pi*w.radius^2*w.length)<1.e-7*max(w.dm,1.) || error("Wood geometry/DM mismatch")
end

function paid_phytomer!(t::Tree,p::Parameters,gu::GrowthUnit)
    n=length(gu.node_indices)
    parent=n==0 ? gu.parent : gu.node_indices[end]
    len=par(p,"internode_birth_length");r=par(p,"internode_birth_radius")
    wooddm=par(p,"wood_density")*pi*r*r*len
    leafdm=par(p,"leaf_birth_dm");count=gu.multiplicity
    # Parallel equivalent axes and their leaves share the same multiplicity.
    retained=par(p,"carbon_fraction")*(wooddm+leafdm)*count
    cost=retained/par(p,"vegetative_yield")
    t.nsc>=cost || return false
    t.nsc-=cost;t.ledger.growth_resp_c+=cost-retained
    wi=length(t.wood)+1;id=newid!(t);base=t.wood[parent].tip
    push!(t.wood,Wood(id,parent,gu.id,t.time,len,r,wooddm,count,gu.direction,base,vadd(base,vscale(gu.direction,len)),true))
    li=length(t.leaves)+1
    push!(t.leaves,Leaf(newid!(t),wi,t.time,leafdm*par(p,"leaf_sla"),leafdm,count,0.,1.,true))
    push!(gu.node_indices,wi);push!(gu.leaf_indices,li)
    event!(t,:phytomer_birth,id;carbon=cost,note="Wood and leaf seed DM paid before insertion; respiration recorded separately")
    true
end

function start_gu!(t::Tree,p::Parameters,parent,season)
    rng=event_rng(t,parent,season,"direction_and_fate")
    az=2pi*rand(rng);a=deg2rad(par(p,"branch_angle"))
    dir=(sin(a)*cos(az),sin(a)*sin(az),cos(a))
    fate=:vegetative
    if season==:spring && rand(rng)<par(p,"spring_reproductive_probability")*clamp(t.seasonal.induction_last,0.,1.)
        fate=rand(rng)<par(p,"leafless_reproductive_fraction") ? :leafless_reproductive : :leafy_reproductive
    end
    gu=GrowthUnit(newid!(t),parent,t.time,season,fate,0.,Int[],Int[],par(p,"cohort_new_count"),dir,true)
    # Leafless reproductive units remain symbolic until paid flower construction.
    if fate==:leafless_reproductive || paid_phytomer!(t,p,gu)
        push!(t.gus,gu);event!(t,:flush_start,gu.id;note=String(season));return true
    end
    false
end

struct Demand
    kind::Symbol
    index::Int
    dm::Float64
end

function vegetative_demands!(t::Tree,p::Parameters,f::Forcing,dt)
    demands=Demand[]
    thermal=max(0.,f.temperature-par(p,"shoot_base_temp"))*dt/86400
    liveheads=[t.heads[i] for i in eachindex(t.heads) if t.wood[i].alive]
    psi_avg=isempty(liveheads) ? f.soil_psi : sum(liveheads)/length(liveheads)
    waterfactor=clamp((psi_avg-par(p,"psi_close"))/(par(p,"psi_open")-par(p,"psi_close")),0.,1.)
    fullarea=par(p,"leaf_shape_area_factor")*par(p,"leaf_length")*par(p,"leaf_width")
    for gu in t.gus
        gu.alive || continue
        gu.fate==:leafless_reproductive && continue
        gu.thermal_time+=thermal
        if gu.thermal_time>par(p,"shoot_window_gdd"); continue; end
        while length(gu.node_indices)<Int(par(p,"shoot_nodes")) &&
              gu.thermal_time>=length(gu.node_indices)*par(p,"node_interval_gdd")
            paid_phytomer!(t,p,gu) || break
        end
        for rank in eachindex(gu.node_indices)
            idx=gu.node_indices[rank];w=t.wood[idx];li=gu.leaf_indices[rank];l=t.leaves[li]
            w.alive && l.alive || continue
            age=max(0.,gu.thermal_time-(rank-1)*par(p,"node_interval_gdd"))
            potential_l=par(p,"internode_birth_length") + (par(p,"internode_target")-par(p,"internode_birth_length"))*min(1.,age/par(p,"internode_expansion_gdd"))
            delta_l=max(0.,potential_l-w.length)*waterfactor
            push!(demands,Demand(:elongation,idx,par(p,"wood_density")*pi*w.radius^2*delta_l*w.count))
            potential_a=max(par(p,"leaf_birth_dm")*par(p,"leaf_sla"),fullarea*min(1.,age/par(p,"leaf_expansion_gdd")))
            dm=max(0.,potential_a-l.area)/par(p,"leaf_sla")*l.count*waterfactor
            push!(demands,Demand(:leaf,li,dm))
        end
    end
    active_season=f.temperature>par(p,"shoot_base_temp")
    if active_season
        for (i,w) in enumerate(t.wood)
            w.alive || continue
            push!(demands,Demand(:radial,i,w.dm*w.count*par(p,"radial_relative_demand")*dt/86400*waterfactor))
        end
        push!(demands,Demand(:root,0,t.root_dm*par(p,"root_relative_demand")*dt/86400*waterfactor))
    end
    demands
end

function allocate_growth!(t::Tree,p::Parameters,demands,fruit_demand_c)
    fc=par(p,"carbon_fraction");eta=par(p,"vegetative_yield")
    vegetable=sum((d.dm*fc/eta for d in demands);init=0.)
    scale=min(1.,t.nsc/max(vegetable+max(fruit_demand_c,0.),eps()))
    elong=zeros(length(t.wood));radial=copy(elong)
    retained=0.
    for d in demands
        dm=d.dm*scale;retained+=dm*fc
        if d.kind==:elongation;elong[d.index]+=dm
        elseif d.kind==:radial;radial[d.index]+=dm
        elseif d.kind==:leaf
            l=t.leaves[d.index];l.dm+=dm/l.count;l.area=l.dm*par(p,"leaf_sla")
        elseif d.kind==:root;t.root_dm+=dm
        end
    end
    cost=vegetable*scale;t.nsc-=cost;t.ledger.growth_resp_c+=cost-retained
    for (i,w) in enumerate(t.wood)
        w.alive || continue
        grow_wood!(w,elong[i]/w.count,radial[i]/w.count,p)
    end
    update_positions!(t)
    # Fruit loading is a kinetic demand; unused allowance remains in finite NSC.
    scale*max(fruit_demand_c,0.)
end

function prune!(t::Tree,p::Parameters,index::Int)
    index>1 || error("Root trunk pruning is not supported")
    oldc=carbon_stock(t,p);oldw=water_stock(t); doomed=Set([index])
    for i in eachindex(t.wood)
        t.wood[i].parent in doomed && push!(doomed,i)
    end
    for i in doomed;t.wood[i].alive=false;end
    for l in t.leaves;l.parent in doomed && (l.alive=false);end
    for fruit in t.fruits;fruit.parent in doomed && (fruit.alive=false);end
    for gu in t.gus
        (gu.parent in doomed || any(i->i in doomed,gu.node_indices)) && (gu.alive=false)
    end
    c=oldc-carbon_stock(t,p);w=oldw-water_stock(t)
    t.ledger.removed_c+=c;t.ledger.removed_water+=w
    event!(t,:pruning,t.wood[index].id;carbon=c,water=w,note="Subtree carbon and fruit water exported")
end

function flush_opportunity!(t::Tree,p::Parameters,season::Symbol)
    hosts=Int[]
    for (i,w) in enumerate(t.wood)
        w.alive && w.parent!=0 || continue
        age=Dates.value(t.time-w.born)/86400000
        terminal=!any(q->q.alive && q.parent==i,t.wood)
        if w.gu==0 || (terminal && age>=par(p,"branch_maturity_days"));push!(hosts,i);end
    end
    load=sum((fruit_geometry(f,p).fw*f.count for f in t.fruits if f.alive);init=0.)/1000/max(total_leaf_area(t),eps())
    suppression=1/(1+load/par(p,"load_induction_scale"))
    chance=1-(1-par(p,"flush_probability")*suppression)^par(p,"bud_cohort_count")
    for parent in hosts
        rand(event_rng(t,parent,season,"occurrence"))<chance && start_gu!(t,p,parent,season)
    end
end

function daily_phenology!(t::Tree,p::Parameters,temp_daily)
    s=t.seasonal;today=Date(t.time);doy=dayofyear(today)
    load=sum((fruit_geometry(f,p).fw*f.count for f in t.fruits if f.alive);init=0.)/1000/max(total_leaf_area(t),eps())
    memory_weight=-expm1(-1/par(p,"load_memory_days"))
    s.crop_memory=(1-memory_weight)*s.crop_memory+memory_weight*load
    if year(today)!=s.year
        # Only developmental clocks reset. NSC, wood, roots and leaf cohorts persist.
        # October-January belongs to one target spring; January must not reset
        # or freeze its accumulated induction before that spring's GU fate.
        s.year=year(today)
        s.bud_gdd=0.;s.bloom_gdd=0.;s.spring_done=false;s.bloomed=false;s.set_done=false
        s.summer_done=false;s.autumn_done=false;s.bloom_time=nothing;s.flowers=0
        event!(t,:year_carryover,0;note="Persistent stocks retained; developmental clocks reset")
    end
    if doy>=Int(par(p,"gdd_origin_doy"))
        s.bud_gdd+=max(temp_daily-par(p,"budburst_tb"),0.)
        s.bloom_gdd+=max(temp_daily-par(p,"bloom_tb"),0.)
    end
    # Start a fresh Oct-Jan season once, retaining the same accumulation across
    # New Year. This prevents last January leaking into the following spring.
    induction_year=year(today)+(month(today)>=10)
    if induction_year!=s.induction_year
        s.induction=0.;s.induction_year=induction_year
    end
    # Fall/winter induction state is phenomenological, not a CiFT or hormone concentration.
    if month(today)>=10 || month(today)==1
        cool=max(0.,1-abs(temp_daily-par(p,"induction_opt_temp"))/par(p,"induction_width"))
        s.induction+=cool/par(p,"induction_days")/(1+(load+s.crop_memory)/par(p,"load_induction_scale"))
    end
    if !s.spring_done && s.bud_gdd>=par(p,"budburst_gdd")
        s.induction_last=clamp(s.induction,0.,1.)
        flush_opportunity!(t,p,:spring);s.spring_done=true;event!(t,:budburst,0)
    end
    if !s.bloomed && s.bloom_gdd>=par(p,"bloom_gdd")
        # Number and timing are distinct. Flower construction is funded and retained.
        reproductive=sum((gu.multiplicity for gu in t.gus if gu.alive && year(gu.born)==s.year && gu.season==:spring && gu.fate!=:vegetative);init=0.)
        potential=round(Int,par(p,"flower_potential_per_bud")*reproductive)
        n=min(potential,floor(Int,t.nsc/par(p,"flower_cost_c")))
        c=n*par(p,"flower_cost_c");t.nsc-=c;s.reproductive_c+=c
        s.flowers=n;s.bloomed=true;s.bloom_time=t.time;event!(t,:bloom,0;carbon=c,note="Timing from thermal clock; flower number from explicit uncalibrated induction mapping")
    end
    if s.bloomed && !s.set_done && Dates.value(t.time-s.bloom_time)/86400000>=par(p,"fruit_set_age")
        target=min(Int(par(p,"fruit_max_per_tree")),round(Int,s.flowers*par(p,"fruit_set_probability")))
        hosts=[isempty(gu.node_indices) ? gu.parent : gu.node_indices[end] for gu in t.gus
               if gu.alive && year(gu.born)==s.year && gu.season==:spring && gu.fate!=:vegetative]
        if !isempty(hosts)
            for i in 1:target;new_fruit!(t,p,hosts[mod1(i,length(hosts))],1,s.bloom_time);end
        end
        # All explicit flower construction carbon leaves the model as dropped floral tissue.
        t.ledger.removed_c+=s.reproductive_c;s.reproductive_c=0.;s.set_done=true
    end
    if !s.summer_done && doy>=Int(par(p,"summer_flush_doy"))
        flush_opportunity!(t,p,:summer);s.summer_done=true
    end
    if !s.autumn_done && doy>=Int(par(p,"autumn_flush_doy"))
        flush_opportunity!(t,p,:autumn);s.autumn_done=true
    end
    if doy>=Int(par(p,"harvest_doy"))
        for fruit in t.fruits
            fruit.alive || continue
            c=fruit.count*(fruit.peel.soluble_c+fruit.peel.structural_c+fruit.pulp.soluble_c+fruit.pulp.structural_c)
            w=fruit.count*(fruit.peel.water+fruit.pulp.water)
            fruit.alive=false;t.ledger.removed_c+=c;t.ledger.removed_water+=w
            event!(t,:harvest,fruit.id;carbon=c,water=w,note="Prescribed management date; not predicted ripeness")
        end
    end
    for leaf in t.leaves
        leaf.alive || continue
        age=Dates.value(t.time-leaf.born)/86400000+leaf.age_at_start
        if age>=par(p,"leaf_lifespan_days")
            c=leaf.dm*leaf.count*par(p,"carbon_fraction")
            leaf.alive=false;t.ledger.removed_c+=c;event!(t,:leaf_abscission,leaf.id;carbon=c)
        end
    end
end
