module RootZoneWater

using TOML

export SoilProfile, RootZoneState, load_soil_profile, initial_state,
    soil_water_potential_mpa, prepare_hour, finish_hour

function checked_number(value, field; lower=0., upper=Inf)
    value isa Real && !(value isa Bool) ||
        throw(ArgumentError("$field must be numeric"))
    number=Float64(value)
    isfinite(number) && lower<=number<=upper ||
        throw(ArgumentError("$field must be finite and within [$lower, $upper]"))
    number
end

"""
Explicit parameters for a homogeneous effective root zone. Volumetric water
content θ is dimensionless. The supplied retention table has increasing θ and
signed, nonpositive water potentials in MPa. Its last point defines the wet
storage limit and its first point defines the supported dry limit. Capacity
inputs are event-scale effective bounds, expressed as mm in a single hour.
In particular a bound derived from Ksat is an approximation to infiltration
or drainage, not an orchard infiltration observation.
"""
struct SoilProfile
    soil_id::String
    root_depth_m::Float64
    ground_area_m2::Float64
    initial_theta::Float64
    field_capacity_theta::Float64
    infiltration_limit_mm_h::Float64
    drainage_limit_mm_h::Float64
    retention_theta::Vector{Float64}
    retention_psi_mpa::Vector{Float64}

    function SoilProfile(soil_id::AbstractString, values::AbstractDict)
        isempty(strip(soil_id)) && throw(ArgumentError("soil profile ID must not be empty"))
        depth=checked_number(values["root_depth_m"],"root_depth_m";upper=floatmax(Float64)/1000)
        area=checked_number(values["ground_area_m2"],"ground_area_m2")
        min(depth,area)>0 || throw(ArgumentError("root depth and ground area must be positive"))
        theta=[checked_number(value,"retention_theta";upper=1.) for value in values["retention_theta"]]
        potential=[checked_number(value,"retention_psi_mpa";lower=-Inf,upper=0.) for value in values["retention_psi_mpa"]]
        length(theta)==length(potential)>=2 ||
            throw(ArgumentError("retention requires at least two matched θ and potential points"))
        all(>(0.),diff(theta)) && all(>(0.),diff(potential)) ||
            throw(ArgumentError("retention θ and signed potential must both strictly increase"))
        initial=checked_number(values["initial_theta"],"initial_theta";lower=first(theta),upper=last(theta))
        field=checked_number(values["field_capacity_theta"],"field_capacity_theta";lower=first(theta),upper=last(theta))
        intake=checked_number(values["infiltration_limit_mm_h"],"infiltration_limit_mm_h")
        drainage=checked_number(values["drainage_limit_mm_h"],"drainage_limit_mm_h")
        new(String(soil_id),depth,area,initial,field,intake,drainage,theta,potential)
    end
end

"""Load one explicit [soils.<id>] table from a TOML parameter record."""
function load_soil_profile(path::AbstractString, soil_id::AbstractString)
    table=TOML.parsefile(path)
    soils=get(table,"soils",Dict())
    haskey(soils,soil_id) || throw(ArgumentError("soil profile $soil_id is absent from $path"))
    SoilProfile(soil_id,soils[soil_id])
end

"""Water depth stored in the root zone, per unit effective ground area."""
struct RootZoneState
    water_mm::Float64

    RootZoneState(water_mm::Real)=new(checked_number(water_mm,"root-zone water storage"))
end

layer_depth_mm(profile::SoilProfile)=1000*profile.root_depth_m
initial_state(profile::SoilProfile)=RootZoneState(layer_depth_mm(profile)*profile.initial_theta)

function checked_storage(profile::SoilProfile, water)
    depth=layer_depth_mm(profile)
    lowest=depth*first(profile.retention_theta)
    highest=depth*last(profile.retention_theta)
    tolerance=32*eps(max(1.,highest))
    isfinite(water) && lowest-tolerance<=water<=highest+tolerance ||
        throw(DomainError(water,"root-zone storage is outside the profile retention range [$lowest, $highest] mm"))
    clamp(water,lowest,highest)
end

"""Interpolate the supplied retention points in θ; reject real extrapolation."""
function soil_water_potential_mpa(profile::SoilProfile, state::RootZoneState)
    theta=profile.retention_theta
    potential=profile.retention_psi_mpa
    storage=checked_storage(profile,state.water_mm)
    water_content=clamp(storage/layer_depth_mm(profile),first(theta),last(theta))
    index=searchsortedlast(theta,water_content)
    index==length(theta) && return last(potential)
    weight=(water_content-theta[index])/(theta[index+1]-theta[index])
    (1-weight)*potential[index]+weight*potential[index+1]
end

"""
Prepare a single hour with explicit rainfall and irrigation depths in mm
over the same effective ground area. Rain and irrigation share one intake
limit. Water which exceeds the intake or storage limit becomes runoff. Then
drain water above field capacity. The rate grows linearly from zero at
field capacity to the drainage limit at saturation, capped by the available
excess. The resulting water potential supplies the crop for the hour. This
ordering approximates unresolved timing inside the hour.
"""
function prepare_hour(profile::SoilProfile, state::RootZoneState; rainfall_mm, irrigation_mm)
    rain=checked_number(rainfall_mm,"rainfall_mm")
    irrigation=checked_number(irrigation_mm,"irrigation_mm")
    incoming=checked_number(rain+irrigation,"combined rainfall and irrigation")
    start=checked_storage(profile,state.water_mm)
    depth=layer_depth_mm(profile)
    saturated=depth*last(profile.retention_theta)
    available_storage=saturated-start
    infiltration=min(incoming,profile.infiltration_limit_mm_h,available_storage)
    wetted=min(saturated,start+infiltration)
    field_storage=depth*profile.field_capacity_theta
    excess=max(0.,wetted-field_storage)
    drainage=excess>0. ? min(excess,profile.drainage_limit_mm_h*(excess/(saturated-field_storage))) : 0.
    pre_uptake=RootZoneState(wetted-drainage)
    (; soil_water_start_mm=start,rainfall_mm=rain,irrigation_mm=irrigation,
        infiltration_mm=infiltration,runoff_mm=incoming-infiltration,drainage_mm=drainage,
        soil_psi_mpa=soil_water_potential_mpa(profile,pre_uptake),
        soil_water_before_uptake_mm=pre_uptake.water_mm)
end

"""
Accept the signed crop root flow in grams for the same entire hour. Positive
flow is extraction; negative flow returns water to soil. One litre over one
square metre is one mm. Return above the saturated limit is recorded as
overflow. A dry proposal outside the supplied retention table fails before
changing state. This does not alter a solved crop uptake or create water.
"""
function finish_hour(profile::SoilProfile, prepared, root_uptake_g)
    uptake_g=checked_number(root_uptake_g,"root_uptake_g";lower=-Inf)
    uptake=checked_number((uptake_g/1000)/profile.ground_area_m2,"root uptake depth";lower=-Inf)
    proposal=prepared.soil_water_before_uptake_mm-uptake
    isfinite(proposal) || throw(DomainError(proposal,"root-water proposal exceeds numeric range"))
    maximum=layer_depth_mm(profile)*last(profile.retention_theta)
    overflow=max(0.,proposal-maximum)
    final_water=checked_storage(profile,min(proposal,maximum))
    final=RootZoneState(final_water)
    residual=(final_water-prepared.soil_water_start_mm)-prepared.infiltration_mm+
        prepared.drainage_mm+uptake+overflow
    ledger=(soil_water_start_mm=prepared.soil_water_start_mm,
        rainfall_mm=prepared.rainfall_mm,irrigation_mm=prepared.irrigation_mm,
        infiltration_mm=prepared.infiltration_mm,runoff_mm=prepared.runoff_mm,
        drainage_mm=prepared.drainage_mm,root_uptake_mm=uptake,root_return_overflow_mm=overflow,
        soil_water_end_mm=final_water,soil_psi_mpa=prepared.soil_psi_mpa,
        soil_psi_end_mpa=soil_water_potential_mpa(profile,final),soil_water_residual_mm=residual)
    (;state=final,ledger)
end

end
