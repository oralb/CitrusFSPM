abstract type AbstractRadiationModel end

"Explicit historical layered approximation, retained for regression comparisons."
struct LayeredBeer <: AbstractRadiationModel end

"""
Ray-traced PAR coupled to individual radiation-leaf gas exchange.

scene_provider(t,p) returns (mesh, owner_ids, metadata); owner_ids maps each
radiation leaf ID to its physiological Leaf.id. beam_provider(t,p,f) and
optics_provider(scene,t,p,f) must provide all optical and illumination inputs.
No source direction, direct/diffuse partition, optics or fallback is inferred.
"""
struct RayTracedPAR{S,B,O} <: AbstractRadiationModel
    scene_provider::S
    beam_provider::B
    optics_provider::O
    seed::Int
    maxiter::Int
    pkill::Float64
    function RayTracedPAR(scene_provider,beam_provider,optics_provider;
                         seed::Integer,maxiter::Integer,pkill::Real)
        maxiter>=1 || throw(ArgumentError("maxiter must be positive"))
        isfinite(pkill) && 0<pkill<1 || throw(ArgumentError("pkill must be in (0,1)"))
        new{typeof(scene_provider),typeof(beam_provider),typeof(optics_provider)}(
            scene_provider,beam_provider,optics_provider,Int(seed),Int(maxiter),Float64(pkill))
    end
end

"""
Spectral PAR coupling with explicitly supplied scene and complete band inputs.

scene_provider(t,p) returns the same scene/owner contract as RayTracedPAR.
band_provider(scene,t,p,f) returns SpectralPARBand entries with all band-specific
beams and organ optics. The 400–700 nm photon flux must sum to Forcing.ppfd,
without automatic rescaling. Absorbed photons are summed per radiation leaf
before the existing PAR gas-exchange response; spatial leaves are evaluated
separately. No wavelength-dependent photosynthetic action spectrum is introduced.
"""
struct SpectralRayTracedPAR{S,B} <: AbstractRadiationModel
    scene_provider::S
    band_provider::B
    seed::Int
    maxiter::Int
    pkill::Float64
    function SpectralRayTracedPAR(scene_provider,band_provider;
                                 seed::Integer,maxiter::Integer,pkill::Real)
        maxiter>=1 || throw(ArgumentError("maxiter must be positive"))
        isfinite(pkill) && 0<pkill<1 || throw(ArgumentError("pkill must be in (0,1)"))
        new{typeof(scene_provider),typeof(band_provider)}(
            scene_provider,band_provider,Int(seed),Int(maxiter),Float64(pkill))
    end
end

function radiation_at_step(::LayeredBeer,t::Tree,p::Parameters,f::Forcing)
    (light=absorbed_ppfd(t,p,f),metadata=Dict{String,Any}(
        "backend"=>"layered_beer_explicit_legacy","time"=>string(f.time)))
end

function radiation_at_step(model::RayTracedPAR,t::Tree,p::Parameters,f::Forcing)
    par(p,"fruit_photosynthesis_amax")==0 || throw(ArgumentError(
        "Ray-traced fruit photosynthesis needs its own surface/response mapping; the current ray coupling requires fruit_photosynthesis_amax=0"))
    scene=model.scene_provider(t,p)
    beams=model.beam_provider(t,p,f)
    all(b->b isa PARBeam,beams) || throw(ArgumentError("beam provider must return PARBeam entries"))
    total=sum((b.horizontal_ppfd for b in beams);init=0.0)
    isapprox(total,f.ppfd;rtol=1.e-10,atol=1.e-10) || throw(ArgumentError(
        "explicit beam horizontal PPFD must sum to Forcing.ppfd; no automatic rescaling"))
    optics=model.optics_provider(scene,t,p,f)
    # A separate reproducible radiation RNG leaves phenology and architecture RNGs intact.
    digest=bytes2hex(sha256(string(model.seed,":",f.time)))
    stepseed=Int(parse(UInt32,digest[1:8];base=16))
    result=raytrace_par(scene.mesh,beams,optics;seed=stepseed,maxiter=model.maxiter,pkill=model.pkill)
    Set(keys(scene.owner_ids))==Set(result.leaf_ids) || throw(ArgumentError(
        "scene owner map must match exactly the ray-traced leaf IDs"))
    samples=LeafLightSamples([scene.owner_ids[id] for id in result.leaf_ids],
                            result.leaf_area_m2,result.absorbed_ppfd)
    metadata=Dict{String,Any}("backend"=>"PlantRayTracer","time"=>string(f.time),
        "input"=>result.metadata,"scene"=>scene.metadata,
        "source_metadata"=>result.source_metadata,
        "radiation_leaf_ids"=>result.leaf_ids,
        "beams"=>[(kind=String(b.kind),direction=b.direction,horizontal_ppfd=b.horizontal_ppfd,nrays=b.nrays) for b in beams],
        "optics"=>[(kind=String(k[1]),id=k[2],reflectance=o.reflectance,transmittance=o.transmittance,
                    scattering=String(o.scattering)) for (k,o) in sort(collect(optics);by=x->(String(first(x)[1]),first(x)[2]))],
        "leaf_samples"=>length(samples.owner_ids),
        "physiological_leaf_cohorts"=>length(unique(samples.owner_ids)),
        "gas_exchange_aggregation"=>"evaluate each radiation leaf first, then sum by area; no mean-light shortcut")
    (light=samples,metadata=metadata)
end

function radiation_at_step(model::SpectralRayTracedPAR,t::Tree,p::Parameters,f::Forcing)
    par(p,"fruit_photosynthesis_amax")==0 || throw(ArgumentError(
        "Spectral fruit photosynthesis needs its own surface/response mapping; current coupling requires fruit_photosynthesis_amax=0"))
    scene=model.scene_provider(t,p)
    bands=model.band_provider(scene,t,p,f)
    ordered,total=_spectral_par_contract(bands)
    isapprox(total,f.ppfd;rtol=1.e-10,atol=1.e-10) || throw(ArgumentError(
        "explicit spectral band photon flux must sum to Forcing.ppfd; no automatic rescaling"))
    digest=bytes2hex(sha256(string(model.seed,":",f.time)))
    stepseed=Int(parse(UInt32,digest[1:8];base=16))
    result=raytrace_spectral_par(scene.mesh,ordered;seed=stepseed,maxiter=model.maxiter,pkill=model.pkill)
    Set(keys(scene.owner_ids))==Set(result.leaf_ids) || throw(ArgumentError(
        "scene owner map must match exactly the ray-traced leaf IDs"))
    samples=LeafLightSamples([scene.owner_ids[id] for id in result.leaf_ids],
                            result.leaf_area_m2,result.absorbed_ppfd)
    metadata=Dict{String,Any}("backend"=>"PlantRayTracer_spectral_PAR","time"=>string(f.time),
        "input"=>result.metadata,"scene"=>scene.metadata,"source_metadata"=>result.source_metadata,
        "band_budgets"=>result.band_budgets,"radiation_leaf_ids"=>result.leaf_ids,
        "bands"=>[(id=b.id,wavelength_min_nm=b.wavelength_min_nm,wavelength_max_nm=b.wavelength_max_nm,
                    provenance=b.provenance,input=b.result.metadata,optics=b.result.optics_metadata,
                    source_metadata=b.result.source_metadata,leaf_ids=b.result.leaf_ids,
                    leaf_area_m2=b.result.leaf_area_m2,absorbed_umol_s=b.result.absorbed_umol_s,
                    absorbed_ppfd=b.result.absorbed_ppfd) for b in result.bands],
        "leaf_samples"=>length(samples.owner_ids),
        "physiological_leaf_cohorts"=>length(unique(samples.owner_ids)),
        "gas_exchange_aggregation"=>"sum band photons per radiation leaf, evaluate each leaf, then sum by area",
        "photosynthetic_spectral_response"=>"existing PAR photon response; no additional action spectrum")
    (light=samples,metadata=metadata)
end

_radiation_serializable(x::NamedTuple)=Dict(String(k)=>_radiation_serializable(v) for (k,v) in pairs(x))
_radiation_serializable(x::AbstractDict)=Dict(string(k)=>_radiation_serializable(v) for (k,v) in x)
_radiation_serializable(x::Union{Tuple,AbstractVector})=[_radiation_serializable(v) for v in x]
_radiation_serializable(x::Symbol)=String(x)
_radiation_serializable(x)=x
