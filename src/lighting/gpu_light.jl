module CitrusGPULight

using SHA
import PlantGeomPrimitives as G

export resolve_light_backend

const KERNEL_PATH = joinpath(@__DIR__, "gpu_trace_kernel.jl")
const PROJECT_ROOT = normpath(joinpath(@__DIR__, "../.."))

struct GPUTracer{Backend,Kernel}
    name::String
    backend::Backend
    kernel::Kernel
    implementation_sha256::String
    workgroup_size::Int
    cached_mesh::Ref{Any}
    cached_scene::Ref{Any}
end

# Keep the optional GPU environment behind the pinned crop project on LOAD_PATH.
# Loading CPU runs and asking for help do not require GPU packages or a device.
function gpu_environment(name="metal")
    directory = get(ENV, "CITRUS_GPU_PROJECT", "")
    origin = "CITRUS_GPU_PROJECT"
    if isempty(directory)
        directory = joinpath(PROJECT_ROOT, "tools", "gpu", name)
        isdir(directory) || return nothing
        origin = "Bundled $name GPU project"
    end
    project = abspath(directory)
    isfile(joinpath(project, "Project.toml")) || error("$origin must name a Julia project directory")
    isfile(joinpath(project, "Manifest.toml")) || error("$origin is not instantiated; instantiate it to create its Manifest.toml")
    # Load the optional project before Julia's implicit user-wide environment.
    project in LOAD_PATH || insert!(LOAD_PATH, min(2, length(LOAD_PATH) + 1), project)
    project
end

function supported_platform(name)
    name == "metal" && return Sys.isapple() && Sys.ARCH == :aarch64
    Sys.islinux() || Sys.iswindows()
end

function configure_gpu(name, project, workgroup_size=64)
    package_name = name == "metal" ? :Metal : :CUDA
    package = Base.require(@__MODULE__, package_name)
    Base.invokelatest(package.functional) || error("$package_name cannot initialize a compatible GPU")
    isdefined(@__MODULE__, :CitrusGPUTraceKernel) || include(joinpath(@__DIR__, "gpu_trace_kernel.jl"))
    Base.invokelatest(probe_gpu, name, package, project, workgroup_size)
end

function probe_gpu(name, package, project, workgroup_size=64)
    kernel = CitrusGPUTraceKernel
    # Probe the production geometry upload, trace, synchronization and readback
    # with a black square under a perpendicular, perfectly covering beam.
    host = Float32[0]
    array = name == "metal" ? package.MtlArray(host) : package.CuArray(host)
    backend = kernel.KernelAbstractions.get_backend(array)
    vertices = [(0.,0.,0.), (1.,0.,0.), (1.,1.,0.), (0.,0.,0.), (1.,1.,0.), (0.,1.,0.)]
    geometry = kernel.prepare_geometry(backend, vertices, [1,1])
    # Exercise a full requested workgroup and give each probe ray exact binary power.
    probe_ray_count = max(32, nextpow(2, workgroup_size))
    sources = [(origin=(0.,0.,1.), edge_u=(1.,0.,0.), edge_v=(0.,1.,0.),
        direction=(0.,0.,-1.), nrays=probe_ray_count, emitted_umol_s=1., band_index=1)]
    probe = kernel.trace_sources(backend, geometry, sources;
        reflectance=zeros(Float32,1,1), transmittance=zeros(Float32,1,1), seed=1, maxiter=16, pkill=.2, workgroup_size)
    isapprox(only(probe.absorbed_by_source), 1.; atol=1e-6, rtol=0) &&
        first(only(probe.traced_ray_counts)) == probe_ray_count || error("$name failed the production ray tracing probe")
    kernel_digest = bytes2hex(sha256(read(KERNEL_PATH)))
    implementation_digest = bytes2hex(sha256(vcat(read(@__FILE__), read(KERNEL_PATH))))
    tracer = GPUTracer(name, backend, kernel, implementation_digest, workgroup_size, Ref{Any}(nothing), Ref{Any}(nothing))
    device = package.device()
    device_name = name == "metal" ? String(device.name) : sprint(show, device)
    information = Dict{String,Any}(
        "light_backend_selected" => name,
        "light_gpu_workgroup_size" => workgroup_size,
        "light_backend_package" => string(nameof(package)),
        "light_backend_package_version" => string(Base.pkgversion(package)),
        "light_kernel_abstractions_version" => string(Base.pkgversion(kernel.KernelAbstractions)),
        "light_backend_device" => device_name,
        "light_backend_probe" => "production black-tile kernel passed",
        "light_backend_precision" => "Float32 device transport; Float64 host flux and crop solver",
        "light_backend_rng" => kernel.RNG_NAME,
        "light_kernel_sha256" => kernel_digest,
        "light_gpu_implementation_sha256" => implementation_digest)
    if !isnothing(project)
        information["light_gpu_project_sha256"] = bytes2hex(sha256(read(joinpath(project,"Project.toml"))))
        information["light_gpu_manifest_sha256"] = bytes2hex(sha256(read(joinpath(project,"Manifest.toml"))))
    end
    tracer, information
end

function resolve_light_backend(requested::AbstractString="auto"; gpu_workgroup_size=64)
    gpu_workgroup_size isa Integer && !(gpu_workgroup_size isa Bool) && 1 <= gpu_workgroup_size <= 1024 ||
        throw(ArgumentError("--gpu-workgroup-size must be an integer in 1:1024; the device may impose a lower limit"))
    gpu_workgroup_size = Int(gpu_workgroup_size)
    requested in ("cpu","metal","cuda","auto") || error("--light-backend must be cpu, metal, cuda, or auto")
    cpu = Dict{String,Any}("light_backend_requested"=>requested, "light_backend_selected"=>"cpu",
        "light_backend_precision"=>"Float64", "light_backend_rng"=>"Random.Xoshiro (PlantRayTracer)",
        "light_gpu_workgroup_size"=>0)
    requested == "cpu" && return nothing, cpu
    candidate = requested == "auto" ? (Sys.isapple() ? "metal" : "cuda") : requested
    try
        supported_platform(candidate) || error("$candidate does not support $(Sys.KERNEL)/$(Sys.ARCH)")
        project = gpu_environment(candidate)
        tracer, information = configure_gpu(candidate, project, gpu_workgroup_size)
        information["light_backend_requested"] = requested
        return tracer, information
    catch exception
        exception isa InterruptException && rethrow()
        if requested != "auto"
            println(stderr, "Requested light backend $candidate could not start.")
            rethrow()
        end
        reason = Base.invokelatest(sprint, showerror, exception)
        diagnostic = join(Iterators.take(filter(!isempty, strip.(split(reason, '\n'))), 3), " ")
        cpu["light_backend_fallback_reason"] = "$candidate: $(first(diagnostic, min(length(diagnostic), 800)))"
        return nothing, cpu
    end
end

function prepare_scene(tracer, C, mesh, optics)
    # The crop runner supplies one immutable mesh for every hour of a day.
    # Replace the cache as soon as the runner supplies its next mesh object.
    if tracer.cached_mesh[] === mesh
        return tracer.cached_scene[]
    end
    triangle_keys, organ_keys, areas = C._par_mesh_contract(mesh, optics)
    index_by_organ = Dict(key=>index for (index,key) in pairs(organ_keys))
    geometry = tracer.kernel.prepare_geometry(tracer.backend, G.vertices(mesh), [index_by_organ[key] for key in triangle_keys])
    leaf_indices = findall(key->key[1] == :leaf, organ_keys)
    leaf_ids = [organ_keys[index][2] for index in leaf_indices]
    leaf_area = [areas[organ_keys[index]] for index in leaf_indices]
    geometry_hash = C._par_input_hash(mesh, (), optics, 0, 0, 0.)
    scene = (; geometry, organ_keys, leaf_indices, leaf_ids, leaf_area, geometry_hash,
        emitters=Dict{NTuple{3,Float64},Tuple{Float64,NamedTuple}}())
    tracer.cached_mesh[] = mesh
    tracer.cached_scene[] = scene
    scene
end

function device_emitter_origin(bounds, direction)
    # VPL places its emitter just above the tallest vertex in Float64. That
    # margin can round to zero in Float32. Move the start upstream along the
    # same beam so it clears the packed geometry without changing coverage.
    device_z = Float64(nextfloat(Float32(bounds.z), 4))
    upstream = (device_z - bounds.z) / direction[3]
    (bounds.x0 + upstream * direction[1], bounds.y0 + upstream * direction[2], device_z)
end

function (tracer::GPUTracer)(C, mesh, bands; seed, maxiter, pkill, source_details=true)
    scene = prepare_scene(tracer, C, mesh, first(bands).optics)
    band_count = length(bands)
    reflectance = Matrix{Float32}(undef,length(scene.organ_keys),band_count)
    transmittance = similar(reflectance)
    per_band = Vector{Vector{NamedTuple}}(undef, band_count)
    packed_sources = NamedTuple[]
    for (band_index,band) in pairs(bands)
        length(band.optics) == length(scene.organ_keys) || error("optics must match every organ")
        for (organ_index,key) in pairs(scene.organ_keys)
            optical = band.optics[key]
            optical isa C.PAROptics || error("invalid optical material")
            reflectance[organ_index,band_index] = optical.reflectance
            transmittance[organ_index,band_index] = optical.transmittance
        end
        per_band[band_index] = NamedTuple[]
        for (index,beam) in pairs(band.beams)
            iszero(beam.horizontal_ppfd) && continue
            area,bounds = get!(scene.emitters, beam.direction) do
                _,a,b = C._par_emitter(mesh,beam)
                a,b
            end
            emitted = area * beam.horizontal_ppfd
            isfinite(emitted) || error("emitted photon rate is nonfinite")
            source_index = 0
            if emitted > 0
                push!(packed_sources, (origin=device_emitter_origin(bounds,beam.direction),
                    edge_u=(bounds.x1-bounds.x0,0.,0.), edge_v=(0.,bounds.y1-bounds.y0,0.),
                    direction=beam.direction, band_index=band_index,
                    nrays=beam.nrays, emitted_umol_s=emitted))
                source_index = length(packed_sources)
            end
            info = (index=index,kind=beam.kind,direction=beam.direction,horizontal_ppfd=beam.horizontal_ppfd,
                nrays=beam.nrays,emitter_area_m2=area,emitter_bounds_m=bounds,emitted_umol_s=emitted)
            push!(per_band[band_index], (; source_index, info))
        end
    end
    traced = isempty(packed_sources) ? nothing : tracer.kernel.trace_sources(tracer.backend, scene.geometry, packed_sources;
        reflectance,transmittance,seed,maxiter,pkill,workgroup_size=tracer.workgroup_size)
    map(eachindex(bands)) do band_index
        band = bands[band_index]
        values_by_organ = zeros(length(scene.organ_keys))
        sources = map(per_band[band_index]) do source
            index = source.source_index
            values = iszero(index) ? zeros(length(scene.organ_keys)) : view(traced.absorbed_by_source,:,index)
            all(value->isfinite(value) && value>=0, values) || error("invalid GPU photon absorption")
            values_by_organ .+= values
            absorption = (absorbed_umol_s=sum(values),traced_ray_counts=iszero(index) ? (0,0) : traced.traced_ray_counts[index])
            details = source_details ? (organ_absorbed_umol_s=Dict(zip(scene.organ_keys,values)),) : (;)
            merge(source.info,absorption,details)
        end
        absorbed = values_by_organ[scene.leaf_indices]
        band_hash = bytes2hex(sha256(repr((tracer.implementation_sha256,tracer.name,tracer.workgroup_size,scene.geometry_hash,
            band.id,band.wavelength_min_nm,band.wavelength_max_nm,band.beams,band.provenance,
            reflectance[:,band_index],transmittance[:,band_index],seed,maxiter,pkill))))
        result = (leaf_ids=scene.leaf_ids,leaf_area_m2=scene.leaf_area,absorbed_umol_s=absorbed,
            absorbed_ppfd=absorbed ./ scene.leaf_area,organ_absorbed_umol_s=Dict(zip(scene.organ_keys,values_by_organ)),
            source_metadata=sources,metadata=(input_sha256=band_hash,acceleration="CitrusFSPM GPU BVH",
                light_gpu_workgroup_size=tracer.workgroup_size))
        (id=band.id,wavelength_min_nm=band.wavelength_min_nm,wavelength_max_nm=band.wavelength_max_nm,
            provenance=band.provenance,result=result)
    end
end

end # module CitrusGPULight
