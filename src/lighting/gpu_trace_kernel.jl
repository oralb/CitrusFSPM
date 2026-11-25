module CitrusGPUTraceKernel

using KernelAbstractions
using LinearAlgebra

export prepare_geometry, trace_sources, trace_sources_reference, self_test, RNG_NAME

const RNG_NAME = "Philox4x32-10/source-ray-draw-v1"
const TRANSPORT_REFERENCE = "PlantRayTracer 1.0.1; Lambertian.jl, Black.jl, Triangle.jl, RayTracer.jl"

# Independently expressed Philox4x32-10 algorithm. Constants and known answers:
# https://github.com/DEShawResearch/random123/blob/main/tests/kat_vectors
@inline function philox(counter::NTuple{4,UInt32}, key::NTuple{2,UInt32})
    c0,c1,c2,c3 = counter
    k0,k1 = key
    for round in 1:10
        product0 = UInt64(0xd2511f53) * UInt64(c0)
        product1 = UInt64(0xcd9e8d57) * UInt64(c2)
        c0,c1,c2,c3 = UInt32(product1 >> 32) ⊻ c1 ⊻ k0,
            UInt32(product1 & 0xffffffff), UInt32(product0 >> 32) ⊻ c3 ⊻ k1,
            UInt32(product0 & 0xffffffff)
        k0 += UInt32(0x9e3779b9)
        k1 += UInt32(0xbb67ae85)
    end
    return (c0,c1,c2,c3)
end

@inline function uniform_draw(ray::UInt32, source::UInt32, draw::UInt32, seed::UInt64)
    values = philox((ray, source, draw >> 2, UInt32(0)),
        (UInt32(seed & 0xffffffff), UInt32(seed >> 32)))
    word = values[Int((draw & UInt32(3)) + UInt32(1))]
    return Float32(word >> 8) * Float32(0x1p-24)
end

struct PackedGeometry{T,O,B,L,P}
    triangle_count::Int
    organ_count::Int
    triangles::T
    organs::O
    bounds::B
    links::L
    order::P
    host_triangles::Matrix{Float32}
    host_organs::Vector{Int32}
    host_bounds::Matrix{Float32}
    host_links::Matrix{Int32}
    host_order::Vector{Int32}
end

function upload(backend, values)
    backend === nothing && return values
    device_values = KernelAbstractions.allocate(backend, eltype(values), size(values))
    copyto!(device_values, values)
    return device_values
end

"""Pack three vertices per triangle and dense positive organ indices; upload once per geometry.

A median BVH uses preorder escape links, requiring no per-ray stack. Float32
bounds enclose the Float32 reconstructed triangles, with one ULP outward padding.
`backend=nothing` builds a host-only fixture for `trace_sources_reference`.
"""
function prepare_geometry(backend, vertices, triangle_organ_indices)
    length(vertices) % 3 == 0 || throw(ArgumentError("Expected three vertices per triangle"))
    triangle_count = length(vertices) ÷ 3
    length(triangle_organ_indices) == triangle_count || throw(DimensionMismatch("Triangle organ count"))
    triangle_count > 0 || throw(ArgumentError("Geometry must contain at least one triangle"))
    triangle_count <= typemax(Int32) || throw(ArgumentError("Geometry exceeds Int32 indexing"))
    organs = Int32.(triangle_organ_indices)
    minimum(organs) > 0 || throw(ArgumentError("Organ indices must be positive"))
    organ_count = Int(maximum(organs))
    sort(unique(organs)) == collect(Int32(1):Int32(organ_count)) ||
        throw(ArgumentError("Organ indices must be dense 1:N"))
    triangles = Matrix{Float32}(undef, 18, triangle_count)
    triangle_bounds = Matrix{Float32}(undef, 6, triangle_count)
    centroids = Matrix{Float64}(undef, 3, triangle_count)
    for index in 1:triangle_count
        point = Float64.(collect(vertices[3index-2]))
        edge_u = Float64.(collect(vertices[3index-1])) - point
        edge_v = Float64.(collect(vertices[3index])) - point
        length(point) == 3 || throw(ArgumentError("Vertices require three coordinates"))
        all(isfinite, vcat(point,edge_u,edge_v)) || throw(ArgumentError("Nonfinite geometry"))
        normal = cross(edge_u,edge_v)
        norm(normal) > 0 || throw(ArgumentError("Degenerate triangle $index"))
        normal /= norm(normal)
        tangent_u = normalize(edge_u)
        tangent_v = normalize(cross(normal,edge_u))
        triangles[:,index] .= vcat(point,edge_u,edge_v,tangent_u,tangent_v,normal)
        all(isfinite,view(triangles,:,index)) || throw(ArgumentError("Geometry overflows Float32"))
        for coordinate in 1:3
            origin = triangles[coordinate,index]
            endpoint_u = origin + triangles[coordinate+3,index]
            endpoint_v = origin + triangles[coordinate+6,index]
            triangle_bounds[coordinate,index] = prevfloat(min(origin,endpoint_u,endpoint_v))
            triangle_bounds[coordinate+3,index] = nextfloat(max(origin,endpoint_u,endpoint_v))
            centroids[coordinate,index] = (Float64(origin)+endpoint_u+endpoint_v)/3
        end
    end
    bounds_rows = NTuple{6,Float32}[]
    links_rows = NTuple{3,Int32}[] # escape node, first triangle offset, triangle count
    order = Int32[]
    function build(indices)
        node = length(bounds_rows)+1
        push!(bounds_rows, ntuple(axis -> axis <= 3 ? minimum(triangle_bounds[axis,indices]) :
            maximum(triangle_bounds[axis,indices]), 6))
        push!(links_rows,(Int32(0),Int32(0),Int32(0)))
        if length(indices) <= 4
            first_triangle = length(order)+1
            append!(order,Int32.(indices))
            links_rows[node] = (Int32(node+1),Int32(first_triangle),Int32(length(indices)))
        else
            extents = [maximum(centroids[axis,indices])-minimum(centroids[axis,indices]) for axis in 1:3]
            axis = argmax(extents)
            sort!(indices; by=index -> (centroids[axis,index],index))
            midpoint = length(indices) ÷ 2
            build(indices[1:midpoint])
            build(indices[midpoint+1:end])
            links_rows[node] = (Int32(length(bounds_rows)+1),Int32(0),Int32(0))
        end
    end
    build(collect(1:triangle_count))
    bounds = reduce(hcat,collect.(bounds_rows))
    links = reduce(hcat,collect.(links_rows))
    # A one-node tree must retain matrix dimensions.
    bounds = reshape(bounds,6,:)
    links = reshape(links,3,:)
    packed = PackedGeometry(triangle_count,organ_count,upload(backend,triangles),upload(backend,organs),
        upload(backend,bounds),upload(backend,links),upload(backend,order),
        triangles,organs,bounds,links,order)
    backend === nothing || KernelAbstractions.synchronize(backend)
    return packed
end

@inline dot3(a,b) = a[1]*b[1]+a[2]*b[2]+a[3]*b[3]
@inline cross3(a,b) = (a[2]*b[3]-a[3]*b[2],a[3]*b[1]-a[1]*b[3],a[1]*b[2]-a[2]*b[1])
@inline sub3(a,b) = (a[1]-b[1],a[2]-b[2],a[3]-b[3])
@inline scale3(a,factor) = (a[1]*factor,a[2]*factor,a[3]*factor)
@inline add_scaled3(a,b,factor) = (a[1]+b[1]*factor,a[2]+b[2]*factor,a[3]+b[3]*factor)
@inline triple(matrix,first,column) = (matrix[first,column],matrix[first+1,column],matrix[first+2,column])
@inline function slab_hit(bounds,node,origin,direction,nearest)
    near = 0f0
    far = nearest
    for axis in 1:3
        lower = bounds[axis,node]
        upper = bounds[axis+3,node]
        if direction[axis] == 0f0
            (origin[axis] < lower || origin[axis] > upper) && return false
        else
            first = (lower-origin[axis])/direction[axis]
            last = (upper-origin[axis])/direction[axis]
            near = max(near,min(first,last))
            far = min(far,max(first,last))
            far < near && return false
        end
    end
    return far > 0f0
end

@inline function closest_hit(triangles,bounds,links,order,origin,direction,previous_triangle=Int32(0))
    nearest = Float32(Inf)
    selected = Int32(0)
    node = Int32(1)
    while node <= size(links,2)
        if !slab_hit(bounds,node,origin,direction,nearest)
            node = links[1,node]
        elseif links[3,node] == 0
            node += Int32(1)
        else
            first = links[2,node]
            last = first+links[3,node]-Int32(1)
            for offset in first:last
                index = order[offset]
                # An outgoing straight ray cannot physically hit the same planar
                # triangle again before another surface. Exclude its floating-
                # point self-intersection without enlarging geometry or epsilon.
                index == previous_triangle && continue
                point = (triangles[1,index],triangles[2,index],triangles[3,index])
                edge_u = (triangles[4,index],triangles[5,index],triangles[6,index])
                edge_v = (triangles[7,index],triangles[8,index],triangles[9,index])
                perpendicular = cross3(direction,edge_v)
                determinant = dot3(edge_u,perpendicular)
                if determinant != 0f0
                    inverse = 1f0/determinant
                    displacement = sub3(origin,point)
                    u = dot3(displacement,perpendicular)*inverse
                    if u > 0f0 && u < 1f0
                        orthogonal = cross3(displacement,edge_u)
                        v = dot3(direction,orthogonal)*inverse
                        distance = dot3(edge_v,orthogonal)*inverse
                        if v > 0f0 && u+v < 1f0 && distance > 0f0 &&
                                (distance < nearest || (distance == nearest && (selected == 0 || index < selected)))
                            nearest,selected = distance,index
                        end
                    end
                end
            end
            node = links[1,node]
        end
    end
    return selected,nearest
end

@inline function add_absorption!(output,organ,source,amount,::Val{true})
    KernelAbstractions.@atomic output[organ,source] += amount
    return nothing
end
@inline function add_absorption!(output,organ,source,amount,::Val{false})
    output[organ,source] += amount
    return nothing
end

@inline function trace_one!(output,counts,status,triangles,organs,bounds,links,order,
        source_geometry,source_ends,source_bands,source_power,reflectance,transmittance,
        seed,maxiter,pkill,global_ray,atomic_mode)
    # Binary search maps one work item to a stable source/local-primary-ray stream.
    lower,upper = Int32(1),Int32(length(source_ends))
    while lower < upper
        midpoint = (lower+upper) >>> 1
        if global_ray <= source_ends[midpoint]
            upper = midpoint
        else
            lower = midpoint+Int32(1)
        end
    end
    source = lower
    previous_end = source == 1 ? Int32(0) : source_ends[source-1]
    local_ray = UInt32(global_ray-previous_end)
    source_stream = UInt32(source)
    draw = UInt32(0)
    sample_u = uniform_draw(local_ray,source_stream,draw,seed); draw += UInt32(1)
    sample_v = uniform_draw(local_ray,source_stream,draw,seed); draw += UInt32(1)
    origin = add_scaled3(add_scaled3(triple(source_geometry,1,source),
        triple(source_geometry,4,source),sample_u),triple(source_geometry,7,source),sample_v)
    direction = triple(source_geometry,10,source)
    power = source_power[source]
    band = source_bands[source]
    iteration = Int32(1)
    travelled = Int32(1)
    error_code = UInt8(0)
    previous_triangle = Int32(0)
    while true
        triangle,distance = closest_hit(triangles,bounds,links,order,origin,direction,previous_triangle)
        triangle == 0 && break
        organ = organs[triangle]
        reflection = reflectance[organ,band]
        transmission = transmittance[organ,band]
        if reflection == 0f0 && transmission == 0f0
            add_absorption!(output,organ,source,power,atomic_mode)
            break
        end
        # VPL draws azimuth and zenith before selecting transmission/reflection.
        azimuth = Float32(2pi)*uniform_draw(local_ray,source_stream,draw,seed); draw += UInt32(1)
        cosine = sqrt(uniform_draw(local_ray,source_stream,draw,seed)); draw += UInt32(1)
        sine = sqrt(max(0f0,1f0-cosine*cosine))
        transmission_probability = transmission/(transmission+reflection)
        transmitted = uniform_draw(local_ray,source_stream,draw,seed) < transmission_probability
        draw += UInt32(1)
        coefficient = transmitted ? transmission/transmission_probability : reflection/(1f0-transmission_probability)
        add_absorption!(output,organ,source,power*(1f0-coefficient),atomic_mode)
        power *= coefficient
        power == 0f0 && break
        if iteration >= maxiter
            terminate = uniform_draw(local_ray,source_stream,draw,seed) < pkill
            draw += UInt32(1)
            terminate && break
            power /= 1f0-pkill
        end
        if !isfinite(power)
            error_code = UInt8(1)
            break
        end
        intersection = add_scaled3(origin,direction,distance)
        cosine_phi,sine_phi = cos(azimuth),sin(azimuth)
        new_direction = add_scaled3(add_scaled3(scale3(triple(triangles,16,triangle),cosine),
            triple(triangles,10,triangle),cosine_phi*sine),triple(triangles,13,triangle),sine_phi*sine)
        inverse_length = inv(sqrt(dot3(new_direction,new_direction)))
        sign = transmitted ? -1f0 : 1f0
        direction = scale3(new_direction,inverse_length*sign)
        # Same offset rule as VPL, evaluated in the explicitly selected Float32 type.
        origin = add_scaled3(intersection,direction,2f0*eps(Float32))
        if iteration == typemax(Int32) || draw > typemax(UInt32)-UInt32(8)
            error_code = UInt8(2)
            break
        end
        previous_triangle = triangle
        iteration += Int32(1)
        travelled += Int32(1)
    end
    counts[global_ray] = travelled
    status[global_ray] = error_code
    return nothing
end

@kernel function transport_kernel!(output,counts,status,triangles,organs,bounds,links,order,
        source_geometry,source_ends,source_bands,source_power,reflectance,transmittance,seed,maxiter,pkill)
    ray = @index(Global,Linear)
    trace_one!(output,counts,status,triangles,organs,bounds,links,order,source_geometry,
        source_ends,source_bands,source_power,reflectance,transmittance,seed,maxiter,pkill,Int32(ray),Val(true))
end

function prepare_sources(geometry,sources,reflectance,transmittance,maxiter,pkill)
    maxiter >= 1 || throw(ArgumentError("maxiter is the positive roulette start, not a bounce cutoff"))
    0 < pkill < 1 || throw(ArgumentError("pkill must be strictly between zero and one"))
    reflection = ndims(reflectance) == 1 ? reshape(Float32.(reflectance),:,1) : Float32.(reflectance)
    transmission = ndims(transmittance) == 1 ? reshape(Float32.(transmittance),:,1) : Float32.(transmittance)
    size(reflection) == size(transmission) || throw(DimensionMismatch("Optics matrices differ"))
    size(reflection,1) == geometry.organ_count || throw(DimensionMismatch("Optics require one row per organ"))
    all(isfinite,reflection) && all(isfinite,transmission) || throw(ArgumentError("Nonfinite optics"))
    all(reflection .>= 0) && all(transmission .>= 0) && all(reflection .+ transmission .<= 1f0) ||
        throw(ArgumentError("Optics must be nonnegative with reflectance + transmittance <= 1"))
    source_geometry = Matrix{Float32}(undef,12,length(sources))
    ends = Vector{Int32}(undef,length(sources))
    bands = Vector{Int32}(undef,length(sources))
    power = Vector{Float32}(undef,length(sources))
    ray_count = 0
    for (index,source) in enumerate(sources)
        source.nrays > 0 || throw(ArgumentError("Each submitted source needs positive nrays"))
        source.nrays isa Integer || throw(ArgumentError("nrays must be integer"))
        isfinite(source.emitted_umol_s) && source.emitted_umol_s >= 0 || throw(ArgumentError("Invalid emitted flux"))
        direction = Float64.(collect(source.direction))
        norm(direction) > 0 || throw(ArgumentError("Zero source direction"))
        direction /= norm(direction)
        source_geometry[:,index] .= vcat(collect(source.origin),collect(source.edge_u),collect(source.edge_v),direction)
        all(isfinite,view(source_geometry,:,index)) || throw(ArgumentError("Nonfinite Float32 emitter"))
        band = Int(get(source,:band_index,1))
        1 <= band <= size(reflection,2) || throw(ArgumentError("Source band_index outside optics matrix"))
        ray_count += source.nrays
        ray_count <= typemax(Int32) || throw(ArgumentError("Batch exceeds Int32 ray indexing"))
        ends[index],bands[index] = Int32(ray_count),Int32(band)
        power[index] = Float32(source.emitted_umol_s/source.nrays)
        isfinite(power[index]) || throw(ArgumentError("Per-ray power overflows Float32"))
    end
    return source_geometry,ends,bands,power,reflection,transmission
end

function finish_result(absorption,counts,status,sources,geometry,seed,maxiter,pkill,backend_name,workgroup_size=0)
    all(iszero,status) || error("GPU transport failed; error codes: $(sort(unique(status))) (1=nonfinite power, 2=counter exhaustion)")
    all(isfinite,absorption) || error("Nonfinite accumulated absorption")
    totals = Tuple{Int,Int}[]
    first = 1
    for source in sources
        last = first+source.nrays-1
        count = sum(Int64,view(counts,first:last))
        push!(totals,(Int(count),Int(count)))
        first = last+1
    end
    return (absorbed_by_source=Float64.(absorption),traced_ray_counts=totals,
        metadata=(rng=RNG_NAME,seed=string(UInt64(seed)),backend=backend_name,workgroup_size=workgroup_size,
            geometry_precision="Float32",transport_precision="Float32",accumulation_precision="Float32 atomic per organ/source; Float64 host output",
            repeatability="Stable per-ray streams; atomic addition order can change final bits",
            bvh="median split; four-triangle leaves; preorder escape links",triangle_count=geometry.triangle_count,
            organ_count=geometry.organ_count,source_count=length(sources),
            emitter="Uniform rectangle, same area distribution as VPL two-triangle AreaSource",
            intersection="VPL strict barycentric predicates; ties choose lowest triangle index; exclude immediately previous planar triangle",
            transport_reference=TRANSPORT_REFERENCE,roulette_start=Int(maxiter),roulette_kill_probability=Float64(pkill),
            bounce_cutoff="none",emitted_umol_s=sum(source.emitted_umol_s for source in sources;init=0.0)))
end

function validate_workgroup_size(value)
    value isa Integer && !(value isa Bool) && 1 <= value <= 1024 ||
        throw(ArgumentError("GPU workgroup size must be an integer in 1:1024; the device may impose a lower limit"))
    return Int(value)
end


"""Trace a batch of rectangle sources, including all spectral bands in one launch.

Optics are `[organ, band]` matrices (vectors mean one band). `band_index` defaults
to one. Each source supplies `origin`, `edge_u`, `edge_v`, `direction`, `nrays`,
and its total `emitted_umol_s`. The result is `[organ, source]` absorbed flux.
The returned ray-count tuples are `(net,total)`; sensors are not supported.
`workgroup_size` defaults to 64 and accepts integers 1:1024; the production
probe also checks whether the chosen backend can execute that launch size.
"""
function trace_sources(backend,geometry,sources;reflectance,transmittance,seed,maxiter=16,pkill=0.2,workgroup_size=64)
    workgroup_size = validate_workgroup_size(workgroup_size)
    arguments = prepare_sources(geometry,sources,reflectance,transmittance,maxiter,pkill)
    ray_count = isempty(sources) ? 0 : Int(last(arguments[2]))
    host_absorption = zeros(Float32,geometry.organ_count,length(sources))
    host_counts = zeros(Int32,ray_count)
    host_status = zeros(UInt8,ray_count)
    if ray_count > 0
        output,counts,status = upload(backend,host_absorption),upload(backend,host_counts),upload(backend,host_status)
        device_arguments = map(values -> upload(backend,values),arguments)
        transport_kernel!(backend,workgroup_size)(output,counts,status,geometry.triangles,geometry.organs,
            geometry.bounds,geometry.links,geometry.order,device_arguments...,UInt64(seed),Int32(maxiter),Float32(pkill);ndrange=ray_count)
        KernelAbstractions.synchronize(backend)
        copyto!(host_absorption,output); copyto!(host_counts,counts); copyto!(host_status,status)
        KernelAbstractions.synchronize(backend)
    end
    return finish_result(host_absorption,host_counts,host_status,sources,geometry,seed,maxiter,pkill,string(typeof(backend)),workgroup_size)
end

"""Serial host fixture using identical packed Float32 transport and counter streams."""
function trace_sources_reference(geometry,sources;reflectance,transmittance,seed,maxiter=16,pkill=0.2)
    arguments = prepare_sources(geometry,sources,reflectance,transmittance,maxiter,pkill)
    ray_count = isempty(sources) ? 0 : Int(last(arguments[2]))
    absorption = zeros(Float32,geometry.organ_count,length(sources))
    counts = zeros(Int32,ray_count)
    status = zeros(UInt8,ray_count)
    for ray in 1:ray_count
        trace_one!(absorption,counts,status,geometry.host_triangles,geometry.host_organs,
            geometry.host_bounds,geometry.host_links,geometry.host_order,arguments...,
            UInt64(seed),Int32(maxiter),Float32(pkill),Int32(ray),Val(false))
    end
    return finish_result(absorption,counts,status,sources,geometry,seed,maxiter,pkill,"serial host reference")
end

function self_test(backend=nothing;workgroup_size=64)
    workgroup_size = validate_workgroup_size(workgroup_size)
    @assert philox((0x00000000,0x00000000,0x00000000,0x00000000),(0x00000000,0x00000000)) ==
        (0x6627e8d5,0xe169c58d,0xbc57ac4c,0x9b00dbd8)
    @assert philox((0xffffffff,0xffffffff,0xffffffff,0xffffffff),(0xffffffff,0xffffffff)) ==
        (0x408f276d,0x41c83b0e,0xa20bc7c6,0x6d5451fd)
    @assert philox((0x243f6a88,0x85a308d3,0x13198a2e,0x03707344),(0xa4093822,0x299f31d0)) ==
        (0xd16cfe09,0x94fdcceb,0x5001e420,0x24126ea1)
    vertices = [(-2.,-2.,0.),(2.,-2.,0.),(2.,2.,0.),(-2.,-2.,0.),(2.,2.,0.),(-2.,2.,0.)]
    geometry = prepare_geometry(backend,vertices,[1,1])
    source = (origin=(-0.5,-0.5,1.),edge_u=(1.,0.,0.),edge_v=(0.,1.,0.),direction=(0.,0.,-1.),nrays=1024,emitted_umol_s=1024.)
    sources = [merge(source,(band_index=1,)),merge(source,(band_index=2,))]
    optics = reshape([0.,0.25],1,2)
    reference = trace_sources_reference(geometry,sources;reflectance=optics,transmittance=zeros(1,2),seed=123)
    @assert reference.absorbed_by_source == reshape([1024.,768.],1,2)
    @assert reference.traced_ray_counts == [(1024,1024),(2048,2048)]
    if backend !== nothing
        device_result = trace_sources(backend,geometry,sources;reflectance=optics,transmittance=zeros(1,2),seed=123,workgroup_size)
        @assert device_result.absorbed_by_source == reference.absorbed_by_source
        @assert device_result.traced_ray_counts == reference.traced_ray_counts
        @assert device_result.metadata.workgroup_size == workgroup_size
    end
    return (passed=true,rng_vectors=3,black_and_lambertian_bands=2,backend=string(typeof(backend)),
        workgroup_size=backend === nothing ? 0 : workgroup_size)
end

end
