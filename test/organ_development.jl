using Test
include("../src/simulation/run_phase1.jl")

@testset "Leaf thermal window, paid expansion and mature ceiling" begin
    cfg=J.parsefile(joinpath(ROOT,"data/plant/structure.json"))
    x=initialize(cfg)
    params=TOML.parsefile(joinpath(ROOT,"config/phenology.toml"))["development"]
    id=10001
    o=only(o for o in x.plant.state.organs if o.id==id)
    meta=copy(x.meta)
    m=merge(meta[id],(born_day=0,initial_B=o.structural_c_g,target_B=2o.structural_c_g))
    meta[id]=m
    function potential(before,increment)
        window=(start_gdd=before,increment=increment,duration=150.,shoots=Dict(1=>(leaf_gdd_origin=0.,)))
        demand_parameters(x.plant,meta,x.base,x.bk,Date(2015,4,1),15.,2,12,params;leaf_window=window)
    end
    @test potential(0.,0.).organ_kinetics[id].potential_growth_c_g_h==0
    @test potential(15.,1.).organ_kinetics[id].potential_growth_c_g_h<potential(75.,1.).organ_kinetics[id].potential_growth_c_g_h
    @test potential(149.,8.).organ_kinetics[id].potential_growth_c_g_h≈m.target_B-o.structural_c_g
    @test potential(150.,10.).organ_kinetics[id].potential_growth_c_g_h==0
    @test potential(15.,1.).organ_kinetics[10002].potential_growth_c_g_h==0
    ids=[l.id for l in x.plant.state.organs if l.kind==:leaf]
    forcing=FP.FunctionalForcing(temperature_C=20.,ambient_rh=.75,vpd_kpa=.5,co2_ppm=420.,pressure_kpa=101.3,
        soil_psi_mpa=-.03,absorbed_ppfd=Dict(i=>0. for i in ids))
    k=potential(145.,1.)
    function rates(sugar)
        os=[a.id==id ? Baseline.replace_organ(a;S=sugar) : a for a in x.plant.state.organs]
        state=FP.PlantState(0.,os,x.plant.state.fruits)
        FP.carbon_allocation_rates(state,forcing,k,1/12).evaluation.organ_rates[id]
    end
    enough=rates(.05)
    # Even the depleted leaf must pay its measured dark respiration during the step.
    at_maintenance=rates(enough.respiration_c_g_h/12+1e-14)
    @test at_maintenance.structural_growth_c_g_h<1e-10
    @test enough.structural_growth_c_g_h>1e-5
end

@testset "Individual BBCH, finite donor, stage and cohort clocks" begin
    x=initialize(J.parsefile(joinpath(ROOT,"data/plant/structure.json")))
    ac=TOML.parsefile(joinpath(ROOT,"config/phenology.toml"))["development"]
    prof=TOML.parsefile(BUD_PROFILE_PATH)
    bud=SETTINGS["reproduction"]
    observations=Dict(51=>0.,55=>prof["thermal_fractions"][1],56=>prof["thermal_fractions"][2],59=>prof["thermal_fractions"][3],60=>1.)
    @test all(flower_stage(q,prof)==code for (code,q) in observations)
    r=R.ReproductionState()
    function donor(p,s)
        organs=[o.id==3 ? Baseline.replace_organ(o;S=s) : o for o in p.state.organs]
        FP.update_planting_state(p,FP.PlantState(p.state.time_h,organs,p.state.fruits),p.parameters)
    end
    plant=donor(x.plant,0.)
    plan=(flower_ids=[2000001,2000002],)
    sites=Dict(id=>(flower_id=id,flowering_year=2016,planned_on="2015-06-01",shoot_id=1,parent_id=4,node_rank=i,
        flower_type=:leafy_inflorescence,source_profile="synthetic",status=:potential,bloom_evaluated_on="") for (i,id) in enumerate(plan.flower_ids))
    season=FloralSeason(bud_gdd=ac["budburst_gdd"])
    date=Date(2016,4,1)
    step(p,t,d)=advance_flower_season!(p,r,sites,plan,season,t,d,ac,bud,prof,3,site->true)
    z=step(plant,8.,date)
    @test all(x->x.bbch==51,z.rows)
    season.bloom_gdd=ac["full_bloom_gdd"]
    z=step(z.plant,8.,date+Day(1))
    @test all(x->x.paid_today_c_g==0 && x.thermal_fraction==1 && x.bbch==51,z.rows)
    @test isnothing(season.first_open) && isnothing(season.full_bloom)
    p=donor(z.plant,.1)
    z=step(p,8.,date+Day(2))
    @test sum(x->x.paid_today_c_g,z.rows)≈.1
    @test z.rows[1].paid_fraction≈z.rows[2].paid_fraction
    @test all(row->row.bbch==55,z.rows)
    @test sum(x->x.retained_c_g,z.rows)+z.resp≈.1
    @test isnothing(season.first_open)
    z=step(donor(z.plant,1.),8.,date+Day(3))
    @test all(x->x.bbch==60,z.rows)
    @test season.first_open==season.full_bloom==date+Day(3)
    @test all(f->f.full_bloom_on==season.full_bloom && f.transition_on==season.first_open+Day(25),values(r.flowers))
    @test R.flower_carbon_stock(r)≈2bud["flower_retained_c_g"]
    again=step(z.plant,15.,date+Day(4))
    @test isempty(again.rows) && again.resp==0

    # Different pre-existing bud funding levels can separate first and population full bloom.
    season2=FloralSeason(bud_gdd=ac["budburst_gdd"])
    r2=R.ReproductionState()
    plan2=(flower_ids=[1,2,3],)
    sites2=Dict(id=>merge(sites[2000001],(flower_id=id,status=:potential,node_rank=id)) for id in plan2.flower_ids)
    advance_flower_season!(plant,r2,sites2,plan2,season2,8.,date,ac,bud,prof,3,site->true)
    f=r2.flowers[1];f.retained_c_g=bud["flower_retained_c_g"]
    season2.bloom_gdd=ac["full_bloom_gdd"]
    first=advance_flower_season!(plant,r2,sites2,plan2,season2,8.,date+Day(1),ac,bud,prof,3,site->true)
    @test season2.first_open==date+Day(1) && isnothing(season2.full_bloom)
    @test isnothing(R.dafb(r2.flowers[1],date+Day(1)))
    advance_flower_season!(donor(first.plant,1.),r2,sites2,plan2,season2,8.,date+Day(2),ac,bud,prof,3,site->true)
    @test season2.full_bloom==date+Day(2) && r2.flowers[1].full_bloom_on==date+Day(2)
end

@testset "One petal-fall payment, retry from a living ovary and carbon balance at expiry" begin
    cfg=SETTINGS["reproduction"]
    @test (cfg["petal_fall_days"],cfg["transition_days"],cfg["set_deadline_dafb"])==(3,25,27)
    x=initialize(J.parsefile(joinpath(ROOT,"data/plant/structure.json")))
    opening=Date(year(x.plant.origin.planted_at)+1,4,16)
    function plant_at(date,sugar)
        elapsed=Float64(Dates.value(date-Date(x.plant.origin.planted_at))*24)
        os=[o.id==3 ? Baseline.replace_organ(o;S=sugar) : o for o in x.plant.state.organs]
        FP.update_planting_state(x.plant,FP.PlantState(elapsed,os,x.plant.state.fruits),x.plant.parameters)
    end
    full=cfg["flower_retained_c_g"];ovary=cfg["ovary_retained_c_g"]
    r=R.ReproductionState()
    for id in (2_000_001,2_000_002)
        r.flowers[id]=R.FlowerRecord(id,4,id-2_000_000,:leafy_inflorescence,cfg["flower_dry_mass_g"],full,ovary,
            opening,opening,opening+Day(25),Date(year(opening),11,25),"synthetic","synthetic carbon fixture",:flower,nothing,nothing,nothing,opening-Day(28),60)
    end
    before=R.flower_carbon_stock(r)
    losses=sum(R.shed_corolla!(r,f,opening+Day(3),plant_at(opening+Day(3),0.).state.time_h,cfg["ovary_dry_g"]) for f in values(r.flowers))
    @test losses≈2(full-ovary)
    @test before≈losses+R.flower_carbon_stock(r)
    @test all(f->f.status==:ovary && f.flower_dry_mass_g==cfg["ovary_dry_g"],values(r.flowers))
    @test_throws ArgumentError R.shed_corolla!(r,r.flowers[2_000_001],opening+Day(4),24.,cfg["ovary_dry_g"])
    model=FP.load_scenario(joinpath(ROOT,"config/functional.toml");accept_assumptions=true)
    kwargs=(flower_id=2_000_001,fruit_id=1_000_001,donor_id=3,dry_mass_g=cfg["young_fruit_dry_g"],water_g=cfg["young_fruit_water_g"],
        external_water_input_g=cfg["young_fruit_water_g"],transition_respiration_c_g=0.,fruit_parameters=model.state.fruits[1].parameters,
        bulk_density_g_cm3=.95,fruit_elapsed_h=0.,provenance="synthetic retry fixture",event_id="retry-fixture")
    for d in (25,26)
        poor=plant_at(opening+Day(d),0.)
        attempt=R.commit_fruit_transition(FP,poor,r;kwargs...)
        @test !attempt.committed && isempty(attempt.plant.state.fruits)
        @test R.total_carbon_stock(FP,attempt.plant,attempt.reproduction)==R.total_carbon_stock(FP,poor,r)
        @test attempt.reproduction.flowers[2_000_001].retained_c_g==ovary
        @test r.flowers[2_000_001].status==:ovary && length(r.events)==2
    end
    paid=R.commit_fruit_transition(FP,plant_at(opening+Day(27),1.),r;kwargs...)
    @test paid.committed && paid.reproduction.flowers[2_000_001].transitioned_on==opening+Day(27)
    @test paid.ledger.litter_c_g==0 && paid.ledger.transferred_ovary_c_g≈ovary
    @test paid.ledger.paid_soluble_c_g≈cfg["young_fruit_dry_g"]*paid.plant.parameters.fruit_carbon_fraction-ovary
    @test abs(paid.ledger.carbon_residual_g)<1e-10 && abs(paid.ledger.water_residual_g)<1e-10
    # The cell clock starts with the fruit, and only when the fruit_cells module asks for it.
    clocked=R.commit_fruit_transition(FP,plant_at(opening+Day(27),1.),r;kwargs...,start_cell_clock=true)
    @test isnothing(only(paid.plant.state.fruits).cells)
    cells=only(clocked.plant.state.fruits).cells
    @test cells.dvs==0 && cells.initial_fresh_mass_g≈cfg["young_fruit_dry_g"]+cfg["young_fruit_water_g"]
    current=paid.reproduction;last=current.flowers[2_000_002]
    amount_before=R.total_carbon_stock(FP,paid.plant,current)
    dropped=R.expire_unfunded!(current,last,opening+Day(28),paid.plant.state.time_h+24)
    @test dropped≈ovary && R.total_carbon_stock(FP,paid.plant,current)+dropped≈amount_before
    @test last.status==:set_expired && current.events[end].dafb==28
    @test_throws ArgumentError R.expire_unfunded!(current,last,opening+Day(29),paid.plant.state.time_h+48)
end
