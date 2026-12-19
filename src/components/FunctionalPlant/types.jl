function scalar(x, name; lower=0., upper=Inf, positive=false)
    x isa Real && !(x isa Bool) || throw(ArgumentError("$name must be a real scalar"))
    y=Float64(x)
    isfinite(y) && lower<=y<=upper && (!positive || y>0) ||
        throw(DomainError(x,"invalid $name"))
    y
end

"""Explicit vegetative carbon pools. Effective water is a fixed concentration
scale, NOT a simulated tissue-water store or a whole-fruit density estimate.
Every record is one organ/account; do not additionally multiply a cohort count.
"""
struct VegetativeOrgan
    id::Int
    kind::Symbol
    hydraulic_node::Int
    structural_c_g::Float64
    sugar_c_g::Float64
    starch_c_g::Float64
    effective_water_g::Float64
    area_m2::Float64
    capacity::Float64
    function VegetativeOrgan(;id,kind,hydraulic_node,structural_c_g,sugar_c_g,
            starch_c_g,effective_water_g,area_m2,capacity)
        id isa Integer && id>0 || throw(ArgumentError("positive organ ID required"))
        hydraulic_node isa Integer && hydraulic_node>0 || throw(ArgumentError("invalid node"))
        kind in (:leaf,:stem,:root) || throw(ArgumentError("unsupported organ kind"))
        a=scalar(area_m2,:area_m2)
        kind==:leaf || a==0 || throw(ArgumentError("nonleaf photosynthesis is not implemented"))
        new(id,kind,hydraulic_node,scalar(structural_c_g,:structural_c_g;positive=true),
            scalar(sugar_c_g,:sugar_c_g),scalar(starch_c_g,:starch_c_g),
            scalar(effective_water_g,:effective_water_g;positive=true),a,
            scalar(capacity,:capacity;upper=1))
    end
end

"""One Fishman mass state with explicit multiplicity. The same effective
carbon fraction is used for substrate and fruit DW in this limited adapter.
Fishman elapsed time is calendar time minus `time_origin_h` plus `age_offset_h`.
The default origin zero preserves existing scenarios; later births supply their
accepted calendar time so a new fruit does not inherit the tree's age.
"""
struct FruitUnit
    id::Int
    hydraulic_node::Int
    count::Int
    state::SingleFruit.MassState
    bulk_density_g_cm3::Float64
    parameters::SingleFruit.FishmanParameters
    age_offset_h::Float64
    time_origin_h::Float64
    turgor_bar::Union{Nothing,Float64}
    cells::Union{Nothing,SingleFruit.CellState}
    function FruitUnit(;id,hydraulic_node,count,state,bulk_density_g_cm3,parameters,age_offset_h,time_origin_h=0.,
            turgor_bar=nothing,cells=nothing)
        id isa Integer && id>0 || throw(ArgumentError("positive fruit ID required"))
        hydraulic_node isa Integer && hydraulic_node>0 || throw(ArgumentError("invalid node"))
        count isa Integer && count>0 || throw(ArgumentError("fruit count must be positive integer"))
        new(id,hydraulic_node,count,state,
            scalar(bulk_density_g_cm3,:bulk_density_g_cm3;positive=true),parameters,
            scalar(age_offset_h,:age_offset_h),scalar(time_origin_h,:time_origin_h),
            isnothing(turgor_bar) ? nothing : scalar(turgor_bar,:fruit_turgor_bar),cells)
    end
end

struct PlantState
    time_h::Float64
    organs::Vector{VegetativeOrgan}
    fruits::Vector{FruitUnit}
    function PlantState(time_h,organs,fruits)
        ids=[getfield.(organs,:id);getfield.(fruits,:id)]
        length(ids)==length(unique(ids)) || throw(ArgumentError("duplicate organ/fruit ID"))
        all(f->f.time_origin_h<=time_h,fruits) || throw(ArgumentError("fruit time origin is after the plant state"))
        new(scalar(time_h,:time_h),collect(VegetativeOrgan,organs),collect(FruitUnit,fruits))
    end
end

struct HydraulicNetwork
    parent::Vector{Int}
    height_m::Vector{Float64}
    edge_k_g_h_mpa::Vector{Float64}
    root_k_g_h_mpa::Float64
    function HydraulicNetwork(parent,height_m,edge_k_g_h_mpa,root_k_g_h_mpa)
        n=length(parent)
        n>0 && length(height_m)==length(edge_k_g_h_mpa)==n || throw(ArgumentError("network size mismatch"))
        parent[1]==0 && all(0<parent[i]<i for i in 2:n) || throw(ArgumentError("ordered rooted tree required"))
        h=[scalar(x,:height_m;lower=-Inf) for x in height_m]
        k=[scalar(x,:edge_k_g_h_mpa;positive=i>1) for (i,x) in enumerate(edge_k_g_h_mpa)]
        new(Int.(parent),h,k,scalar(root_k_g_h_mpa,:root_k_g_h_mpa;positive=true))
    end
end

const LeafLightSample = NamedTuple{(:absorbed_ppfd,:area_fraction),Tuple{Float64,Float64}}

"""Optional within-account irradiance samples preserve nonlinear leaf responses.
Fractions sum to one within each supplied leaf account. Account area, not a
second leaf count, scales the area-weighted sum. `absorbed_ppfd` remains the
single-sample default and the display value for accounts with samples.

P074 annual prototype may explicitly set `allow_temperature_extrapolation=true`
to evaluate the existing biochemical/Q10 equations at -5 to 49.85 degC. The
lower bound is a numerical scenario envelope, NOT a citrus frost-tolerance
threshold, winter calibration or new cold-acclimation mechanism. Temperature
is passed unchanged. Coupled frost scenarios can also enable the existing
leaf response equations down to -12 degC by setting frost_temperature_extrapolation.
"""
struct FunctionalForcing
    temperature_C::Float64
    ambient_rh::Float64
    vpd_kpa::Float64
    co2_ppm::Float64
    pressure_kpa::Float64
    soil_psi_mpa::Float64
    absorbed_ppfd::Dict{Int,Float64}
    leaf_light_samples::Dict{Int,Vector{LeafLightSample}}
    allow_temperature_extrapolation::Bool
    frost_temperature_extrapolation::Bool
    fruit_saturation_pressure_model::Symbol
    fruit_active_clock::Union{Nothing,SingleFruit.DeVisserTransportClock}
    fruit_bulk_modulus_mpa::Union{Nothing,Float64}
    fruit_environment::Dict{Int,@NamedTuple{tissue_C::Float64,evaporation_g_h::Float64}}
    fruit_cell_parameters::Union{Nothing,SingleFruit.CellParameters}
    function FunctionalForcing(;temperature_C,ambient_rh,vpd_kpa,co2_ppm,
            pressure_kpa,soil_psi_mpa,absorbed_ppfd,leaf_light_samples=Dict(),
            allow_temperature_extrapolation=false,frost_temperature_extrapolation::Bool=false,fruit_saturation_pressure_model::Symbol=:fishman_1998,
            fruit_active_clock::Union{Nothing,SingleFruit.DeVisserTransportClock}=nothing,
            fruit_bulk_modulus_mpa=nothing,fruit_environment=Dict(),fruit_cell_parameters=nothing)
        allow_temperature_extrapolation isa Bool || throw(ArgumentError(
            "temperature extrapolation opt-in must be Boolean"))
        frost_temperature_extrapolation && !allow_temperature_extrapolation &&
            throw(ArgumentError("cold-temperature scenarios require temperature extrapolation"))
        SingleFruit.fruit_temperature_bounds_K(fruit_saturation_pressure_model)
        isnothing(fruit_cell_parameters) || !isnothing(fruit_bulk_modulus_mpa) || throw(ArgumentError(
            "the cell-number sink limit acts through the elastic fruit turgor and requires a fruit bulk modulus"))
        light=Dict(Int(k)=>scalar(v,:absorbed_ppfd) for (k,v) in pairs(absorbed_ppfd))
        samples=Dict{Int,Vector{LeafLightSample}}()
        for (id,rows) in pairs(leaf_light_samples)
            haskey(light,id) || throw(ArgumentError("light samples reference an absent leaf account"))
            samples[Int(id)]=LeafLightSample[(absorbed_ppfd=scalar(r.absorbed_ppfd,:sample_ppfd),
                area_fraction=scalar(r.area_fraction,:sample_area_fraction;positive=true)) for r in rows]
            isempty(samples[Int(id)]) && throw(ArgumentError("a sampled leaf account cannot be empty"))
            isapprox(sum(r.area_fraction for r in samples[Int(id)]),1.;atol=1e-10,rtol=0.) ||
                throw(ArgumentError("within-account light area fractions must sum to one"))
        end
        thermal=Dict{Int,@NamedTuple{tissue_C::Float64,evaporation_g_h::Float64}}()
        for (id,v) in fruit_environment
            thermal[id]=(tissue_C=scalar(v.tissue_C,:fruit_tissue_C;lower=-50.,upper=50.),
                evaporation_g_h=scalar(v.evaporation_g_h,:fruit_evaporation_g_h))
        end
        new(scalar(temperature_C,:temperature_C;
                lower=frost_temperature_extrapolation ? -12. : allow_temperature_extrapolation ? -5. : 9.85,upper=49.85),
            scalar(ambient_rh,:ambient_rh;upper=1),scalar(vpd_kpa,:vpd_kpa),
            scalar(co2_ppm,:co2_ppm;positive=true),scalar(pressure_kpa,:pressure_kpa;positive=true),
            scalar(soil_psi_mpa,:soil_psi_mpa;lower=-Inf),
            light,samples,allow_temperature_extrapolation,frost_temperature_extrapolation,fruit_saturation_pressure_model,fruit_active_clock,
            isnothing(fruit_bulk_modulus_mpa) ? nothing : scalar(fruit_bulk_modulus_mpa,:fruit_bulk_modulus_mpa;positive=true),thermal,
            fruit_cell_parameters)
    end
end

struct OrganKinetics
    sugar_target_per_structural_c::Float64
    storage_per_h::Float64
    mobilization_per_h::Float64
    exchange_g_water_h::Float64
    maintenance_per_h::Float64
    maintenance_q10::Float64
    maintenance_reference_C::Float64
    potential_growth_c_g_h::Float64
    growth_respiration_per_structural_c::Float64
    function OrganKinetics(;sugar_target_per_structural_c,storage_per_h,
            mobilization_per_h,exchange_g_water_h,maintenance_per_h,
            maintenance_q10,maintenance_reference_C,potential_growth_c_g_h,
            growth_respiration_per_structural_c)
        new(scalar(sugar_target_per_structural_c,:sugar_target_per_structural_c),
            scalar(storage_per_h,:storage_per_h),scalar(mobilization_per_h,:mobilization_per_h),
            scalar(exchange_g_water_h,:exchange_g_water_h),scalar(maintenance_per_h,:maintenance_per_h),
            scalar(maintenance_q10,:maintenance_q10;positive=true),
            scalar(maintenance_reference_C,:maintenance_reference_C;lower=-Inf),
            scalar(potential_growth_c_g_h,:potential_growth_c_g_h),
            scalar(growth_respiration_per_structural_c,:growth_respiration_per_structural_c))
    end
end

struct FunctionalParameters
    network::HydraulicNetwork
    leaf_parameters::Citrus.Parameters
    organ_kinetics::Dict{Int,OrganKinetics}
    fruit_carbon_fraction::Float64
    phloem_bracket_sugar_g_g_water::Tuple{Float64,Float64}
    root_scan_points::Int
    function FunctionalParameters(;network,leaf_parameters,organ_kinetics,
            fruit_carbon_fraction,phloem_bracket_sugar_g_g_water,root_scan_points=17)
        lo,hi=phloem_bracket_sugar_g_g_water
        lo=scalar(lo,:phloem_lower);hi=scalar(hi,:phloem_upper;positive=true)
        hi>lo || throw(ArgumentError("empty phloem bracket"))
        root_scan_points isa Integer && root_scan_points>=3 || throw(ArgumentError("root scan needs >=3 points"))
        new(network,leaf_parameters,Dict(organ_kinetics),
            scalar(fruit_carbon_fraction,:fruit_carbon_fraction;positive=true,upper=1),
            (lo,hi),root_scan_points)
    end
end

carbon_stock(s::PlantState,p::FunctionalParameters)=
    sum((o.structural_c_g+o.sugar_c_g+o.starch_c_g for o in s.organs);init=0.)+
    sum((f.count*f.state.dry_mass_g*p.fruit_carbon_fraction for f in s.fruits);init=0.)
water_stock(s::PlantState)=sum((f.count*f.state.water_g for f in s.fruits);init=0.)

function validate_mapping(s::PlantState,f::FunctionalForcing,p::FunctionalParameters)
    n=length(p.network.parent)
    all(o->1<=o.hydraulic_node<=n,[s.organs;s.fruits]) || throw(ArgumentError("hydraulic node not found"))
    Set(keys(p.organ_kinetics))==Set(o.id for o in s.organs) || throw(ArgumentError("kinetics IDs mismatch"))
    Set(keys(f.absorbed_ppfd))==Set(o.id for o in s.organs if o.kind==:leaf) ||
        throw(ArgumentError("absorbed light must cover exactly the leaf IDs"))
    validate_light_samples(f)
    nothing
end

function validate_light_samples(f::FunctionalForcing)
    for (id,rows) in f.leaf_light_samples
        haskey(f.absorbed_ppfd,id) || throw(ArgumentError("light samples reference an absent leaf account"))
        !isempty(rows) && all(r->isfinite(r.absorbed_ppfd) && r.absorbed_ppfd>=0 &&
            isfinite(r.area_fraction) && r.area_fraction>0,rows) ||
            throw(ArgumentError("sample PPFD and positive area fractions must be finite"))
        isapprox(sum(r.area_fraction for r in rows),1.;atol=1e-10,rtol=0.) ||
            throw(ArgumentError("within-account light area fractions must sum to one"))
    end
    nothing
end
