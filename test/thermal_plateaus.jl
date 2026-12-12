using Test
include("../src/simulation/run_phase1.jl")
module ThermalPlateauTest
import ..FP
include("../src/thermal/coupled_leaf_temperature.jl")
include("../src/thermal/citrus_thermal_cache.jl")
end

@testset "Identical coupled-leaf response on each clamped hydraulic plateau" begin
    model=initialize(J.parsefile(joinpath(ROOT,"data/plant/structure.json")));plant=model.plant
    leaves=[o.id for o in plant.state.organs if o.kind==:leaf]; params=plant.parameters.leaf_parameters
    sat(T)=0.6108*exp(17.27*T/(T+237.3))
    for photons in (0.,850.)
        forcing=FP.FunctionalForcing(temperature_C=25.,ambient_rh=.70,vpd_kpa=.30sat(25.),co2_ppm=420.,pressure_kpa=101.3,
            soil_psi_mpa=-.03,absorbed_ppfd=Dict(id=>photons for id in leaves),allow_temperature_extrapolation=true)
        inputs=Dict(id=>(;absorbed_shortwave_W_m2=photons*.20,incident_longwave_upper_W_m2=380.,
            incident_longwave_lower_W_m2=420.,emissivity=.95,sensible_heat_conductance_W_m2_K=32.,latent_heat_vaporization_J_kg=2.45e6) for id in leaves)
        module_cache=ThermalPlateauTest.CitrusThermalCache
        cache=module_cache.prepare_thermal_leaf_exchange(plant.state,forcing,params,inputs;air_vapor_pressure_kpa=.70sat(25.),
            saturation_pressure_kpa=sat,temperature_bounds_C=(-5.,49.85))
        id=first(leaves);mid=(cache.psi_close+cache.psi_open)/2
        for psi in (cache.psi_open+.23,cache.psi_open,cache.psi_close-.8,cache.psi_close,mid,mid+.07)
            @test FP.cached_leaf_exchange(cache,id,psi) == module_cache.thermal_leaf_exchange(cache,id,psi).gas_exchange
        end
        @test length(cache.open_gas)==length(cache.closed_gas)==1
    end
end

@testset "Day and night gas exchange use the solved cold leaf temperature" begin
    plant=initialize(J.parsefile(joinpath(ROOT,"data/plant/structure.json"))).plant
    leaves=[o.id for o in plant.state.organs if o.kind==:leaf]
    id=first(leaves); param=plant.parameters.leaf_parameters
    sat(T)=0.6108*exp(17.27*T/(T+237.3))
    m=ThermalPlateauTest.CitrusThermalCache
    function case(air,ppfd,enabled)
        forcing=FP.FunctionalForcing(temperature_C=air,ambient_rh=.7,vpd_kpa=.3sat(air),
            co2_ppm=420.,pressure_kpa=101.3,soil_psi_mpa=-.03,absorbed_ppfd=Dict(i=>ppfd for i in leaves),
            allow_temperature_extrapolation=true,frost_temperature_extrapolation=enabled)
        lw=5.670374419e-8*(air+273.15)^4
        inputs=Dict(i=>(;absorbed_shortwave_W_m2=ppfd/4.6,incident_longwave_upper_W_m2=lw,
            incident_longwave_lower_W_m2=lw,emissivity=.95,sensible_heat_conductance_W_m2_K=32.,
            latent_heat_vaporization_J_kg=2.45e6) for i in leaves)
        cache=m.prepare_thermal_leaf_exchange(plant.state,forcing,param,inputs;air_vapor_pressure_kpa=.7sat(air),
            saturation_pressure_kpa=sat,temperature_bounds_C=(-5.,49.85))
        m.thermal_leaf_exchange(cache,id,cache.psi_open)
    end
    for ppfd in (0.,350.)
        cold=case(-10.,ppfd,true)
        @test -12 <= cold.leaf_temperature_C < -5
        @test abs(cold.energy_residual_W_m2)<=1e-7
        @test cold.gas_exchange.resp ≈ FP.Citrus.parameter(param,"rd25")*FP.Citrus.parameter(param,"rd_q10")^((cold.leaf_temperature_C-25)/10)
        warm=case(4.,ppfd,true)
        @test warm==case(4.,ppfd,false)
        @test warm.gas_exchange.resp > cold.gas_exchange.resp
        if ppfd>0
            @test 0<cold.gas_exchange.agross<warm.gas_exchange.agross
        else
            @test cold.gas_exchange.agross==0
        end
    end
    @test_throws DomainError case(-13.,0.,true)
end
