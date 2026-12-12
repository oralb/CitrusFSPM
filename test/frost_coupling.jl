using Dates, Test
include("../src/simulation/run_phase1.jl")
include("../src/pipeline/weather_input.jl")
include("../src/frost/organ_frost.jl")
include("../src/frost/frost_input.jl")
include("../src/frost/frost_crop.jl")

@testset "Shoot support, living fractions and reproductive stocks" begin
    cfg=J.parsefile(joinpath(ROOT,"data/plant/structure.json"))
    nursery=initialize(cfg)
    tree=nursery.plant
    state=OrganFrost.State("january")
    t=DateTime(2017,1,1)
    measure=OrganFrost.Exposure(kind=:shoot,id=4,temperature=4.,source="numerical example",
        fraction=.7,fraction_source="synthetic length",last_live_node=2)
    leaf=OrganFrost.Exposure(kind=:leaf,id=10001,temperature=4.,source="numerical example",
        fraction=.5,fraction_source="synthetic area")
    exposures=Dict(t=>Dict((:shoot,4)=>measure,(:leaf,10001)=>leaf))
    trace=IOBuffer()
    FrostCrop.exposures!(trace,state,(;exposures,roots=Dict[]),t,tree,nursery.meta,nursery.shoots,(),4.)
    @test occursin("\"support_lost\"",String(take!(trace)))
    @test FrostCrop.can_break(tree,state,4,2)
    @test !FrostCrop.can_break(tree,state,4,3)
    @test FrostCrop.green_fraction(tree,state,10001)==.5
    @test FrostCrop.green_fraction(tree,state,10002)==1.
    @test FrostCrop.green_fraction(tree,state,10003)==0.
    push!(state.dead_buds,(4,2))
    @test !FrostCrop.can_break(tree,state,4,2)
    @test FrostCrop.leaf_summary(tree,state).functioning_leaves==2
    p=FrostCrop.parameters(tree,tree.parameters,state)
    @test p.organ_kinetics[4].maintenance_per_h==.7*tree.parameters.organ_kinetics[4].maintenance_per_h
    @test p.organ_kinetics[10003].exchange_g_water_h==0.

    # Put a live numerical fruit and two flowers on specified nodes. Test only
    # the loss-of-support transaction; establishment physiology is out of scope here.
    sample=FP.load_scenario(joinpath(ROOT,"config/functional.toml");accept_assumptions=true)
    fruit=only(sample.state.fruits)
    fid=900001
    unit=FP.FruitUnit(id=fid,hydraulic_node=2,count=fruit.count,state=fruit.state,
        bulk_density_g_cm3=fruit.bulk_density_g_cm3,parameters=fruit.parameters,
        age_offset_h=0.,time_origin_h=0.)
    accounts=copy(tree.provenance)
    accounts[fid]=Baseline.provenance(fid,:scion,4;birth=0.)
    planted=FP.PlantingState(tree.origin,FP.PlantState(0.,tree.state.organs,[unit]),tree.parameters,accounts,tree.events)
    repro=R.ReproductionState()
    function add(id,rank,status,attached=nothing)
        date=Date(t)
        repro.flowers[id]=R.FlowerRecord(id,4,rank,:leafy_inflorescence,.02,.01,.001,date,date,date,date,
            "numerical fixture","numerical fixture",status,attached,nothing,nothing)
    end
    add(901,1,:flower)
    add(902,3,:flower)
    add(903,4,:fruit,fid)
    before=R.total_carbon_stock(FP,planted,repro)
    after,c,w=FrostCrop.lose_reproductive_support(planted,repro,state)
    @test repro.flowers[901].status==:flower
    @test all(i->repro.flowers[i].status==:frost_support_lost,(902,903))
    @test c ≈ .01 + unit.count*unit.state.dry_mass_g*tree.parameters.fruit_carbon_fraction
    @test w ≈ unit.count*unit.state.water_g
    @test R.total_carbon_stock(FP,after,repro)+c ≈ before
    @test only(after.events[end].fruit_ledger).second.destination==:frost_litter
    @test after.events[end].ledger.harvest_c_g==0.
    @test FrostCrop.lose_reproductive_support(after,repro,state)[2:3]==(0.,0.)
    @test length(repro.events)==2
    empty_wood=OrganFrost.State("january")
    zero=OrganFrost.Exposure(kind=:shoot,id=4,temperature=3.,source="numerical example",
        fraction=0.,fraction_source="synthetic living length")
    OrganFrost.assess!(empty_wood,t,zero)
    @test !FrostCrop.can_break(tree,empty_wood,4,1)
end

@testset "Canopy temperature provenance and one assessment per floral site" begin
    nursery=initialize(J.parsefile(joinpath(ROOT,"data/plant/structure.json")))
    tree=nursery.plant; t=DateTime(2016,2,14); state=OrganFrost.State("january")
    bud=(id=702,parent_id=4,node_rank=2,bud_on=Date(t)-Day(3),status=:bud)
    md=(id=703,parent_id=4,node_rank=3,bud_on=Date(t)-Day(3),status=:bud)
    for h in 0:1
        now=t+Hour(h)
        obs=OrganFrost.Exposure(kind=:bud,id=80002,parent=4,rank=2,temperature=nothing,source="",stage="short")
        measured=OrganFrost.Exposure(kind=:bud,id=703,parent=4,rank=3,temperature=2.,source="bud thermocouple",stage="short")
        shoot=OrganFrost.Exposure(kind=:shoot,id=4,temperature=1.,source="wood thermocouple")
        supplied=Dict(now=>Dict((:bud,obs.id)=>obs,(:bud,measured.id)=>measured,(:shoot,4)=>shoot))
        io=IOBuffer()
        FrostCrop.exposures!(io,state,(exposures=supplied,roots=Dict[],sparse=true),now,tree,nursery.meta,
            nursery.shoots,[(leaf_id=10001,leaf_temperature_C=-7.2)],-3.6;flowers=(bud,md),sites=((flower_id=704,parent_id=4,node_rank=4,status=:potential),))
        table=[Dict(zip(OrganFrost.COLUMNS,HourlyWeatherInput.parse_csv_line(line))) for line in split(chomp(String(take!(io))),'\n')]
        bids=filter(a->a[:kind]=="bud",table)
        @test length(bids)==3 && length(Set(a[:organ_id] for a in bids))==3
        b=only(filter(a->a[:organ_id]=="702",bids))
        @test b[:temperature_source]=="air_temperature_proxy" && b[:temperature_C]=="-3.6"
        @test any(a->a[:organ_id]=="703" && a[:temperature_source]=="bud thermocouple" && a[:vitality]!="dead",bids)
        @test only(filter(a->a[:organ_id]=="704",bids))[:assessment]=="bud_stage_unresolved"
        @test any(a->a[:kind]=="shoot" && a[:temperature_source]=="wood thermocouple",table)
        @test all(a->a[:temperature_C]=="",filter(a->a[:kind]=="root",table))
        h==1 && @test occursin("assumed_for_floral_bud",b[:reference])
    end
    @test (4,2) in state.dead_buds
    @test !FrostCrop.can_break(tree,state,4,2) && FrostCrop.can_break(tree,state,4,3)
end
