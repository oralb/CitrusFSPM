using Test, Serialization, TOML
include("../src/simulation/run_phase1.jl")

@testset "Cell-number sink limit in the canopy solver" begin
    x=FP.load_scenario(joinpath(ROOT,"config/functional.toml");accept_assumptions=true)
    fruit=only(x.state.fruits)
    light=Dict(o.id=>300. for o in x.state.organs if o.kind==:leaf)
    conf=TOML.parsefile(joinpath(ROOT,"config/simulation.toml"))["reproduction"]["fruit_cells"]
    cellp=FP.SingleFruit.CellParameters(;(Symbol(k)=>v for (k,v) in conf if k ∉ ("enabled","sources","status"))...)
    function forcing(cells)
        FP.FunctionalForcing(;temperature_C=25.,ambient_rh=.65,vpd_kpa=1.,co2_ppm=420.,pressure_kpa=101.3,
            absorbed_ppfd=light,soil_psi_mpa=-.03,fruit_bulk_modulus_mpa=8.,
            fruit_environment=Dict(fruit.id=>(tissue_C=25.,evaporation_g_h=.01)),
            fruit_cell_parameters=cells ? cellp : nothing)
    end
    advance(s,f,h)=FP.advance_interval(s,f,x.parameters,h;max_step_h=1/12,min_step_h=1/4096,
        transport=:effective_gradient,record_fruit_water=true)
    fw(f)=f.state.water_g+f.state.dry_mass_g
    with_cells(dvs)=FP.PlantState(0.,x.state.organs,[FP.FruitUnit(id=fruit.id,hydraulic_node=fruit.hydraulic_node,
        count=fruit.count,state=fruit.state,bulk_density_g_cm3=fruit.bulk_density_g_cm3,parameters=fruit.parameters,
        age_offset_h=fruit.age_offset_h,cells=FP.SingleFruit.CellState(initial_fresh_mass_g=fw(fruit),dvs=dvs))])

    # The cell model needs the elastic turgor state.
    @test_throws ArgumentError FP.FunctionalForcing(;temperature_C=25.,ambient_rh=.65,vpd_kpa=1.,co2_ppm=420.,
        pressure_kpa=101.3,absorbed_ppfd=light,soil_psi_mpa=-.03,fruit_cell_parameters=cellp)
    # A fruit without a cell state is rejected under the cell model.
    @test_throws ArgumentError advance(x.state,forcing(true),1/24)

    constant=advance(x.state,forcing(false),48.)
    growing=advance(with_cells(.4),forcing(true),48.)
    finished=advance(with_cells(1.),forcing(true),48.)
    for r in (constant,growing,finished)
        @test abs(r.water_residual_g)<1e-6 && abs(r.carbon_residual_g)<1e-7
    end
    gf=only(growing.state.fruits); ff=only(finished.state.fruits); cf=only(constant.state.fruits)
    @test gf.cells.dvs>.4 && gf.cells.relative_cell_mass>1
    @test ff.cells.dvs==1. && ff.cells.relative_cell_mass==1.
    # Without wall yielding the fruit takes up less water and turgor builds.
    @test fw(ff)<fw(gf)
    @test ff.turgor_bar>gf.turgor_bar
    # Cell states survive a serialized restart.
    io=IOBuffer(); serialize(io,growing.state); seekstart(io)
    @test only(deserialize(io).fruits).cells.dvs==gf.cells.dvs
    println("48 h at 25 C, fresh mass g: start=$(round(fw(fruit),digits=3)) constant_phi=$(round(fw(cf),digits=3)) ",
        "cells_dvs0.4=$(round(fw(gf),digits=3)) cells_dvs1=$(round(fw(ff),digits=3)); ",
        "turgor bar: $(round(cf.turgor_bar,digits=2)) $(round(gf.turgor_bar,digits=2)) $(round(ff.turgor_bar,digits=2))")
end
