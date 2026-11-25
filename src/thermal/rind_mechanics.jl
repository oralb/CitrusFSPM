module RindMechanics

export equivalent_radius_mm, rind_strain, RindLayer, rind_membrane_load

function positive_number(value, name)
    value isa Real && !(value isa Bool) && isfinite(value) && value>0 ||
        throw(ArgumentError("$name must be finite and positive"))
    Float64(value)
end

"""Radius of a volume-equivalent sphere. cm³ in, mm out."""
function equivalent_radius_mm(fruit_volume_cm3)
    10*cbrt(3/(4pi)*positive_number(fruit_volume_cm3,:fruit_volume_cm3))
end

"""
Compute geometric stretch relative to an independently supplied relaxed
radius for each mechanically load-bearing layer. The reference radii can vary
with growth or hydration. A hydraulic outer-compartment volume cannot by
itself identify the relaxed radii of the albedo and flavedo.
"""
function rind_strain(fruit_volume_cm3; relaxed_albedo_radius_mm, relaxed_flavedo_radius_mm)
    radius_mm=equivalent_radius_mm(fruit_volume_cm3)
    albedo_radius=positive_number(relaxed_albedo_radius_mm,:relaxed_albedo_radius_mm)
    flavedo_radius=positive_number(relaxed_flavedo_radius_mm,:relaxed_flavedo_radius_mm)
    (; radius_mm, albedo_strain=(radius_mm-albedo_radius)/albedo_radius,
       flavedo_strain=(radius_mm-flavedo_radius)/flavedo_radius)
end

"""
Explicit mechanical inputs for a layer. The tensile limit, if available, is
failure stress in MPa for the relevant hydration, temperature, and stage.
A puncture force in newtons has no direct conversion to this quantity.
"""
struct RindLayer
    thickness_mm::Float64
    young_modulus_mpa::Float64
    poisson_ratio::Float64
    tensile_limit_mpa::Union{Nothing,Float64}

    function RindLayer(; thickness_mm, young_modulus_mpa, poisson_ratio,
            tensile_limit_mpa=nothing)
        thickness=positive_number(thickness_mm,:thickness_mm)
        modulus=positive_number(young_modulus_mpa,:young_modulus_mpa)
        poisson_ratio isa Real && !(poisson_ratio isa Bool) && -1<poisson_ratio<.5 ||
            throw(ArgumentError("poisson_ratio must be in (-1, 0.5) for an isotropic 3D material"))
        limit=isnothing(tensile_limit_mpa) ? nothing : positive_number(tensile_limit_mpa,:tensile_limit_mpa)
        new(thickness,modulus,poisson_ratio,limit)
    end
end

"""
Screen a bonded, thin spherical rind at small elastic strain using equibiaxial
plane stress. For each layer σ = E ε/(1−ν). Its contribution to membrane
force per unit length is σ times thickness. The pressure required to support
the prescribed geometry is 2 times the summed membrane force divided by the
radius. It is a reaction load under this approximation, distinct from the
turgor of individual juice vesicles. Positive stress is tensile.

The signed linear expression can report compression, in which case shell
stability remains unresolved. Thickness/radius and strain are returned so the
caller can assess approximation validity. Peak stress at the stylar end,
viscoelasticity, damage propagation, and fracture probability are outside
this calculation.
"""
function rind_membrane_load(fruit_volume_cm3, albedo::RindLayer, flavedo::RindLayer;
        relaxed_albedo_radius_mm, relaxed_flavedo_radius_mm)
    strain=rind_strain(fruit_volume_cm3;relaxed_albedo_radius_mm,relaxed_flavedo_radius_mm)
    thickness_mm=albedo.thickness_mm+flavedo.thickness_mm
    thickness_mm<strain.radius_mm || throw(ArgumentError("total rind thickness must be smaller than the fruit radius"))
    albedo_stress_mpa=albedo.young_modulus_mpa*strain.albedo_strain/(1-albedo.poisson_ratio)
    flavedo_stress_mpa=flavedo.young_modulus_mpa*strain.flavedo_strain/(1-flavedo.poisson_ratio)
    # MPa × mm = 1000 N/m.
    resultant_N_m=1e3*(albedo_stress_mpa*albedo.thickness_mm+flavedo_stress_mpa*flavedo.thickness_mm)
    pressure_mpa=2e-3*resultant_N_m/strain.radius_mm
    albedo_utilization=isnothing(albedo.tensile_limit_mpa) ? nothing :
        max(0.,albedo_stress_mpa)/albedo.tensile_limit_mpa
    flavedo_utilization=isnothing(flavedo.tensile_limit_mpa) ? nothing :
        max(0.,flavedo_stress_mpa)/flavedo.tensile_limit_mpa
    (; strain..., thickness_radius_ratio=thickness_mm/strain.radius_mm,
       albedo_stress_mpa, flavedo_stress_mpa, resultant_N_m,
       membrane_reaction_pressure_mpa=pressure_mpa, albedo_utilization, flavedo_utilization)
end

end
