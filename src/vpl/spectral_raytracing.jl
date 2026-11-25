"""
An explicitly defined PAR wavelength interval and its illumination/materials.

`beams` are PARBeam entries whose horizontal_ppfd is the photon flux already
integrated over this band (μmol photons m⁻² s⁻¹), not a spectral density per nm.
No bandwidth multiplication, spectral shape, face, or optical average is inferred.
`optics` specifies every scene organ at this band. `provenance` identifies the
source/assumption used to represent the interval. Intervals must form a complete,
nonoverlapping partition of 400–700 nm when passed to raytrace_spectral_par.
"""
struct SpectralPARBand{O<:AbstractDict}
    id::Symbol
    wavelength_min_nm::Float64
    wavelength_max_nm::Float64
    beams::Tuple{Vararg{PARBeam}}
    optics::O
    provenance::String
    function SpectralPARBand(;id::Symbol,wavelength_min_nm::Real,wavelength_max_nm::Real,
                             beams,optics::AbstractDict,provenance::AbstractString)
        lo=Float64(wavelength_min_nm);hi=Float64(wavelength_max_nm)
        all(isfinite,(lo,hi)) && 400<=lo<hi<=700 || throw(ArgumentError(
            "spectral PAR bands require finite 400 ≤ lower < upper ≤ 700 nm"))
        !isempty(beams) && all(b->b isa PARBeam,beams) || throw(ArgumentError(
            "each band requires explicit PARBeam entries, including a zero-flux beam for darkness"))
        isempty(strip(provenance)) && throw(ArgumentError("band source/assumption provenance is required"))
        copied=copy(optics)
        new{typeof(copied)}(id,lo,hi,Tuple(beams),copied,String(provenance))
    end
end

function _spectral_par_contract(bands)
    !isempty(bands) && all(b->b isa SpectralPARBand,bands) || throw(ArgumentError(
        "provide explicit SpectralPARBand entries covering 400–700 nm"))
    length(unique(b.id for b in bands))==length(bands) || throw(ArgumentError("spectral band IDs must be unique"))
    ordered=sort(collect(bands);by=b->(b.wavelength_min_nm,b.wavelength_max_nm,String(b.id)))
    first(ordered).wavelength_min_nm==400. && last(ordered).wavelength_max_nm==700. ||
        throw(ArgumentError("bands must cover the complete PAR interval 400–700 nm; no missing spectrum is inferred"))
    all(ordered[i].wavelength_max_nm==ordered[i+1].wavelength_min_nm for i in 1:length(ordered)-1) ||
        throw(ArgumentError("spectral bands must be contiguous and nonoverlapping"))
    total=sum(b.horizontal_ppfd for band in ordered for b in band.beams)
    isfinite(total) || throw(ArgumentError("summed spectral photon flux is nonfinite"))
    ordered,total
end

function _spectral_band_seed(seed,band)
    digest=bytes2hex(sha256(repr((seed,band.id,band.wavelength_min_nm,band.wavelength_max_nm))))
    Int(parse(UInt32,digest[1:8];base=16))
end

"""
    raytrace_spectral_par(mesh, bands; seed, maxiter, pkill)

Trace every explicit wavelength band with actual rays via raytrace_par. Each
band retains independent organ optics, directions, photon flux and source/organ
budgets. Leaf rates are summed only after tracing each band; reflectance and
transmittance are never averaged. Band-integrated rates remain in μmol photons/s.

Band seeds depend on explicit ID/bounds, not input order. The returned `bands`
contain the full raytrace_par result, including optical metadata and per-source
organ absorption. `emitted_minus_estimated_absorbed_umol_s` is a budget diagnostic,
not an exact escaped-ray count under Russian roulette. Independent seed/ray-count
convergence is still required. This is a numerical spectral interface, not a
citrus calibration or a new photosynthetic action spectrum.
"""
function raytrace_spectral_par(mesh::PlantGeomPrimitives.Mesh,bands::Union{AbstractVector,Tuple};
                              seed::Integer,maxiter::Integer,pkill::Real,parallel_bands::Bool=false)
    ordered,total=_spectral_par_contract(bands)
    results=Vector{NamedTuple}(undef,length(ordered));sources=NamedTuple[];budgets=NamedTuple[]
    function trace_band(index)
        band=ordered[index]
        result=raytrace_par(mesh,band.beams,band.optics;seed=_spectral_band_seed(seed,band),
                           maxiter=maxiter,pkill=pkill)
        results[index]=(id=band.id,wavelength_min_nm=band.wavelength_min_nm,
                       wavelength_max_nm=band.wavelength_max_nm,provenance=band.provenance,result=result)
    end
    if parallel_bands && Threads.nthreads()>1
        # Band objects own their materials and RNG. Keep the same sorted
        # reduction order so scheduling does not change the scenario forcing.
        Threads.@threads for index in eachindex(ordered)
            trace_band(index)
        end
    else
        foreach(trace_band,eachindex(ordered))
    end
    for (band,traced) in zip(ordered,results)
        result=traced.result
        emitted=sum(s.emitted_umol_s for s in result.source_metadata)
        absorbed=sum(values(result.organ_absorbed_umol_s))
        push!(budgets,(band_id=band.id,emitted_umol_s=emitted,absorbed_umol_s=absorbed,
                       emitted_minus_estimated_absorbed_umol_s=emitted-absorbed,
                       organ_absorbed_umol_s=result.organ_absorbed_umol_s))
        for s in result.source_metadata
            push!(sources,merge((band_id=band.id,wavelength_min_nm=band.wavelength_min_nm,
                                 wavelength_max_nm=band.wavelength_max_nm),s))
        end
    end
    reference=first(results).result
    ids=reference.leaf_ids;areas=reference.leaf_area_m2
    organ_keys=keys(reference.organ_absorbed_umol_s)
    all(b.result.leaf_ids==ids && b.result.leaf_area_m2==areas &&
        Set(keys(b.result.organ_absorbed_umol_s))==Set(organ_keys) for b in results) ||
        error("spectral tracing returned inconsistent geometry identities across bands")
    organ_absorbed=Dict(k=>sum(b.result.organ_absorbed_umol_s[k] for b in results) for k in organ_keys)
    leaf_absorbed=[organ_absorbed[(:leaf,id)] for id in ids]
    emitted=sum(b.emitted_umol_s for b in budgets)
    absorbed=sum(values(organ_absorbed))
    all(isfinite,values(organ_absorbed)) && isfinite(emitted) && isfinite(absorbed) ||
        error("summed spectral photon budget is nonfinite")
    io=IOBuffer();println(io,"explicit-spectral-par-v1",repr((seed,maxiter,pkill)))
    for b in results
        println(io,repr((b.id,b.wavelength_min_nm,b.wavelength_max_nm,b.provenance,b.result.metadata.input_sha256)))
    end
    (leaf_ids=copy(ids),leaf_area_m2=copy(areas),absorbed_umol_s=leaf_absorbed,
     absorbed_ppfd=leaf_absorbed./areas,organ_absorbed_umol_s=organ_absorbed,
     bands=results,band_budgets=budgets,source_metadata=sources,
     metadata=(engine="PlantRayTracer",engine_version=string(Base.pkgversion(PlantRayTracer)),
               julia_version=string(VERSION),seed=seed,maxiter=maxiter,pkill=Float64(pkill),
               incident_horizontal_ppfd=total,wavelength_coverage_nm=(400.,700.),
               band_count=length(results),band_flux_convention="photon flux integrated within each band; not per nm",
               aggregation="trace each band separately, then sum photon absorption per organ",
               emitted_umol_s=emitted,absorbed_umol_s=absorbed,
               emitted_minus_estimated_absorbed_umol_s=emitted-absorbed,
               photon_rate_units="umol photons/s",ppfd_units="umol photons/m2/s",
               input_sha256=bytes2hex(sha256(take!(io))),
               implementation_sha256=bytes2hex(sha256(read(@__FILE__)))))
end
