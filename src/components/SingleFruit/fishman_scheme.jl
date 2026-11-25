export FishmanParameters, FishmanForcing, fishman_age_fraction,
       fishman_surface_flux, fishman_evaluate, propose_fishman_step

# Rounded physical constants and approximation used by Fishman Appendix 2.
# These are not measured citrus parameters. Water molar mass / partial molar
# volume is 18 g/mol / 18 cm³/mol, giving the source density approximation 1.
const FISHMAN_R_CM3_BAR_MOL_K = 83.0
const FISHMAN_WATER_MOLAR_MASS_G = 18.0
const FISHMAN_WATER_DENSITY_G_CM3 = 1.0
const FISHMAN_PARAMETER_NAMES = (
    :area_coefficient, :area_exponent, :vapour_conductance_cm_h, :internal_rh,
    :xylem_area_fraction, :phloem_area_fraction,
    :Lx_g_cm2_bar_h, :Lp_g_cm2_bar_h, :sigma_p, :ps_g_cm2_h,
    :vmax_g_gDW_h, :KM_g_sugar_g_water, :t_star_h, :tau_h,
    :qg, :qm_293_per_h, :Q10, :wall_extensibility_per_bar_h,
    :yield_pressure_bar, :sugar_molar_mass_g_mol,
    :fruit_background_osmotic_bar, :phloem_background_osmotic_bar,
    :soluble_sugar_fraction_Z,
)

"""
Original-scheme parameters, all mandatory; no peach or citrus defaults.

Area = area_coefficient * geometry fresh mass^area_exponent (cm², g).
The background osmotic terms are constant positive pressures (bar), not
preserved solute stocks. t_star and tau use the explicitly supplied elapsed-h
clock, not DAFB by default. P040 specifies Msol=Z*total DW. Z is mandatory;
a volume law is deliberately not inferred.
"""
struct FishmanParameters{T<:NamedTuple}
    values::T
    function FishmanParameters(; kwargs...)
        supplied = Set(keys(kwargs))
        expected = Set(FISHMAN_PARAMETER_NAMES)
        supplied == expected || throw(ArgumentError(
            "Explicit Fishman parameter set required; missing=$(setdiff(expected,supplied)), extra=$(setdiff(supplied,expected))"))
        positive = Set((:area_coefficient, :KM_g_sugar_g_water, :tau_h,
            :Q10, :sugar_molar_mass_g_mol))
        fractions = Set((:internal_rh, :xylem_area_fraction,
            :phloem_area_fraction, :sigma_p, :soluble_sugar_fraction_Z))
        vals = map(FISHMAN_PARAMETER_NAMES) do name
            checked(kwargs[name],name; lower=name == :t_star_h ? -Inf : 0,
                upper=name in fractions ? 1 : Inf, positive=name in positive)
        end
        values = NamedTuple{FISHMAN_PARAMETER_NAMES}(vals)
        new{typeof(values)}(values)
    end
end

"""
Atmospheric forcing, shared stem water potential and phloem sugar/water ratio.
The pressure model defaults to the legacy Fishman approximation. Selecting
`:ashrae_hyland_wexler` changes only the saturation-pressure calculation and its
accepted temperature domain; it does not validate the biological coefficients.
"""
struct FishmanForcing
    temperature_K::Float64
    ambient_rh::Float64
    stem_water_potential_bar::Float64
    phloem_sugar_g_g_water::Float64
    saturation_pressure_model::Symbol
    coupled_surface_loss_g_h::Union{Nothing,Float64}
    function FishmanForcing(; temperature_K, ambient_rh,
            stem_water_potential_bar, phloem_sugar_g_g_water,
            saturation_pressure_model::Symbol=:fishman_1998,coupled_surface_loss_g_h=nothing)
        lower, upper = fruit_temperature_bounds_K(saturation_pressure_model)
        new(checked(temperature_K,:temperature_K; lower,upper),
            checked(ambient_rh,:ambient_rh; lower=0,upper=1),
            checked(stem_water_potential_bar,:stem_water_potential_bar),
            checked(phloem_sugar_g_g_water,:phloem_sugar_g_g_water; lower=0),
            saturation_pressure_model,isnothing(coupled_surface_loss_g_h) ? nothing : checked(coupled_surface_loss_g_h,:coupled_surface_loss_g_h;lower=0))
    end
end

"""Eq11 factor 1/(1+exp((t-t*)/tau)), evaluated without exponential overflow."""
function fishman_age_fraction(elapsed_h::Real, t_star_h::Real, tau_h::Real)
    t = checked(elapsed_h,:elapsed_h; lower=0)
    mid = checked(t_star_h,:t_star_h)
    tau = checked(tau_h,:tau_h; positive=true)
    z = (t-mid)/tau
    if z >= 0
        a = exp(-z)
        a/(1+a)
    else
        1/(1+exp(z))
    end
end

"""Transport-only sensitivity in the existing donor-responsive fruit model.

The S2 Cappricia age multiplier uses the instantaneous temperature to scale
elapsed hours from bloom. Scaling 55 / 180 aligns the 21 °C tomato driver
endpoint with the Miyagawa harvest stage reported by Kang et al. (2019).
All other Fishman hydraulic, capacity, substrate and respiration terms are
evaluated using their usual states and clocks.
"""
struct DeVisserTransportClock
    full_bloom_offset_h::Float64
    age_scale::Float64
    function DeVisserTransportClock(mode::Symbol, full_bloom_offset_h::Real; age_scale=nothing)
        !isnothing(age_scale) && mode !== :s2_miyagawa &&
            throw(ArgumentError("A calibrated transport time scale requires s2_miyagawa"))
        scale = if mode === :s2_raw
            1.0
        elseif mode === :s2_miyagawa
            isnothing(age_scale) ? 55.0 / 180.0 : checked(age_scale,:transport_age_scale;lower=0)
        else
            throw(ArgumentError("Unknown De Visser transport clock $mode"))
        end
        new(checked(full_bloom_offset_h,:full_bloom_offset_h),scale)
    end
end

function de_visser_age_fraction(clock::DeVisserTransportClock, elapsed_h, temperature_K)
    bloom_age_h = checked(elapsed_h + clock.full_bloom_offset_h,:full_bloom_age_h; lower=0)
    source_hours = bloom_age_h * clock.age_scale * 1.4^((temperature_K-273.15-21)/10)
    exp(-1.69e-6 * source_hours^2)
end

"""
Eq3 signed surface flux in g/h. Negative means the original equation's surface
water gain when Ha>Hf; it is not clamped to zero. The forcing's selected physical
saturation-pressure model sets the accepted temperature domain.
"""
function fishman_surface_flux(area_cm2::Real, f::FishmanForcing, p::FishmanParameters)
    area = checked(area_cm2,:area_cm2; positive=true)
    v = p.values
    psat = saturation_vapour_pressure_bar(f.temperature_K; model=f.saturation_pressure_model)
    alpha = FISHMAN_WATER_MOLAR_MASS_G*psat/(FISHMAN_R_CM3_BAR_MOL_K*f.temperature_K)
    checked(area*alpha*v.vapour_conductance_cm_h*(v.internal_rh-f.ambient_rh),
        :signed_surface_water_loss_g_h)
end

"""
Assemble Fishman transport and pressure with the P084 growth-respiration floor.
The respiration breakdown is per fruit in g of dry material per hour. P040 uses Msol=Z*total DW;
there is no inferred initial offset or second sugar mass added to DW.
Explicit volume_cm3 prevents a silent choice about dry density.
The mandatory excluded_tissue_fresh_mass_g retains Eq4's external tissue term
(the original peach stone). Pass zero explicitly only for a stated whole-fruit
scope with no excluded mass. The common stem potential gives Px=Psi, Pp=Psi+pi_p.
One representative sugar and constant non-sugar osmotic backgrounds are used.
Without a carried turgor, Eqs. 15–16 supply the pressure (also the initial
condition at fruit set). A carried turgor drives both vascular pathways at the
same pressure. The canopy integrator advances it only after accepting mass fluxes.
"""
function fishman_evaluate(state::MassState, f::FishmanForcing, p::FishmanParameters;
        elapsed_h::Real, volume_cm3::Real,
        excluded_tissue_fresh_mass_g::Real, active_clock::Union{Nothing,DeVisserTransportClock}=nothing,
        turgor_bar::Union{Nothing,Real}=nothing)
    v = p.values
    volume = checked(volume_cm3,:volume_cm3; positive=true)
    soluble_sugar_g = checked(v.soluble_sugar_fraction_Z*state.dry_mass_g,
        :soluble_sugar_g; lower=0)
    cf = fruit_concentration(state,soluble_sugar_g)
    excluded = checked(excluded_tissue_fresh_mass_g,:excluded_tissue_fresh_mass_g; lower=0)
    fw = checked(state.water_g+state.dry_mass_g+excluded,:geometry_fresh_mass_g; positive=true)
    area = checked(v.area_coefficient*fw^v.area_exponent,:surface_area_cm2; positive=true)
    ax = checked(v.xylem_area_fraction*area,:xylem_area_cm2; lower=0)
    ap = checked(v.phloem_area_fraction*area,:phloem_area_cm2; lower=0)
    c = TransportCoefficients(
        Kx_g_h_bar=ax*v.Lx_g_cm2_bar_h, Kp_g_h_bar=ap*v.Lp_g_cm2_bar_h,
        sigma_x=1., sigma_p=v.sigma_p, diffusion_capacity_g_h=ap*v.ps_g_cm2_h,
        vmax_g_gDW_h=v.vmax_g_gDW_h, KM_ratio=v.KM_g_sugar_g_water)
    factor = FISHMAN_R_CM3_BAR_MOL_K*f.temperature_K*
        FISHMAN_WATER_DENSITY_G_CM3/v.sugar_molar_mass_g_mol
    pi_f = checked(factor*cf+v.fruit_background_osmotic_bar,:fruit_osmotic_bar; lower=0)
    pi_p = checked(factor*f.phloem_sugar_g_g_water+v.phloem_background_osmotic_bar,
        :phloem_osmotic_bar; lower=0)
    b = VascularBoundary(f.stem_water_potential_bar,
        f.stem_water_potential_bar+pi_p,0.,pi_p,f.phloem_sugar_g_g_water)
    surface_loss = isnothing(f.coupled_surface_loss_g_h) ? fishman_surface_flux(area,f,p) : f.coupled_surface_loss_g_h
    pressure = isnothing(turgor_bar) ? pressure_approximation(b,c;fruit_osmotic_bar=pi_f,volume_cm3=volume,
        wall_extensibility_per_bar_h=v.wall_extensibility_per_bar_h,
        yield_pressure_bar=v.yield_pressure_bar,
        water_density_g_cm3=FISHMAN_WATER_DENSITY_G_CM3,transpiration_g_h=surface_loss) : nothing
    pf = isnothing(pressure) ? checked(turgor_bar,:fruit_turgor_bar;lower=0) : require_supported_pressure(pressure)
    fruit = FruitBoundary(pf,pi_f,cf)
    water = water_fluxes(b,fruit,c)
    # Reuse original signed convection/diffusion. Apply Eq11 to active uptake
    # using a stable fraction rather than an overflowing inhibition ratio.
    sugar0 = sugar_fluxes(state,b,fruit,c;
        phloem_solution_g_h=water.phloem_solution_g_h,inhibition_ratio=0.)
    age_fraction = isnothing(active_clock) ? fishman_age_fraction(elapsed_h,v.t_star_h,v.tau_h) :
        de_visser_age_fraction(active_clock,elapsed_h,f.temperature_K)
    active = checked(sugar0.active_substrate_g_h*age_fraction,:aged_active_uptake; lower=0)
    us = checked(active+sugar0.convective_substrate_g_h+sugar0.diffusive_substrate_g_h,
        :total_substrate_g_h)
    qm = checked(v.qm_293_per_h*v.Q10^((f.temperature_K-293.)/10.),:maintenance_per_h; lower=0)
    respiration = fruit_respiration(us,state.dry_mass_g,qm,v.qg)
    rates = MassRates(water.xylem_g_h,water.phloem_solution_g_h,surface_loss,active,
        sugar0.convective_substrate_g_h,sugar0.diffusive_substrate_g_h,respiration.total_dry_g_h)
    (;rates,respiration,pressure,vascular=b,fruit,transport=c,surface_area_cm2=area,
        xylem_area_cm2=ax,phloem_area_cm2=ap,volume_cm3=volume,
        age_fraction,maintenance_per_h=qm,soluble_sugar_g=Float64(soluble_sugar_g),
        geometry_fresh_mass_g=fw,excluded_tissue_fresh_mass_g=excluded)
end

"""One explicit frozen-rate interval using the source-scheme evaluator."""
function propose_fishman_step(state::MassState, f::FishmanForcing, p::FishmanParameters;
        elapsed_h::Real, volume_cm3::Real,
        excluded_tissue_fresh_mass_g::Real, dt_seconds::Real, active_clock::Union{Nothing,DeVisserTransportClock}=nothing)
    evaluation = fishman_evaluate(state,f,p;elapsed_h,volume_cm3,excluded_tissue_fresh_mass_g,active_clock)
    StepProposal(state,evaluation.rates,dt_seconds)
end
