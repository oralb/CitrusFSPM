"""
Optional module `whole_tree_light`: leaves, branches, petioles, fruit and the ground in one traced scene.

The original light calculation traces rays over the leaves alone and treats fruit
separately. Here the same tracer follows every ray through all surfaces, so branches
and fruit shade the leaves, and light scattered by leaves, bark, rind and the ground reaches
both. Forcing, bands, sky patches and leaf optics are those of the original calculation.

The ground is bare soil or Tyvek mulch and has no edge. A square of it under the tree is part
of the scene, so it receives the tree's shadow. Ground beyond the square is taken as fully lit,
and its reflected light enters as an upward diffuse field, traced through the same scene turned
upside down.
"""
module WholeTreeLight

using LinearAlgebra, Random, SHA
import PlantGeomPrimitives as G
import PlantRayTracer as R
import ..HemisphereLight as Light

export surface_reflectance, tree_scene, fruit_energy

const V3 = G.Vec{Float64}
const JOULES_NM_PER_MICROMOLE = 6.62607015e-34 * 299792458 * 6.02214076e23 * 1e3
const PETIOLE_RADIUS_M = 0.0006   # as in the original fruit shading
const CELL_SPLITS = 2             # each rind heat cell is drawn as 2 x 2 facets

"""
    surface_reflectance(settings; fruit)

Reflectance of the ground, wood and fruit in PAR and near infrared, from [whole_tree_light].

Soil values come from an apple orchard study (De Melo-Abreu, Snyder & Ribeiro 2002,
Acta Hort. 584:73-80): 0.15 for wet and 0.25 for dry soil, for total solar radiation.
They are split so that the PAR and near-infrared parts, weighted by their share of solar
energy, still add up to the published value.

Tyvek values come from sheets measured with an integrating sphere (Schmidt et al. 2020,
Proc. SPIE 11451, 114512S), given for the two parts of the spectrum.
"""
function surface_reflectance(settings; fruit)
    ground = if settings["ground"] == "tyvek"
        (par=settings["tyvek_reflectance"]["par"], nir=settings["tyvek_reflectance"]["nir"])
    else
        ratio, share = settings["soil_nir_to_par_ratio"], settings["par_share_of_solar_energy"]
        par = settings["soil_reflectance"][settings["ground"]] / (share + (1 - share) * ratio)
        (par=par, nir=ratio * par)
    end
    wood = settings["wood_reflectance"]
    values = (ground=ground, wood=(par=wood["par"], nir=wood["nir"]), fruit=(par=fruit, nir=fruit))
    all(r -> all(x -> 0 <= x < 1, r), values) || throw(ArgumentError("[whole_tree_light] reflectances must lie in [0, 1)"))
    values
end

"""
Opaque diffuse surface for branches, fruit and the ground. Every facet of these bodies has its
normal on the outer side. PlantRayTracer 1.0.1 sends reflected light to the side of the
normal, whichever side the ray came from, and starts it so close to the facet that rounding
can make it hit the same facet twice. A distance of a micrometre prevents the second hit.
Leaves keep the material of the original calculation.
"""
struct Opaque <: R.Material
    power::Vector{Float64}
    reflectance::Float64
end
Opaque(reflectance::Real) = Opaque(zeros(1), Float64(reflectance))
R.calculate_interaction(m::Opaque, power, ray, intersection, rng) =
    (mode=:ρ, coef=m.reflectance, θ=acosd(sqrt(rand(rng))), Φ=360rand(rng))
function R.absorb_power!(m::Opaque, power, interaction)
    m.power[1] += power[1] * (1 - interaction.coef)
    power[1] *= interaction.coef
    nothing
end
function R.generate_ray(::Opaque, ray::R.Ray{FT}, disp::G.Vec{FT}, intersection, interaction, rng) where {FT}
    direction = R.polar_to_cartesian(intersection.axes, interaction.θ, interaction.Φ)
    R.Ray(intersection.pint .+ direction .* FT(1e-6), direction)
end

"Mesh prepared once and traced for every band and hour."
struct Surfaces
    mesh::G.Mesh
    organ::Vector{Int}                       # organ index of each triangle
    keys::Vector{Tuple{Symbol,Int}}
    accelerated::Base.RefValue{Any}
    emitters::Dict{NTuple{3,Float64},Any}
end

struct TreeScene
    sky::Surfaces                            # the tree above its square of ground
    inverted::Surfaces                       # the same scene upside down, for light from the ground around it
    reflectance::NamedTuple
    leaf_area::Dict{Int,Float64}
    fruit_ids::Vector{Int}
    cells_per_fruit::Int
    leaf_only_area::Dict{NTuple{3,Float64},Float64}
    key::String
end

function tube!(vertices, base, tip, radius, sides)
    line = tip - base
    norm(line) > 0 || return 0
    axis = normalize(line)
    u = normalize(cross(axis, abs(axis[3]) > .98 ? V3(1., 0., 0.) : V3(0., 0., 1.)))
    v = cross(axis, u)
    # Widen the prism so that its side area equals that of the cylinder.
    r = radius * (pi / sides) / sin(pi / sides)
    ring = [r * (cospi(2k / sides) * u + sinpi(2k / sides) * v) for k in 0:sides-1]
    for i in 1:sides
        x, y = ring[i], ring[mod1(i + 1, sides)]
        append!(vertices, (base + x, base + y, tip + y, base + x, tip + y, tip + x)) # normals point outwards
    end
    2sides
end

"Facets of a unit sphere, cell by cell in the order of the fruit heat grid, with the sphere's own area and outward normals."
function rind_facets(nlat, nlon)
    point(i, j) = V3(sinpi(i / (nlat * CELL_SPLITS)) * sinpi(2j / (nlon * CELL_SPLITS)),
        sinpi(i / (nlat * CELL_SPLITS)) * cospi(2j / (nlon * CELL_SPLITS)), cospi(i / (nlat * CELL_SPLITS)))
    corners = V3[]; cells = Int[]
    for lat in 1:nlat, lon in 1:nlon, a in 1:CELL_SPLITS, b in 1:CELL_SPLITS
        i, j = (lat - 1) * CELL_SPLITS + a, (lon - 1) * CELL_SPLITS + b
        top, bottom = (point(i - 1, j - 1), point(i - 1, j)), (point(i, j - 1), point(i, j))
        if i < nlat * CELL_SPLITS
            append!(corners, (top[1], bottom[2], bottom[1])); push!(cells, (lat - 1) * nlon + lon)
        end
        if i > 1
            append!(corners, (top[1], top[2], bottom[2])); push!(cells, (lat - 1) * nlon + lon)
        end
    end
    corners .*= sqrt(4pi / sum(G.areas(G.Mesh(copy(corners)))))
    corners, cells
end

function surfaces(vertices, kinds, ids)
    mesh = G.Mesh(vertices)
    G.add_property!(mesh, :organ_kind, kinds)
    G.add_property!(mesh, :organ_id, ids)
    G.add_property!(mesh, :cohort_count, ones(Int, length(ids)))
    organs = collect(zip(kinds, ids))
    order = sort!(unique(organs); by=k -> (String(k[1]), k[2]))
    index = Dict(k => i for (i, k) in pairs(order))
    Surfaces(mesh, [index[k] for k in organs], order, Ref{Any}(nothing), Dict{NTuple{3,Float64},Any}())
end

"""
    tree_scene(geometry, fruits, settings, reflectance; nlat=3, nlon=8)

Build the traced surfaces of one day. `fruits` lists `(id, centre, radius_m)`. Fruit
facets carry the number of their rind heat cell.
"""
function tree_scene(geometry, fruits, settings, reflectance; nlat=3, nlon=8)
    vertices = V3[V3(v...) for v in G.vertices(geometry.mesh)]
    ids = Int.(G.properties(geometry.mesh)[:organ_id])
    kinds = fill(:leaf, length(ids))
    add!(kind, id, count) = (append!(kinds, fill(kind, count)); append!(ids, fill(id, count)))
    for w in geometry.wood
        add!(:wood, 1, tube!(vertices, w.base, w.tip, w.radius_m, 8))
    end
    for l in geometry.leaves
        add!(:petiole, 1, tube!(vertices, l.petiole_start, l.petiole_end, PETIOLE_RADIUS_M, 4))
    end
    facets, cells = rind_facets(nlat, nlon)
    for (k, f) in pairs(fruits)
        append!(vertices, (V3(f.centre...) + f.radius_m * p for p in facets))
        append!(kinds, fill(:fruit, length(cells)))
        append!(ids, (k - 1) * nlat * nlon .+ cells)
    end
    low, high = (ntuple(i -> f(v[i] for v in vertices), 3) for f in (minimum, maximum))
    z = min(0., low[3]) - 1e-4
    margin = settings["ground_margin_heights"] * (high[3] - z)
    x0, x1, y0, y1 = low[1] - margin, high[1] + margin, low[2] - margin, high[2] + margin
    square(z) = (V3(x0, y0, z), V3(x1, y0, z), V3(x1, y1, z), V3(x0, y0, z), V3(x1, y1, z), V3(x0, y1, z))
    append!(vertices, square(z))
    add!(:ground, 1, 2)
    # Swapping two corners keeps each normal on its own side of the mirrored facet.
    upside_down = [V3(v[1], v[2], -v[3]) for i in 1:3:length(vertices) for v in vertices[[i, i + 2, i + 1]]]
    # Light rising from under the square belongs to the square itself, which the first trace covers.
    append!(upside_down, square(-z + 1e-4))
    leaf_area = Dict{Int,Float64}()
    for (id, a) in zip(G.properties(geometry.mesh)[:organ_id], G.areas(geometry.mesh))
        leaf_area[id] = get(leaf_area, id, 0.) + a
    end
    key = bytes2hex(sha256(repr((vertices, ids, reflectance))))
    TreeScene(surfaces(vertices, kinds, ids), surfaces(upside_down, vcat(kinds, [:cover, :cover]), vcat(ids, [1, 1])), reflectance,
        leaf_area, Int[f.id for f in fruits], nlat * nlon,
        Dict{NTuple{3,Float64},Float64}(), key)
end

"Leaves keep their own optics. The other surfaces are opaque. Petioles reflect like leaves."
function optics(C, scene, surfaces, band)
    leaf = first(values(band.optics))
    part = band.wavelength_min_nm >= 700 ? :nir : :par
    opaque(r) = C.PAROptics(reflectance=r, transmittance=0., scattering=:lambertian)
    shared = Dict(:petiole => opaque(leaf.reflectance), :wood => opaque(getfield(scene.reflectance.wood, part)),
        :fruit => opaque(getfield(scene.reflectance.fruit, part)), :ground => opaque(getfield(scene.reflectance.ground, part)), :cover => opaque(0.))
    Dict(k => k[1] === :leaf ? band.optics[k] : shared[k[1]] for k in surfaces.keys)
end

function emitter(C, surfaces, beam)
    get!(surfaces.emitters, beam.direction) do
        C._par_emitter(surfaces.mesh, beam)
    end
end

"Light sent out by a set of beams over the leaf-only scene, per ray (umol/s)."
function ray_power(C, scene, leaf_mesh, beams)
    area(beam) = get!(() -> C._par_emitter(leaf_mesh, beam)[2], scene.leaf_only_area, beam.direction)
    sum(b.horizontal_ppfd * area(b) for b in beams) / sum(b.nrays for b in beams)
end

"""
The ground square widens the area that rays start from. Each ray keeps the mean power it has in
the leaf-only trace, so the tree meets as many rays as before and no single ray dominates a fruit.
"""
function with_ray_power(C, surfaces, beam, power)
    rays = power > 0 ? max(1, ceil(Int, beam.horizontal_ppfd * emitter(C, surfaces, beam)[2] / power)) : 1
    C.PARBeam(; beam.kind, beam.direction, beam.horizontal_ppfd, nrays=rays)
end

function sky_beams(C, scene, leaf_mesh, band)
    power = Dict(kind => ray_power(C, scene, leaf_mesh, filter(b -> b.kind === kind, band.beams))
        for kind in unique(b.kind for b in band.beams))
    [with_ray_power(C, scene.sky, beam, power[beam.kind]) for beam in band.beams]
end

"Light reflected by the lit ground around the square, as downward beams on the upside-down scene."
function ground_beams(C, scene, leaf_mesh, band)
    reflectance = getfield(scene.reflectance.ground, band.wavelength_min_nm >= 700 ? :nir : :par)
    flux = reflectance * sum(b.horizontal_ppfd for b in band.beams)
    flux > 0 || return [C.PARBeam(kind=:diffuse, direction=(0., 0., -1.), horizontal_ppfd=0., nrays=1)]
    power = ray_power(C, scene, leaf_mesh, band.beams)
    # Fine enough for the square to screen the steep directions that belong to it.
    map(Light.hemisphere_patches((8, 24); sky_model=:uniform_radiance)) do p
        with_ray_power(C, scene.inverted, C.PARBeam(kind=:diffuse, direction=p.direction,
            horizontal_ppfd=flux * p.horizontal_weight, nrays=1), power)
    end
end

function prepare!(C, surfaces)
    isnothing(surfaces.accelerated[]) || return surfaces.accelerated[]
    settings = R.RTSettings(verbose=false, parallel=false, nx=0, ny=0, nz=0)
    surfaces.accelerated[] = R.accelerate(G.Mesh(collect(G.vertices(surfaces.mesh))); settings,
        acceleration=R.BVH, rule=R.SAH{3}(4, 16))
end

"One band on the CPU, with the ray tracer of the original calculation."
function trace_band(C, surfaces, band, seed, maxiter, pkill)
    accelerated = surfaces.accelerated[]
    settings = R.RTSettings(verbose=false, parallel=false, nx=0, ny=0, nz=0,
        sampler=Random.Xoshiro(seed), maxiter=Int(maxiter), pkill=Float64(pkill))
    # A leaf reflectance of exactly zero would leave the choice of the next ray undefined.
    leaf(o) = R.Lambertian(τ=o.transmittance, ρ=max(o.reflectance, 1e-12))
    materials = Union{R.Lambertian{1},Opaque}[k[1] === :leaf ? leaf(band.optics[k]) : Opaque(band.optics[k].reflectance) for k in surfaces.keys]
    by_triangle = materials[surfaces.organ]
    absorbed = zeros(length(materials)); sources = NamedTuple[]
    for beam in band.beams
        plane, area, _ = surfaces.emitters[beam.direction]
        emitted = area * beam.horizontal_ppfd
        emitted > 0 || continue
        source = R.Source(R.AreaSource(plane), R.FixedSource(G.Vec(beam.direction...)), emitted / beam.nrays, beam.nrays)
        R.trace!(R.RayTracer(accelerated, by_triangle, (source,), settings))
        for (i, m) in pairs(materials)
            absorbed[i] += only(R.power(m))
        end
        push!(sources, (; beam.kind, beam.direction, beam.horizontal_ppfd, beam.nrays, emitter_area_m2=area, emitted_umol_s=emitted))
    end
    all(x -> isfinite(x) && x >= 0, absorbed) || error("invalid photon absorption in the whole-tree scene")
    (organ_absorbed_umol_s=Dict(zip(surfaces.keys, absorbed)), source_metadata=sources)
end

function trace_surfaces(C, surfaces, bands; seed, maxiter, pkill, parallel_bands, gpu_tracer)
    if !isnothing(gpu_tracer)
        return [b.result for b in gpu_tracer(C, surfaces.mesh, bands; seed, maxiter, pkill, source_details=false)]
    end
    prepare!(C, surfaces)
    for band in bands, beam in band.beams
        emitter(C, surfaces, beam)
    end
    results = Vector{Any}(undef, length(bands))
    trace_index(i) = (results[i] = trace_band(C, surfaces, bands[i], C._spectral_band_seed(seed, bands[i]), maxiter, pkill))
    if parallel_bands && Threads.nthreads() > 1
        Threads.@threads for i in eachindex(bands)
            trace_index(i)
        end
    else
        foreach(trace_index, eachindex(bands))
    end
    results
end

"""
Trace the bands of one hour through the whole tree. The result has the form of the
leaf-only trace, with the absorption of every other surface in `organ_absorbed_umol_s`.
"""
function (scene::TreeScene)(C, leaf_mesh, bands; seed, maxiter, pkill, parallel_bands=false, gpu_tracer=nothing, source_details=false)
    with(surfaces, band, beams) = (; band.id, band.wavelength_min_nm, band.wavelength_max_nm,
        optics=optics(C, scene, surfaces, band), beams, band.provenance)
    from_sky = [with(scene.sky, b, sky_beams(C, scene, leaf_mesh, b)) for b in bands]
    from_ground = [with(scene.inverted, b, ground_beams(C, scene, leaf_mesh, b)) for b in bands]
    options = (; maxiter, pkill, parallel_bands, gpu_tracer)
    ground_seed = Int(parse(UInt32, bytes2hex(sha256(repr(("light-from-surrounding-soil", seed))))[1:8]; base=16))
    first_pass = trace_surfaces(C, scene.sky, from_sky; seed, options...)
    second_pass = trace_surfaces(C, scene.inverted, from_ground; seed=ground_seed, options...)
    ids = sort!(collect(keys(scene.leaf_area))); area = [scene.leaf_area[id] for id in ids]
    map(eachindex(bands)) do i
        a, b, band = first_pass[i], second_pass[i], bands[i]
        organs = mergewith(+, a.organ_absorbed_umol_s, b.organ_absorbed_umol_s)
        delete!(organs, (:cover, 1))
        absorbed = [organs[(:leaf, id)] for id in ids]
        label = repr(("whole-tree-light-v1", scene.key, band.id, seed, maxiter, pkill,
            [(x.direction, x.horizontal_ppfd, x.nrays) for x in from_sky[i].beams]))
        (; band.id, band.wavelength_min_nm, band.wavelength_max_nm, band.provenance,
            result=(leaf_ids=ids, leaf_area_m2=area, absorbed_umol_s=absorbed, absorbed_ppfd=absorbed ./ area,
                organ_absorbed_umol_s=organs, source_metadata=vcat(a.source_metadata, b.source_metadata),
                metadata=(input_sha256=bytes2hex(sha256(label)),)))
    end
end

"Energy absorbed by each rind heat cell of each fruit (W), summed over the traced bands."
function fruit_energy(scene::TreeScene, traced)
    n = scene.cells_per_fruit
    energy = Dict(id => zeros(n) for id in scene.fruit_ids)
    for band in traced
        joules = JOULES_NM_PER_MICROMOLE / ((band.wavelength_min_nm + band.wavelength_max_nm) / 2)
        for (k, id) in pairs(scene.fruit_ids), cell in 1:n
            energy[id][cell] += joules * band.result.organ_absorbed_umol_s[(:fruit, (k - 1) * n + cell)]
        end
    end
    energy
end

end # module WholeTreeLight
