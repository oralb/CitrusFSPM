using Test, Serialization
include("../src/simulation/run_phase1.jl")

@testset "Individual elastic fruit water storage in the canopy solver" begin
    x=FP.load_scenario(joinpath(ROOT,"config/functional.toml");accept_assumptions=true)
    fruit=only(x.state.fruits)
    light=Dict(o.id=>300. for o in x.state.organs if o.kind==:leaf)
    function forcing(soil,evaporation,modulus)
        FP.FunctionalForcing(;temperature_C=25.,ambient_rh=.65,vpd_kpa=1.,co2_ppm=420.,pressure_kpa=101.3,
            absorbed_ppfd=light,soil_psi_mpa=soil,fruit_bulk_modulus_mpa=modulus,
            fruit_environment=Dict(fruit.id=>(tissue_C=25.,evaporation_g_h=evaporation)))
    end
    advance(s,f,h,dt)=FP.advance_interval(s,f,x.parameters,h;max_step_h=dt,min_step_h=1/4096,
        transport=:effective_gradient,record_fruit_water=true)
    wet=forcing(-.03,.01,8.)
    dry=forcing(-.70,.08,8.)
    traditional=advance(x.state,forcing(-.03,.01,nothing),1/24,1/24)
    first=advance(x.state,wet,1/24,1/24)
    @test only(first.state.fruits).state==only(traditional.state.fruits).state
    @test only(traditional.state.fruits).turgor_bar===nothing
    @test only(first.state.fruits).turgor_bar>0
    @test first.evaluation.hydraulics.fruit_evaluations[fruit.id].fruit.Pf_bar ==
        traditional.evaluation.hydraulics.fruit_evaluations[fruit.id].fruit.Pf_bar
    function cycle(dt)
        initial=advance(x.state,wet,1.,dt)
        contracted=advance(initial.state,dry,4.,dt)
        recovered=advance(contracted.state,wet,4.,dt)
        for (before,after) in ((initial,contracted),(contracted,recovered))
            start_fruit=only(before.state.fruits); end_fruit=only(after.state.fruits)
            w=after.fruit_water_ledger[start_fruit.id]
            @test start_fruit.count*(end_fruit.state.water_g-start_fruit.state.water_g) ≈
                w.xylem_water_g+w.phloem_water_approx_g-w.surface_water_loss_g atol=1e-9
            @test abs(after.water_residual_g)<1e-7 && abs(after.carbon_residual_g)<1e-8
        end
        f1=only(initial.state.fruits); f2=only(contracted.state.fruits); f3=only(recovered.state.fruits)
        radius=CanopyFruit.radius_m
        @test radius(f2)<radius(f1) && radius(f3)>radius(f2)
        @test f2.turgor_bar<f1.turgor_bar && f3.turgor_bar>f2.turgor_bar
        @test contracted.fruit_water_ledger[fruit.id].xylem_water_g<0
        # The accepted pressure must persist over hourly calls and serialized restart.
        io=IOBuffer(); serialize(io,contracted.state); seekstart(io)
        restarted=advance(deserialize(io),wet,4.,dt)
        @test only(restarted.state.fruits).turgor_bar==f3.turgor_bar
        @test only(restarted.state.fruits).state==f3.state
        return (diameter_loss_mm=2000*(radius(f1)-radius(f2)),recovery_mm=2000*(radius(f3)-radius(f2)))
    end
    a=cycle(1/12); b=cycle(1/24); c=cycle(1/48)
    for key in keys(a)
        @test abs(b[key]-c[key])<abs(a[key]-b[key])
        @test isapprox(a[key],c[key];rtol=.03)
    end
    # Equal masses at one node can have different accepted pressure histories.
    another=FP.FruitUnit(id=102,hydraulic_node=fruit.hydraulic_node,count=1,state=fruit.state,
        bulk_density_g_cm3=fruit.bulk_density_g_cm3,parameters=fruit.parameters,age_offset_h=0.,turgor_bar=4.)
    paired=FP.PlantState(0.,x.state.organs,[fruit,another])
    @test FP._identical_fruit_representatives(paired)==[1,2]
    @test_throws DomainError forcing(-.03,.01,-8.)
end
