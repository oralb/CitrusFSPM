using Test, Dates, LinearAlgebra, TOML
include("../src/simulation/run_phase1.jl")
const F=CanopyFruit
@testset "Attached fruit radiation, evaporation and rind events" begin
    grid=F.surface_grid();n=length(grid.n);unit=F.V3(0.,0.,1.)
    fish=(area_coefficient=5.286,area_exponent=.6595,vapour_conductance_cm_h=32.7272727,internal_rh=.98)
    f=(id=2,state=(water_g=33.,dry_mass_g=5.),bulk_density_g_cm3=.95,parameters=(values=fish,))
    origin=F.V3(0.,0.,0.);r=F.radius_m(f)
    function patch(sky,ground)
        (;centre=origin,origins=[origin+r*v for v in grid.n],neighbors=Tuple{F.V3,Float64}[],sky,ground)
    end
    sky=[(1+v[3])/2 for v in grid.n];soil=1 .-sky
    open=(acc=nothing,patches=Dict(2=>patch(sky,soil)))
    noon=DateTime(2000,9,1,12);L=F.SIGMA*298.15^4
    met=(global_W_m2=0.,diffuse_W_m2=0.,up_sw_W_m2=0.,down_lw_W_m2=L,up_lw_W_m2=L,wind_2m_m_s=1.)
    ctx=(;p=TOML.parsefile(F.MATERIAL),grid,solar=t->unit,peel=[(Date(2000,9,1),.21)])
    initial=F.initial(f,n,25.)
    still=F.physics(f,initial,met,open,ctx,noon,25.,.98,4)
    @test maximum(abs.(still.T.-25))<1e-8 && still.loss<1e-10
    dry=F.physics(f,initial,met,open,ctx,noon,25.,.35,4)
    @test dry.mean_rind<still.mean_rind && dry.loss>0 && dry.latent_J>0 && dry.maxerr<1e-4
    beam=merge(met,(global_W_m2=700.,))
    sunny=F.physics(f,initial,beam,open,ctx,noon,25.,.45,4)
    roof=(base=F.V3(0.,0.,.013),tip=F.V3(0.,0.,.153),radius_m=.2)
    acc=F.cast_context((mesh=nothing,wood=[roof],leaves=[]))
    shadow=F.physics(f,initial,beam,(;acc,patches=open.patches),ctx,noon,25.,.45,4)
    @test sunny.sw_W_m2>shadow.sw_W_m2 && sunny.mean_core>shadow.mean_core && sunny.loss>shadow.loss
    @test isapprox(sunny.sunlit,1.;atol=1e-10)
    @test F.accepted(f,initial,still).strain[2]≈0 atol=1e-9
    swollen=merge(f,(state=(water_g=56.,dry_mass_g=5.),))
    event=F.accepted(swollen,initial,sunny)
    @test all(event.state.albedo) && all(event.state.flavedo)
    @test all(F.accepted(f,event.state,dry).state.flavedo)
    @test event.strain[1]<event.strain[2]<event.strain[3]
    @test sum(grid.w)≈4pi
end
@testset "Two identical fruit accounts receive their own environment in the coupled water and carbon solver" begin
    x=FP.load_scenario(joinpath(ROOT,"config/functional.toml");accept_assumptions=true)
    base=only(x.state.fruits)
    fruit(id)=FP.FruitUnit(;id,hydraulic_node=base.hydraulic_node,count=1,state=base.state,
        bulk_density_g_cm3=base.bulk_density_g_cm3,parameters=base.parameters,age_offset_h=base.age_offset_h)
    state=FP.PlantState(0.,x.state.organs,[fruit(101),fruit(102)])
    function forcing(micro)
        FP.FunctionalForcing(temperature_C=25.,ambient_rh=.6,vpd_kpa=1.,co2_ppm=420.,pressure_kpa=101.3,
            soil_psi_mpa=-.03,absorbed_ppfd=Dict(o.id=>300. for o in state.organs if o.kind===:leaf),
            fruit_saturation_pressure_model=:ashrae_hyland_wexler,fruit_environment=micro)
    end
    micro=Dict(101=>(tissue_C=27.,evaporation_g_h=.03),102=>(tissue_C=23.,evaporation_g_h=.005))
    result=FP.advance_interval(state,forcing(micro),x.parameters,1.;max_step_h=.25,min_step_h=1/2048,
        transport=:effective_gradient,record_fruit_water=true)
    for (i,f) in enumerate(result.state.fruits)
        w=result.fruit_water_ledger[f.id]
        @test w.surface_water_loss_g≈micro[f.id].evaporation_g_h
        @test f.state.water_g-base.state.water_g≈w.xylem_water_g+w.phloem_water_approx_g-w.surface_water_loss_g atol=1e-10
    end
    @test result.fruit_ledger[101].maintenance_respiration_c_g>result.fruit_ledger[102].maintenance_respiration_c_g
    @test result.max_carbon_residual_g<1e-8 && result.max_water_residual_g<1e-8
    @test_throws ErrorException FP.advance_interval(state,forcing(Dict(101=>micro[101])),x.parameters,1.;max_step_h=.25,min_step_h=1/2048,transport=:effective_gradient)
end
