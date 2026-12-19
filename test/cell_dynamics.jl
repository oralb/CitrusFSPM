using Test
include("../src/components/SingleFruit/SingleFruit.jl")
using .SingleFruit

const P = CellParameters(base_temperature_C=13.0, thermal_time_to_ripe_dd=1876.0,
    reference_temperature_C=21.0,
    division_fold=1.5, division_b=60.0, division_c=0.03, division_d=1.23, division_q10=1.60,
    expansion_fold=76.0, expansion_b=7.0, expansion_c=0.30, expansion_d=2.31, expansion_q10=3.97,
    extensibility_scale_per_bar=0.18)

function run_constant(temperature_C; dt=0.25)
    s = CellState(initial_fresh_mass_g=1.053725)
    hours = 0.0
    while s.dvs < 1 && hours < 24 * 2000
        s = advance_cells(s, temperature_C, dt, P)
        hours += dt
    end
    (state=s, hours=hours)
end

@testset "Cell-number sink limit" begin
    @test_throws ArgumentError CellParameters(base_temperature_C=13.0)
    # Richards derivative integrates to the curve's rise.
    b, c, d = 7.0, 0.30, 2.31
    level(x) = (1 + exp(-b * (x - c)))^(1 / (1 - d))
    n = 20_000
    integral = sum(richards_rate((i - 0.5) / n, b, c, d) for i in 1:n) / n
    @test isapprox(integral, level(1.0) - level(0.0); rtol=1e-6)

    # At the reference temperature the folds are reached when DVS reaches 1.
    r = run_constant(21.0)
    @test r.state.dvs == 1.0
    @test isapprox(r.state.relative_number, 1.5; rtol=2e-3)
    @test isapprox(r.state.relative_cell_mass, 76.0; rtol=2e-3)
    @test isapprox(potential_fresh_mass_g(r.state), 1.053725 * 1.5 * 76.0; rtol=3e-3)
    @test isapprox(r.hours, 24 * 1876.0 / (21.0 - 13.0); rtol=1e-3)

    # Growth and wall yielding stop with development.
    @test cell_wall_extensibility(r.state, 21.0, P) == 0.0
    @test cell_rates(r.state, 30.0, P) == (dvs_h=0.0, number_h=0.0, cell_mass_h=0.0)

    # Below the base temperature DVS stops while Q10 still scales the cell rates.
    s0 = CellState(initial_fresh_mass_g=1.0, dvs=0.3)
    cold = cell_rates(s0, 10.0, P)
    @test cold.dvs_h == 0.0
    @test cold.cell_mass_h > 0

    # With the transferred division Q10 (1.6) and a 13 C base, warmer constant
    # temperatures leave fewer new cells; the expansion response is not monotone.
    @test run_constant(25.0).state.relative_number < r.state.relative_number < run_constant(17.0).state.relative_number

    # phi is the relative potential growth rate scaled by f.
    s1 = CellState(initial_fresh_mass_g=1.0, dvs=0.3, relative_number=1.4, relative_cell_mass=30.0)
    q = cell_rates(s1, 21.0, P)
    @test cell_wall_extensibility(s1, 21.0, P) ≈ 0.18 * (q.number_h / 1.4 + q.cell_mass_h / 30.0)
end
