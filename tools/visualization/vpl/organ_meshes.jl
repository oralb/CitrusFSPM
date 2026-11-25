"""Rebuild a VPL Mesh for each recorded organ, preserving its physiological ID."""
module PaperOrganMeshes
using VirtualPlantLab, LinearAlgebra
import VirtualPlantLab.PlantGeomPrimitives as G
vec3(v) = G.Vec(Float64(v[1]),Float64(v[2]),Float64(v[3]))
function basis(n)
    ref=abs(n[3])>.99 ? G.Vec(1.,0.,0.) : G.Vec(0.,0.,1.)
    u=normalize(cross(ref,n)); u,cross(n,u),n
end

function cylinder(a,b,r)
    delta=b-a; len=norm(delta); u,v,n=basis(delta/len)
    m=G.SolidCylinder(length=len,width=2r,height=2r,n=32)
    G.Mesh([a+q[1]*u+q[2]*v+q[3]*n for q in G.vertices(m)])
end

function blade(leaf)
    c=vec3(leaf["centre"]); a=vec3(leaf["major"]); b=vec3(leaf["minor"])
    rim=[c+cos(k*pi/8)*a+sin(k*pi/8)*b for k in 0:15]
    m=G.Mesh([v for i in eachindex(rim) for v in (c,rim[i],rim[mod1(i+1,16)])]);
    isapprox(sum(G.areas(m)),leaf["area_m2"];atol=1e-12,rtol=1e-10) || error("Leaf geometry and one-sided area disagree")
    m
end

const SPHERE=G.Ellipsoid(length=2.,width=2.,height=2.,n=48)
const FLOWER_SPHERE=G.Ellipsoid(length=2.,width=2.,height=2.,n=20)
function ellipsoid(centre,u,v,w; sphere=SPHERE)
    # VPL's unit sphere is anchored at its base (z=0), with centre at z=1.
    G.Mesh([centre+q[1]*u+q[2]*v+(q[3]-1)*w for q in G.vertices(sphere)])
end

function organs(frame, flower_profile; detailed_flowers=false)
    pieces = NamedTuple[]
    function add(kind,id,mesh,material=kind)
        G.add_property!(mesh,:organ_kind,kind); G.add_property!(mesh,:organ_id,string(id))
        push!(pieces,(; kind,id,mesh,material))
    end
    for item in frame["wood"]
        a=vec3(item["base"]); b=vec3(item["tip"])
        norm(b-a)>0 && add("wood",item["id"],cylinder(a,b,item["radius_m"]))
    end
    for item in frame["leaves"]
        add("petiole",item["id"],cylinder(vec3(item["petiole_start"]),vec3(item["petiole_end"]),.0006))
        add("leaves",item["id"],blade(item))
    end
    for kind in ("flowers","ovaries","fruits"), item in get(frame,kind,[])
        id=item["id"];c=vec3(item["centre"]);radius=item["radius_m"]
        tip=kind=="fruits" ? (haskey(item,"pedicel_tip") ? vec3(item["pedicel_tip"]) : c-radius*normalize(c-vec3(item["pedicel_base"]))) : c
        base=vec3(item["pedicel_base"])
        norm(tip-base)>1e-13 && add(kind,id,cylinder(base,tip,.0007),"wood")
        if kind=="fruits"
            add(kind,id,ellipsoid(c,G.Vec(radius,0.,0.),G.Vec(0.,radius,0.),G.Vec(0.,0.,radius)),something(get(item,"peel_hex",nothing),"fruits"))
        else
            u,v,w=basis(normalize(vec3(item["flower_normal"])));world(q)=radius*(q[1]*u+q[2]*v+q[3]*w)
            for part in flower_profile["components"]
                if kind=="ovaries"
                    (part["name"]=="ovary" || part["material"]=="calyx") || continue
                elseif !detailed_flowers && part["material"]!="petal"
                    continue
                end
                if part["shape"] == "ellipsoid"
                    axes=[world(a)*r for (a,r) in zip(part["axes"],part["radii"])]
                    mesh=ellipsoid(c+world(part["centre"]),axes...;sphere=FLOWER_SPHERE)
                else
                    part["shape"] == "cylinder" || error("Unsupported flower component")
                    mesh=cylinder(c+world(part["base"]),c+world(part["tip"]),radius*part["radius"])
                end
                add(kind,id,mesh,part["material"])
            end
        end
    end
    pieces
end
end
