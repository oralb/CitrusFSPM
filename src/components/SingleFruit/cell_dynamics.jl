export CellParameters, CellState, richards_rate, cell_rates, advance_cells,
       potential_fresh_mass_g, cell_wall_extensibility

const CELL_PARAMETER_NAMES = (
    :base_temperature_C, :thermal_time_to_ripe_dd, :reference_temperature_C,
    :division_fold, :division_b, :division_c, :division_d, :division_q10,
    :expansion_fold, :expansion_b, :expansion_c, :expansion_d, :expansion_q10,
    :extensibility_scale_per_bar,
)

"""
Cell-number sink limit after De Visser, Molenaar & Struik (2026, J Exp Bot,
Supplementary Protocol S1 eqs 14-22 and S2). All values are mandatory.

The cell clock starts at the fruit account (the young-fruit transition), not at
anthesis. DVS = thermal time since that origin / `thermal_time_to_ripe_dd`.
Cell number and potential cell mass are relative to their values at the origin
(n = N/N0, s = S/S0), so absolute citrus cell counts are not needed: potential
fresh mass = initial fresh mass * n * s. Each grows along the first derivative
of a Richards curve in DVS, scaled so that at the reference temperature the
whole curve adds `fold - 1` between DVS 0 and 1. As in S2, temperature enters
the rate through Q10 relative to the reference temperature while DVS advances
with linear thermal time. Rates are zero once DVS reaches 1 (S2 instead holds
DVS at 1 and keeps a small residual rate).

Wall extensibility follows S1 eq 22: phi = f * dln(potential FW)/dt, so wall
yielding stops when potential cell division and expansion stop.
`extensibility_scale_per_bar` is f; S2 uses 1.8 MPa^-1 (0.18 bar^-1).
"""
struct CellParameters{T<:NamedTuple}
    values::T
    function CellParameters(; kwargs...)
        supplied = Set(keys(kwargs))
        expected = Set(CELL_PARAMETER_NAMES)
        supplied == expected || throw(ArgumentError(
            "Explicit cell parameter set required; missing=$(setdiff(expected,supplied)), extra=$(setdiff(supplied,expected))"))
        positive = Set((:thermal_time_to_ripe_dd, :division_b, :expansion_b,
            :division_q10, :expansion_q10, :extensibility_scale_per_bar))
        vals = map(CELL_PARAMETER_NAMES) do name
            lower = name in (:division_fold, :expansion_fold) ? 1.0 :
                name in (:division_d, :expansion_d) ? 1.0 + eps() :
                name in (:base_temperature_C, :reference_temperature_C, :division_c, :expansion_c) ? -Inf : 0.0
            checked(kwargs[name], name; lower, positive=name in positive)
        end
        values = NamedTuple{CELL_PARAMETER_NAMES}(vals)
        values.reference_temperature_C > values.base_temperature_C || throw(ArgumentError(
            "reference temperature must exceed the base temperature"))
        new{typeof(values)}(values)
    end
end

"""Relative cell number, relative potential cell mass and DVS since the cell clock origin."""
struct CellState
    dvs::Float64
    relative_number::Float64
    relative_cell_mass::Float64
    initial_fresh_mass_g::Float64
    function CellState(; dvs=0.0, relative_number=1.0, relative_cell_mass=1.0, initial_fresh_mass_g)
        new(checked(dvs, :cell_dvs; lower=0), checked(relative_number, :relative_cell_number; lower=1),
            checked(relative_cell_mass, :relative_cell_mass; lower=1),
            checked(initial_fresh_mass_g, :initial_fresh_mass_g; positive=true))
    end
end

"""Richards curve value with asymptote 1: (1+exp(-b(x-c)))^(1/(1-d))."""
richards_level(x, b, c, d) = (1 + exp(-b * (x - c)))^(1 / (1 - d))

"""S2 first derivative of the Richards curve with asymptote 1, d(level)/dx."""
function richards_rate(x::Real, b::Real, c::Real, d::Real)
    z = b * (x - c)
    # The level term underflows to zero far below c; return zero there.
    z < -700 && return 0.0
    b * (1 + exp(-z))^(1 / (1 - d)) / ((d - 1) * (exp(z) + 1))
end

"""
Per-hour rates of DVS, relative cell number and relative cell mass at tissue
temperature `temperature_C`. Returns zero development and growth after DVS 1.
"""
function cell_rates(state::CellState, temperature_C::Real, p::CellParameters)
    v = p.values
    T = checked(temperature_C, :cell_temperature_C)
    state.dvs >= 1 && return (dvs_h=0.0, number_h=0.0, cell_mass_h=0.0)
    dvs_h = max(T - v.base_temperature_C, 0.0) / (24 * v.thermal_time_to_ripe_dd)
    reference_dvs_h = (v.reference_temperature_C - v.base_temperature_C) / (24 * v.thermal_time_to_ripe_dd)
    function component(fold, b, c, d, q10)
        span = richards_level(1.0, b, c, d) - richards_level(0.0, b, c, d)
        span > 0 || throw(DomainError(span, "Richards curve adds nothing between DVS 0 and 1"))
        (fold - 1) / span * richards_rate(state.dvs, b, c, d) * reference_dvs_h * q10^((T - v.reference_temperature_C) / 10)
    end
    (dvs_h=dvs_h,
     number_h=component(v.division_fold, v.division_b, v.division_c, v.division_d, v.division_q10),
     cell_mass_h=component(v.expansion_fold, v.expansion_b, v.expansion_c, v.expansion_d, v.expansion_q10))
end

"""Potential fresh mass (g) = fresh mass at the cell clock origin * n * s."""
potential_fresh_mass_g(state::CellState) =
    state.initial_fresh_mass_g * state.relative_number * state.relative_cell_mass

"""
S1 eq 22: phi (bar^-1 h^-1) = f * (dn/dt / n + ds/dt / s), the relative potential
fresh-mass growth rate scaled by f. Zero once cell division and expansion stop.
"""
function cell_wall_extensibility(state::CellState, temperature_C::Real, p::CellParameters)
    r = cell_rates(state, temperature_C, p)
    checked(p.values.extensibility_scale_per_bar *
        (r.number_h / state.relative_number + r.cell_mass_h / state.relative_cell_mass),
        :cell_wall_extensibility_per_bar_h; lower=0)
end

"""Advance the cell state by `dt_h` hours with rates frozen at the interval start."""
function advance_cells(state::CellState, temperature_C::Real, dt_h::Real, p::CellParameters)
    dt = checked(dt_h, :cell_dt_h; positive=true)
    r = cell_rates(state, temperature_C, p)
    CellState(dvs=min(1.0, state.dvs + dt * r.dvs_h),
        relative_number=state.relative_number + dt * r.number_h,
        relative_cell_mass=state.relative_cell_mass + dt * r.cell_mass_h,
        initial_fresh_mass_g=state.initial_fresh_mass_g)
end
