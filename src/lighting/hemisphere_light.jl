module HemisphereLight

using Dates, LinearAlgebra, Random, SHA
import PlantGeomPrimitives as G

export solar_position, hemisphere_patches, synthetic_daily_ppfd,
       trace_hour_hemisphere, trace_day_hemisphere, hour_light_hemisphere

const SOLAR_SOURCE = "https://www.gml.noaa.gov/grad/solcalc/solareqns.PDF"
const SKY_SOURCE = "https://virtualplantlab.com/stable/howto/SkyDomes/"

function finite_number(value, name; lower=-Inf, upper=Inf)
    value isa Real && !(value isa Bool) && isfinite(value) && lower <= value <= upper ||
        throw(ArgumentError("$name must be finite and in [$lower, $upper]"))
    Float64(value)
end

function positive_integer(value, name)
    value isa Integer && !(value isa Bool) && value > 0 ||
        throw(ArgumentError("$name must be a positive integer"))
    Int(value)
end

"""
    solar_position(date, local_hour; latitude_deg, longitude_deg, timezone_hours=9)

NOAA's fractional-year solar approximation, with the documented leap-year
denominator and east-positive longitude. `local_hour` is civil clock time in
[0,24); no daylight-saving inference is made. Coordinates are x=east, y=north,
z=up. The returned ray direction travels FROM the sun TOWARDS the plant.

The horizon is geometric (solar-centre elevation > 0), without atmospheric
refraction, terrain obstruction, twilight or a finite solar disc. This geometry
does not estimate irradiance from temperature, RH or location.
"""
function solar_position(date::Date, local_hour::Real;
        latitude_deg::Real, longitude_deg::Real, timezone_hours::Real=9)
    hour = finite_number(local_hour, "local_hour"; lower=0, upper=24)
    hour < 24 || throw(ArgumentError("use the next date for local_hour=24"))
    latitude = deg2rad(finite_number(latitude_deg, "latitude_deg"; lower=-90, upper=90))
    longitude = finite_number(longitude_deg, "longitude_deg"; lower=-180, upper=180)
    timezone = finite_number(timezone_hours, "timezone_hours"; lower=-14, upper=14)
    days_in_year = isleapyear(year(date)) ? 366 : 365
    fractional_year = 2pi / days_in_year * (dayofyear(date)-1+(hour-12)/24)
    gamma = fractional_year
    equation_of_time = 229.18*(0.000075 + 0.001868cos(gamma) - 0.032077sin(gamma) -
        0.014615cos(2gamma) - 0.040849sin(2gamma))
    declination = 0.006918 - 0.399912cos(gamma) + 0.070257sin(gamma) -
        0.006758cos(2gamma) + 0.000907sin(2gamma) - 0.002697cos(3gamma) + 0.00148sin(3gamma)
    solar_minutes = mod(60hour + equation_of_time + 4longitude - 60timezone, 1440)
    hour_angle = deg2rad(solar_minutes/4-180)
    # Cartesian components avoid the azimuth quadrant ambiguity of acos alone.
    east = -cos(declination)*sin(hour_angle)
    north = cos(latitude)*sin(declination)-sin(latitude)*cos(declination)*cos(hour_angle)
    up = sin(latitude)*sin(declination)+cos(latitude)*cos(declination)*cos(hour_angle)
    sun_direction = normalize([east,north,up])
    elevation = asind(clamp(sun_direction[3],-1,1))
    (date=string(date), local_hour=hour, latitude_deg=Float64(latitude_deg),
        longitude_deg=longitude, timezone_hours=timezone,
        elevation_deg=elevation, zenith_deg=90-elevation,
        azimuth_deg=mod(rad2deg(atan(east,north)),360),
        above_horizon=sun_direction[3]>0,
        sun_direction=Tuple(sun_direction), ray_direction=Tuple(-sun_direction),
        equation_of_time_minutes=equation_of_time, declination_rad=declination,
        method="NOAA fractional-year approximation; geometric horizon", source=SOLAR_SOURCE)
end

"""
    hemisphere_patches((zenith_rings, azimuth_sectors); sky_model)

Independent equal-solid-angle quadrature, using uniform bins in cos(zenith)
and azimuth. This is a VPL-compatible beam adapter, NOT an installed SkyDomes
package or a call to SkyDomes.equal_solid_angles (which uses different rings).
Every patch covers the same solid angle and has a strictly downward centre ray.

`horizontal_weight` integrates radiance*cos(zenith) exactly over the patch.
`:uniform_radiance` uses constant radiance; `:standard_overcast` uses the
Moon-Spencer shape 1+2*cos(zenith), also exposed by VPL's StandardSky. Both are
explicit environmental scenarios, not sky conditions inferred from RH.
"""
function hemisphere_patches(sky_patches::Tuple{Integer,Integer}; sky_model::Symbol)
    rings = positive_integer(sky_patches[1], "zenith rings")
    sectors = positive_integer(sky_patches[2], "azimuth sectors")
    sky_model in (:uniform_radiance,:standard_overcast) ||
        throw(ArgumentError("sky_model must be :uniform_radiance or :standard_overcast"))
    patches = NamedTuple[]
    delta_azimuth = 2pi/sectors
    # Zenith-to-horizon order is fixed, independent of thread scheduling.
    for ring in 1:rings, sector in 1:sectors
        upper_mu = 1-(ring-1)/rings
        lower_mu = 1-ring/rings
        centre_mu = (upper_mu+lower_mu)/2
        azimuth = (sector-0.5)*delta_azimuth
        horizontal_integral = (upper_mu^2-lower_mu^2)/2
        normalization = pi
        if sky_model == :standard_overcast
            horizontal_integral += 2*(upper_mu^3-lower_mu^3)/3
            normalization = 7pi/3
        end
        sine_zenith = sqrt(1-centre_mu^2)
        direction = (-sine_zenith*sin(azimuth),-sine_zenith*cos(azimuth),-centre_mu)
        push!(patches,(index=length(patches)+1, zenith_ring=ring, azimuth_sector=sector,
            direction=direction, solid_angle_sr=delta_azimuth*(upper_mu-lower_mu),
            horizontal_weight=delta_azimuth*horizontal_integral/normalization,
            cos_zenith_lower=lower_mu, cos_zenith_upper=upper_mu,
            azimuth_lower_rad=(sector-1)*delta_azimuth, azimuth_upper_rad=sector*delta_azimuth))
    end
    patches
end

"""
    synthetic_daily_ppfd(date; latitude_deg, longitude_deg, timezone_hours=9,
                         peak_horizontal_ppfd=1000)

Return 24 declared synthetic horizontal PPFD values at civil hours 0:23.
Positive solar elevation sets daylight. The sine of solar elevation supplies
the shape; the largest HOURLY sample is scaled to the specified peak. Thus the
peak is an hourly-sample convention, not a measured irradiance or continuous
solar-noon value. A polar-night day remains zero. No temperature/RH conversion,
cloud prediction, PAR/W conversion, or direct/diffuse partition is inferred.
"""
function synthetic_daily_ppfd(date::Date; latitude_deg::Real, longitude_deg::Real,
        timezone_hours::Real=9, peak_horizontal_ppfd::Real=1000)
    peak = finite_number(peak_horizontal_ppfd,"peak_horizontal_ppfd"; lower=0)
    shape = [max(0.,solar_position(date,h;latitude_deg,longitude_deg,timezone_hours).sun_direction[3])
        for h in 0:23]
    maximum(shape)>0 ? peak .* shape ./ maximum(shape) : zeros(24)
end

# Assign the requested TOTAL diffuse ray budget exactly, reserving one ray per
# patch and distributing the rest by horizontal weight with stable tie breaks.
function diffuse_ray_counts(patches, total_rays)
    total = positive_integer(total_rays,"diffuse_rays_per_band")
    total >= length(patches) || throw(ArgumentError("diffuse rays must be at least the number of sky patches"))
    remaining = total-length(patches)
    weights = [p.horizontal_weight for p in patches]
    ideal = remaining .* weights ./ sum(weights)
    extra = floor.(Int,ideal)
    order = sortperm(eachindex(extra);by=i->(-(ideal[i]-extra[i]),i))
    for i in order[1:remaining-sum(extra)]
        extra[i] += 1
    end
    extra .+ 1
end

function sky_beams(C,sun, horizontal_ppfd, diffuse_fraction, patches, direct_rays, diffuse_rays)
    total = finite_number(horizontal_ppfd,"horizontal_ppfd"; lower=0)
    fraction = finite_number(diffuse_fraction,"diffuse_fraction"; lower=0,upper=1)
    direct_count = positive_integer(direct_rays,"direct_rays_per_band")
    diffuse_counts = diffuse_ray_counts(patches,diffuse_rays)
    direct_flux = total*(1-fraction)
    diffuse_flux = total*fraction
    direct_flux>0 && !sun.above_horizon && throw(ArgumentError(
        "positive direct PPFD below the geometric solar horizon; correct the supplied forcing or explicitly choose a solar-positive synthetic profile"))
    beams = C.PARBeam[]
    if direct_flux>0
        push!(beams,C.PARBeam(kind=:direct,direction=sun.ray_direction,
            horizontal_ppfd=direct_flux,nrays=direct_count))
    end
    if diffuse_flux>0
        for (patch,ray_count) in zip(patches,diffuse_counts)
            push!(beams,C.PARBeam(kind=:diffuse,direction=patch.direction,
                horizontal_ppfd=diffuse_flux*patch.horizontal_weight,nrays=ray_count))
        end
    end
    # Explicit darkness keeps the spectral/mesh contract testable; the wrapper
    # below skips actual source tracing and BVH construction for zero flux.
    isempty(beams) && push!(beams,C.PARBeam(kind=:diffuse,direction=(0.,0.,-1.),horizontal_ppfd=0.,nrays=1))
    beams
end

function zero_band_result(C,mesh,band,seed,maxiter,pkill)
    _,organ_keys,areas = C._par_mesh_contract(mesh,band.optics)
    ids = sort([key[2] for key in organ_keys if key[1]==:leaf])
    (leaf_ids=ids,leaf_area_m2=[areas[(:leaf,id)] for id in ids],
        absorbed_umol_s=zeros(length(ids)),absorbed_ppfd=zeros(length(ids)),
        organ_absorbed_umol_s=Dict(key=>0. for key in organ_keys),source_metadata=NamedTuple[],
        metadata=(input_sha256=C._par_input_hash(mesh,band.beams,band.optics,seed,maxiter,pkill),))
end

# PlantRayTracer 1.0.1's BVH traversal always inspects its first TWO nodes. If
# SAH cannot split the root (a flat tile with identical triangle-box centres is
# a minimal example), the constructor initializes only node1. Reading node2
# then accesses uninitialized storage. The old project wrapper is preserved.
# Here the exact same VPL scene/sources/RNG are used, but a single-packet BVH is
# replaced by VPL's public Naive accelerator BEFORE any ray is traced. All
# normal multi-packet scenes retain the original BVH SAH{3}(4,16) path.
function trace_band_safely(C,mesh,band,seed,maxiter,pkill)
    R = C.PlantRayTracer
    triangle_keys,organ_keys,areas = C._par_mesh_contract(mesh,band.optics)
    scene = G.Mesh([G.Vec(Float64(v[1]),Float64(v[2]),Float64(v[3])) for v in G.vertices(mesh)])
    materials = Dict{Tuple{Symbol,Int},R.Material}()
    for key in organ_keys
        optical = band.optics[key]
        materials[key] = optical.reflectance+optical.transmittance==0 ? R.Black(1) :
            R.Lambertian(ρ=optical.reflectance,τ=optical.transmittance)
    end
    G.add_property!(scene,:materials,R.Material[materials[key] for key in triangle_keys])
    settings = R.RTSettings(verbose=false,parallel=false,nx=0,ny=0,nz=0,
        sampler=Random.Xoshiro(seed),maxiter=Int(maxiter),pkill=Float64(pkill))
    accelerated = R.accelerate(scene;settings,acceleration=R.BVH,rule=R.SAH{3}(4,16))
    unsplit_root = length(accelerated.acc.tris)==1
    if unsplit_root
        accelerated = R.accelerate(scene;settings,acceleration=R.Naive)
    end
    accelerator_name = unsplit_root ? "Naive (unsplit-root safety fallback)" : "BVH SAH{3}(4,16)"
    absorbed = Dict(key=>0. for key in organ_keys)
    sources = NamedTuple[]
    for (index,beam) in enumerate(band.beams)
        plane,emitter_area,bounds = C._par_emitter(scene,beam)
        emitted = emitter_area*beam.horizontal_ppfd
        isfinite(emitted) || throw(ArgumentError("emitted photon rate is nonfinite"))
        source_absorbed = Dict(key=>0. for key in organ_keys)
        ray_counts = (0,0)
        if emitted>0
            source = R.Source(R.AreaSource(plane),R.FixedSource(G.Vec(beam.direction...)),
                emitted/beam.nrays,beam.nrays)
            tracer = R.RayTracer(accelerated,(source,);settings)
            ray_counts = R.trace!(tracer)
            for key in organ_keys
                value = only(R.power(materials[key]))
                isfinite(value) && value>=0 || error("invalid VPL photon absorption")
                source_absorbed[key] = value
                absorbed[key] += value
            end
        end
        push!(sources,(index=index,kind=beam.kind,direction=beam.direction,horizontal_ppfd=beam.horizontal_ppfd,
            nrays=beam.nrays,emitter_area_m2=emitter_area,emitter_bounds_m=bounds,emitted_umol_s=emitted,
            absorbed_umol_s=sum(values(source_absorbed)),organ_absorbed_umol_s=source_absorbed,
            traced_ray_counts=ray_counts))
    end
    ids = sort([key[2] for key in organ_keys if key[1]==:leaf])
    leaf_area = [areas[(:leaf,id)] for id in ids]
    leaf_absorbed = [absorbed[(:leaf,id)] for id in ids]
    original_input_hash = C._par_input_hash(mesh,band.beams,band.optics,seed,maxiter,pkill)
    (leaf_ids=ids,leaf_area_m2=leaf_area,absorbed_umol_s=leaf_absorbed,
        absorbed_ppfd=leaf_absorbed./leaf_area,organ_absorbed_umol_s=absorbed,source_metadata=sources,
        metadata=(input_sha256=bytes2hex(sha256(original_input_hash*";"*accelerator_name)),
            original_wrapper_input_sha256=original_input_hash,acceleration=accelerator_name,
            unsplit_root_fallback=unsplit_root))
end

# Every band owns fresh VPL materials, an acceleration structure and Xoshiro RNG
# through this safe adapter. Workers only read the input mesh/optics. Results
# are stored by sorted band index and reduced afterwards in that same order.
function trace_bands(C,mesh,bands;seed,maxiter,pkill,parallel_bands,gpu_tracer=nothing,source_details=true,tree_scene=nothing)
    ordered,total = C._spectral_par_contract(bands)
    results = if !isnothing(tree_scene)
        # Optional module whole_tree_light: the same rays meet branches, fruit and the ground too.
        tree_scene(C,mesh,ordered;seed,maxiter,pkill,parallel_bands,gpu_tracer)
    elseif isnothing(gpu_tracer)
        trace_cpu_bands(C,mesh,ordered;seed,maxiter,pkill,parallel_bands)
    else
        gpu_tracer(C,mesh,ordered;seed,maxiter,pkill,source_details)
    end
    reference = first(results).result
    all(b.result.leaf_ids==reference.leaf_ids && b.result.leaf_area_m2==reference.leaf_area_m2 &&
        Set(keys(b.result.organ_absorbed_umol_s))==Set(keys(reference.organ_absorbed_umol_s)) for b in results) ||
        error("inconsistent organ identities across wavelength bands")
    organ_absorbed = Dict(key=>sum(b.result.organ_absorbed_umol_s[key] for b in results)
        for key in keys(reference.organ_absorbed_umol_s))
    leaf_absorbed = [organ_absorbed[(:leaf,id)] for id in reference.leaf_ids]
    budgets = [(band=string(b.id),input_sha256=b.result.metadata.input_sha256,
        emitted_umol_s=sum((s.emitted_umol_s for s in b.result.source_metadata);init=0.),
        absorbed_umol_s=sum(values(b.result.organ_absorbed_umol_s)),
        leaf_absorbed_umol_s=sum(b.result.absorbed_umol_s),
        requested_primary_rays=sum((s.nrays for s in b.result.source_metadata);init=0)) for b in results]
    (leaf_ids=copy(reference.leaf_ids),leaf_area_m2=copy(reference.leaf_area_m2),
        absorbed_ppfd=leaf_absorbed./reference.leaf_area_m2,absorbed_umol_s=leaf_absorbed,
        organ_absorbed_umol_s=organ_absorbed,bands=results,band_budgets=budgets,
        incident_horizontal_ppfd=total)
end

function trace_cpu_bands(C,mesh,ordered;seed,maxiter,pkill,parallel_bands)
    results = Vector{Any}(undef,length(ordered))
    function trace_index(index)
        band = ordered[index]
        band_seed = C._spectral_band_seed(seed,band)
        result = all(iszero(beam.horizontal_ppfd) for beam in band.beams) ?
            zero_band_result(C,mesh,band,band_seed,maxiter,pkill) :
            trace_band_safely(C,mesh,band,band_seed,maxiter,pkill)
        results[index] = (id=band.id,wavelength_min_nm=band.wavelength_min_nm,
            wavelength_max_nm=band.wavelength_max_nm,provenance=band.provenance,result=result)
    end
    if parallel_bands && Threads.nthreads()>1
        Threads.@threads for index in eachindex(ordered)
            trace_index(index)
        end
    else
        foreach(trace_index,eachindex(ordered))
    end
    results
end

"""
    trace_hour_hemisphere(C,mesh, optical_bands, date, hour; ...)

Trace real PlantRayTracer beams. Each `optical_bands` entry requires `id`,
`wavelength_min_nm`, `wavelength_max_nm`, `photon_fraction`, `optics` (an explicit
organ-key => PAROptics dictionary), and `provenance`. Photon fractions must sum
to one and bands must cover 400–700 nm. The caller supplies horizontal PPFD,
diffuse fraction and their provenance. Broadband W/m² is intentionally not
converted automatically. Both direct and diffuse use the declared spectrum.

Returned PPFD is absorbed photons divided by one-sided leaf area. Emission is
the sum over direction-specific finite-scene projected emitters. Emission minus
estimated absorption is a Monte Carlo diagnostic, NOT a counted escape flux
under Russian roulette. Positive diffuse-only twilight can be supplied, but
positive direct forcing below the horizon is rejected.
"""
function trace_hour_hemisphere(C,mesh::G.Mesh,optical_bands,date::Date,hour::Real;
        latitude_deg::Real,longitude_deg::Real,timezone_hours::Real=9,
        horizontal_ppfd::Real,diffuse_fraction::Real,forcing_provenance::AbstractString,
        sky_patches::Tuple{Integer,Integer}=(3,8),sky_model::Symbol=:uniform_radiance,
        direct_rays_per_band::Integer=2000,diffuse_rays_per_band::Integer=2000,
        seed::Integer=20261115,maxiter::Integer=16,pkill::Real=.2,parallel_bands::Bool=false,
        gpu_tracer=nothing,source_details::Bool=true,tree_scene=nothing)
    isempty(strip(forcing_provenance)) && throw(ArgumentError("forcing_provenance is required"))
    seed>=0 || throw(ArgumentError("seed must be nonnegative"))
    maxiter>=1 || throw(ArgumentError("maxiter must be positive"))
    0<finite_number(pkill,"pkill")<1 || throw(ArgumentError("pkill must lie in (0,1)"))
    sun = solar_position(date,hour;latitude_deg,longitude_deg,timezone_hours)
    patches = hemisphere_patches(sky_patches;sky_model)
    beams = sky_beams(C,sun,horizontal_ppfd,diffuse_fraction,patches,direct_rays_per_band,diffuse_rays_per_band)
    isempty(optical_bands) && throw(ArgumentError("explicit optical bands are required"))
    fractions = [finite_number(b.photon_fraction,"photon_fraction";lower=0,upper=1) for b in optical_bands]
    isapprox(sum(fractions),1.;atol=1e-12,rtol=0) || throw(ArgumentError("photon fractions must sum to one"))
    bands = [C.SpectralPARBand(id=Symbol(b.id),wavelength_min_nm=b.wavelength_min_nm,
        wavelength_max_nm=b.wavelength_max_nm,optics=b.optics,
        beams=[C.PARBeam(kind=beam.kind,direction=beam.direction,
            horizontal_ppfd=beam.horizontal_ppfd*fraction,nrays=beam.nrays) for beam in beams],
        provenance=string(b.provenance,"; ",forcing_provenance,"; hemisphere=",sky_model))
        for (b,fraction) in zip(optical_bands,fractions)]
    # A date/hour key separates each instantaneous sampling experiment. Band
    # seeds then use the inherited SHA-based ID/bounds rule, never thread IDs.
    time_key = repr(("hemisphere-hour-v1",seed,string(date),Float64(hour)))
    hour_seed = Int(parse(UInt32,bytes2hex(sha256(time_key))[1:8];base=16))
    traced = trace_bands(C,mesh,bands;seed=hour_seed,maxiter,pkill,parallel_bands,gpu_tracer,source_details,tree_scene)
    input_hash = bytes2hex(sha256(repr((time_key,latitude_deg,longitude_deg,timezone_hours,
        sky_patches,sky_model,forcing_provenance,[b.input_sha256 for b in traced.band_budgets]))))
    emitted = sum(b.emitted_umol_s for b in traced.band_budgets)
    absorbed = sum(values(traced.organ_absorbed_umol_s))
    engine = isnothing(gpu_tracer) ? "PlantRayTracer" : "CitrusFSPM GPU (" * gpu_tracer.name * ")"
    engine_version = isnothing(gpu_tracer) ? string(Base.pkgversion(C.PlantRayTracer)) : gpu_tracer.implementation_sha256
    metadata = (engine=engine,engine_version=engine_version,
        light_backend_selected=isnothing(gpu_tracer) ? "cpu" : gpu_tracer.name,
        julia_version=string(VERSION),adapter="independent hemisphere adapter; SkyDomes not installed",
        solar=sun,sky_model=string(sky_model),sky_patches=sky_patches,
        sky_patch_count=length(patches),horizontal_ppfd=Float64(horizontal_ppfd),
        diffuse_fraction=Float64(diffuse_fraction),forcing_provenance=String(forcing_provenance),
        spectrum="caller-supplied photon fractions shared by direct/diffuse",seed=seed,hour_seed=hour_seed,
        parallel_bands=parallel_bands && isnothing(gpu_tracer),threads=Threads.nthreads(),vendor_parallel=false,
        emitted_umol_s=emitted,absorbed_umol_s=absorbed,
        emitted_minus_estimated_absorbed_umol_s=emitted-absorbed,input_sha256=input_hash,
        implementation_sha256=bytes2hex(sha256(read(@__FILE__))),
        biological_validation=false,units="umol photons m-2 s-1; one-sided leaf area")
    merge(traced,(metadata=metadata,sky_patches=patches,beams=beams))
end

"""
    trace_day_hemisphere(C,g, optics, nrays, day, date; horizontal_ppfd_by_hour,
                         diffuse_fraction, forcing_provenance, ...)

Bridge to the existing paid-geometry object (`g.mesh`, `g.leaves`) and existing
source-optics case dictionary (`optics["bands"]`). This convenience bridge uses
the inherited equal-photon-per-band spectrum unless explicit `photon_fractions`
are supplied. It changes no optical coefficients. This bridge is leaf-only
unless `tree_scene` supplies the surfaces of the optional module whole_tree_light.

Return `(anchors, budgets)`: anchors[0:23] contain ACTUAL absorbed PPFD, without
legacy incident-light normalization or interpolation. The default solar samples
are at each hourly interval's start, matching the existing runner's convention.
`solar_sample_hour_by_hour` can explicitly select representative within-day
times for an interval-mean radiation source. The adapter does not infer whether
a source timestamp denotes an interval start, centre or end. `diffuse_fraction`
may be one value or 24 explicit values. `on_par_trace(hour, result)` optionally
consumes the band-resolved result for each nonempty canopy.
"""
function trace_day_hemisphere(C,g,optics,nrays::Integer,day::Integer,date::Date;
        latitude_deg::Real,longitude_deg::Real,timezone_hours::Real=9,
        horizontal_ppfd_by_hour,diffuse_fraction,forcing_provenance::AbstractString,
        solar_sample_hour_by_hour=collect(0.:23.),hours=0:23,
        sky_patches::Tuple{Integer,Integer}=(3,8),sky_model::Symbol=:uniform_radiance,
        diffuse_rays_per_band::Integer=nrays,photon_fractions=nothing,
        parallel_bands::Bool=false,seed::Integer=20261115,maxiter::Integer=16,pkill::Real=.2,
        gpu_tracer=nothing,on_trace_hour=nothing,on_par_trace=nothing,tree_scene=nothing)
    isempty(strip(forcing_provenance)) && throw(ArgumentError("forcing_provenance is required"))
    seed>=0 || throw(ArgumentError("seed must be nonnegative"))
    maxiter>=1 || throw(ArgumentError("maxiter must be positive"))
    0<finite_number(pkill,"pkill")<1 || throw(ArgumentError("pkill must lie in (0,1)"))
    length(horizontal_ppfd_by_hour)==24 || throw(ArgumentError("provide 24 PPFD values, indexed 1:24 for hours 0:23"))
    length(solar_sample_hour_by_hour)==24 || throw(ArgumentError("provide 24 explicit solar sample hours"))
    solar_samples = [finite_number(h,"solar sample hour";lower=0,upper=24) for h in solar_sample_hour_by_hour]
    all(<(24),solar_samples) || throw(ArgumentError("solar sample hours must be less than 24; date shifts are explicit"))
    fractions = diffuse_fraction isa Real ? fill(diffuse_fraction,24) : collect(diffuse_fraction)
    length(fractions)==24 || throw(ArgumentError("provide one or 24 diffuse fractions"))
    input_bands = optics["bands"]
    isempty(input_bands) && throw(ArgumentError("explicit optical bands are required"))
    weights = isnothing(photon_fractions) ? fill(1/length(input_bands),length(input_bands)) : collect(photon_fractions)
    length(weights)==length(input_bands) || throw(ArgumentError("one photon fraction per optical band is required"))
    weights = [finite_number(w,"photon_fraction";lower=0,upper=1) for w in weights]
    isapprox(sum(weights),1.;atol=1e-12,rtol=0) || throw(ArgumentError("photon fractions must sum to one"))
    spectrum_note = isnothing(photon_fractions) ? "inherited synthetic equal photons per optical band" : "caller-supplied spectral photon fractions"
    # Construct immutable coefficients before the leaf loop, so malformed
    # optics are rejected even while the initial canopy has no optical leaves.
    optical_materials = [C.PAROptics(reflectance=b["reflectance"],transmittance=b["transmittance"],
        scattering=:lambertian) for b in input_bands]
    optical_bands = [(id=Symbol(b["id"]),wavelength_min_nm=b["lower_nm"],wavelength_max_nm=b["upper_nm"],
        photon_fraction=weight,optics=Dict((:leaf,l.id)=>material for l in g.leaves),
        provenance="existing source optical coefficients; "*spectrum_note)
        for (b,weight,material) in zip(input_bands,weights,optical_materials)]
    # Validate the same spectral partition even before leaves exist. An empty
    # canopy must not let malformed optical inputs pass unnoticed until growth.
    zero_beam = C.PARBeam(kind=:diffuse,direction=(0.,0.,-1.),horizontal_ppfd=0.,nrays=1)
    C._spectral_par_contract([C.SpectralPARBand(id=b.id,wavelength_min_nm=b.wavelength_min_nm,
        wavelength_max_nm=b.wavelength_max_nm,optics=b.optics,beams=[zero_beam],
        provenance=b.provenance) for b in optical_bands])
    anchors = Dict{Int,Dict{Int,Float64}}()
    budgets = NamedTuple[]
    for hour in hours
        isnothing(on_trace_hour) || on_trace_hour(hour)
        solar_hour = solar_samples[hour+1]
        incident = finite_number(horizontal_ppfd_by_hour[hour+1],"hourly PPFD";lower=0)
        fraction = finite_number(fractions[hour+1],"diffuse_fraction";lower=0,upper=1)
        if isnothing(g.mesh)
            # The leaf-only geometry builder represents an empty canopy as
            # nothing. Retain forcing/solar provenance but do not invent area.
            sun = solar_position(date,solar_hour;latitude_deg,longitude_deg,timezone_hours)
            patches = hemisphere_patches(sky_patches;sky_model)
            sky_beams(C,sun,incident,fraction,patches,nrays,diffuse_rays_per_band)
            isempty(g.leaves) || throw(ArgumentError("nonempty leaves require a mesh"))
            anchors[hour] = Dict{Int,Float64}()
            for b in optical_bands
                hash = bytes2hex(sha256(repr(("empty-hemisphere-canopy-v1",b,date,hour,solar_hour,incident,fraction,
                    latitude_deg,longitude_deg,timezone_hours,sky_patches,sky_model,seed,forcing_provenance))))
                push!(budgets,(day=day,date=string(date),hour=hour,solar_sample_hour=solar_hour,band=string(b.id),input_sha256=hash,
                    emitted_umol_s=0.,absorbed_umol_s=0.,leaf_absorbed_umol_s=0.,requested_primary_rays=0,
                    incident_horizontal_ppfd=incident,diffuse_fraction=fraction,solar_elevation_deg=sun.elevation_deg,
                    sky_model=string(sky_model),sky_patch_count=length(patches),forcing_provenance=String(forcing_provenance),
                    spectrum_provenance=spectrum_note,empty_canopy=true))
            end
            continue
        end
        result = trace_hour_hemisphere(C,g.mesh,optical_bands,date,solar_hour;latitude_deg,longitude_deg,timezone_hours,
            horizontal_ppfd=incident,diffuse_fraction=fraction,forcing_provenance,sky_patches,sky_model,
            direct_rays_per_band=nrays,diffuse_rays_per_band,parallel_bands,seed,maxiter,pkill,gpu_tracer,source_details=false,tree_scene)
        isnothing(on_par_trace) || on_par_trace(hour,result)
        anchors[hour] = Dict(id=>result.absorbed_ppfd[i] for (i,id) in enumerate(result.leaf_ids))
        for b in result.band_budgets
            push!(budgets,merge((day=day,date=string(date),hour=hour,solar_sample_hour=solar_hour),b,
                (incident_horizontal_ppfd=incident,diffuse_fraction=fraction,
                 solar_elevation_deg=result.metadata.solar.elevation_deg,sky_model=string(sky_model),
                 sky_patch_count=length(result.sky_patches),forcing_provenance=String(forcing_provenance),
                 spectrum_provenance=spectrum_note,empty_canopy=false)))
        end
    end
    anchors,budgets
end

"""Return a copy of the actual traced hourly leaf forcing, with strict ID checks."""
function hour_light_hemisphere(anchors,hour::Integer,ids)
    0<=hour<=23 || throw(ArgumentError("hour must be in 0:23"))
    Set(keys(anchors[hour]))==Set(ids) || throw(ArgumentError("traced and current leaf IDs differ"))
    Dict(id=>anchors[hour][id] for id in ids)
end

end # module HemisphereLight
