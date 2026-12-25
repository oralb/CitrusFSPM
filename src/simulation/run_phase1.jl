# P079 four-calendar-year facility scenario. Historical annual/five-year/600-day runs remain unchanged.
# All physiology and coefficients are inherited; P062 cross-year structural rule
# is restored from its existing source scenario. This is not biological validation.
module Baseline
include("../nursery/run_year.jl")
end
using .Baseline: ROOT, J, C, digest, plain, csv, initialize, parameters, kinetics,
    create_shoot, trace_day, hour_light, demand_parameters, summary
using .Baseline.FunctionalPlant
using .Baseline.AnnualCycle
using .Baseline.LeafProfiles
using .Baseline.AnnualGeometry
using Dates, TOML, SHA
include("checkpoint.jl")
using .Phase1Checkpoint
include("architecture.jl")
using .Phase1Architecture
include("reproduction.jl")
import .Phase1Reproduction as R
include("reproductive_geometry.jl")
using .Phase1ReproductiveGeometry
include("../thermal/canopy_fruit.jl")
if !isdefined(@__MODULE__,:RootZoneWater)
    include("../soil/root_zone.jl")
end
const FP=Baseline.FunctionalPlant
include("organ_development.jl")
include("../results/hourly.jl")
include("../components/FruitAppearance/FruitAppearance.jl")
isdefined(@__MODULE__,:OPTIONAL_MODULES) || include("modules.jl")
const PEEL_PROFILE=FruitAppearance.load_colour_profile(joinpath(@__DIR__,"../../config/aoshima_dafb.toml")).curve
const BUD_PROFILE_PATH=joinpath(@__DIR__,"../../config/floral_development.toml")
const SETTINGS=TOML.parsefile(joinpath(@__DIR__, "../../config/simulation.toml"))
const FRUIT_WATER_COLUMNS=(
    :interval_start_kst,:interval_end_kst,:fruit_id,:fruit_count,:hydraulic_node,:soil_psi_mpa,
    :air_temperature_C,:ambient_rh_fraction,:water_start_g,:water_end_g,
    :dry_mass_start_g,:dry_mass_end_g,:xylem_water_g,:phloem_water_approx_g,
    :surface_water_loss_g,:supply_xylem_psi_mean_mpa,:water_residual_g)
const SOIL_WATER_COLUMNS=(
    :interval_start_kst,:interval_end_kst,:soil_water_start_mm,:rainfall_mm,:irrigation_mm,
    :infiltration_mm,:runoff_mm,:drainage_mm,:root_uptake_mm,:root_return_overflow_mm,
    :soil_water_end_mm,:soil_psi_mpa,:soil_psi_end_mpa,:soil_water_residual_mm)
const SOIL_FLUX_FIELDS=(:rainfall_mm,:irrigation_mm,:runoff_mm,:drainage_mm,:root_uptake_mm,:root_return_overflow_mm)
const FLOWERING_CONTEXT_COLUMNS=(
    :timestamp_kst,:interval_start_kst,:integrated_hours,:root_starch_c_g,:root_sugar_c_g,
    :leaf_count,:leaf_area_m2,:attached_fruit_count,:attached_fruit_dry_mass_g,:attached_fruit_fresh_mass_g,
    :attached_fruit_fresh_mass_g_m2_leaf,:harvest_count)
const FLOWERING_MOTHER_COLUMNS=(
    :timestamp_kst,:next_flowering_year,:shoot_id,:stem_id,:born_on,:node_count,
    :stem_structural_c_g,:stem_starch_c_g,:stem_sugar_c_g)
const FLOWERING_SITE_COLUMNS=(
    :flower_id,:flowering_year,:planned_on,:shoot_id,:parent_id,:node_rank,:flower_type,
    :source_profile,:status,:bloom_evaluated_on)

"P079 facility heating changes forcing only; its actual mean drives daily thermal clocks."
function phase1_climate(date,cfg,settings=SETTINGS)
    w=cfg["weather"];env=settings["environment"]
    outside=w["mean_C"]+w["amplitude_C"]*sin(2pi*(dayofyear(date)-w["phase_doy"])/w["period_days"])
    outdoor=[outside+env["diurnal_temperature_amplitude_C"]*sin(2pi*(hour-6)/24) for hour in 0:23]
    minimum=get(env,"environmental_minimum_C",nothing)
    if !isnothing(minimum)
        minimum isa Real && isfinite(minimum) || error("explicit finite facility temperature minimum required")
    end
    temperatures=isnothing(minimum) ? outdoor : max.(Float64(minimum),outdoor)
    (outdoor_mean_C=outside,outdoor_hourly_C=outdoor,hourly_C=temperatures,
        actual_mean_C=sum(temperatures)/24,heating_degree_hours=sum(temperatures.-outdoor))
end

function checkpoint_source_paths(cfg)
    paths=String[joinpath(ROOT,"config","simulation.toml"),
        joinpath(ROOT,"evidence","fruit_temperature_provenance.toml"),
        joinpath(ROOT,"data/plant/flower_geometry.json")]
    for (directory,_,files) in walkdir(joinpath(ROOT,"src")), name in files
        endswith(name,".jl") && push!(paths,joinpath(directory,name))
    end
    for rel in ("Project.toml","Manifest.toml",
            "config/parameters.toml","evidence/parameter_ledger.json",
            "config/leaf_profile.toml","config/functional.toml",
            "config/nursery.toml","data/plant/structure.json",
            "config/phenology.toml","config/spectral_inputs.toml",
            "data/optics/band_representatives_10nm.csv",cfg["initial_inventory"])
        push!(paths,joinpath(ROOT,rel))
    end
    paths
end

"Photo-referenced display placement only; no geometry enters carbon or radiation."
function flower_display_placement(axis_frame,node_rank,attachment,parent_radius)
    phi=deg2rad((node_rank-1)*137.5+45.)
    radial=cos(phi).*collect(axis_frame.u)+sin(phi).*collect(axis_frame.v)
    normal=radial+[0.,0.,.35];normal/=sqrt(sum(abs2,normal))
    base=collect(attachment)+normal*parent_radius
    (flower_normal=normal,pedicel_base=base,pedicel_length_m=.012,centre=base+normal*.012)
end
function write_csv_rows(io,rows;header=false)
    isempty(rows)&&return
    names=collect(keys(first(rows)))
    esc(x)="\""*replace(string(x),"\""=>"\"\"")*"\""
    header&&println(io,join(string.(names),','))
    for r in rows;println(io,join((esc(r[k]) for k in names),','));end
end

"Select the same spring-shoot cohort for autumn diagnostics and the next bloom."
function spring_mother_shoots(shoots, start_date, shoot_year)
    sort!([shoot for shoot in values(shoots) if shoot.id != 1 && shoot.season == :spring &&
        year(start_date + Day(shoot.born_day)) == shoot_year]; by=shoot->shoot.id)
end

function record_flowering_context(streams, state, shoots, start_date, timestamp, interval_start,
        integrated_hours, leaf_count, leaf_area_m2, harvest_count)
    root_starch = sum((organ.starch_c_g for organ in state.organs if organ.kind == :root); init=0.)
    root_sugar = sum((organ.sugar_c_g for organ in state.organs if organ.kind == :root); init=0.)
    fruit_count = sum((fruit.count for fruit in state.fruits); init=0)
    fruit_dry_mass = sum((fruit.count * fruit.state.dry_mass_g for fruit in state.fruits); init=0.)
    fruit_fresh_mass = fruit_dry_mass + sum((fruit.count * fruit.state.water_g for fruit in state.fruits); init=0.)
    write_csv_rows(streams["flowering_context_daily.csv"], ((
        timestamp_kst=timestamp,interval_start_kst=interval_start,integrated_hours=integrated_hours,
        root_starch_c_g=root_starch,root_sugar_c_g=root_sugar,leaf_count=leaf_count,leaf_area_m2=leaf_area_m2,
        attached_fruit_count=fruit_count,attached_fruit_dry_mass_g=fruit_dry_mass,
        attached_fruit_fresh_mass_g=fruit_fresh_mass,
        attached_fruit_fresh_mass_g_m2_leaf=leaf_area_m2 > 0 ? fruit_fresh_mass / leaf_area_m2 : "",
        harvest_count=harvest_count),))

    # Use September–December as a reporting window only. No induction rates
    # or reserves are inferred from this calendar window.
    month(timestamp) >= 9 || return
    sample_year = year(timestamp)
    mothers = spring_mother_shoots(shoots, start_date, sample_year)
    stems = Dict(organ.id=>organ for organ in state.organs if organ.kind == :stem)
    write_csv_rows(streams["flowering_mother_autumn.csv"], [
        (timestamp_kst=timestamp,next_flowering_year=sample_year+1,shoot_id=shoot.id,
         stem_id=shoot.stem_id,born_on=start_date+Day(shoot.born_day),node_count=shoot.node_count,
         stem_structural_c_g=stems[shoot.stem_id].structural_c_g,
         stem_starch_c_g=stems[shoot.stem_id].starch_c_g,stem_sugar_c_g=stems[shoot.stem_id].sugar_c_g)
        for shoot in mothers if haskey(stems,shoot.stem_id)])
end

function empty_trace(optics,day)
    aa=Dict(h=>Dict{Int,Float64}() for h in (9,12,15))
    bb=[(day=day,hour=h,band=string(b["id"]),
        input_sha256=bytes2hex(sha256("empty_canopy_$h"*string(b["id"]))),
        emitted_umol_s=0.,absorbed_umol_s=0.) for h in (9,12,15) for b in optics["bands"]]
    aa,bb
end

"""
Run the crop integration with optional environmental adapters.

The default arguments retain the historical P079 scenario. The interactive
pipeline supplies CSV weather and hemisphere illumination through callbacks and
selects the saturation vapour pressure equation in the environment settings.
Every supplied source file and runtime option becomes part of checkpoint identity.

`days` counts touched calendar dates. `start_hour` is the fresh nursery origin
on the first date; `end_hour=0` ends at midnight after the last date, otherwise
it is the exclusive hour on that last date. A non-midnight origin receives no
prior daily events or thermal credit. `hourly_window=true` requests explicit
timestamp/interval columns even when both endpoints are midnight. Daily thermal
math still uses the full calendar-day mean; integrated fluxes cover only the
requested hours. A partial final scene retains day-start geometry.
"""
function run_phase1(out;days=1461,nrays=2000,resume=false,stop_after_days=nothing,checkpoint_every_days=30,
        start_date=nothing,start_hour::Int=0,end_hour::Int=0,hourly_window::Bool=false,
        settings=SETTINGS,climate_driver=nothing,trace_driver=nothing,
        synthetic_parallel_bands::Bool=false,
        hourly_light_driver=hour_light,runtime_metadata=Dict{String,Any}(),additional_source_paths=String[],
        progress_callback=nothing,leaf_temperature_driver=nothing,whole_tree_driver=nothing,soil_water_potential_driver=nothing,
        fruit_climate=nothing,record_fruit_water::Bool=true,root_zone=nothing,record_leaf_light_hourly::Bool=true,frost_driver=nothing)
    started=time()
    !resume && ispath(out) && error("use a new output directory; historical runs are immutable")
    resume && !isdir(out) && error("resume requires an existing incomplete checkpointed run")
    days isa Integer && days>=1 || error("duration must be a positive whole number of days")
    0<=start_hour<=23 && 0<=end_hour<=23 || error("start_hour and end_hour must be in 0:23")
    window_mode=hourly_window || start_hour!=0 || end_hour!=0
    final_hour=end_hour==0 ? 24 : end_hour
    requested_duration_h=24(days-1)+final_hour-start_hour
    requested_duration_h>0 || error("hourly window must contain at least one complete hour")
    thermal_enabled=!isnothing(leaf_temperature_driver)
    thermal_date = haskey(runtime_metadata, "leaf_temperature_date_kst") ? Date(runtime_metadata["leaf_temperature_date_kst"]) : nothing
    thermal_last = haskey(runtime_metadata, "leaf_temperature_end_date_kst") ? Date(runtime_metadata["leaf_temperature_end_date_kst"]) : thermal_date
    frost_enabled=!isnothing(frost_driver)
    record_leaf_light=!isnothing(trace_driver) && record_leaf_light_hourly
    soil_enabled=!isnothing(root_zone)
    refill_fraction=soil_enabled && hasproperty(root_zone,:refill_fraction) ? root_zone.refill_fraction : nothing
    soil_enabled && !isnothing(soil_water_potential_driver) &&
        throw(ArgumentError("Use either a dynamic root zone or a prescribed soil water potential"))
    thermal_enabled && isnothing(trace_driver) && error("Leaf temperature requires a spectral PAR trace driver")
    isnothing(start_date) && days>1461 && error("The historical entry point is limited to 1461 days; use the configurable interactive runner for another horizon")
    nrays>0 || error("positive ray budget required")
    checkpoint_every_days isa Integer && checkpoint_every_days>0 || error("positive checkpoint interval required")
    isnothing(stop_after_days) || 0<=stop_after_days<=days || error("invalid requested checkpoint stop day")
    fruit_pressure_model=Symbol(get(settings["environment"],"fruit_saturation_pressure_model","fishman_1998"))
    minimum_fruit_temperature_K,maximum_fruit_temperature_K=FP.SingleFruit.fruit_temperature_bounds_K(fruit_pressure_model)
    legacy_minimum_fruit_temperature_K,_=FP.SingleFruit.fruit_temperature_bounds_K(:fishman_1998)
    axial_fraction=get(settings,"new_shoot_axial_fraction",1.)
    axial_fraction isa Real && !(axial_fraction isa Bool) && settings["birth_seed_fraction"]<axial_fraction<=1 ||
        throw(ArgumentError("new_shoot_axial_fraction must be above the birth seed fraction and at most 1"))
    rconf=settings["reproduction"]
    fruit_water_model=get(rconf,"fruit_water_model","fishman")
    fruit_water_model in ("elastic","fishman") || error("Unknown fruit water model: $fruit_water_model")
    regs=Dict(x["id"]=>x["value"] for x in TOML.parsefile(joinpath(ROOT,"config/parameters.toml"))["parameter"])
    fruit_bulk_modulus_mpa=fruit_water_model=="elastic" ? regs["fruit_bulk_modulus"] : nothing
    # Optional module fruit_cells: cell-number sink limit (De Visser et al. 2026 S1 eqs 14-22).
    # While it is off, the constant Fishman extensibility applies.
    cell_config=module_settings(settings,"fruit_cells")
    fruit_cell_parameters=if isnothing(cell_config)
        nothing
    else
        isnothing(fruit_bulk_modulus_mpa) && error("The fruit_cells module requires fruit_water_model = \"elastic\"")
        FP.SingleFruit.CellParameters(;(Symbol(k)=>v for (k,v) in cell_config if k ∉ ("sources","status"))...)
    end
    clock_mode=Symbol(get(settings["environment"],"fruit_active_clock","fishman"))
    clock_scale=get(settings["environment"],"fruit_clock_scale",nothing)
    !isnothing(clock_scale) && clock_mode!==:s2_miyagawa && error("Only the Miyagawa transport clock accepts an age scale")
    fruit_active_clock=clock_mode===:fishman ? nothing : FP.SingleFruit.DeVisserTransportClock(
        clock_mode,24*rconf["transition_days"]-rconf["fishman_initial_elapsed_h"];age_scale=clock_scale)
    flowering_profile=get(rconf,"flowering_profile",nothing)
    flowering_context_enabled=!isnothing(flowering_profile)
    flowering_input=flowering_context_enabled ? flowering_profile : rconf["source_profile_year"]
    flowering_source=R.profile_expectations(flowering_input,0)
    if flowering_context_enabled
        settings=deepcopy(settings)
        rconf=settings["reproduction"]
        rconf["source_profile_year"]=flowering_source.source_year
        rconf["source_profile_treatment"]=flowering_source.source_treatment
        rconf["potential_rule"]="$(flowering_source.rates_per100.flowers) flowers per 100 previous-year spring mother nodes; allocated by shoot node count and attempted one per shoot per round"
    end
    !resume && mkpath(out)
    if !resume
        open(joinpath(out,"scenario.toml"),"w") do io;TOML.print(io,settings;sorted=true);end
        record_model_constants(joinpath(out,"model_constants.toml"),@__MODULE__)
        if !isempty(runtime_metadata)
            open(joinpath(out,"pipeline_options.toml"),"w") do io;TOML.print(io,runtime_metadata;sorted=true);end
        end
    end
    cfg=J.parsefile(joinpath(ROOT, "data/plant/structure.json"))
    cfg["phase1_architecture"]=reference_config()
    for legacy_key in ("initial_polar_deg", "renewal_polar_deg", "extra_polar_deg")
        delete!(cfg["branching"],legacy_key)
    end
    axial_fraction!=1 && (cfg["phase1_architecture"]["new_shoot_axial_fraction"]=Float64(axial_fraction))
    # Optional module curved_leaves: blades from the Riemannian L-system.
    # While it is off, the leaf stays the flat 16-triangle fan.
    leaf_config=module_settings(settings,"curved_leaves")
    curved_leaves=!isnothing(leaf_config)
    curved_leaves && (cfg["phase1_architecture"]["curved_leaves"]=leaf_config)
    if !isnothing(start_date)
        cfg["scope"]["start_date"]=string(start_date)
        cfg["scope"]["end_date"]=string(start_date+Day(days))
        cfg["scope"]["carbon_water_coupled"]=true
        cfg["scope"]["mass_trajectory_computed"]=true
        cfg["scope"]["mode"]="existing coupled crop model with configurable environmental input"
        cfg["scope"]["calendar_provenance"]="User-selected simulation origin; synthetic planting date, not an observed planting or field recommendation"
        cfg["first_budburst"]["origin"]=string(start_date)
        if !isnothing(climate_driver)
            cfg["inherited_synthetic_weather_inactive"]=cfg["weather"]
            cfg["weather"]=Dict("source"=>get(runtime_metadata,"weather_csv","external hourly climate driver"),
                "status"=>"Actual forcing supplied by climate driver; inherited sinusoid is inactive")
        end
    end
    if !resume;open(joinpath(out,"effective_structure.json"),"w") do io;J.print(io,cfg);end;end
    start=Date(cfg["scope"]["start_date"])
    start_datetime=DateTime(start)+Hour(start_hour)
    end_datetime=DateTime(start+Day(days-1))+Hour(final_hour)
    initialization_cfg=start_hour==0 ? cfg : deepcopy(cfg)
    if start_hour!=0
        initialization_cfg["scope"]["start_date"]=string(start_datetime)
    end
    x=initialize(initialization_cfg);plant=x.plant;meta=x.meta;shoots=x.shoots
    frost=frost_enabled ? FrostCrop.initialize(frost_driver,start_datetime) : nothing
    fruit_states=Dict{Int,CanopyFruit.OrganState}()
    fruit_paths=[joinpath(@__DIR__,"../thermal/canopy_fruit.jl"),joinpath(@__DIR__,"../thermal/rind_mechanics.jl")]
    source_paths=vcat(fruit_paths,checkpoint_source_paths(cfg),additional_source_paths,[BUD_PROFILE_PATH,joinpath(@__DIR__,"organ_development.jl"),joinpath(@__DIR__,"../../config/aoshima_dafb.toml"),joinpath(@__DIR__,"../components/FruitAppearance/FruitAppearance.jl")])
    frost_enabled && append!(source_paths,frost_driver.paths)
    soil_enabled && push!(source_paths,joinpath(@__DIR__, "../soil/root_zone.jl"))
    identity=source_identity(ROOT,source_paths;
        days=days,nrays=nrays,start_hour=start_hour,end_hour=end_hour,hourly_window=window_mode)
    synthetic_parallel_bands && (identity["synthetic_parallel_bands"]=true)
    curved_leaves && (identity["curved_leaves"]=leaf_config)
    isnothing(whole_tree_driver) || (identity["whole_tree_light"]=module_settings(settings,"whole_tree_light"))
    resume || record_source_inputs(joinpath(out,"source_inputs.json"),ROOT,identity["source_sha256"])
    record_fruit_water && (identity["record_fruit_water"]=true)
    identity["fruit_water_model"]=fruit_water_model
    isnothing(fruit_cell_parameters) || (identity["fruit_cell_parameters"]=Dict(string(k)=>v for (k,v) in pairs(fruit_cell_parameters.values)))
    if !isnothing(fruit_bulk_modulus_mpa)
        identity["fruit_bulk_modulus_mpa"]=fruit_bulk_modulus_mpa
        identity["fruit_initial_turgor"]="Fishman pressure of the converged canopy at fruit set"
    end
    if frost_enabled
        identity["organ_frost_mode"]=frost_driver.mode
        identity["organ_frost_seed"]=frost_driver.seed
        identity["organ_frost_prehistory"]=bytes2hex(sha256(repr(sort!(collect(frost_driver.prehistory);by=first))))
    end
    isnothing(fruit_active_clock) || (identity["fruit_active_clock"]=string(clock_mode))
    isnothing(clock_scale) || (identity["fruit_clock_scale"]=fruit_active_clock.age_scale)
    if haskey(rconf, "vmax_g_gDW_h")
        identity["fruit_vmax_g_gDW_h"] = rconf["vmax_g_gDW_h"]
    end
    !record_leaf_light_hourly && (identity["record_leaf_light_hourly"]=false)
    flowering_context_enabled && (identity["flowering_profile"]=flowering_profile)
    if soil_enabled
        isnothing(refill_fraction) || (identity["irrigation_fc_policy"]=Dict("fraction"=>refill_fraction,"hour_kst"=>6))
        identity["root_zone_profile"]=plain(Dict(string(key)=>getproperty(root_zone.profile,key) for key in propertynames(root_zone.profile)))
        identity["root_zone_forcing_sha256"]=bytes2hex(sha256(repr(sort!(collect(root_zone.hours);by=first))))
    end
    if window_mode
        identity["hour_window"]["start_datetime_kst"]=string(start_datetime)
        identity["hour_window"]["end_datetime_exclusive_kst"]=string(end_datetime)
    end
    if !isempty(runtime_metadata)
        identity["runtime_options"]=runtime_metadata
        identity["effective_settings"]=settings
    end
    climate_for(date)=isnothing(climate_driver) ? phase1_climate(date,cfg,settings) : climate_driver(date,cfg)
    profile=load_assumed_leaf_profile(joinpath(ROOT, "config/leaf_profile.toml");
        authority_path=joinpath(ROOT, "config/parameters.toml"),
        ledger_path=joinpath(ROOT, "evidence/parameter_ledger.json"),
        expansion_days=35.,expansion_provenance="Legacy age label for senescence; new leaf growth reads the paid thermal target.")
    schedule=profile.schedules[:spring]
    ac=TOML.parsefile(joinpath(ROOT, "config/phenology.toml"))["development"]
    optical_path=joinpath(ROOT, "config/spectral_inputs.toml")
    rawopt=TOML.parsefile(optical_path);optics=only(filter(o->o["id"]=="joint_high_reading_endpoints",rawopt["cases"]))
    @assert rawopt["source_csv_sha256"]==digest(joinpath(ROOT,"data/optics/band_representatives_10nm.csv"))
    firstclock=ThermalClock(ThermalIntervalRule(base_C=7.6,threshold=109.,provenance="P060 existing first spring proxy");origin=start+Day(start_hour>0 ? 1 : 0),initial_gdd=0.)
    recurrence=ThermalIntervalRule(base_C=9.,threshold=833.33,provenance="P061 transferred citrus GDD")
    clocks=Dict{Int,ThermalClock}();done=Set{Int}();firstdone=false;nextsid=2
    reproduction=R.ReproductionState(); sites=Dict{Int,NamedTuple}(); flowering_plans=Dict{Int,NamedTuple}()
    seasons=Dict{Int,FloralSeason}()
    leaf_gdd=0.
    leaf_base=Float64(regs["shoot_base_temp"]);leaf_span=Float64(regs["leaf_expansion_gdd"])
    leaf_span>0 || error("Positive leaf expansion degree-days required")
    bud_profile=TOML.parsefile(BUD_PROFILE_PATH)
    bud_rows=NamedTuple[]
    potential_rows=NamedTuple[];rejected_reproduction=NamedTuple[]
    fruit_source=only(load_scenario(joinpath(ROOT, "config/functional.toml");accept_assumptions=true).state.fruits)
    fruit_parameters = fruit_source.parameters
    if haskey(rconf, "vmax_g_gDW_h")
        fruit_coefficients = merge(fruit_parameters.values, (;vmax_g_gDW_h=rconf["vmax_g_gDW_h"]))
        fruit_parameters = FP.SingleFruit.FishmanParameters(;fruit_coefficients...)
    end
    allocation=NamedTuple[];fruit_daily=NamedTuple[]
    harvest_total=0
    hourly=NamedTuple[];daily=NamedTuple[];births=NamedTuple[];removal_rows=NamedTuple[]
    pool_header=true;ray_header=true
    shed_cumulative=0;daily_shed=0
    keys_flux=(:gross_assimilation_c_g,:respiration_c_g,:root_uptake_g,:leaf_transpiration_g,:fruit_transpiration_g)
    cumulative=Dict(k=>0. for k in (keys_flux...,:birth_respiration_c_g,:litter_c_g,:reproductive_litter_c_g,:harvest_c_g,:harvest_water_g,:external_water_g))
    initialC=carbon_stock(plant.state,plant.parameters);steps=0;rejected=0;maxcr=0.;maxwr=0.;coldhours=0
    outdoor_coldhours=0;heated_hours=0;heating_degree_hours=0.
    trace_cache=Dict{String,Any}();executed_band_traces=0
    daily_repro=Dict(k=>0. for k in (:reproductive_litter_c_g,:harvest_c_g,:harvest_water_g,:external_water_g))
    daily_harvest=0
    soil_state=soil_enabled ? RootZoneWater.initial_state(root_zone.profile) : nothing
    soil_start_water_mm=soil_enabled ? soil_state.water_mm : 0.
    soil_totals=Dict(key=>0. for key in SOIL_FLUX_FIELDS)
    max_soil_residual_mm=0.
    completed_days=0;elapsed_before=0.;resume_count=0;loaded_checkpoint=nothing
    if resume
        TOML.parsefile(joinpath(out,"scenario.toml"))==settings ||
            error("saved output scenario differs from the checkpoint source scenario")
        J.parsefile(joinpath(out,"effective_structure.json"))==cfg || error("saved effective structure differs from checkpoint source")
        loaded_checkpoint=load_checkpoint(out,identity)
        (;plant,meta,shoots,firstclock,clocks,done,firstdone,nextsid,reproduction,sites,flowering_plans,
            seasons,leaf_gdd,bud_rows,potential_rows,rejected_reproduction,
            allocation,fruit_daily,harvest_total,hourly,daily,births,removal_rows,pool_header,ray_header,
            shed_cumulative,daily_shed,cumulative,initialC,steps,rejected,maxcr,maxwr,coldhours,
            outdoor_coldhours,heated_hours,heating_degree_hours,trace_cache,executed_band_traces,
            daily_repro,daily_harvest,completed_days,elapsed_before,resume_count)=loaded_checkpoint.payload
        if soil_enabled
            (;soil_state,soil_totals,max_soil_residual_mm)=loaded_checkpoint.payload
        end
        frost_enabled && (frost=loaded_checkpoint.payload.frost)
        fruit_states=loaded_checkpoint.payload.fruit_states
        resume_count+=1
    end
    function plan_bloom!(date, flowering_year)
        get!(flowering_plans,flowering_year) do
            mothers=spring_mother_shoots(shoots,start,flowering_year-1)
            plan=R.plan_flower_sites(flowering_input,mothers)
            source_profile="Yahata2006_Table6_$(plan.expectation.source_year)"
            flowering_context_enabled && (source_profile*="_$(plan.expectation.source_treatment)")
            first_id=2_000_001+length(sites)
            flower_ids=first_id:(first_id+length(plan.sites)-1)
            for (fid,site) in zip(flower_ids,plan.sites)
                sites[fid]=(flower_id=fid,flowering_year=flowering_year,planned_on=string(date),
                    shoot_id=site.shoot_id,parent_id=site.parent_id,node_rank=site.node_rank,flower_type=site.flower_type,
                    source_profile=source_profile,status=:potential,bloom_evaluated_on="")
            end
            (expectation=plan.expectation,flower_ids=flower_ids,mother_count=length(mothers))
        end
    end
    stream_names=(RESULT_STREAMS...,"canopy_rind_hourly.csv","organ_daily.csv","scene_frames.jsonl","radiation.csv")
    frost_enabled && (stream_names=(stream_names...,"organ_frost_hourly.csv"))
    record_leaf_light && (stream_names=(stream_names...,"leaf_light_hourly.csv"))
    thermal_enabled && (stream_names=(stream_names...,"leaf_temperature_hourly.csv","thermal_radiation_hourly.csv"))
    !isnothing(fruit_climate) && (stream_names=(stream_names...,"canopy_fruit_surface.csv"))
    record_fruit_water && (stream_names=(stream_names...,"fruit_water_hourly.csv"))
    soil_enabled && (stream_names=(stream_names...,"soil_water_hourly.csv"))
    if flowering_context_enabled
        stream_names=(stream_names...,"flowering_context_daily.csv","flowering_mother_autumn.csv")
    end
    streams=open_checkpoint_streams(out,stream_names;
        receipt=isnothing(loaded_checkpoint) ? nothing : loaded_checkpoint.receipt)
    pool_io=streams["organ_daily.csv"];frame_io=streams["scene_frames.jsonl"];ray_io=streams["radiation.csv"]
    if frost_enabled
        frost_io=streams["organ_frost_hourly.csv"]
        position(frost_io)==0 && println(frost_io,join(OrganFrost.COLUMNS,','))
    end
    if thermal_enabled
        for (name,columns) in (("leaf_temperature_hourly.csv",leaf_temperature_driver.leaf_columns),
                ("thermal_radiation_hourly.csv",leaf_temperature_driver.radiation_columns))
            io=streams[name]
            position(io)==0 && println(io,join(columns,','))
        end
    end
    if record_fruit_water
        fruit_water_io=streams["fruit_water_hourly.csv"]
        position(fruit_water_io)==0 && println(fruit_water_io,join(FRUIT_WATER_COLUMNS,','))
    end
    if soil_enabled
        soil_water_io=streams["soil_water_hourly.csv"]
        position(soil_water_io)==0 && println(soil_water_io,join(SOIL_WATER_COLUMNS,','))
    end
    if flowering_context_enabled
        for (name,columns) in (("flowering_context_daily.csv",FLOWERING_CONTEXT_COLUMNS),
                ("flowering_mother_autumn.csv",FLOWERING_MOTHER_COLUMNS))
            io=streams[name]
            position(io)==0 && println(io,join(columns,','))
        end
    end
    function checkpoint(day)
        saved_at=time()
        payload=(;plant,meta,shoots,firstclock,clocks,done,firstdone,nextsid,reproduction,sites,flowering_plans,
            seasons,leaf_gdd,bud_rows,potential_rows,rejected_reproduction,
            allocation,fruit_daily,harvest_total,hourly,daily,births,removal_rows,pool_header,ray_header,
            shed_cumulative,daily_shed,cumulative,initialC,steps,rejected,maxcr,maxwr,coldhours,
            outdoor_coldhours,heated_hours,heating_degree_hours,trace_cache,executed_band_traces,
            daily_repro,daily_harvest,soil_state,soil_totals,max_soil_residual_mm,
            completed_days=day,elapsed_before=elapsed_before+time()-started,resume_count)
        payload=merge(payload,(;fruit_states))
        frost_enabled && (payload=merge(payload,(;frost)))
        saved=save_checkpoint(out,payload,identity,streams)
        println("Checkpoint day ",day,": ",round(filesize(joinpath(out,"checkpoints",saved["file"]))/1e6;digits=2),
            " MB in ",round(time()-saved_at;digits=3)," s");flush(stdout)
        saved
    end
    function next_hour_trunk_maintenance(current,temperature_C)
        get(settings["reproduction"],"reserve_trunk_maintenance",false) || return 0.
        donor_id=settings["birth_donor_id"]
        organ=only(o for o in current.state.organs if o.id==donor_id)
        FP.wood_maintenance_c_g_h(organ,current.parameters.organ_kinetics[donor_id],temperature_C)
    end

    function record(day,date,Tmean,flux,birthresp,litter,g;outdoor_Tmean=Tmean,heating_degree_hours_daily=0.,
            timestamp_kst=DateTime(date),interval_start_kst=timestamp_kst,integrated_hours=0,
            geometry_timestamp_kst=timestamp_kst,applied_temperature_mean_C=nothing,
            applied_outdoor_temperature_mean_C=nothing)
        row0=summary(plant,meta,date,day,Tmean,flux,birthresp,litter,g,initialC,cumulative)
        frost_enabled && (row0=merge(row0,FrostCrop.leaf_summary(plant,frost)))
        fc=sum((f.count*f.state.dry_mass_g*plant.parameters.fruit_carbon_fraction for f in plant.state.fruits);init=0.)
        fw=water_stock(plant.state);flowerc=R.flower_carbon_stock(reproduction)
        dry=row0.total_dry_mass_g+sum((f.count*f.state.dry_mass_g for f in plant.state.fruits);init=0.)+
            sum((f.flower_dry_mass_g for f in values(reproduction.flowers) if f.status in (:bud,:flower,:ovary));init=0.)
        total=row0.total_c_g+flowerc
        cr=total-initialC-cumulative[:gross_assimilation_c_g]+cumulative[:respiration_c_g]+
            cumulative[:birth_respiration_c_g]+cumulative[:litter_c_g]+cumulative[:reproductive_litter_c_g]+cumulative[:harvest_c_g]
        wr=fw-cumulative[:root_uptake_g]-cumulative[:external_water_g]+cumulative[:leaf_transpiration_g]+
            cumulative[:fruit_transpiration_g]+cumulative[:harvest_water_g]+get(cumulative,:frost_water_loss_g,0.)
        row=merge(row0,(outdoor_temperature_mean_C=outdoor_Tmean,heating_degree_hours=heating_degree_hours_daily,
            total_c_g=total,total_dry_mass_g=dry,fruit_count=length(plant.state.fruits),
            flower_count=count(f->f.status==:flower,values(reproduction.flowers)),bud_count=count(f->f.status==:bud,values(reproduction.flowers)),ovary_count=count(f->f.status==:ovary,values(reproduction.flowers)),flower_c_g=flowerc,
            fruit_c_g=fc,fruit_water_g=fw,fruit_transpiration_g=flux[:fruit_transpiration_g],
            reproductive_litter_c_g=daily_repro[:reproductive_litter_c_g],
            harvest_c_g=daily_repro[:harvest_c_g],harvest_water_g=daily_repro[:harvest_water_g],
            external_water_g=daily_repro[:external_water_g],harvest_count=daily_harvest,
            harvest_count_cumulative=harvest_total,harvest_c_g_cumulative=cumulative[:harvest_c_g],
            nsc_c_g=row0.sugar_c_g+row0.starch_c_g,nsc_fraction_c=(row0.sugar_c_g+row0.starch_c_g)/total,
            carbon_residual_g=cr,water_residual_g=wr,
            shed_leaf_count=daily_shed,shed_leaf_count_cumulative=shed_cumulative,
            leaf_litter_cumulative_g=cumulative[:litter_c_g]))
        if window_mode
            row=merge(row,(timestamp_kst=string(timestamp_kst),interval_start_kst=string(interval_start_kst),
                integrated_hours=integrated_hours,temperature_context_date=string(Date(interval_start_kst)),
                temperature_context_hours=24,applied_temperature_mean_C=applied_temperature_mean_C,
                applied_outdoor_temperature_mean_C=applied_outdoor_temperature_mean_C,
                geometry_timestamp_kst=string(geometry_timestamp_kst)))
        end
        screen_count(k)=sum(f.count for f in plant.state.fruits if haskey(fruit_states,f.id) && fruit_states[f.id].flavedo[k];init=0)
        row=merge(row,(rind_threshold_fruit_24h=screen_count(1),rind_threshold_fruit_48h=screen_count(2),rind_threshold_fruit_72h=screen_count(3)))
        push!(daily,row);frame=geometry_frame(g;date=date,time_h=plant.state.time_h)
        if window_mode
            frame["timestamp_kst"]=string(timestamp_kst)
            frame["geometry_timestamp_kst"]=string(geometry_timestamp_kst)
            frame["geometry_sampling"]=geometry_timestamp_kst==timestamp_kst ?
                "accepted initial or calendar-midnight geometry" :
                "day-start geometry retained; organ mass and elapsed time are accepted endpoint values"
        end
        frame["summary"]=plain(row); frame["buds"]=Any[];frame["ovaries"]=Any[];frame["flowers"]=Any[];frame["fruits"]=Any[]
        placed_fruits=NamedTuple[]
        obstacles=isempty(plant.state.fruits) ? nothing : canopy_obstacles(g)
        wood=Dict(w.id=>w for w in g.wood);fruitby=Dict(f.id=>f for f in plant.state.fruits)
        for flower in sort!(collect(values(reproduction.flowers));by=f->f.id)
            flower.status in (:bud,:flower,:ovary,:fruit) || continue
            site=sites[flower.id];parent="axis$(site.shoot_id)/node$(flower.node_rank)"
            segment=wood[parent];axis_frame=g.axes[site.shoot_id].frame
            attach=collect(segment.tip)
            fruit=flower.status==:fruit ? fruitby[flower.fruit_id] : nothing
            fruit_age=R.dafb(flower,date)
            radius=isnothing(fruit) ? settings["reproduction"]["flower_symbol_radius_m"] :
                cbrt(3*(fruit.state.water_g+fruit.state.dry_mass_g)/(4pi*fruit.bulk_density_g_cm3))/100
            placement=isnothing(fruit) ? flower_display_placement(axis_frame,flower.node_rank,attach,segment.radius_m) :
                fruit_display_placement(axis_frame,flower.node_rank,segment,radius,placed_fruits;obstacles)
            organ=Dict("id"=>isnothing(fruit) ? flower.id : fruit.id,"flower_id"=>flower.id,
                "parent_wood_id"=>parent,"centre"=>collect(placement.centre),"radius_m"=>radius,"attachment_point"=>attach,
                "shoot_id"=>site.shoot_id,"node_rank"=>flower.node_rank,"born_on"=>R.calendar_label(isnothing(flower.bud_on) || !isnothing(fruit) ? flower.flowering_on : flower.bud_on),"bbch"=>flower.bbch,
                "dafb"=>fruit_age,"status"=>string(flower.status),
                "water_g"=>isnothing(fruit) ? nothing : fruit.state.water_g,
                "dry_mass_g"=>isnothing(fruit) ? flower.flower_dry_mass_g : fruit.state.dry_mass_g,
                "carbon_g"=>isnothing(fruit) ? flower.retained_c_g : fruit.state.dry_mass_g*plant.parameters.fruit_carbon_fraction,
                "source_id"=>flower.source_profile,"provenance"=>flower.provenance,
                "geometry_role"=>isnothing(fruit) ? "photo-referenced flower; placement/pedicel are display conventions" : "mass-derived sphere, clear of leaf blades, petioles, woody segments and other attached fruit and fruit stalks",
                "pedicel_base"=>collect(placement.pedicel_base),"pedicel_length_m"=>placement.pedicel_length_m,
                "flower_type"=>string(flower.flower_type))
            if isnothing(fruit)
                organ["flower_normal"]=placement.flower_normal
            else
                appearance=isnothing(fruit_age) || fruit_age<0 ? nothing : FruitAppearance.colour_at_dafb(PEEL_PROFILE,fruit_age)
                screen=get(fruit_states,fruit.id,nothing)
                if !isnothing(screen)
                    organ["albedo_threshold_crossed_48h"]=screen.albedo[2]
                    organ["flavedo_threshold_crossed_48h"]=screen.flavedo[2]
                    isempty(screen.T) || (organ["core_temperature_C"]=last(screen.T))
                end
                organ["peel_rgb"]=isnothing(appearance) ? nothing : collect(appearance.rgb)
                organ["peel_hex"]=isnothing(appearance) ? nothing : appearance.hex
                organ["peel_cci"]=isnothing(appearance) ? nothing : appearance.cci
                organ["peel_domain"]=isnothing(fruit_age) ? "unknown_full_bloom" : fruit_age<0 ? "before_full_bloom" : string(appearance.domain_status)
                delete!(organ,"bbch")
                organ["pedicel_tip"]=collect(placement.pedicel_tip)
                push!(placed_fruits,merge(placement,(radius_m=radius,)))
            end
            if flower.status==:ovary
                delete!(organ,"bbch")
                organ["display_stage"]="post_petal_fall_ovary"
            end
            group=flower.status==:bud ? "buds" : flower.status==:ovary ? "ovaries" : isnothing(fruit) ? "flowers" : "fruits"
            push!(frame[group],organ)
            if !isnothing(fruit)
                fruit_row=(date=string(date),day=day,time_h=plant.state.time_h,id=fruit.id,flower_id=flower.id,
                    water_g=fruit.state.water_g,dry_mass_g=fruit.state.dry_mass_g,carbon_g=fruit.state.dry_mass_g*plant.parameters.fruit_carbon_fraction,
                    radius_m=radius,time_origin_h=fruit.time_origin_h,age_offset_h=fruit.age_offset_h,
                    effective_age_h=plant.state.time_h-fruit.time_origin_h+fruit.age_offset_h,dafb=something(fruit_age,""),peel_cci=something(organ["peel_cci"],""),peel_hex=something(organ["peel_hex"],""),peel_domain=organ["peel_domain"])
                window_mode && (fruit_row=merge(fruit_row,(timestamp_kst=string(timestamp_kst),)))
                push!(fruit_daily,fruit_row)
            end
        end
        J.print(frame_io,frame);println(frame_io)
        poolrows=[(day=day,date=string(date),time_h=plant.state.time_h,id=o.id,kind=string(o.kind),label=meta[o.id].label,
            structural_c_g=o.structural_c_g,sugar_c_g=o.sugar_c_g,starch_c_g=o.starch_c_g,
            area_m2=o.area_m2,capacity=o.capacity,age_days=day-meta[o.id].born_day,
            effective_water_g=o.effective_water_g,carbon_fraction=meta[o.id].carbon_fraction) for o in plant.state.organs]
        if frost_enabled
            poolrows=[merge(row,FrostCrop.organ_summary(plant,meta,frost,row.id)) for row in poolrows]
        end
        poolrows=map(poolrows) do r
            m=meta[r.id]
            if m.kind==:leaf && m.born_day>=0
                age_gdd=clamp(leaf_gdd-shoots[m.shoot_id].leaf_gdd_origin,0.,leaf_span)
                max_area=m.target_B/x.leaf_ref
                potential_area=(m.initial_B+(m.target_B-m.initial_B)*age_gdd/leaf_span)/x.leaf_ref
                return merge(r,(leaf_expansion_gdd=age_gdd,leaf_potential_area_m2=potential_area,leaf_max_area_m2=max_area))
            end
            merge(r,(leaf_expansion_gdd="",leaf_potential_area_m2="",leaf_max_area_m2=r.kind=="leaf" ? r.area_m2 : ""))
        end
        window_mode && (poolrows=[merge(row,(timestamp_kst=string(timestamp_kst),)) for row in poolrows])
        write_csv_rows(pool_io,poolrows;header=position(pool_io)==0);pool_header=false
        if flowering_context_enabled
            record_flowering_context(streams,plant.state,shoots,start,timestamp_kst,interval_start_kst,
                integrated_hours,row0.leaf_count,row0.leaf_area_m2,daily_harvest)
        end
    end
    if !resume
        plant,g,_,_=synchronize_phase1(plant,meta,shoots,cfg,0,x.leaf_ref,x.base,x.bk,schedule;start_hour=start_hour)
        climate=climate_for(start)
        record(0,start,climate.actual_mean_C,Dict(k=>0. for k in keys_flux),0.,0.,g;outdoor_Tmean=climate.outdoor_mean_C,
            timestamp_kst=start_datetime,interval_start_kst=start_datetime)
        checkpoint(0)
    end
    isnothing(progress_callback) || progress_callback("Running crop simulation", plant.state.time_h,
        start_datetime+Hour(round(Int,plant.state.time_h)))
    try
        for day in completed_days:days-1
            if !isnothing(stop_after_days) && day>=stop_after_days
                return Dict("status"=>"STOPPED_AT_ACCEPTED_CHECKPOINT","completed_days"=>day,"physical_time_h"=>plant.state.time_h)
            end
            date=start+Day(day);climate=climate_for(date);Tmean=climate.actual_mean_C
            thermal_today = thermal_enabled && (isnothing(thermal_date) || thermal_date <= date <= thermal_last)
            first_hour=day==0 ? start_hour : 0
            stop_hour=day==days-1 ? final_hour : 24
            interval_start=DateTime(date)+Hour(first_hour)
            interval_end=DateTime(date)+Hour(stop_hour)
            integrated_hours=stop_hour-first_hour
            geometry_timestamp=interval_start
            birthresp=0.;litter=0.
            requests=NamedTuple[];daily_shed=0;daily_harvest=0
            for k in keys(daily_repro);daily_repro[k]=0.;end
            daily_alloc=Dict{Tuple{String,String},Float64}()
            if first_hour==0
                if !firstdone
                    advance_thermal!(firstclock,date,Tmean)
                    if thermal_ready(firstclock)
                        firstdone=true
                        initial_branching=cfg["branching"]
                        for (rank,azi) in zip(initial_branching["initial_attachment_node_ranks"],
                                initial_branching["initial_azimuth_deg"])
                            push!(requests,(parent=1,rank=rank,azimuth=azi))
                        end
                    end
                end
                for (id,clock) in sort(collect(clocks);by=first)
                    (id in done || day<=shoots[id].born_day) && continue
                    advance_thermal!(clock,date,Tmean)
                    if thermal_ready(clock)
                        push!(done,id)
                        # Reuse P062, not a new natural branching law. The same
                        # rule is applied each year; stocks/clocks are never reset.
                        append!(requests,successor_requests(shoots[id],date,start,cfg))
                    end
                end
                birthresp=0.
                for req in requests
                    if frost_enabled && !FrostCrop.can_break(plant,frost,shoots[req.parent].stem_id,req.rank)
                        nextsid+=1
                        continue
                    end
                    insertion_deg=branch_insertion_angle(nextsid)
                    plant,event=create_shoot_phase1(plant,meta,shoots,cfg,x.base,x.bk,x.leaf_ref,day,
                        nextsid,req.parent,req.rank,insertion_deg,req.azimuth;start_hour=start_hour)
                    push!(births,event);birthresp+=event.growth_respiration_c_g
                    if event.accepted
                        shoots[nextsid]=merge(shoots[nextsid],(leaf_gdd_origin=leaf_gdd,))
                        clocks[nextsid]=ThermalClock(recurrence;origin=date+Day(1),initial_gdd=0.)
                    end
                    nextsid+=1
                end
                # Inventory the sites once the current spring cohort is fixed.
                # This is a planning date, independent of floral induction.
                if dayofyear(date)>=cfg["season_labels"]["summer_start_doy"]
                    plan_bloom!(date,year(date)+1)
                end
                # A successful transaction returns a new floral inventory. Retrieve each current record by ID.
                queue=sort!(collect(keys(reproduction.flowers));by=id->(something(reproduction.flowers[id].transition_on,Date(9999)),id))
                for flower_id in queue
                    flower=reproduction.flowers[flower_id]
                    result=nothing
                    age=R.dafb(flower,date)
                    waiting=flower.status in (:flower,:ovary)
                    deadline=rconf["set_deadline_dafb"]
                    if waiting && !isnothing(age) && age>deadline
                        daily_repro[:reproductive_litter_c_g]+=R.expire_unfunded!(reproduction,flower,date,plant.state.time_h)
                        continue
                    end
                    if waiting && date>=flower.transition_on && date<flower.harvest_on
                        result=R.commit_fruit_transition(FP,plant,reproduction;flower_id=flower.id,fruit_id=flower.id-1_000_000,
                            donor_id=settings["birth_donor_id"],dry_mass_g=rconf["young_fruit_dry_g"],water_g=rconf["young_fruit_water_g"],
                            external_water_input_g=rconf["young_fruit_water_g"],transition_respiration_c_g=0.,
                            reserve_c_g=next_hour_trunk_maintenance(plant,climate.hourly_C[1]),
                            fruit_parameters,bulk_density_g_cm3=fruit_source.bulk_density_g_cm3,
                            fruit_elapsed_h=rconf["fishman_initial_elapsed_h"],
                            provenance="P077 approved 25DAA Nii1980 proxy; water=FW-DW; mismatch with separate printed water preserved in evidence; initialization is not a fitted fruit trajectory",
                            event_id="transition_$(flower.id)",start_cell_clock=!isnothing(fruit_cell_parameters))
                    elseif flower.status==:fruit && date==flower.harvest_on
                        result=R.commit_harvest(FP,plant,reproduction;flower_id=flower.id,event_id="harvest_$(flower.id)")
                        daily_harvest+=1;harvest_total+=1
                    end
                    isnothing(result) && continue
                    if !result.committed
                        push!(rejected_reproduction,(date=string(date),kind="fruit_funding_deferred",id=flower.id,
                            requested_c_g=result.requested_carbon_c_g,available_c_g=result.available_soluble_c_g))
                        continue
                    end
                    plant=result.plant;reproduction=result.reproduction
                    birthresp+=result.ledger.birth_respiration_c_g
                    for k in keys(daily_repro);daily_repro[k]+=getproperty(result.ledger,k);end
                end
                for k in keys(daily_repro);cumulative[k]+=daily_repro[k];end
                plant,g,litter,removed=synchronize_phase1(plant,meta,shoots,cfg,day,x.leaf_ref,x.base,x.bk,schedule;start_hour=start_hour)
                append!(removal_rows,removed);daily_shed+=length(removed);shed_cumulative+=length(removed)
            else
                # No midnight events or thermal credit are invented before a fresh hourly origin.
                g=sizes_phase1(plant,meta,shoots,cfg,day)
            end
            # Optional module whole_tree_light: branches, fruit and the ground join the leaves in the traced scene.
            tree_scene=(isnothing(whole_tree_driver) || isempty(g.leaves)) ? nothing :
                whole_tree_driver.scene(g,plant.state.fruits,CanopyFruit.placements(g,reproduction,sites,plant.state.fruits))
            # Exact reuse only: age/capacity and wood radius do not affect this
            # leaf-only mesh. Every changed leaf mesh receives actual new rays.
            # Solar geometry and weather vary with date. Custom drivers may only
            # reuse the same date, geometry and configuration, never another day.
            mesh_key=bytes2hex(sha256(string([(l.id,l.centre,l.major,l.minor) for l in g.leaves],optics,nrays,
                isnothing(trace_driver) ? "" : string(date,runtime_metadata),curved_leaves ? repr(g.leaf_shape) : "",
                isnothing(tree_scene) ? "" : tree_scene.key)))
            # Thermal PAR energy is only retained for the active day. It must
            # come from that day's spectral trace, never a stale cache entry.
            executed=thermal_today || !haskey(trace_cache,mesh_key)
            par_energy_by_hour=nothing
            fruit_par_by_hour=nothing
            if executed
                trace_result=isnothing(trace_driver) ?
                    (isempty(g.leaves) ? empty_trace(optics,day) :
                        trace_day(g,optics,nrays,day;parallel_bands=synthetic_parallel_bands)) :
                    isnothing(tree_scene) ? trace_driver(g,optics,nrays,day,date) :
                    trace_driver(g,optics,nrays,day,date;tree_scene)
                aa,bb=trace_result
                isnothing(tree_scene) || (fruit_par_by_hour=trace_result[4])
                thermal_today && (par_energy_by_hour=trace_result[3])
                trace_cache[mesh_key]=(anchors=aa,budgets=bb,source_day=day)
                executed_band_traces+=isempty(g.leaves) ? 0 : isnothing(trace_driver) ? length(bb) :
                    count(b->b.emitted_umol_s>0,bb)
            end
            traced=trace_cache[mesh_key];anchors=traced.anchors
            rayrows=[merge(b,(day=day,source_day=traced.source_day,
                ray_executed=executed&&!isempty(g.leaves)&&(isnothing(trace_driver)||b.emitted_umol_s>0),mesh_sha256=mesh_key,
                empty_canopy=isempty(g.leaves))) for b in traced.budgets]
            write_csv_rows(ray_io,rayrows;header=position(ray_io)==0);ray_header=false
            # One daily geometry/light refresh, exactly as the previous adult loop.
            flux=Dict(k=>0. for k in keys_flux)
            environment_settings=settings["environment"]
            integration_settings=settings["numerics"]
            # All topology changes occur at the daily boundary. Hourly advances
            # change leaf physiology and mass, so the ordered IDs can be reused.
            # The light driver treats this input list as read-only.
            fruit_scene=(isnothing(fruit_climate) || isempty(plant.state.fruits)) ? nothing :
                CanopyFruit.day_scene(g,reproduction,sites,plant.state.fruits,fruit_climate.grid)
            capture = geometry_frame(g;date=date,time_h=plant.state.time_h)
            capture["timestamp_kst"] = string(interval_start)
            J.print(streams["geometry_intervals.jsonl"],capture); println(streams["geometry_intervals.jsonl"])
            fruit_flowers = Dict(f.fruit_id=>f for f in values(reproduction.flowers) if f.status==:fruit)
            fruit_positions = isnothing(fruit_scene) && !isempty(plant.state.fruits) ?
                CanopyFruit.placements(g,reproduction,sites,plant.state.fruits) : nothing
            daily_leaf_ids=[organ.id for organ in plant.state.organs if organ.kind==:leaf]
            date_label=string(date)
            for hour in first_hour:stop_hour-1
                temperature_C=climate.hourly_C[hour+1]
                outdoor_temperature_C=climate.outdoor_hourly_C[hour+1]
                relative_humidity=if hasproperty(climate,:hourly_rh)
                    climate.hourly_rh[hour+1]
                else
                    synthetic_daylight_fraction=max(0.,sin(pi*(hour-6)/12))
                    environment_settings["relative_humidity_max"]-(environment_settings["relative_humidity_max"]-
                        environment_settings["relative_humidity_min"])*synthetic_daylight_fraction
                end
                vapor_pressure_deficit_kpa=0.6108*exp(17.27*temperature_C/(temperature_C+237.3))*(1-relative_humidity)
                fruit_temperature_K=temperature_C+273.15
                fruit_attached=!isempty(plant.state.fruits)
                fruit_below_original_range=fruit_attached && fruit_temperature_K<legacy_minimum_fruit_temperature_K
                heating_applied_C=temperature_C-outdoor_temperature_C
                coldhours+=Int(temperature_C<9.85)
                outdoor_coldhours+=Int(outdoor_temperature_C<9.85)
                heated_hours+=Int(temperature_C>outdoor_temperature_C)
                heating_degree_hours+=heating_applied_C
                absorbed_ppfd=hourly_light_driver(anchors,hour,daily_leaf_ids)
                if record_leaf_light
                    light_io=streams["leaf_light_hourly.csv"]
                    position(light_io)==0 && println(light_io,"date,hour,leaf_id,absorbed_ppfd")
                    for leaf_id in sort!(collect(keys(absorbed_ppfd)))
                        println(light_io,date,',',hour,',',leaf_id,',',absorbed_ppfd[leaf_id])
                    end
                end
                if fruit_attached && !(minimum_fruit_temperature_K<=fruit_temperature_K<=maximum_fruit_temperature_K)
                    error("Attached-fruit temperature $(temperature_C) C at $(date) hour $(hour) is outside the $(fruit_pressure_model) equation range $(minimum_fruit_temperature_K)–$(maximum_fruit_temperature_K) K.")
                end
                timestamp=DateTime(date)+Hour(hour)
                soil_hour=if soil_enabled
                    supply=root_zone.hours[timestamp]
                    applied=if !isnothing(refill_fraction) && hour==6
                        capacity=1000 * root_zone.profile.root_depth_m * root_zone.profile.field_capacity_theta
                        refill_fraction * max(0.0, capacity - soil_state.water_mm)
                    else
                        supply.irrigation_mm
                    end
                    RootZoneWater.prepare_hour(root_zone.profile,soil_state;rainfall_mm=supply.rainfall_mm,irrigation_mm=applied)
                end
                soil_psi_mpa=if soil_enabled
                    soil_hour.soil_psi_mpa
                elseif isnothing(soil_water_potential_driver)
                    environment_settings["soil_psi_mpa"]
                else
                    soil_water_potential_driver(timestamp)
                end
                tree_nir=isnothing(tree_scene) ? nothing : whole_tree_driver.nir(g,tree_scene,timestamp)
                coupled_fruit=Dict{Int,NamedTuple}()
                for f in plant.state.fruits
                    if !haskey(fruit_states,f.id)
                        n=isnothing(fruit_climate) ? 0 : length(fruit_climate.grid.n)
                        fruit_states[f.id]=CanopyFruit.initial(f,n,temperature_C)
                    end
                    if !isnothing(fruit_climate)
                        met=get(fruit_climate.weather,timestamp,nothing)
                        isnothing(met) && error("Missing attached-fruit radiation and wind at $timestamp")
                        traced_W=isnothing(tree_scene) ? nothing :
                            fruit_par_by_hour[hour][f.id].+(isnothing(tree_nir.fruit) ? 0. : tree_nir.fruit[f.id])
                        coupled_fruit[f.id]=CanopyFruit.physics(f,fruit_states[f.id],met,fruit_scene,fruit_climate,timestamp,
                            temperature_C,relative_humidity,4;traced_W)
                    end
                end
                micro=Dict(id=>(tissue_C=v.mean_core,evaporation_g_h=v.loss) for (id,v) in coupled_fruit)
                hourly_forcing=FunctionalForcing(temperature_C=temperature_C,ambient_rh=relative_humidity,
                    vpd_kpa=vapor_pressure_deficit_kpa,co2_ppm=environment_settings["co2_ppm"],
                    pressure_kpa=environment_settings["pressure_kpa"],soil_psi_mpa=soil_psi_mpa,
                    absorbed_ppfd=absorbed_ppfd,allow_temperature_extrapolation=environment_settings["temperature_extrapolation"],
                    frost_temperature_extrapolation=frost_enabled && thermal_today && environment_settings["temperature_extrapolation"],
                    fruit_saturation_pressure_model=fruit_pressure_model,fruit_active_clock=fruit_active_clock,
                    fruit_bulk_modulus_mpa=fruit_bulk_modulus_mpa,fruit_environment=micro,
                    fruit_cell_parameters=fruit_cell_parameters)
                leaf_increment=max(0.,temperature_C-leaf_base)/24
                window=(start_gdd=leaf_gdd,increment=leaf_increment,duration=leaf_span,shoots=shoots)
                hourly_parameters=demand_parameters(plant,meta,x.base,x.bk,date,Tmean,day,hour,ac;leaf_window=window)
                frost_enabled && (hourly_parameters=FrostCrop.parameters(plant,hourly_parameters,frost))
                thermal_hour=if thermal_today
                    par_energy=isempty(daily_leaf_ids) ? Dict{Int,Float64}() : par_energy_by_hour[hour]
                    leaf_temperature_driver.prepare(g,par_energy,plant.state,hourly_forcing,
                        hourly_parameters.leaf_parameters,timestamp;
                        (isnothing(tree_nir) ? (;) : (;nir_energy=tree_nir.leaf))...)
                else
                    nothing
                end
                leaf_exchange_cache=thermal_today ? thermal_hour.cache :
                    prepare_leaf_exchange(plant.state,hourly_forcing,hourly_parameters.leaf_parameters)
                frost_enabled && (leaf_exchange_cache=FrostCrop.leaf_cache(plant,leaf_exchange_cache,frost))
                hour_result=advance_interval(plant.state,hourly_forcing,hourly_parameters,1.;
                    max_step_h=integration_settings["max_step_h"],min_step_h=integration_settings["min_step_h"],
                    transport=:effective_gradient,leaf_cache=leaf_exchange_cache,record_fruit_water)
                for f in hour_result.state.fruits
                    old=fruit_states[f.id];heat=get(coupled_fruit,f.id,nothing)
                    evolved=CanopyFruit.accepted(f,old,isnothing(heat) ? (;T=Float64[]) : heat)
                    fruit_states[f.id]=evolved.state
                    carbon=hour_result.fruit_ledger[f.id];nfruit=f.count
                    !isnothing(heat) && !isapprox(carbon.transpiration_g/nfruit,heat.loss;atol=1e-9,rtol=1e-8) &&
                        error("Fruit water debit and latent heat use different evaporation")
                    io=streams["canopy_rind_hourly.csv"];endtime=timestamp+Hour(1)
                    hydraulic=hour_result.evaluation.hydraulics.fruit_evaluations[f.id]
                    base=(;interval_start_kst=timestamp,interval_end_kst=endtime,fruit_id=f.id,fruit_count=nfruit,
                        fruit_osmotic_pressure_mpa=hydraulic.fruit.pi_f_bar/10,fruit_turgor_mpa=hydraulic.fruit.Pf_bar/10,
                        local_vascular_psi_mpa=hydraulic.vascular.Px_bar/10,root_psi_mpa=soil_psi_mpa,
                        air_C=temperature_C,rh_fraction=relative_humidity,water_g=f.state.water_g,dry_mass_g=f.state.dry_mass_g,
                        vascular_water_g=carbon.vascular_water_g/nfruit,surface_loss_g=carbon.transpiration_g/nfruit,
                        net_sugar_c_g=carbon.net_import_c_g/nfruit,maintenance_c_g=carbon.maintenance_respiration_c_g/nfruit,
                        growth_respiration_c_g=carbon.growth_respiration_c_g/nfruit,radius_mm=evolved.radius_mm,
                        rind_C=isnothing(heat) ? "" : heat.mean_rind,core_C=isnothing(heat) ? "" : heat.mean_core,
                        peel_min_C=isnothing(heat) ? "" : minimum(heat.T[1:end-1]),peel_max_C=isnothing(heat) ? "" : maximum(heat.T[1:end-1]),
                        incident_shortwave_W_m2=isnothing(heat) ? "" : heat.sw_W_m2,direct_visible_fraction=isnothing(heat) ? "" : heat.sunlit,
                        latent_energy_J=isnothing(heat) ? "" : heat.latent_J,energy_residual_J=isnothing(heat) ? "" : heat.maxerr,
                        peel_mass_fraction=isnothing(heat) ? "" : heat.peel_fraction,
                        albedo_strain_pct_24h=100evolved.strain[1],albedo_strain_pct_48h=100evolved.strain[2],albedo_strain_pct_72h=100evolved.strain[3],
                        flavedo_strain_pct_24h=100evolved.strain[1],flavedo_strain_pct_48h=100evolved.strain[2],flavedo_strain_pct_72h=100evolved.strain[3],
                        albedo_crossed_24h=evolved.state.albedo[1],albedo_crossed_48h=evolved.state.albedo[2],albedo_crossed_72h=evolved.state.albedo[3],
                        flavedo_crossed_24h=evolved.state.flavedo[1],flavedo_crossed_48h=evolved.state.flavedo[2],flavedo_crossed_72h=evolved.state.flavedo[3])
                    if !isnothing(f.turgor_bar)
                        base=merge(base,(;fruit_turgor_end_mpa=f.turgor_bar/10))
                    end
                    write_csv_rows(io,(base,);header=position(io)==0)
                    centre = isnothing(fruit_scene) ? get(fruit_positions,f.id,nothing) : fruit_scene.patches[f.id].centre
                    record_fruit_exchange(streams["fruit_exchange_hourly.csv"],timestamp,f,hour_result,old,evolved,heat,centre,get(fruit_flowers,f.id,nothing))
                    if !isnothing(heat)
                        grid = fruit_climate.grid
                        grid_io = streams["fruit_surface_grid.csv"]
                        if position(grid_io)==0
                            for (i,v) in enumerate(grid.n)
                                result_row(grid_io,(;cell_id=i,east=v[1],north=v[2],up=v[3],solid_angle_sr=grid.w[i]))
                            end
                        end
                        result_row(streams["fruit_surface_hourly.csv"],(;interval_start_kst=timestamp,fruit_id=f.id,
                            temperature_C_by_cell="["*join(heat.T[1:end-1],",")*"]",core_C=heat.T[end]))
                    end
                    if !isnothing(heat) && fruit_climate.detail_date==date
                        io=streams["canopy_fruit_surface.csv"]
                        cells=[(;timestamp_kst=endtime,fruit_id=f.id,cell_id=i,east=v[1],north=v[2],up=v[3],
                            solid_angle_sr=fruit_climate.grid.w[i],temperature_C=heat.T[i]) for (i,v) in enumerate(fruit_climate.grid.n)]
                        write_csv_rows(io,cells;header=position(io)==0)
                    end
                end
                if soil_enabled
                    accepted_soil=RootZoneWater.finish_hour(root_zone.profile,soil_hour,hour_result.ledger.root_uptake_g)
                    soil_state=accepted_soil.state
                    ledger=accepted_soil.ledger
                    for key in SOIL_FLUX_FIELDS
                        soil_totals[key]+=getproperty(ledger,key)
                    end
                    max_soil_residual_mm=max(max_soil_residual_mm,abs(ledger.soil_water_residual_mm))
                    write_csv_rows(soil_water_io,((;interval_start_kst=timestamp,
                        interval_end_kst=timestamp+Hour(1),ledger...),))
                end
                if record_fruit_water && !isempty(plant.state.fruits)
                    # Integration preserves fruit identity, order and multiplicity
                    # within the hour. Set and harvest occur outside this interval.
                    rows=map(plant.state.fruits,hour_result.state.fruits) do before,after
                        water=hour_result.fruit_water_ledger[before.id]
                        count=before.count
                        water_start_g=count*before.state.water_g
                        water_end_g=count*after.state.water_g
                        residual=water_end_g-water_start_g-water.xylem_water_g-
                            water.phloem_water_approx_g+water.surface_water_loss_g
                        (;interval_start_kst=timestamp,interval_end_kst=timestamp+Hour(1),
                            fruit_id=before.id,fruit_count=count,hydraulic_node=before.hydraulic_node,
                            soil_psi_mpa=hourly_forcing.soil_psi_mpa,
                            air_temperature_C=temperature_C,ambient_rh_fraction=relative_humidity,
                            water_start_g,water_end_g,dry_mass_start_g=count*before.state.dry_mass_g,
                            dry_mass_end_g=count*after.state.dry_mass_g,water...,water_residual_g=residual)
                    end
                    write_csv_rows(fruit_water_io,rows)
                end
                if thermal_today
                    thermal_rows=leaf_temperature_driver.accepted_rows(thermal_hour,hour_result,hourly_parameters,timestamp)
                    write_csv_rows(streams["leaf_temperature_hourly.csv"],thermal_rows)
                    write_csv_rows(streams["thermal_radiation_hourly.csv"],(thermal_hour.radiation_row,))
                end
                if frost_enabled
                    FrostCrop.exposures!(frost_io,frost,frost_driver,timestamp,plant,meta,shoots,
                        thermal_today ? thermal_rows : (),temperature_C; flowers=values(reproduction.flowers),sites=values(sites),complete_log=true)
                end
                record_organ_exchange(streams,timestamp,plant,hour_result,hourly_parameters,hourly_forcing,meta)
                record_flower_states(streams["flower_hourly.csv"],timestamp,reproduction,sites)
                plant=update_planting_state(plant,hour_result.state,hourly_parameters)
                leaf_gdd+=leaf_increment
                if frost_enabled
                    plant,loss_c,loss_water=FrostCrop.lose_reproductive_support(plant,reproduction,frost)
                    if loss_c>0 || !isempty(frost.dead_buds)
                        for f in values(reproduction.flowers)
                            if f.status==:frost_support_lost && sites[f.id].status==:developing
                                sites[f.id]=merge(sites[f.id],(status=:frost_support_lost,))
                            end
                        end
                    end
                    cumulative[:reproductive_litter_c_g]+=loss_c
                    daily_repro[:reproductive_litter_c_g]+=loss_c
                    cumulative[:frost_water_loss_g]=get(cumulative,:frost_water_loss_g,0.)+loss_water
                end
                for key in keys_flux
                    flux_value=getproperty(hour_result.ledger,key)
                    flux[key]+=flux_value
                    cumulative[key]+=flux_value
                end
                for (id,ledger) in hour_result.organ_ledger
                    kind=string(meta[id].kind)
                    for (key,value) in pairs(ledger);pair=(kind,string(key));daily_alloc[pair]=get(daily_alloc,pair,0.)+value;end
                end
                for ledger in values(hour_result.fruit_ledger), (key,value) in pairs(ledger)
                    pair=("fruit",string(key));daily_alloc[pair]=get(daily_alloc,pair,0.)+value
                end
                steps+=hour_result.steps;rejected+=hour_result.rejected_steps
                maxcr=max(maxcr,hour_result.max_carbon_residual_g);maxwr=max(maxwr,hour_result.max_water_residual_g)
                hour_row=(date=date_label,time_h=plant.state.time_h,temperature_C=temperature_C,
                    outdoor_temperature_C=outdoor_temperature_C,heating_applied_C=heating_applied_C,
                    attached_fruit_below_original_range=fruit_below_original_range,
                    low_temperature_extrapolation=temperature_C<9.85,total_c_g=R.total_carbon_stock(FP,plant,reproduction),
                    functional_c_g=carbon_stock(plant.state,hourly_parameters),flower_c_g=R.flower_carbon_stock(reproduction),
                    phloem_sugar_g_g_water=hour_result.evaluation.phloem_sugar_g_g_water,
                    gross_assimilation_c_g=hour_result.ledger.gross_assimilation_c_g,respiration_c_g=hour_result.ledger.respiration_c_g,
                    root_uptake_g=hour_result.ledger.root_uptake_g,leaf_transpiration_g=hour_result.ledger.leaf_transpiration_g,
                    carbon_residual_g=hour_result.carbon_residual_g,water_residual_g=hour_result.water_residual_g,
                    accepted_steps=hour_result.steps,rejected_steps=hour_result.rejected_steps)
                frost_enabled && (hour_row=merge(hour_row,(frost_reproductive_litter_c_g=loss_c,frost_fruit_water_loss_g=loss_water)))
                window_mode && (hour_row=merge(hour_row,(timestamp_kst=string(DateTime(date)+Hour(hour)),)))
                push!(hourly,hour_row)
                diagnostic=hour_result.evaluation
                hydraulic=diagnostic.hydraulics
                result_row(streams["clock_hourly.csv"],(;interval_start_kst=timestamp,interval_end_kst=timestamp+Hour(1),
                    hour_row...,ambient_rh_fraction=relative_humidity, vpd_kpa=vapor_pressure_deficit_kpa,
                    co2_ppm=hourly_forcing.co2_ppm,pressure_kpa=hourly_forcing.pressure_kpa,soil_psi_mpa,
                    organ_count=length(hour_result.state.organs),fruit_count=length(hour_result.state.fruits),
                    frost_enabled,leaf_energy_balance=thermal_today,fruit_energy_balance=!isnothing(fruit_climate),
                    soil_water_balance=soil_enabled,leaf_gdd_end=leaf_gdd,
                    transit_residual_c_g_h=diagnostic.transit_residual_c_g_h,hydraulic_iterations=hydraulic.iterations,
                    root_evaluations=diagnostic.root_diagnostics.evaluations,root_iterations=diagnostic.root_diagnostics.iterations,
                    hydraulic_max_residual_g_h=hydraulic.max_node_residual_g_h,
                    root_uptake_g_h=hydraulic.root_uptake_g_h,fruit_vascular_inflow_g_h=hydraulic.fruit_vascular_inflow_g_h,
                    fruit_transpiration_g=hour_result.ledger.fruit_transpiration_g,
                    max_substep_carbon_residual_g=hour_result.max_carbon_residual_g,max_substep_water_residual_g=hour_result.max_water_residual_g))
                if frost_enabled
                    if (:root,1) in frost.dead
                        # Root ID 1 is the entire root system; an individual fine root cannot trigger this stop.
                        terminal=Dict("status"=>"WHOLE_ROOT_SYSTEM_DEAD","time_kst"=>string(timestamp+Hour(1)),
                            "accepted_hours"=>plant.state.time_h,"standing_c_g"=>R.total_carbon_stock(FP,plant,reproduction),
                            "standing_fruit_water_g"=>water_stock(plant.state),"frost_mode"=>frost.mode)
                        csv(joinpath(out,"hourly_balance.csv"),hourly)
                        open(io->TOML.print(io,terminal),joinpath(out,"frost_terminal.toml"),"w")
                        return terminal
                    end
                end
                isnothing(progress_callback) || progress_callback("Integrating crop", plant.state.time_h,
                    DateTime(date)+Hour(hour+1))
            end
            # Credit spring heat only after the observed local day has been integrated.
            if first_hour==0 && stop_hour==24 && year(date)>year(start)
                yy=year(date)
                season=get!(FloralSeason,seasons,yy)
                plan=plan_bloom!(date,yy)
                if !isempty(plan.flower_ids) && (isnothing(season.full_bloom) ||
                        any(id->haskey(reproduction.flowers,id) && reproduction.flowers[id].status==:bud,plan.flower_ids))
                    # Reserve exactly one existing hourly cost before allocating donor sugar.
                    # At the terminal boundary only the last observed temperature is available.
                    next_temp=if get(rconf,"reserve_trunk_maintenance",false) && day+1<days
                        first(climate_for(Date(interval_end)).hourly_C)
                    else
                        last(climate.hourly_C)
                    end
                    reserve=next_hour_trunk_maintenance(plant,next_temp)
                    developed=advance_flower_season!(plant,reproduction,sites,plan,season,Tmean,Date(interval_end),
                        ac,rconf,bud_profile,settings["birth_donor_id"],site->!frost_enabled || FrostCrop.can_break(plant,frost,site.parent_id,site.node_rank);reserve_c_g=reserve)
                    plant=developed.plant;birthresp+=developed.resp;append!(bud_rows,developed.rows)
                end
            end
            if stop_hour==24
                end_date=Date(interval_end)
                for flower in values(reproduction.flowers)
                    age=R.dafb(flower,end_date)
                    if flower.status in (:flower,:ovary) && !isnothing(age) && age>rconf["set_deadline_dafb"]
                        shed=R.expire_unfunded!(reproduction,flower,end_date,plant.state.time_h)
                        daily_repro[:reproductive_litter_c_g]+=shed
                        cumulative[:reproductive_litter_c_g]+=shed
                    elseif flower.status==:flower && end_date>=flower.flowering_on+Day(rconf["petal_fall_days"])
                        shed=R.shed_corolla!(reproduction,flower,end_date,plant.state.time_h,rconf["ovary_dry_g"])
                        daily_repro[:reproductive_litter_c_g]+=shed
                        cumulative[:reproductive_litter_c_g]+=shed
                    end
                end
            end
            cumulative[:birth_respiration_c_g]+=birthresp;cumulative[:litter_c_g]+=litter
            snapshot_day=stop_hour==24 ? day+1 : day
            snapshot_date=Date(interval_end)
            if stop_hour==24
                plant,g,end_litter,removed=synchronize_phase1(plant,meta,shoots,cfg,day+1,x.leaf_ref,x.base,x.bk,schedule;start_hour=start_hour)
                cumulative[:litter_c_g]+=end_litter;litter+=end_litter
                append!(removal_rows,removed);daily_shed+=length(removed);shed_cumulative+=length(removed)
                geometry_timestamp=interval_end
            end
            applied_hours=first_hour+1:stop_hour
            period_heating=window_mode && integrated_hours!=24 ? sum(climate.hourly_C[i]-climate.outdoor_hourly_C[i] for i in applied_hours) : climate.heating_degree_hours
            record(snapshot_day,snapshot_date,Tmean,flux,birthresp,litter,g;outdoor_Tmean=climate.outdoor_mean_C,
                heating_degree_hours_daily=period_heating,timestamp_kst=interval_end,
                interval_start_kst=interval_start,integrated_hours=integrated_hours,
                geometry_timestamp_kst=geometry_timestamp,
                applied_temperature_mean_C=sum(climate.hourly_C[i] for i in applied_hours)/integrated_hours,
                applied_outdoor_temperature_mean_C=sum(climate.outdoor_hourly_C[i] for i in applied_hours)/integrated_hours)
            for ((kind,metric),value) in sort!(collect(daily_alloc);by=first)
                allocation_row=(date=string(snapshot_date),day=snapshot_day,kind=kind,metric=metric,value=value)
                window_mode && (allocation_row=merge(allocation_row,(timestamp_kst=string(interval_end),
                    interval_start_kst=string(interval_start),integrated_hours=integrated_hours)))
                push!(allocation,allocation_row)
            end
            for io in values(streams);flush(io);end
            if stop_hour==24 && (mod(day+1,checkpoint_every_days)==0 || day+1==days || day+1==stop_after_days)
                isnothing(progress_callback) || progress_callback("Saving checkpoint", plant.state.time_h, interval_end)
                checkpoint(day+1)
            end
            stop_hour==24 && mod(day+1,30)==0 && (println("Accepted ",day+1,"/",days," days; leaves=",daily[end].leaf_count,
                " fruits=",length(plant.state.fruits)," DW=",round(daily[end].total_dry_mass_g;digits=3)," g; C residual=",daily[end].carbon_residual_g);flush(stdout))
        end
    catch err
        open(joinpath(out,"failure.txt"),"w") do io;showerror(io,err,catch_backtrace());end
        csv(joinpath(out,"partial_hourly.csv"),hourly)
        csv(joinpath(out,"partial_daily.csv"),daily)
        open(joinpath(out,"partial_reproduction_events.json"),"w") do io;J.print(io,plain.(reproduction.events));end
        rethrow()
    finally
        for io in values(streams);close(io);end
    end
    plant.state.time_h==requested_duration_h || error("accepted elapsed time does not match the requested hourly window")
    csv(joinpath(out,"hourly_balance.csv"),hourly);csv(joinpath(out,"daily.csv"),daily)
    csv(joinpath(out,"birth_events.csv"),births);csv(joinpath(out,"leaf_removal_events.csv"),removal_rows)
    csv(joinpath(out,"allocation_daily.csv"),allocation);csv(joinpath(out,"fruit_daily.csv"),fruit_daily)
    if isempty(fruit_daily)
        write(joinpath(out,"fruit_daily.csv"),"date,day,time_h,id,flower_id,water_g,dry_mass_g,carbon_g,radius_m,time_origin_h,age_offset_h,effective_age_h,dafb,peel_cci,peel_hex,peel_domain" * (window_mode ? ",timestamp_kst\n" : "\n"))
    end
    for (yy,sn) in sort!(collect(seasons);by=first)
        plan=flowering_plans[yy];e=plan.expectation;ids=plan.flower_ids
        opened=[id for id in ids if haskey(reproduction.flowers,id) && !isnothing(reproduction.flowers[id].flowering_on)]
        row=(year=yy,date=something(R.calendar_label(sn.full_bloom),""),eligible_previous_spring_nodes=e.eligible_nodes,
            potential_flower_mean=e.expectations.flowers,integer_potential=length(ids),accepted=length(opened),
            rejected=count(id->sites[id].status==:frost_ineligible || sites[id].status==:frost_support_lost,ids),
            profile_year=e.source_year,eligible_mother_shoots=plan.mother_count,
            mother_shoots_with_potential=length(Set(sites[id].shoot_id for id in ids)),
            mother_shoots_with_flowers=length(Set(sites[id].shoot_id for id in opened)),
            first_open_on=something(R.calendar_label(sn.first_open),""),eligible_at_swelling=sn.eligible,
            developing=count(id->haskey(reproduction.flowers,id) && reproduction.flowers[id].status==:bud,ids))
        if flowering_context_enabled
            row=merge(row,(flowering_profile=flowering_profile,source_treatment=e.source_treatment,
                source_harvest_date=string(e.source_harvest_date),flowers_per_100_nodes=e.rates_per100.flowers))
        end
        push!(potential_rows,row)
    end
    open(joinpath(out,"bud_development_daily.csv"),"w") do io
        println(io,"date,flower_id,parent_id,node_rank,bbch,thermal_fraction,paid_fraction,paid_today_c_g,retained_c_g,growth_respiration_today_c_g,nongrowth_respiration_today_c_g,donor_id,donor_sugar_before_g")
        write_csv_rows(io,bud_rows)
    end
    csv(joinpath(out,"potential_flowering.csv"),potential_rows);csv(joinpath(out,"rejected_reproduction.csv"),rejected_reproduction)
    site_path=joinpath(out,"flower_bud_sites.csv")
    open(site_path,"w") do io
        println(io,join(FLOWERING_SITE_COLUMNS,','))
        write_csv_rows(io,[sites[id] for id in sort!(collect(keys(sites)))])
    end
    open(joinpath(out,"reproduction_events.json"),"w") do io;J.print(io,plain.(reproduction.events));end
    open(joinpath(out,"reproduction_final.json"),"w") do io;J.print(io,plain(R.reproduction_snapshot(reproduction;date=Date(end_datetime))));end
    annual=NamedTuple[]
    # Flows are attributed to their integration interval, not the following snapshot date.
    for yy in year(start):year(start+Day(days-1))
        rows=window_mode ? [r for r in daily if r.integrated_hours>0 && year(DateTime(r.interval_start_kst))==yy] :
            [r for r in daily if r.day>0 && year(Date(r.date)-Day(1))==yy]
        isempty(rows)&&continue
        last=rows[end]
        annual_row=(year=yy,end_date=last.date,total_dry_mass_g=last.total_dry_mass_g,total_c_g=last.total_c_g,
            sugar_c_g=last.sugar_c_g,starch_c_g=last.starch_c_g,nsc_c_g=last.nsc_c_g,nsc_fraction_c=last.nsc_fraction_c,
            structural_c_g=last.structural_c_g,leaf_area_m2=last.leaf_area_m2,leaf_count=last.leaf_count,shoot_count=last.shoot_count,
            gross_c_g=sum(r.gross_c_g for r in rows),respiration_c_g=sum(r.respiration_c_g for r in rows),
            birth_respiration_c_g=sum(r.birth_respiration_c_g for r in rows),
            total_respiration_c_g=sum(r.respiration_c_g+r.birth_respiration_c_g for r in rows),
            leaf_litter_c_g=sum(r.litter_c_g for r in rows),reproductive_litter_c_g=sum(r.reproductive_litter_c_g for r in rows),
            harvest_count=sum(r.harvest_count for r in rows),harvest_c_g=sum(r.harvest_c_g for r in rows),
            harvest_water_g=sum(r.harvest_water_g for r in rows),peak_fruit_count=maximum(r.fruit_count for r in rows),
            peak_flower_count=maximum(r.flower_count for r in rows),carbon_residual_g=last.carbon_residual_g,water_residual_g=last.water_residual_g)
        window_mode && (annual_row=merge(annual_row,(end_datetime_kst=last.timestamp_kst,
            integrated_hours=sum(r.integrated_hours for r in rows))))
        push!(annual,annual_row)
    end
    csv(joinpath(out,"annual_summary.csv"),annual)
    payload=Dict("meta"=>Dict("status"=>"PHASE1 LITERATURE-BORROWED COUPLED PROTOTYPE — NOT BIOLOGICALLY VALIDATED",
        "decision"=>get(settings,"decision",SETTINGS["decision"]),"title"=>"CitrusFSPM", "start_date"=>string(start),
        "end_date"=>string(start+Day(days)),"days"=>days,"initial_dry_mass_g"=>76.,
        "initial_leaf_age_proxy_days"=>35,"leaf_lifespan_days"=>730,
        "fruit_scope_label"=>"Literature-based potential flowers → finite carbon payment → fruit → 25 November harvest",
        "fruit_scope_note"=>"No fruit in the first year. Every accepted flower transitions to fruit. Natural fruit drop, NSC-driven floral induction and an alternate-bearing prediction mechanism are not included.",
        "notes"=>["Spring/summer/autumn shoot lengths of 0.195/0.246/0.126 m and node counts of 11/13/9 are borrowed literature means.",
            "All new shoots draw a parent-relative insertion angle from a 35–75 degree scaled Beta(3, 2) with mean 59 degrees. The 180-degree renewal azimuth is a spatial convention.",
            "Flower construction and respiratory costs are paid from swelling to anthesis. After petal fall, ovaries can transition from day 25 while donor funding and the DAFB deadline permit using the Nii1980 young-fruit mass proxy. Initial water is recorded as an input.",
            "Shoot, flower and fruit costs are paid from trunk sugar; rejected payments remain recorded.",
            "Harvest on 25 November, a representative date for the reported late-November period, removes the actual remaining carbon and water. This is harvest removal, not natural fruit drop.",
            "Organ carbon and reserve-carbon histories continue across years; natural alternate bearing has not been demonstrated.",
            "Limitations include 30-band leaf ray tracing, a 730-day leaf lifespan and uncalibrated fruit coefficients.",
            "The baseline uses repeated synthetic weather.",
            "The P079 hypothetical facility imposes an hourly 13 C minimum. GDD uses the daily mean of the heated temperatures; humidity, light and soil conditions retain the existing synthetic inputs.",
            "Potential flower sites are inventoried after the spring cohort is fixed. Sites follow Yahata Table 6 density by mother-shoot node count.",
            "Flowers use photo-referenced geometry. Fruit spheres retain mass-derived radii and original parent nodes; modeled pedicels deflect or extend to keep fruits apart."],
        "limits"=>"No independent biological validation, endogenous floral induction, calibrated background fruit drop, fruit/wood optical shading, ABA or C-N"),
        "daily"=>plain.(daily),"frame_file"=>"scene_frames.jsonl")
    if !isempty(runtime_metadata)
        payload["meta"]["environment"] = runtime_metadata
        payload["meta"]["decision"] = settings["decision"]
        if !isnothing(climate_driver)
            filter!(note->!occursin("repeated synthetic weather",note) &&
                !occursin("P079 hypothetical facility",note),payload["meta"]["notes"])
        end
        push!(payload["meta"]["notes"],"The run's forcing and experiment options are recorded in pipeline_options.toml.")
    end
    if axial_fraction!=1
        push!(payload["meta"]["notes"],"New shoot length caps use $(100*axial_fraction)% of the source references; earlier radial growth uses the same paid structural carbon and volume proxy.")
    end
    if window_mode
        merge!(payload["meta"],Dict("start_datetime_kst"=>string(start_datetime),
            "end_datetime_exclusive_kst"=>string(end_datetime),"duration_h"=>requested_duration_h,
            "hourly_window"=>true,"temperature_context"=>"Full 24-hour calendar-day means retain the daily model; flux/heating totals cover only integrated hours.",
            "initialization_policy"=>"Fresh nursery state at the selected hour; no midnight events or thermal credit before that origin.",
            "partial_endpoint_geometry"=>"No end-day synchronization before midnight; final partial frame retains day-start geometry."))
    end
    open(joinpath(out,"scene_meta.json"),"w") do io;J.print(io,payload);end
    receipt=Dict("status"=>"COMPLETE_PHASE1_COUPLED_REFERENCE",
        "decision"=>get(settings,"decision",SETTINGS["decision"]),"duration_days"=>days,"duration_h"=>plant.state.time_h,
        "start_date"=>string(start),"end_date"=>string(start+Day(days)),"requested_calendar_years"=>4,
        "initial_dry_mass_g"=>76.,"final_dry_mass_g"=>daily[end].total_dry_mass_g,
        "initial_c_g"=>initialC,"final_c_g"=>daily[end].total_c_g,"initial_leaf_count"=>25,
        "final_leaf_count"=>daily[end].leaf_count,"accepted_shoots"=>count(b->b.accepted,births),
        "rejected_shoots"=>count(b->!b.accepted,births),"fruit_count"=>length(plant.state.fruits),"fruit_mode"=>"literature_potential_paid_carbon",
        "leaf_expansion_base_C"=>leaf_base,"leaf_expansion_gdd"=>leaf_span,
        "new_leaf_max_area_m2"=>cfg["new_leaf_geometry"]["leaf_area_m2"],
        "fruit_set_deadline_dafb"=>rconf["set_deadline_dafb"],"petal_fall_days_after_individual_opening"=>rconf["petal_fall_days"],"floral_development"=>"thermal_and_paid_carbon",
        "flower_stage_fractions"=>bud_profile["thermal_fractions"],"fruit_colour_source"=>PEEL_PROFILE.source["id"],
        "fruit_respiration_model"=>"P084_nonnegative_growth","fruit_carbon_fraction"=>plant.parameters.fruit_carbon_fraction,
        "harvest_count"=>harvest_total,"shed_leaf_count"=>shed_cumulative,
        "low_temperature_hours"=>coldhours,"outdoor_low_temperature_hours"=>outdoor_coldhours,
        "attached_fruit_hours_below_original_range"=>count(row->row.attached_fruit_below_original_range,hourly),
        "fruit_saturation_pressure_model"=>string(fruit_pressure_model),
        "fruit_temperature_provenance_sha256"=>digest(joinpath(@__DIR__, "../../evidence/fruit_temperature_provenance.toml")),
        "environmental_minimum_C"=>get(settings["environment"],"environmental_minimum_C","not_set"),
        "heated_hours"=>heated_hours,"heating_degree_hours"=>heating_degree_hours,
        "temperature_policy"=>"P079 synthetic facility heating; hourly actual=max(minimum,outdoor); actual daily mean drives thermal clocks",
        "checkpoint_interval_days"=>checkpoint_every_days,"resume_count"=>resume_count,
        "checkpoint_sources_sha256"=>identity["source_sha256"],
        "global_carbon_residual_g"=>daily[end].carbon_residual_g,"global_water_residual_g"=>daily[end].water_residual_g,
        "max_step_carbon_residual_g"=>maxcr,"max_step_water_residual_g"=>maxwr,
        "max_attachment_residual_m"=>maximum(r.attachment_residual_m for r in daily),
        "actual_spectral_traces"=>executed_band_traces,"ray_anchor_evaluations"=>3days,
        "actual_ray_anchor_count"=>executed_band_traces÷30,"unique_optical_meshes"=>length(trace_cache),"nrays_per_band"=>nrays,
        "accepted_steps"=>steps,"rejected_steps"=>rejected,"cumulative_fluxes"=>Dict(string(k)=>v for (k,v) in cumulative),
        "julia_version"=>string(VERSION),"manifest_sha256"=>digest(joinpath(ROOT, "Manifest.toml")),
        "production_parameter_sha256"=>digest(joinpath(ROOT, "config/parameters.toml")),
        "runner_sha256"=>digest(@__FILE__),"geometry_sha256"=>digest(joinpath(Baseline.ROOT,"src/nursery/geometry.jl")),
        "support_sha256"=>digest(joinpath(@__DIR__, "architecture.jl")),
        "reproduction_sha256"=>digest(joinpath(@__DIR__, "reproduction.jl")),
        "reproductive_geometry_sha256"=>digest(joinpath(@__DIR__, "reproductive_geometry.jl")),
        "flower_bud_sites_sha256"=>digest(site_path),
        "baseline_runner_sha256"=>digest(joinpath(Baseline.ROOT,"src/nursery/run_year.jl")),
        "source_inventory_sha256"=>digest(joinpath(ROOT,cfg["initial_inventory"])),
        "scenario_sha256"=>digest(joinpath(@__DIR__, "../../config/simulation.toml")),"elapsed_seconds"=>elapsed_before+time()-started,
        "scene_frames_sha256"=>digest(joinpath(out,"scene_frames.jsonl")),
        "scene_meta_sha256"=>digest(joinpath(out,"scene_meta.json")),"biological_validation"=>false,
        "calibration"=>false,"new_physiology_values_are_scenario_assumptions"=>true)
    if haskey(rconf, "vmax_g_gDW_h")
        receipt["fruit_vmax_g_gDW_h"] = fruit_parameters.values.vmax_g_gDW_h
    end
    isnothing(clock_scale) || (receipt["fruit_clock_scale"]=fruit_active_clock.age_scale)
    if flowering_context_enabled
        receipt["flowering_profile"]=Dict("name"=>flowering_profile,"source_doi"=>"10.2503/jjshs.75.32",
            "source_flowering_year"=>flowering_source.source_year,
            "source_treatment"=>flowering_source.source_treatment,
            "source_harvest_date"=>string(flowering_source.source_harvest_date),
            "flowers_per_100_previous_spring_mother_nodes"=>flowering_source.rates_per100.flowers,
            "role"=>"Prescribed density. The source harvest date identifies the field treatment; the model keeps its configured harvest date.")
    end
    if soil_enabled
        residual_mm=soil_state.water_mm-soil_start_water_mm-soil_totals[:rainfall_mm]-soil_totals[:irrigation_mm]+
            soil_totals[:runoff_mm]+soil_totals[:drainage_mm]+soil_totals[:root_uptake_mm]+soil_totals[:root_return_overflow_mm]
        receipt["root_zone_water_balance"]=merge(Dict(string(key)=>value for (key,value) in soil_totals),
            Dict("initial_soil_water_mm"=>soil_start_water_mm,"final_soil_water_mm"=>soil_state.water_mm,
                "max_hour_residual_mm"=>max_soil_residual_mm,"global_residual_mm"=>residual_mm))
    end
    if !isempty(runtime_metadata)
        receipt["decision"] = settings["decision"]
        receipt["runtime_options"] = runtime_metadata
        receipt["temperature_policy"] = get(runtime_metadata,"temperature_policy","configured weather")
        receipt["scenario_sha256"] = digest(joinpath(out,"scenario.toml"))
        delete!(receipt,"requested_calendar_years")
        if !isnothing(trace_driver)
            receipt["ray_anchor_evaluations"] = sum(length(v.anchors) for v in values(trace_cache))
            receipt["actual_ray_anchor_count"] = sum(length(unique(b.hour for b in v.budgets if b.emitted_umol_s>0)) for v in values(trace_cache))
        end
        receipt["trace_cache_entries"] = length(trace_cache)
        delete!(receipt,"unique_optical_meshes")
    end
    if frost_enabled
        receipt["organ_frost_mode"]=frost.mode
        receipt["frost_seed"]=frost.seed
        receipt["frost_leaf_response_lower_C"]=-12.0
        receipt["frost_shoot_bud_temperature_fallback"]="hourly crop air temperature (air_temperature_proxy)"
        receipt["frost_organ_log"]=frost_driver.sparse ? "freezing, observations and episode closure" : "all hours"
        receipt["frost_dead_organs"]=[string(k,"/",id) for (k,id) in sort!(collect(frost.dead))]
        receipt["frost_fruit_water_loss_g"]=get(cumulative,:frost_water_loss_g,0.)
    end
    if window_mode
        merge!(receipt,Dict("hourly_window"=>true,"start_hour"=>start_hour,"end_hour"=>end_hour,
            "start_datetime_kst"=>string(start_datetime),"end_datetime_exclusive_kst"=>string(end_datetime),
            "calendar_dates_touched"=>days,"date_fields_scope"=>"calendar-date envelope; exact endpoints are the datetime fields",
            "partial_final_day"=>final_hour!=24,"temperature_context_hours_per_date"=>24))
        delete!(receipt,"requested_calendar_years")
    end
    open(joinpath(out,"run_receipt.toml"),"w") do io;TOML.print(io,receipt;sorted=true);end
    if window_mode
        println("Completed ",requested_duration_h," hours across ",days," calendar dates; DW ",receipt["final_dry_mass_g"]," g, C residual ",receipt["global_carbon_residual_g"])
    else
        println("Completed ",days," days; DW ",receipt["final_dry_mass_g"]," g, C residual ",receipt["global_carbon_residual_g"])
    end
    receipt
end
if abspath(PROGRAM_FILE)==abspath(@__FILE__)
    resume="--resume" in ARGS;args=filter(!=("--resume"),ARGS)
    1<=length(args)<=3 || error("run_phase1.jl OUTPUT [days=1461] [rays_per_band=2000] [--resume]")
    run_phase1(abspath(args[1]);days=length(args)>=2 ? parse(Int,args[2]) : 1461,
        nrays=length(args)>=3 ? parse(Int,args[3]) : 2000,resume=resume)
end
