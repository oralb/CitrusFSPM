_ledger_snapshot(x::Ledger)=NamedTuple{fieldnames(Ledger)}(Tuple(getfield(x,k) for k in fieldnames(Ledger)))

function _forcing_plan_hash(weather)
    io=IOBuffer()
    for f in weather
        println(io,repr((f.time,f.temperature,f.ppfd,f.vpd,f.co2,f.pressure,f.soil_psi)))
    end
    bytes2hex(sha256(take!(io)))
end

function _validate_forcing_plan(weather,forcing_step_seconds)
    isempty(weather) && throw(ArgumentError("Empty weather series"))
    for f in weather
        all(isfinite,(f.temperature,f.ppfd,f.vpd,f.co2,f.pressure,f.soil_psi)) ||
            throw(ArgumentError("All forcing fields must be finite at $(f.time)"))
        f.temperature > -273.15 && min(f.ppfd,f.vpd,f.co2)>=0 && f.pressure>0 ||
            throw(ArgumentError("Invalid forcing units/range at $(f.time)"))
    end
    inferred=length(weather)>1 ? Dates.value(weather[2].time-weather[1].time)/1000 : 3600.
    dt=isnothing(forcing_step_seconds) ? inferred : Float64(forcing_step_seconds)
    isfinite(dt) && 0<dt<=3600 || throw(ArgumentError("Forcing interval must be positive and at most one hour"))
    milliseconds=round(Int,dt*1000)
    milliseconds>0 && isapprox(dt*1000,milliseconds;rtol=0.,atol=1.e-8) ||
        throw(ArgumentError("Forcing interval must be representable as positive whole milliseconds"))
    all(weather[i].time==weather[1].time+Millisecond((i-1)*milliseconds) for i in eachindex(weather)) ||
        throw(ArgumentError("The entire forcing plan must use one contiguous time grid"))
    dt
end

function _daily_context(weather,dt,provided,method,provenance)
    grouped=Dict{Date,Vector{Forcing}}()
    for f in weather;push!(get!(grouped,Date(f.time),Forcing[]),f);end
    dates=sort(collect(keys(grouped)))
    partial=[d for d in dates if first(grouped[d]).time!=DateTime(d) ||
        last(grouped[d]).time+Millisecond(round(Int,dt*1000))!=DateTime(d+Day(1))]
    if isnothing(provided)
        daily=Dict(d=>sum(f.temperature for f in grouped[d])/length(grouped[d]) for d in dates)
        all(isfinite,values(daily)) || throw(ArgumentError("Daily temperature mean overflowed"))
        (daily,"arithmetic mean of planned forcing samples",
         "Derived from the complete supplied forcing plan; partial dates use only its available samples",partial)
    else
        provided isa AbstractDict && all(k->k isa Date,keys(provided)) ||
            throw(ArgumentError("daily_temperatures must map Date values to explicit daily temperatures"))
        all(d->haskey(provided,d),dates) || throw(ArgumentError("Daily temperature context must cover every planned date"))
        all(x->x isa Real && isfinite(x) && x > -273.15,values(provided)) ||
            throw(ArgumentError("Daily temperatures must be finite and above absolute zero"))
        !isempty(strip(method)) && !isempty(strip(provenance)) ||
            throw(ArgumentError("Explicit daily temperatures require averaging_method and daily_temperature_provenance"))
        (Dict(d=>Float64(provided[d]) for d in dates),String(method),String(provenance),partial)
    end
end

"""
    SimulationSession(tree, parameters, full_weather; daily_temperatures=nothing,
                      averaging_method="", daily_temperature_provenance="",
                      forcing_step_seconds=nothing)

An explicit execution clock for one prevalidated forcing plan. It fixes the daily
temperature context before chunking and retains initial stock/ledger baselines.
Pass this same session to every `simulate!` chunk. A session belongs to one Tree
object and parameter set; persist the Tree and session together for resumption.
This is runtime state, not a new physiological mechanism or parameter.

Without a supplied daily-temperature map the existing arithmetic mean of the
complete supplied plan is preserved. Partial first/last days are recorded as such;
their available-sample means are not claimed to be full-day means or (Tmax+Tmin)/2.
Supply an explicit Date=>temperature map, method and provenance when those days
need an independently established mean. One-row plans retain the legacy 3600s
interval unless `forcing_step_seconds` is explicitly given.

After a runtime failure a session cannot continue: the physiological step may
already have mutated stocks. Restore a pre-failure checkpoint. Invalid plans and
chunks are rejected before physiological or event-log mutation.
"""
mutable struct SimulationSession
    tree::Tree
    weather::Vector{Forcing}
    plan_hash::String
    parameter_hash::String
    dt::Float64
    daily_temperatures::Dict{Date,Float64}
    averaging_method::String
    daily_temperature_provenance::String
    partial_plan_days::Vector{Date}
    initial_c::Float64
    initial_water::Float64
    initial_ledger::NamedTuple
    next_index::Int
    last_phenology_date::Union{Nothing,Date}
    status::Symbol
    radiation_model::Any
    fruit_max_step::Float64
    save_every::Int
    snapshot_every::Int
end

_simulation_started(t::Tree)=any(e->e.event==:simulation_session_start,t.events)

function SimulationSession(t::Tree,p::Parameters,weather::Vector{Forcing};
        daily_temperatures=nothing,averaging_method::AbstractString="",
        daily_temperature_provenance::AbstractString="",forcing_step_seconds=nothing)
    dt=_validate_forcing_plan(weather,forcing_step_seconds)
    t.time==first(weather).time || throw(ArgumentError("Tree start and forcing plan start differ"))
    _simulation_started(t) && throw(ArgumentError(
        "This Tree already entered a simulation session; resume its original session instead of reconstructing the daily clock"))
    daily,method,provenance,partial=_daily_context(weather,dt,daily_temperatures,
                                                averaging_method,daily_temperature_provenance)
    SimulationSession(t,copy(weather),_forcing_plan_hash(weather),effective_parameter_hash(p),dt,
        daily,method,provenance,partial,carbon_stock(t,p),water_stock(t),_ledger_snapshot(t.ledger),
        1,nothing,:ready,nothing,0.,0,0)
end

function _check_simulation_options(fruit_max_step,save_every,snapshot_every)
    fruit_max_step isa Real && isfinite(fruit_max_step) && fruit_max_step>0 ||
        throw(ArgumentError("fruit_max_step must be finite and positive"))
    save_every isa Integer && !(save_every isa Bool) && save_every>0 ||
        throw(ArgumentError("save_every must be a positive integer"))
    snapshot_every isa Integer && !(snapshot_every isa Bool) && snapshot_every>=0 ||
        throw(ArgumentError("snapshot_every must be a nonnegative integer"))
end

function _check_session_chunk(s::SimulationSession,t,p,weather,radiation,fruit_max_step,save_every,snapshot_every)
    s.tree===t || throw(ArgumentError("SimulationSession belongs to a different Tree"))
    s.status in (:ready,:active) || throw(ArgumentError("SimulationSession is $(s.status); it cannot continue"))
    effective_parameter_hash(p)==s.parameter_hash || throw(ArgumentError("Parameters changed during the forcing plan"))
    _forcing_plan_hash(s.weather)==s.plan_hash || throw(ArgumentError("The session forcing plan was edited"))
    isempty(weather) && throw(ArgumentError("Empty weather chunk"))
    stop=s.next_index+length(weather)-1
    stop<=length(s.weather) || throw(ArgumentError("Weather chunk extends beyond the declared forcing plan"))
    all(weather[i]==s.weather[s.next_index+i-1] for i in eachindex(weather)) ||
        throw(ArgumentError("Weather chunk must equal the next contiguous slice of the declared forcing plan"))
    t.time==first(weather).time || throw(ArgumentError("Tree time and next chunk start differ"))
    if s.status==:ready
        _simulation_started(t) && throw(ArgumentError("Another simulation session already started on this Tree"))
    else
        radiation===s.radiation_model && fruit_max_step==s.fruit_max_step &&
            save_every==s.save_every && snapshot_every==s.snapshot_every || throw(ArgumentError(
                "A resumed session must keep its radiation model, fruit_max_step, save_every and snapshot_every"))
    end
    nothing
end

function _session_metadata(s::SimulationSession)
    Dict{String,Any}("plan_sha256"=>s.plan_hash,"parameter_sha256"=>s.parameter_hash,
        "plan_start"=>string(first(s.weather).time),"plan_end"=>string(last(s.weather).time+Millisecond(round(Int,s.dt*1000))),
        "next_forcing_index"=>s.next_index,"status"=>String(s.status),
        "last_phenology_date"=>isnothing(s.last_phenology_date) ? "" : string(s.last_phenology_date),
        "averaging_method"=>s.averaging_method,"daily_temperature_provenance"=>s.daily_temperature_provenance,
        "daily_temperatures"=>Dict(string(d)=>x for (d,x) in s.daily_temperatures),
        "partial_plan_days"=>string.(s.partial_plan_days),
        "ledger_baseline"=>Dict(String(k)=>v for (k,v) in pairs(s.initial_ledger)),
        "snapshot_stride"=>s.snapshot_every,
        "snapshot_timing"=>"initial, requested global forcing steps, and full-plan final state; no duplicate chunk-boundary snapshots")
end

"Copy the actual physiological organ state; no display fruits or geometry are inferred."
function record_development_state(t::Tree,p::Parameters)
    wood=[(id=w.id,parent_index=w.parent,parent_wood_id=w.parent==0 ? 0 : t.wood[w.parent].id,
        gu_id=w.gu,born=w.born,base_m=w.base,tip_m=w.tip,direction=w.direction,
        length_m=w.length,radius_m=w.radius,dm_g=w.dm,count=w.count,alive=w.alive) for w in t.wood]
    leaves=[(id=l.id,parent_index=l.parent,parent_wood_id=t.wood[l.parent].id,born=l.born,
        area_m2=l.area,dm_g=l.dm,count=l.count,position_fraction=l.position_fraction,
        position_m=leaf_position(t,l),age_at_start_days=l.age_at_start,alive=l.alive) for l in t.leaves]
    fruits=[begin
        g=fruit_geometry(f,p)
        (id=f.id,parent_index=f.parent,parent_wood_id=t.wood[f.parent].id,bloom=f.bloom,
         dafb=Dates.value(t.time-f.bloom)/86400000,count=f.count,alive=f.alive,
         volume_m3=g.volume,fw_g=g.fw,dm_g=g.dm,anchor_m=t.wood[f.parent].tip,
         peel=(water_g=f.peel.water,soluble_c_gC=f.peel.soluble_c,structural_c_gC=f.peel.structural_c),
         pulp=(water_g=f.pulp.water,soluble_c_gC=f.pulp.soluble_c,structural_c_gC=f.pulp.structural_c))
    end for f in t.fruits]
    gus=[(id=g.id,parent_index=g.parent,parent_wood_id=t.wood[g.parent].id,born=g.born,
        season=g.season,fate=g.fate,thermal_time=g.thermal_time,node_count=length(g.node_indices),
        node_indices=copy(g.node_indices),leaf_indices=copy(g.leaf_indices),
        multiplicity=g.multiplicity,direction=g.direction,alive=g.alive) for g in t.gus]
    seasonal=NamedTuple{fieldnames(SeasonalState)}(Tuple(getfield(t.seasonal,k) for k in fieldnames(SeasonalState)))
    (time=t.time,nsc_gC=t.nsc,root_dm_g=t.root_dm,wood=wood,leaves=leaves,fruits=fruits,
     growth_units=gus,seasonal=seasonal,ledger=_ledger_snapshot(t.ledger))
end

function nonleaf_respiration(t::Tree,p::Parameters,temp,dt)
    rate=par(p,"wood_maintenance")*sum((w.dm*w.count for w in t.wood if w.alive);init=0.) +
         par(p,"root_maintenance")*t.root_dm
    rate*par(p,"maintenance_q10")^((temp-par(p,"maintenance_ref_temp"))/10)*dt/86400
end

function step!(t::Tree,p::Parameters,f::Forcing,dt; radiation::AbstractRadiationModel,fruit_max_step=60.)
    empty!(t.fruit_fluxes)
    # Organ births and potential growth are resolved before indexing hydraulic nodes.
    demands=vegetative_demands!(t,p,f,dt)
    length(t.heads)==length(t.wood) || (t.heads=fill(f.soil_psi,length(t.wood)))
    rad=radiation_at_step(radiation,t,p,f)
    I=rad.light
    cache=hydraulic_matrix(t,p,f)
    coupled=coupled_canopy(t,p,f,I,cache);t.heads=coupled.heads
    t.nsc+=coupled.gas.gross*dt;t.ledger.gross_c+=coupled.gas.gross*dt
    leafresp=coupled.gas.resp*dt;nonleaf=nonleaf_respiration(t,p,f.temperature,dt)
    if t.nsc+1.e-10<leafresp+nonleaf
        error("Unfunded maintenance at $(t.time): NSC=$(t.nsc), demand=$(leafresp+nonleaf). No negative stock or silent carbon creation; revise initialization or add a documented starvation module.")
    end
    t.nsc-=leafresp+nonleaf;t.ledger.leaf_resp_c+=leafresp;t.ledger.nonleaf_resp_c+=nonleaf
    fruit_request=0.
    for (i,fruit) in enumerate(t.fruits)
        fruit.alive || continue
        st=tissue_state(fruit.peel,p,f.temperature)
        q=cache.kp[i]*(t.heads[fruit.parent]-par(p,"gravity_mpa")*t.wood[fruit.parent].tip[3]-st.psi)
        fruit_request+=fruit_loading_demand(t,p,fruit,q)*fruit.count*dt
    end
    fruit_budget=allocate_growth!(t,p,demands,fruit_request)
    # Geometry and axial conductance now reflect the growth actually paid for.
    cache=hydraulic_matrix(t,p,f)
    elapsed=0.;substeps=0
    alive=any(x->x.alive,t.fruits)
    while elapsed<dt-1.e-9
        substeps+=1
        substeps<=10000 || error("Fruit integration needs >10000 steps in one forcing interval at $(t.time); inspect uncalibrated hydraulic/wall/osmotic parameters")
        ds=min(alive ? fruit_max_step : dt,dt-elapsed)
        if alive
            # Elastic water equilibration can be stiff in young fruits. Limit the
            # explicit step from an approximate tissue capacitance / conductance.
            for (i,fruit) in enumerate(t.fruits)
                fruit.alive || continue
                scale=(fruit_geometry(fruit,p).volume/par(p,"fruit_reference_volume"))^par(p,"fruit_transport_exponent")
                ktot=cache.kx[i]+cache.kp[i]+2par(p,"fruit_k_internal")*scale
                tau=min(fruit.peel.water,fruit.pulp.water)/(par(p,"fruit_bulk_modulus")*ktot)
                ds=min(ds,.15tau)
            end
        end
        ds>1.e-6 || error("Fruit water integration step collapsed; no clamping fallback")
        q=fruit_water_step!(t,p,f,cache,coupled.gas.water,ds)
        retries=0
        while isnothing(q)
            ds/=2;retries+=1
            retries<=24 || error("Cannot preserve positive fruit water state")
            q=fruit_water_step!(t,p,f,cache,coupled.gas.water,ds)
        end
        # Shared competition factor inside each substep prevents vector order
        # deciding which fruit receives the remaining allowance.
        requests=Float64[fruit.alive ? fruit_loading_demand(t,p,fruit,q[i])*fruit.count*ds : 0.
                  for (i,fruit) in enumerate(t.fruits)]
        total=sum(requests);allowance=min(fruit_budget,t.nsc)
        factor=total>0 ? min(1.,allowance/total) : 0.
        for (i,fruit) in enumerate(t.fruits)
            fruit.alive || continue
            used=fruit_carbon_step!(t,p,fruit,f.temperature,f.ppfd,ds,q[i],requests[i]*factor)
            fruit_budget-=used
        end
        elapsed+=ds
    end
    t.time=f.time+Millisecond(round(Int,dt*1000))
    minimum([t.nsc;t.root_dm])>=-1.e-9 || error("Negative carbon/DM state")
    (mean_gs=coupled.gas.mean_gs,root_uptake_g=cache.rootk*(cache.soil-t.heads[1])*dt,
     radiation_metadata=rad.metadata,light_samples=I)
end

function record_tree(t::Tree,p::Parameters,c0,w0,gas;ledger0=Ledger())
    ledger=t.ledger
    resp=ledger.leaf_resp_c+ledger.nonleaf_resp_c+ledger.fruit_resp_c+ledger.growth_resp_c
    resp0=ledger0.leaf_resp_c+ledger0.nonleaf_resp_c+ledger0.fruit_resp_c+ledger0.growth_resp_c
    ce=carbon_stock(t,p)-c0-(ledger.gross_c-ledger0.gross_c)+(resp-resp0)+(ledger.removed_c-ledger0.removed_c)
    we=water_stock(t)-w0-(ledger.root_water-ledger0.root_water)-(ledger.seed_water-ledger0.seed_water)+
        (ledger.transpired_water-ledger0.transpired_water)+(ledger.removed_water-ledger0.removed_water)
    (time=t.time,nsc_gC=t.nsc,carbon_stock_gC=carbon_stock(t,p),carbon_error_gC=ce,water_error_g=we,
     leaf_area_m2=total_leaf_area(t),wood_dm_g=sum((w.dm*w.count for w in t.wood if w.alive);init=0.),
     root_dm_g=t.root_dm,wood_nodes=count(w->w.alive,t.wood),leaf_cohorts=count(l->l.alive,t.leaves),
     fruit_number=sum((f.count for f in t.fruits if f.alive);init=0),
     fruit_fw_g=sum((fruit_geometry(f,p).fw*f.count for f in t.fruits if f.alive);init=0.),
     gross_cumulative_gC=ledger.gross_c,respiration_cumulative_gC=resp,
     water_root_cumulative_g=ledger.root_water,transpiration_cumulative_g=ledger.transpired_water,
     mean_gs=gas.mean_gs,bud_gdd=t.seasonal.bud_gdd,bloom_gdd=t.seasonal.bloom_gdd,
     induction=t.seasonal.induction,crop_memory=t.seasonal.crop_memory,
     empirical_extrapolations=ledger.empirical_extrapolations,fruit_respiration_limited=ledger.respiration_limited)
end

function record_fruits(t::Tree,p::Parameters,f::Forcing,dt)
    records=NamedTuple[]
    for fruit in t.fruits
        fruit.alive || continue
        g=fruit_geometry(fruit,p);a=tissue_state(fruit.peel,p,f.temperature);b=tissue_state(fruit.pulp,p,f.temperature)
        q=get(t.fruit_fluxes,fruit.id,FruitFlux())
        push!(records,(time=t.time,fruit_id=fruit.id,parent_wood_id=t.wood[fruit.parent].id,count=fruit.count,
            dafb=Dates.value(t.time-fruit.bloom)/86400000,fw_g=g.fw,dm_g=g.dm,volume_m3=g.volume,D_m=g.diameter,H_m=g.height,
            water_peel_g=fruit.peel.water,water_pulp_g=fruit.pulp.water,
            soluble_c_peel_gC=fruit.peel.soluble_c,soluble_c_pulp_gC=fruit.pulp.soluble_c,
            structural_c_peel_gC=fruit.peel.structural_c,structural_c_pulp_gC=fruit.pulp.structural_c,
            psi_peel_MPa=a.psi,psi_pulp_MPa=b.psi,turgor_peel_MPa=a.pressure,turgor_pulp_MPa=b.pressure,
            Jx_g_s=q.xylem_water/dt,Jph_g_s=q.phloem_water/dt,Jinternal_g_s=q.internal_water/dt,
            E_g_s=q.transpiration/dt,Cimport_gC_s=q.carbon_import/dt,Cinternal_gC_s=q.carbon_internal/dt,
            R_gC_s=q.respiration/dt,Agross_gC_s=q.photosynthesis/dt))
    end
    records
end

"""
Run one complete plan or the next chunk of an explicit SimulationSession.

Use one session constructed from the complete forcing plan for chunked execution;
calling again on a previously simulated Tree without it is rejected. Phenology
keeps its existing start-of-day ordering and the plan's fixed daily temperatures.
`snapshot_every=0` disables copied organ snapshots; a positive stride records the
initial state, matching global forcing steps, and the full-plan final state.
Returned `tree` is still the live Tree; development snapshots and event vectors
are copies. Export a chunk's live tree before advancing it if needed.
"""
function simulate!(t::Tree,p::Parameters,weather::Vector{Forcing};radiation=nothing,fruit_max_step=60.,
                   save_every=1,progress=false,session=nothing,snapshot_every::Int=0)
    radiation isa AbstractRadiationModel || throw(ArgumentError(
        "Select an explicit radiation model: RayTracedPAR with geometry, sky and optics; LayeredBeer() is only an explicit legacy comparison. No automatic fallback."))
    _check_simulation_options(fruit_max_step,save_every,snapshot_every)
    isnothing(session) || session isa SimulationSession || throw(ArgumentError("session must be a SimulationSession"))
    s=isnothing(session) ? SimulationSession(t,p,weather) : session
    _check_session_chunk(s,t,p,weather,radiation,fruit_max_step,save_every,snapshot_every)
    dt=s.dt;c0=s.initial_c;w0=s.initial_water
    rows=NamedTuple[];fruits=NamedTuple[];snapshots=NamedTuple[]
    max_carbon_error=0.;max_water_error=0.
    radiation_records=Dict{String,Any}[];radiation_leaf_records=NamedTuple[]
    if s.status==:ready
        snapshot_every>0 && push!(snapshots,record_development_state(t,p))
        event!(t,:simulation_session_start,0;
            note="Runtime bookkeeping only; zero mass. Fixed forcing plan SHA256="*s.plan_hash)
        s.status=:active;s.radiation_model=radiation;s.fruit_max_step=Float64(fruit_max_step)
        s.save_every=Int(save_every);s.snapshot_every=snapshot_every
    end
    try
        for f in weather
            i=s.next_index
            if Date(f.time)!=s.last_phenology_date
                daily_phenology!(t,p,s.daily_temperatures[Date(f.time)])
                s.last_phenology_date=Date(f.time)
            end
            gas=step!(t,p,f,dt;radiation=radiation,fruit_max_step=fruit_max_step)
            row=record_tree(t,p,c0,w0,gas;ledger0=s.initial_ledger)
            max_carbon_error=max(max_carbon_error,abs(row.carbon_error_gC))
            max_water_error=max(max_water_error,abs(row.water_error_g))
            abs(row.carbon_error_gC)<1.e-5*max(1.,c0) || error("Whole-tree C balance failed: $(row.carbon_error_gC)")
            abs(row.water_error_g)<1.e-5*max(1.,abs(t.ledger.root_water-s.initial_ledger.root_water)) ||
                error("Whole-tree water balance failed: $(row.water_error_g)")
            if i%save_every==0
                push!(rows,row);append!(fruits,record_fruits(t,p,f,dt))
                push!(radiation_records,gas.radiation_metadata)
                if gas.light_samples isa LeafLightSamples
                    light=gas.light_samples
                    for j in eachindex(light.owner_ids)
                        push!(radiation_leaf_records,(time=f.time,radiation_sample=j,
                            physiological_leaf_id=light.owner_ids[j],area_m2=light.area_m2[j],
                            absorbed_ppfd_umol_m2_s=light.absorbed_ppfd[j]))
                    end
                end
            end
            if snapshot_every>0 && (i%snapshot_every==0 || i==length(s.weather))
                push!(snapshots,record_development_state(t,p))
            end
            s.next_index+=1
            if progress && i%720==0
                println("Completed $(f.time), organs=$(length(t.wood)), fruit=$(row.fruit_number), C error=$(row.carbon_error_gC)")
                flush(stdout)
            end
        end
    catch
        s.status=:failed
        rethrow()
    end
    s.next_index>length(s.weather) && (s.status=:complete)
    (tree=t,tree_records=rows,fruit_records=fruits,events=copy(t.events),initial_c=c0,initial_water=w0,
     forcing_step_seconds=dt,fruit_max_step_seconds=fruit_max_step,forcing=copy(weather),record_stride=save_every,
     radiation_records=radiation_records,radiation_leaf_records=radiation_leaf_records,
     session=s,session_metadata=_session_metadata(s),development_snapshots=snapshots,end_time=t.time,
     balance_maxima=(carbon_gC=max_carbon_error,water_g=max_water_error))
end
