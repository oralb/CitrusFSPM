module SingleFruit

export MassState, VascularBoundary, FruitBoundary, TransportCoefficients,
       MassRates, IntegratedFluxes, StepProposal, AcceptedStep,
       water_fluxes, active_uptake, sugar_fluxes, mass_rates,
       fruit_concentration, PressureApproximation, pressure_approximation,
       require_supported_pressure, propose_step, accept_step,
       water_residual, dry_mass_residual

"""Check an explicitly supplied scalar; no missing-value or coefficient defaults."""
function checked(value::Real, name::Symbol; lower=-Inf, upper=Inf, positive=false)
    value isa Bool && throw(ArgumentError("$name must be a physical scalar, not Bool"))
    x = Float64(value)
    isfinite(x) || throw(DomainError(value, "$name must be finite"))
    lower <= x <= upper || throw(DomainError(value, "$name outside [$lower, $upper]"))
    positive && x <= 0 && throw(DomainError(value, "$name must be positive"))
    x
end

"""One fruit's water and dry-material stocks in g; neither field is elemental gC."""
struct MassState
    water_g::Float64
    dry_mass_g::Float64
    function MassState(water_g::Real, dry_mass_g::Real)
        new(checked(water_g, :water_g; lower=0), checked(dry_mass_g, :dry_mass_g; lower=0))
    end
end

"""
Externally supplied vascular pressures (bar), positive osmotic pressures (bar),
and phloem sugar concentration Cp (g specified sugar / g water).

The water-mass denominator is the user's explicit model convention, not an
unambiguous definition in the original paper. This core does not derive osmotic
pressure from concentration or set Px=Pp.
"""
struct VascularBoundary
    Px_bar::Float64
    Pp_bar::Float64
    pi_x_bar::Float64
    pi_p_bar::Float64
    Cp_ratio::Float64
    function VascularBoundary(Px::Real, Pp::Real, pi_x::Real, pi_p::Real, Cp::Real)
        new(checked(Px, :Px_bar), checked(Pp, :Pp_bar),
            checked(pi_x, :pi_x_bar; lower=0), checked(pi_p, :pi_p_bar; lower=0),
            checked(Cp, :Cp_ratio; lower=0))
    end
end

"""Explicit fruit turgor/osmotic pressure (bar) and Cf (g sugar / g water)."""
struct FruitBoundary
    Pf_bar::Float64
    pi_f_bar::Float64
    Cf_ratio::Float64
    function FruitBoundary(Pf::Real, pi_f::Real, Cf::Real)
        new(checked(Pf, :Pf_bar; lower=0), checked(pi_f, :pi_f_bar; lower=0),
            checked(Cf, :Cf_ratio; lower=0))
    end
end

"""
Compute Cf from explicitly supplied soluble sugar and water stocks. The sugar
stock must be a component of DW; it is not inferred as Z*DW or Z*delta(DW).
No molecular composition, osmotic background, or carbon conversion is selected.
"""
function fruit_concentration(state::MassState, soluble_sugar_g::Real)
    sugar = checked(soluble_sugar_g, :soluble_sugar_g; lower=0, upper=state.dry_mass_g)
    state.water_g > 0 || throw(DomainError(state.water_g, "Concentration requires positive water stock"))
    checked(sugar/state.water_g, :Cf_g_sugar_g_water; lower=0)
end

"""
All coefficients are mandatory and are not citrus/peach defaults.

Kx=Ax*Lx and Kp=Ap*Lp: g h^-1 bar^-1; diffusion_capacity=Ap*ps: g h^-1;
vmax: g substrate (g dry material)^-1 h^-1; KM: same g/g basis as Cp.
Area changes, temperature responses, and inhibition-age laws are not computed.
"""
struct TransportCoefficients
    Kx_g_h_bar::Float64
    Kp_g_h_bar::Float64
    sigma_x::Float64
    sigma_p::Float64
    diffusion_capacity_g_h::Float64
    vmax_g_gDW_h::Float64
    KM_ratio::Float64
    function TransportCoefficients(; Kx_g_h_bar::Real, Kp_g_h_bar::Real,
            sigma_x::Real, sigma_p::Real, diffusion_capacity_g_h::Real,
            vmax_g_gDW_h::Real, KM_ratio::Real)
        new(checked(Kx_g_h_bar, :Kx_g_h_bar; lower=0),
            checked(Kp_g_h_bar, :Kp_g_h_bar; lower=0),
            checked(sigma_x, :sigma_x; lower=0, upper=1),
            checked(sigma_p, :sigma_p; lower=0, upper=1),
            checked(diffusion_capacity_g_h, :diffusion_capacity_g_h; lower=0),
            checked(vmax_g_gDW_h, :vmax_g_gDW_h; lower=0),
            checked(KM_ratio, :KM_ratio; positive=true))
    end
end

"""
Original Eq15/16 pressure approximation result. pressure_bar is nothing when
N<0, because the paper's unspecified "close to zero" rule does not determine a
mass-consistent shrinking regime. No pressure clipping or hidden fallback occurs.
Only the water-volume term is included; dry-material volume is omitted by source.
"""
struct PressureApproximation
    pressure_bar::Union{Nothing,Float64}
    regime::Symbol
    water_net_g_h::Union{Nothing,Float64}
    wall_volume_change_cm3_h::Union{Nothing,Float64}
    forcing_numerator_g_h::Float64
    dry_volume_term_included::Bool
end

"""
Fishman Eq15/16 under its explicit pi_x=0 and sigma_x=1 assumptions.

All other inputs are mandatory: volume cm^3, wall extensibility bar^-1 h^-1,
yield pressure bar, water density g cm^-3, osmotic pressure bar, transpiration g/h.
This is a separate algebraic helper, not a whole-state feedback/integration law.
"""
function pressure_approximation(b::VascularBoundary, c::TransportCoefficients;
        fruit_osmotic_bar::Real, volume_cm3::Real, wall_extensibility_per_bar_h::Real,
        yield_pressure_bar::Real, water_density_g_cm3::Real, transpiration_g_h::Real)
    b.pi_x_bar == 0 && c.sigma_x == 1 ||
        throw(ArgumentError("Original Eq15/16 require pi_x=0 and sigma_x=1; generalized closure is not selected"))
    pi_f = checked(fruit_osmotic_bar, :fruit_osmotic_bar; lower=0)
    volume = checked(volume_cm3, :volume_cm3; positive=true)
    phi = checked(wall_extensibility_per_bar_h, :wall_extensibility_per_bar_h; lower=0)
    y = checked(yield_pressure_bar, :yield_pressure_bar; lower=0)
    rho = checked(water_density_g_cm3, :water_density_g_cm3; positive=true)
    transpiration = checked(transpiration_g_h, :transpiration_g_h)
    k = checked(c.Kx_g_h_bar+c.Kp_g_h_bar, :total_conductance_g_h_bar; positive=true)
    g = checked(rho*volume*phi, :growth_conductance_g_h_bar; lower=0)
    n = checked(c.Kx_g_h_bar*(b.Px_bar+pi_f) +
        c.Kp_g_h_bar*(b.Pp_bar-c.sigma_p*(b.pi_p_bar-pi_f))-transpiration,
        :forcing_numerator_g_h)
    n < 0 && return PressureApproximation(nothing,:unsupported_low_pressure,nothing,nothing,n,false)
    threshold = checked(k*y, :yield_threshold_g_h; lower=0)
    if n >= threshold
        denominator = checked(k+g, :pressure_denominator_g_h_bar; positive=true)
        # Equivalent Eq15 form avoids cancellation below Y at the branch boundary.
        pressure = checked(y+(n-threshold)/denominator, :fruit_pressure_bar; lower=0)
        wall_rate = checked(volume*phi*(pressure-y), :wall_volume_change_cm3_h)
        regime = :eq15_yield_branch
    else
        pressure = checked(n/k, :fruit_pressure_bar; lower=0)
        wall_rate = 0.
        regime = :eq16_subyield_branch
    end
    net = checked(n-k*pressure, :water_net_g_h)
    PressureApproximation(pressure,regime,net,wall_rate,n,false)
end

"""Return supported pressure or explicitly reject an unsupported source regime."""
function require_supported_pressure(result::PressureApproximation)
    isnothing(result.pressure_bar) && throw(DomainError(result.forcing_numerator_g_h,
        "Unsupported low-pressure regime; source prose does not specify a shrinking closure"))
    result.pressure_bar
end

"""Fishman Eqs7–8. Positive is supply→fruit. Up is source solution mass flow."""
function water_fluxes(b::VascularBoundary, f::FruitBoundary, c::TransportCoefficients)
    ux = c.Kx_g_h_bar * (b.Px_bar - f.Pf_bar - c.sigma_x*(b.pi_x_bar - f.pi_f_bar))
    up = c.Kp_g_h_bar * (b.Pp_bar - f.Pf_bar - c.sigma_p*(b.pi_p_bar - f.pi_f_bar))
    (xylem_g_h=checked(ux, :xylem_g_h), phloem_solution_g_h=checked(up, :phloem_solution_g_h))
end

"""
Eq10 with explicit CI/KI. No age function or default inhibition is supplied.
The current no-age-inhibition scenario can explicitly pass inhibition_ratio=0.
"""
function active_uptake(state::MassState, b::VascularBoundary, c::TransportCoefficients;
                       inhibition_ratio::Real)
    inhibition = checked(inhibition_ratio, :inhibition_ratio; lower=0)
    denominator = checked(c.KM_ratio + b.Cp_ratio, :uptake_denominator; positive=true)
    value = state.dry_mass_g * c.vmax_g_gDW_h * (b.Cp_ratio/denominator) / (1 + inhibition)
    checked(value, :active_substrate_g_h; lower=0)
end

"""
Eq9 preserves active uptake, signed mean-concentration drag, and signed diffusion.
These are source substrate masses, not elemental carbon. Mean concentration is
(Cp+Cf)/2; an upwind donor rule or max(Up,0) would be a different approximation.
"""
function sugar_fluxes(state::MassState, b::VascularBoundary, f::FruitBoundary,
                      c::TransportCoefficients; phloem_solution_g_h::Real,
                      inhibition_ratio::Real)
    up = checked(phloem_solution_g_h, :phloem_solution_g_h)
    active = active_uptake(state, b, c; inhibition_ratio)
    mean_c = b.Cp_ratio/2 + f.Cf_ratio/2
    drag = checked((1-c.sigma_p)*mean_c*up, :convective_substrate_g_h)
    diffusion = checked(c.diffusion_capacity_g_h*(b.Cp_ratio-f.Cf_ratio), :diffusive_substrate_g_h)
    total = checked(active+drag+diffusion, :total_substrate_g_h)
    (active_substrate_g_h=active, convective_substrate_g_h=drag,
        diffusive_substrate_g_h=diffusion, total_substrate_g_h=total)
end

"""Explicit rates in g/h at one frozen state/boundary; source dry-material basis."""
struct MassRates
    xylem_g_h::Float64
    phloem_water_approx_g_h::Float64
    transpiration_g_h::Float64
    active_substrate_g_h::Float64
    convective_substrate_g_h::Float64
    diffusive_substrate_g_h::Float64
    respiration_dry_g_h::Float64
    water_change_g_h::Float64
    dry_change_g_h::Float64
    function MassRates(ux, up, transpiration, active, drag, diffusion, respiration)
        x = checked(ux, :xylem_g_h)
        p = checked(up, :phloem_water_approx_g_h)
        e = checked(transpiration, :transpiration_g_h)
        a = checked(active, :active_substrate_g_h; lower=0)
        d = checked(drag, :convective_substrate_g_h)
        f = checked(diffusion, :diffusive_substrate_g_h)
        r = checked(respiration, :respiration_dry_g_h; lower=0)
        new(x,p,e,a,d,f,r,checked(x+p-e, :water_change_g_h),
            checked(a+d+f-r, :dry_change_g_h))
    end
end

"""P084 dry-material respiration in g/h. Only positive growth incurs a growth cost."""
function fruit_respiration(substrate_g_h, dry_mass_g, maintenance_per_h, growth_ratio)
    maintenance = checked(maintenance_per_h * dry_mass_g, :maintenance_dry_g_h; lower=0)
    surplus = checked(substrate_g_h - maintenance, :substrate_after_maintenance_g_h)
    growth = growth_ratio * (max(0.0, surplus) / (1 + growth_ratio))
    total = checked(maintenance + growth, :respiration_dry_g_h; lower=0)
    (; maintenance_dry_g_h=maintenance, growth_dry_g_h=growth, total_dry_g_h=total)
end

"""
Eqs17,18 with P084: dS=Us-R, R=qm*S+qg*max(dS,0); dW=Ux+Up-T.

qm is the externally evaluated maintenance rate h^-1. No Q10 or source-specific
temperature law is selected. R is a dry-material loss in g/h. Under a substrate
deficit, maintenance continues and the dry stock pays the full deficit.
Up is explicitly used as approximate water influx under Fishman's dilute-solution
assumption. This is not exact water/solute composition accounting.
"""
function mass_rates(state::MassState, b::VascularBoundary, f::FruitBoundary,
                    c::TransportCoefficients; inhibition_ratio::Real,
                    transpiration_g_h::Real, maintenance_per_h::Real,
                    growth_respiration_ratio::Real)
    qm = checked(maintenance_per_h, :maintenance_per_h; lower=0)
    qg = checked(growth_respiration_ratio, :growth_respiration_ratio; lower=0)
    water = water_fluxes(b,f,c)
    sugar = sugar_fluxes(state,b,f,c;
        phloem_solution_g_h=water.phloem_solution_g_h, inhibition_ratio)
    respiration = fruit_respiration(sugar.total_substrate_g_h, state.dry_mass_g, qm, qg)
    MassRates(water.xylem_g_h, water.phloem_solution_g_h, transpiration_g_h,
        sugar.active_substrate_g_h, sugar.convective_substrate_g_h,
        sugar.diffusive_substrate_g_h, respiration.total_dry_g_h)
end

"""Per-fruit amounts over one interval, g. No parent stock is read or changed."""
struct IntegratedFluxes
    xylem_water_g::Float64
    phloem_water_approx_g::Float64
    transpired_water_g::Float64
    active_substrate_g::Float64
    convective_substrate_g::Float64
    diffusive_substrate_g::Float64
    respired_dry_g::Float64
    function IntegratedFluxes(r::MassRates, dt_seconds::Real)
        hours = checked(dt_seconds, :dt_seconds; positive=true)/3600
        values = (r.xylem_g_h, r.phloem_water_approx_g_h, r.transpiration_g_h,
            r.active_substrate_g_h, r.convective_substrate_g_h,
            r.diffusive_substrate_g_h, r.respiration_dry_g_h)
        new((checked(v*hours, :integrated_flux_g) for v in values)...)
    end
end

"""
Immutable, frozen-rate forward-Euler proposal. Negative candidate stocks may be
inspected here but cannot be accepted. No closed pressure/concentration feedback,
adaptive integration, source allocation, or biological time law is implied.
"""
struct StepProposal
    initial::MassState
    dt_seconds::Float64
    rates::MassRates
    ledger::IntegratedFluxes
    proposed_water_g::Float64
    proposed_dry_mass_g::Float64
    function StepProposal(state::MassState, rates::MassRates, dt_seconds::Real)
        dt = checked(dt_seconds, :dt_seconds; positive=true)
        ledger = IntegratedFluxes(rates, dt)
        water = checked(state.water_g + rates.water_change_g_h*(dt/3600), :proposed_water_g)
        dry = checked(state.dry_mass_g + rates.dry_change_g_h*(dt/3600), :proposed_dry_mass_g)
        new(state, dt, rates, ledger, water, dry)
    end
end

function propose_step(state::MassState, b::VascularBoundary, f::FruitBoundary,
                      c::TransportCoefficients; dt_seconds::Real, inhibition_ratio::Real,
                      transpiration_g_h::Real, maintenance_per_h::Real,
                      growth_respiration_ratio::Real)
    rates = mass_rates(state,b,f,c; inhibition_ratio, transpiration_g_h,
        maintenance_per_h, growth_respiration_ratio)
    StepProposal(state, rates, dt_seconds)
end

water_residual(s0::MassState, s1::MassState, l::IntegratedFluxes) =
    (s1.water_g-s0.water_g) - (l.xylem_water_g+l.phloem_water_approx_g-l.transpired_water_g)
dry_mass_residual(s0::MassState, s1::MassState, l::IntegratedFluxes) =
    (s1.dry_mass_g-s0.dry_mass_g) -
    (l.active_substrate_g+l.convective_substrate_g+l.diffusive_substrate_g-l.respired_dry_g)

struct AcceptedStep
    state::MassState
    ledger::IntegratedFluxes
    water_residual_g::Float64
    dry_mass_residual_g::Float64
    dt_seconds::Float64
end

"""
Accept only a proposal for the supplied starting state with nonnegative stocks
and both mass ledgers balanced to floating-point tolerance. Returns new values;
the input state and any parent organ are never mutated. Transaction identity and
source budget approval belong to the future coupling caller, not this local core.
"""
function accept_step(state::MassState, proposal::StepProposal)
    (state.water_g == proposal.initial.water_g && state.dry_mass_g == proposal.initial.dry_mass_g) ||
        throw(ArgumentError("Proposal was evaluated for a different starting state"))
    next = MassState(proposal.proposed_water_g, proposal.proposed_dry_mass_g)
    l = proposal.ledger
    wr = checked(water_residual(state,next,l), :water_residual_g)
    dr = checked(dry_mass_residual(state,next,l), :dry_mass_residual_g)
    wscale = max(1.,state.water_g,next.water_g,abs(l.xylem_water_g),
        abs(l.phloem_water_approx_g),abs(l.transpired_water_g))
    dscale = max(1.,state.dry_mass_g,next.dry_mass_g,l.active_substrate_g,
        abs(l.convective_substrate_g),abs(l.diffusive_substrate_g),l.respired_dry_g)
    abs(wr) <= 32eps(Float64)*wscale || throw(ArgumentError("Water ledger does not balance"))
    abs(dr) <= 32eps(Float64)*dscale || throw(ArgumentError("Dry-material ledger does not balance"))
    AcceptedStep(next,l,wr,dr,proposal.dt_seconds)
end

include("saturation_pressure.jl")
include("fishman_scheme.jl")
include("cell_dynamics.jl")

end # module
