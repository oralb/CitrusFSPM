const PG = PlantGraphs
const PGP = PlantGeomPrimitives
const PGT = PlantGeomTurtle

struct VPLWood <: PG.Node
    id::Int
    base::V3
    direction::V3
    length::Float64
    radius::Float64
    multiplicity::Float64
end
struct VPLLeaf <: PG.Node
    id::Int
    position::V3
    azimuth::Float64
    length::Float64
    width::Float64
    multiplicity::Float64
end
struct VPLFruit <: PG.Node
    id::Int
    position::V3
    diameter::Float64
    height::Float64
    multiplicity::Float64
end

function orient(turtle,position,direction)
    head=PGP.Vec(direction...)
    # Make an orthonormal, right-handed local frame.
    reference=abs(direction[3])>.9 ? PGP.Vec(1.,0.,0.) : PGP.Vec(0.,0.,1.)
    arm=normalize(cross(reference,head));up=normalize(cross(head,arm))
    PGT.set!(turtle;to=PGP.Vec(position...),head=head,arm=arm,up=up)
end

function PGT.feed!(turtle::PGT.Turtle,n::VPLWood,vars)
    orient(turtle,n.base,n.direction)
    # v1.0 primitive implementation and tests: length is axial turtle extent.
    PGP.SolidCylinder!(turtle;length=n.length,width=2n.radius,height=2n.radius,n=64,
        organ_id=n.id,organ_kind=:wood,cohort_count=n.multiplicity)
    nothing
end
function PGT.feed!(turtle::PGT.Turtle,n::VPLLeaf,vars)
    dir=(cos(n.azimuth),sin(n.azimuth),0.)
    orient(turtle,n.position,dir)
    segments=64
    # Normalize the finite-polygon ellipse to the physiological one-sided area.
    correction=sqrt(pi/(segments/2*sin(2pi/segments)))
    PGP.Ellipse!(turtle;length=n.length*correction,width=n.width*correction,n=segments,
        organ_id=n.id,organ_kind=:leaf,cohort_count=n.multiplicity)
    nothing
end
function PGT.feed!(turtle::PGT.Turtle,n::VPLFruit,vars)
    orient(turtle,n.position,(0.,0.,1.))
    PGP.Ellipsoid!(turtle;length=n.height,width=n.diameter,height=n.diameter,n=24,
        organ_id=n.id,organ_kind=:fruit,cohort_count=n.multiplicity)
    nothing
end

"Build a VPL graph snapshot with the same organ IDs and parent topology as physiology."
function to_vpl_graph(t::Tree,p::Parameters)
    function branch(index)
        w=t.wood[index]
        node=VPLWood(w.id,w.base,w.direction,w.length,w.radius,w.count)
        descendants=Any[]
        full=par(p,"leaf_shape_area_factor")*par(p,"leaf_length")*par(p,"leaf_width")
        for l in t.leaves
            l.alive && l.parent==index || continue
            scale=sqrt(l.area/full)
            push!(descendants,VPLLeaf(l.id,leaf_position(t,l),deg2rad(par(p,"phyllotaxis")*l.id),
                par(p,"leaf_length")*scale,par(p,"leaf_width")*scale,l.count))
        end
        for f in t.fruits
            f.alive && f.parent==index || continue
            g=fruit_geometry(f,p);push!(descendants,VPLFruit(f.id,w.tip,g.diameter,g.height,Float64(f.count)))
        end
        for (i,child) in enumerate(t.wood)
            child.alive && child.parent==index && push!(descendants,branch(i))
        end
        isempty(descendants) ? node : node+Tuple(descendants)
    end
    PG.Graph(axiom=branch(1))
end

"VPL v1 represents a scene as a property-carrying Mesh. No display or GPU required."
vpl_scene(t::Tree,p::Parameters)=PGP.Mesh(to_vpl_graph(t,p))

function write_obj(t::Tree,p::Parameters,path)
    mesh=vpl_scene(t,p)
    PGP.save_mesh(mesh;fileformat=:OBJ,filename=path)
    # OBJ does not preserve VPL per-triangle metadata, so retain a sidecar.
    open(path*".toml","w") do io
        TOML.print(io,Dict("representation"=>"one mesh per explicit organ/cohort; cohort_count metadata in VPL mesh",
             "physiological_leaf_area_m2"=>total_leaf_area(t),
             "note"=>"Physiological graph snapshot with representative leaf cohorts, not a measured tree or the virtual radiation mesh. The explicitly selected radiation backend and its inputs are recorded in radiation_manifest.toml."))
    end
    path
end
