import PlantRayTracer

"""
An explicitly supplied downward PAR beam or diffuse-sky quadrature patch.

`direction` is the ray travel vector, normalized on construction; its z component
must be negative. `horizontal_ppfd` is this beam/patch's contribution on an
unobstructed horizontal plane, in μmol photons m⁻² s⁻¹. A diffuse sky must be
provided as explicit patches: no sun position, sky distribution, or direct/diffuse
partition is inferred. `nrays` is a numerical sampling count, not photon count.
"""
struct PARBeam
    kind::Symbol
    direction::NTuple{3,Float64}
    horizontal_ppfd::Float64
    nrays::Int
    function PARBeam(;kind::Symbol,direction,horizontal_ppfd::Real,nrays::Integer)
        kind in (:direct,:diffuse) || throw(ArgumentError("PAR kind must be :direct or :diffuse"))
        length(direction)==3 || throw(ArgumentError("ray direction must have three components"))
        d=Tuple(Float64(x) for x in direction)
        all(isfinite,d) && norm(collect(d))>0 || throw(ArgumentError("ray direction must be finite and nonzero"))
        u=Tuple(x/norm(collect(d)) for x in d)
        u[3]<0 || throw(ArgumentError("sky PAR rays must travel downward (direction z < 0)"))
        q=Float64(horizontal_ppfd)
        isfinite(q) && q>=0 || throw(ArgumentError("horizontal PPFD must be finite and nonnegative"))
        nrays>0 || throw(ArgumentError("nrays must be positive"))
        new(kind,u,q,Int(nrays))
    end
end

"""
Explicit, single PAR-band surface optical properties. No citrus defaults exist.

The currently supported `scattering=:lambertian` must be supplied explicitly. It
uses diffuse reflection AND diffuse transmission, with the same coefficients on
both faces. Zero reflectance and transmittance uses a black material. Coefficients
and the scattering law require a source or an explicitly approved scenario.
"""
struct PAROptics
    reflectance::Float64
    transmittance::Float64
    scattering::Symbol
    function PAROptics(;reflectance::Real,transmittance::Real,scattering::Symbol)
        r=Float64(reflectance);t=Float64(transmittance)
        all(isfinite,(r,t)) && 0<=r<=1 && 0<=t<=1 && r+t<=1 ||
            throw(ArgumentError("optics require 0 ≤ reflectance, transmittance and their sum ≤ 1"))
        scattering==:lambertian || throw(ArgumentError("only explicit :lambertian scattering is implemented"))
        new(r,t,scattering)
    end
end

function _par_mesh_contract(mesh, optics)
    G=PlantGeomPrimitives
    nv=G.nvertices(mesh);nt=G.ntriangles(mesh)
    nv>0 && nv==3nt || throw(ArgumentError("PAR scene must contain complete triangles"))
    all(v->all(isfinite,v),G.vertices(mesh)) || throw(ArgumentError("scene coordinates must be finite metres"))
    props=G.properties(mesh)
    for name in (:organ_kind,:organ_id,:cohort_count)
        haskey(props,name) && length(props[name])==nt ||
            throw(ArgumentError("scene needs one $name per triangle"))
    end
    all(==(1),props[:cohort_count]) || throw(ArgumentError(
        "ray tracing requires explicit individual geometry with cohort_count == 1; cohort meshes cannot be replicated implicitly"))
    all(x->x isa Symbol,props[:organ_kind]) || throw(ArgumentError("organ_kind values must be Symbols"))
    all(x->x isa Integer && x>0,props[:organ_id]) || throw(ArgumentError("organ_id values must be positive integers"))
    organ_keys=[(props[:organ_kind][i],Int(props[:organ_id][i])) for i in 1:nt]
    organ_keys_unique=sort(unique(organ_keys);by=x->(String(x[1]),x[2]))
    Set(keys(optics))==Set(organ_keys_unique) || throw(ArgumentError(
        "optics must specify every (organ_kind, organ_id) in the scene, with no unmatched entries"))
    all(o->o isa PAROptics,values(optics)) || throw(ArgumentError("all optical entries must be PAROptics"))
    areas=G.areas(mesh)
    all(a->isfinite(a) && a>0,areas) || throw(ArgumentError("degenerate/nonfinite triangles are not allowed"))
    organ_area=Dict(k=>0.0 for k in organ_keys_unique)
    for i in 1:nt
        organ_area[organ_keys[i]]+=areas[i]
    end
    organ_keys,organ_keys_unique,organ_area
end

# Project every scene vertex back along the beam to a horizontal emission plane.
# This covers finite scenes at oblique incidence without periodic scene clones.
function _par_emitter(mesh, beam::PARBeam)
    G=PlantGeomPrimitives
    verts=G.vertices(mesh);d=beam.direction
    lo=ntuple(i->minimum(v[i] for v in verts),3)
    hi=ntuple(i->maximum(v[i] for v in verts),3)
    z=hi[3]+sqrt(eps(Float64))*max(maximum(hi[i]-lo[i] for i in 1:3),1.0)
    px=[v[1]+d[1]/d[3]*(z-v[3]) for v in verts]
    py=[v[2]+d[2]/d[3]*(z-v[3]) for v in verts]
    x0,x1=extrema(px);y0,y1=extrema(py)
    a=(x1-x0)*(y1-y0)
    isfinite(a) || throw(ArgumentError("beam projection is nonfinite; check direction and scene scale"))
    # A scene with zero projected width has zero interception for this beam.
    a==0 && return nothing,0.0,(x0=x0,x1=x1,y0=y0,y1=y1,z=z)
    plane=G.Mesh([G.Vec(x0,y0,z),G.Vec(x1,y0,z),G.Vec(x1,y1,z),
                  G.Vec(x0,y0,z),G.Vec(x1,y1,z),G.Vec(x0,y1,z)])
    plane,a,(x0=x0,x1=x1,y0=y0,y1=y1,z=z)
end

function _par_input_hash(mesh,beams,optics,seed,maxiter,pkill)
    io=IOBuffer()
    print(io,"explicit-par-v1\n",repr((seed,maxiter,pkill)),"\n")
    for v in PlantGeomPrimitives.vertices(mesh);println(io,repr(Tuple(v)));end
    props=PlantGeomPrimitives.properties(mesh)
    for name in (:organ_kind,:organ_id,:cohort_count);println(io,name,"=",repr(props[name]));end
    for key in sort(collect(keys(optics));by=x->(String(x[1]),x[2]))
        o=optics[key];println(io,repr((key,o.reflectance,o.transmittance,o.scattering)))
    end
    for b in beams;println(io,repr((b.kind,b.direction,b.horizontal_ppfd,b.nrays)));end
    bytes2hex(sha256(take!(io)))
end

"""
    raytrace_par(mesh, beams, optics; seed, maxiter=16, pkill=0.2)

Trace PAR on explicit individual triangle surfaces in metres. `mesh` needs
`:organ_kind`, `:organ_id`, and `:cohort_count == 1` per triangle; `optics` maps
every `(kind,id)` to PAROptics. Leaves must be a single tessellation of each
lamina, not two duplicated coincident faces or a closed solid. Summed triangle
area is their one-sided area; absorption from either face is divided by it.

Returns leaf IDs, one-sided areas, absorbed photon rates (μmol s⁻¹), and absorbed
PPFD (μmol m⁻² s⁻¹), plus all-organ absorption and numerical provenance. No cohort
area weighting, radiation partition, optical coefficients, or leaf placement is
inferred. An explicit zero-flux beam is required for darkness.

Sources are traced separately and summed. This avoids PlantRayTracer 1.0.1's
multi-source boundary-index routing and retains source-resolved photon budgets.
Finite scenes are not cloned. Russian roulette after `maxiter` intersections is
unbiased in expectation; emitted minus estimated absorption is NOT an exact
escaped-photon counter. Sampling uncertainty requires independent seeds/ray-count
convergence, and synthetic tests do not constitute biological validation.
"""
function raytrace_par(mesh::PlantGeomPrimitives.Mesh,beams::Union{AbstractVector,Tuple},
                      optics::AbstractDict;seed::Integer,maxiter::Integer=16,pkill::Real=0.2)
    isempty(beams) && throw(ArgumentError("provide explicit PAR beams (a zero-flux beam for darkness)"))
    all(b->b isa PARBeam,beams) || throw(ArgumentError("every beam must be an explicit PARBeam"))
    maxiter>=1 || throw(ArgumentError("maxiter must be at least one"))
    isfinite(pkill) && 0<pkill<1 || throw(ArgumentError("Russian-roulette pkill must lie strictly between 0 and 1"))
    organ_keys,unique_keys,organ_area=_par_mesh_contract(mesh,optics)
    G=PlantGeomPrimitives;R=PlantRayTracer
    # Fresh geometry and materials: neither caller geometry nor material state is mutated.
    scene=G.Mesh([G.Vec(Float64(v[1]),Float64(v[2]),Float64(v[3])) for v in G.vertices(mesh)])
    mats=Dict{Tuple{Symbol,Int},R.Material}()
    for k in unique_keys
        o=optics[k]
        mats[k]=o.reflectance+o.transmittance==0 ? R.Black(1) :
            R.Lambertian(ρ=o.reflectance,τ=o.transmittance)
    end
    G.add_property!(scene,:materials,R.Material[mats[k] for k in organ_keys])
    absorbed=Dict(k=>0.0 for k in unique_keys)
    sources=NamedTuple[]
    sampler=Random.Xoshiro(seed)
    settings=R.RTSettings(verbose=false,parallel=false,nx=0,ny=0,nz=0,
                          sampler=sampler,maxiter=Int(maxiter),pkill=Float64(pkill))
    # Build once for all beams. In 1.0.1 AvgSplit returns Inf (not the expected 0)
    # for unsplittable packets, producing incorrect boxes and deep dense-index
    # trees. SAH handles these packets correctly. Bound the tree depth because
    # this implementation stores nodes by implicit complete-binary-tree indices.
    acc=R.accelerate(scene;settings=settings,acceleration=R.BVH,rule=R.SAH{3}(4,16))
    for (i,beam) in enumerate(beams)
        plane,emitter_area,bounds=_par_emitter(scene,beam)
        emitted=emitter_area*beam.horizontal_ppfd
        isfinite(emitted) || throw(ArgumentError("emitted photon rate overflows; check PPFD and geometry units"))
        source_absorbed=Dict(k=>0.0 for k in unique_keys)
        ray_counts=(0,0)
        if emitted>0
            source=R.Source(R.AreaSource(plane),R.FixedSource(G.Vec(beam.direction...)),
                            emitted/beam.nrays,beam.nrays)
            rt=R.RayTracer(acc,(source,);settings=settings)
            ray_counts=R.trace!(rt)
            for k in unique_keys
                value=only(R.power(mats[k]))
                isfinite(value) && value>=0 || error("ray tracer returned nonfinite or negative absorbed photon power")
                source_absorbed[k]=value
                absorbed[k]+=value
            end
        end
        push!(sources,(index=i,kind=beam.kind,direction=beam.direction,
                       horizontal_ppfd=beam.horizontal_ppfd,nrays=beam.nrays,
                       emitter_area_m2=emitter_area,emitter_bounds_m=bounds,
                       emitted_umol_s=emitted,absorbed_umol_s=sum(values(source_absorbed)),
                       organ_absorbed_umol_s=source_absorbed,traced_ray_counts=ray_counts))
    end
    leaf_ids=sort([k[2] for k in unique_keys if k[1]==:leaf])
    leaf_area=[organ_area[(:leaf,id)] for id in leaf_ids]
    leaf_absorbed=[absorbed[(:leaf,id)] for id in leaf_ids]
    (leaf_ids=leaf_ids,leaf_area_m2=leaf_area,absorbed_umol_s=leaf_absorbed,
     absorbed_ppfd=leaf_absorbed./leaf_area,organ_absorbed_umol_s=absorbed,
     source_metadata=sources,
     optics_metadata=[(organ_kind=k[1],organ_id=k[2],reflectance=optics[k].reflectance,
                       transmittance=optics[k].transmittance,scattering=optics[k].scattering)
                      for k in unique_keys],
     metadata=(engine="PlantRayTracer",engine_version=string(Base.pkgversion(R)),
               julia_version=string(VERSION),seed=seed,maxiter=maxiter,pkill=Float64(pkill),
               parallel=false,grid_clones=(0,0,0),acceleration="BVH SAH{3}(4,16)",
               incident_horizontal_ppfd=sum(b.horizontal_ppfd for b in beams),
               geometry_units="m",photon_rate_units="umol photons/s",
               ppfd_units="umol photons/m2/s",leaf_area_convention="single lamina, one-sided",
               input_sha256=_par_input_hash(mesh,beams,optics,seed,maxiter,pkill),
               implementation_sha256=bytes2hex(sha256(read(@__FILE__)))))
end
