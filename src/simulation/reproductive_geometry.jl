module Phase1ReproductiveGeometry

using LinearAlgebra: cross, dot, norm, normalize
import PlantGeomPrimitives as G

export fruit_display_placement, canopy_obstacles

# Metres. The nominal stem span is inherited from the flower display.
# A micrometre of clearance absorbs rounding in the stored coordinates.
const NOMINAL_PEDICEL_M = 0.012
const CLEARANCE_M = 1e-6

const V3 = G.Vec{Float64}
const PETIOLE_RADIUS_M = 0.0006
pedicel_radius(r) = max(0.0007,0.04r)  # covers both manuscript and browser geometry
squared(v) = dot(v,v)

struct BladeObstacle{N}
    centre::V3
    normal::V3
    rim::NTuple{N,V3}
    bound::Float64
    relief::Float64
end
struct StemObstacle
    base::V3
    tip::V3
    radius::Float64
end

"Each triangle of a curved blade is its own flat obstacle."
function triangle_obstacles(mesh)
    corners = G.vertices(mesh)
    map(1:3:length(corners)) do i
        rim = (V3(corners[i]),V3(corners[i+1]),V3(corners[i+2]))
        c = sum(rim)/3
        BladeObstacle(c,normalize(cross(rim[2]-rim[1],rim[3]-rim[1])),rim,maximum(norm(p-c) for p in rim),0.0)
    end
end

function canopy_obstacles(geometry)
    curved = !isnothing(get(geometry,:leaf_shape,nothing)) && !isempty(geometry.leaves)
    blades = curved ? triangle_obstacles(geometry.mesh) : BladeObstacle{16}[]
    stems = [StemObstacle(w.base,w.tip,w.radius_m) for w in geometry.wood]
    for leaf in geometry.leaves
        push!(stems,StemObstacle(leaf.petiole_start,leaf.petiole_end,PETIOLE_RADIUS_M))
        curved && continue
        c,a,b = leaf.centre,leaf.major,leaf.minor
        # This polygon circumscribes the smooth display ellipse and the 16 optical triangles.
        rim = ntuple(16) do i
            angle = (i-0.5)*pi/8
            c+(cos(angle)*a+sin(angle)*b)/cos(pi/16)
        end
        relief = 0.07norm(b)  # maximum height of the browser leaf above its plane
        push!(blades,BladeObstacle(c,normalize(cross(a,b)),rim,max(norm(a),norm(b))/cos(pi/16)+relief,relief))
    end
    (;blades,stems)
end

function segment_distance2(point,base,tip)
    line=tip-base
    length2=squared(line)
    t=length2==0 ? 0.0 : clamp(dot(point-base,line)/length2,0.,1.)
    squared(point-(base+t*line))
end

function touches_blade(c,r,b::BladeObstacle)
    delta=c-b.centre
    squared(delta)>(r+b.bound)^2 && return false
    reach=r+b.relief
    abs(dot(delta,b.normal))>reach && return false
    inside=true
    previous=last(b.rim)
    for vertex in b.rim
        segment_distance2(c,previous,vertex)<=reach^2 && return true
        inside &= dot(cross(vertex-previous,c-previous),b.normal)>=0
        previous=vertex
    end
    inside
end

function clears_canopy(c,base,direction,r,placed,obstacles)
    margin=r+CLEARANCE_M
    for old in placed
        squared(c-old.centre)>(margin+old.radius_m)^2 || return false
        if hasproperty(old,:pedicel_tip)
            segment_distance2(c,old.pedicel_base,old.pedicel_tip)>(margin+pedicel_radius(old.radius_m))^2 || return false
        end
        segment_distance2(old.centre,base,c-r*direction)>(old.radius_m+pedicel_radius(r)+CLEARANCE_M)^2 || return false
    end
    for stem in obstacles.stems
        segment_distance2(c,stem.base,stem.tip)>(margin+stem.radius)^2 || return false
    end
    all(b->!touches_blade(c,margin,b),obstacles.blades)
end

function canopy_placement(base,radial,down,side,radius,placed,obstacles)
    # Search stem lengths from short to long; prefer the original downward direction
    # on ties. Candidate centres must pass the solid tests in world coordinates.
    directions=V3[]
    for tilt in (atand(0.7),0.,55.,75.,88.)
        for theta in (0.,45.,-45.,90.,-90.,135.,-135.,180.,22.5,-22.5,67.5,-67.5,112.5,-112.5,157.5,-157.5)
            push!(directions,normalize(cosd(tilt)*radial+sind(tilt)*(cosd(theta)*down+sind(theta)*side)))
            tilt==0 && break
        end
    end
    far=radius+NOMINAL_PEDICEL_M
    for b in obstacles.blades
        far=max(far,norm(b.centre-base)+b.bound+radius)
    end
    for s in obstacles.stems
        far=max(far,max(norm(s.base-base),norm(s.tip-base))+s.radius+radius)
    end
    for f in placed
        far=max(far,norm(f.centre-base)+f.radius_m+radius)
    end
    step=0.002   # numerical search resolution in metres, independent of growth kinetics
    first_distance=radius+NOMINAL_PEDICEL_M
    for index in 0:ceil(Int,(far-first_distance)/step)+2
        distance=first_distance+index*step
        for direction in directions
            centre=base+distance*direction
            if clears_canopy(centre,base,direction,radius,placed,obstacles)
                return (centre=centre,pedicel_base=base,pedicel_tip=centre-radius*direction,
                    pedicel_length_m=distance-radius)
            end
        end
    end
    error("No unobstructed fruit placement at attachment $base for radius $radius")
end

"""Find the first usable distance on the ray by crossing forbidden intervals."""
function clear_distance(base, direction, distance, radius, placed)
    blocked = Tuple{Float64,Float64}[]
    for fruit in placed
        offset = fruit.centre - base
        along = dot(offset, direction)
        perpendicular = offset - along * direction
        required = radius + fruit.radius_m + CLEARANCE_M
        discriminant = required^2 - dot(perpendicular, perpendicular)
        discriminant > 0 || continue
        half_span = sqrt(discriminant)
        along + half_span > distance && push!(blocked, (along - half_span, along + half_span))
    end
    for (entry, exit) in sort!(blocked; by=first)
        distance <= entry && break
        distance = max(distance, exit)
    end
    distance
end

"""Pack one mass-derived sphere, tethered to its original node.

Try downward/outward directions first. Prefer the shortest free stem span
among the sampled directions, extending it when the spheres need more room.
This is a scene placement rule. It supplies no forces or pedicel growth to
the crop model.
"""
function fruit_display_placement(axis_frame, node_rank, parent, radius, placed; obstacles=nothing)
    azimuth = deg2rad((node_rank - 1) * 137.5 + 45.)
    radial = normalize(cos(azimuth) * axis_frame.u + sin(azimuth) * axis_frame.v)
    base = parent.tip + parent.radius_m * radial
    gravity = G.Vec(0., 0., -1.)
    tangent = gravity - dot(gravity, radial) * radial
    down = norm(tangent) > 1e-12 ? normalize(tangent) : axis_frame.w
    side = cross(radial, down)
    isnothing(obstacles) || return canopy_placement(base,radial,down,side,radius,placed,obstacles)
    preferred_distance = radius + NOMINAL_PEDICEL_M
    best_direction, best_distance = radial, Inf
    for angle in (0., 45., -45., 90., -90., 135., -135., 180., nothing)
        direction = isnothing(angle) ? radial :
            normalize(radial + 0.7 * (cosd(angle) * down + sind(angle) * side))
        # Clear the parent axis as well: its entire cylinder is behind the
        # plane through the pedicel base with normal radial.
        minimum = max(preferred_distance, (radius + CLEARANCE_M) / dot(direction, radial))
        distance = clear_distance(base, direction, minimum, radius, placed)
        if distance < best_distance
            best_direction, best_distance = direction, distance
        end
        distance == preferred_distance && break
    end
    centre = base + best_distance * best_direction
    (centre=centre, pedicel_base=base, pedicel_tip=centre - radius * best_direction,
        pedicel_length_m=best_distance - radius)
end

end
