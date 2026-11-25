"""Original organ illustrations and serialised VPL surfaces for the manuscript plates."""
module StageMeshes
using LinearAlgebra, JSON
using ..PaperOrganMeshes: G, blade, ellipsoid, cylinder, vec3, organs, basis

function pack(p)
    vertices=G.vertices(p.mesh)
    unique_vertices=unique(vertices)
    lookup=Dict(v=>i-1 for (i,v) in enumerate(unique_vertices))
    (;kind=p.kind,id=p.id,material=p.material,vertices=collect.(unique_vertices),indices=[lookup[v] for v in vertices])
end

const Z=G.Vec(0.,0.,1.)
const X=G.Vec(1.,0.,0.)
const Y=G.Vec(0.,1.,0.)

# A closed dome or open sepal cup. The tip of each lobe rises between the
# intervening valleys. Dimensions other than the printed bud measurement
# describe illustration design; they do not enter the crop model.
function lobed_cup(height,width; lobes=5,tip=0.20,base=0.,profile=:cup)
    faces=G.Vec{Float64}[]
    function point(i,j)
        t=j/16; a=i*2pi/80
        if profile==:closed
            radius=width*(.08+.92sin(pi*t)^.64)*(1+.027cos(lobes*a))
            radius*=j==16 ? 0. : 1.
            z=base+height*t
        else
            edge=1-tip*(1-cos(lobes*a))/2
            radius=width*(.11+.89sin(.68pi*t))*t^0.15
            z=base+height*t*edge
        end
        G.Vec(radius*cos(a),radius*sin(a),z)
    end
    for i in 0:79,j in 0:15
        a,b,c,d=point(i,j),point(i+1,j),point(i+1,j+1),point(i,j+1)
        append!(faces,(a,b,c,a,c,d))
    end
    G.Mesh(faces)
end

function floral_parts(code,profile)
    piece(material,m)=(;kind="flowers",id=code,material=material,mesh=m)
    result=NamedTuple[]
    if code==60
        # Tilt the flower face toward the reader, keeping five petals and the
        # existing distinct calyx, anther and pistil display components.
        normal=normalize(G.Vec(.10,-.75,.66))
        frame=Dict("flowers"=>[Dict("id"=>code,"centre"=>[0.,0.,.001],"pedicel_base"=>[0.,0.,-.008],
            "radius_m"=>.016,"flower_normal"=>collect(normal))],"leaves"=>[],"fruits"=>[],"wood"=>[])
        return organs(frame,profile;detailed_flowers=true)
    end
    # The relative sizes of the first four panels are illustrative. The long
    # late bud is consistent with the cultivar's measured pre-opening aspect.
    h,w,cover,material = code==51 ? (.006,.0022,.90,"scale") :
        code==55 ? (.009,.0034,.78,"calyx") : code==56 ? (.012,.0042,.50,"calyx") :
        (.019,.00375,.26,"calyx")
    if code==51
        push!(result,piece("wood",cylinder(-.005Z-.0015X,.003Z+.0010X,.00115)))
    else
        push!(result,piece("floral_stem",cylinder(-.004Z,0.0001Z,.0006)))
    end
    inner=code==51 ? "young_scale" : code==55 ? "green_bud" : "petal"
    push!(result,piece(inner,lobed_cup(h,w;profile=:closed)))
    push!(result,piece(material,lobed_cup(h*cover,w*1.11;tip=.29,base=-h*.025)))
    return result
end

function canopy_organs(frame,profile;detailed_flowers=false)
    pieces=organs(frame,profile;detailed_flowers)
    for bud in get(frame,"buds",[])
        centre=vec3(bud["centre"]); w=normalize(vec3(bud["flower_normal"]))
        u,v,_=basis(w)
        for piece in floral_parts(bud["bbch"],profile)
            mesh=G.Mesh([centre+q[1]*u+q[2]*v+q[3]*w for q in G.vertices(piece.mesh)])
            push!(pieces,(kind="buds",id=bud["id"],material=piece.material,mesh=mesh))
        end
    end
    pieces
end

function development(stages,flower)
    groups=Dict{String,Any}()
    groups["fruit"]=map(stages["fruit"]) do row
        r=row["radius_m"];c=G.Vec(0.,0.,r)
        surface=c+r*Z
        [pack((kind="fruits",id=row["id"],material=row["peel_hex"],mesh=ellipsoid(c,r*X,r*Y,r*Z))),
         pack((kind="fruits",id=row["id"],material="floral_stem",mesh=cylinder(surface,surface+row["pedicel_length_m"]*Z,.0007)))]
    end
    groups["leaf"]=map(stages["leaf"]) do row
        a=norm(vec3(row["major"]));b=norm(vec3(row["minor"]));c=a*Z
        l=Dict("centre"=>collect(c),"major"=>collect(a*Z),"minor"=>collect(b*X),"area_m2"=>row["area_m2"])
        [pack((kind="leaves",id=row["id"],material="leaves",mesh=blade(l)))]
    end
    groups["flower"]=[pack.(floral_parts(row["code"],flower)) for row in stages["flower"]]
    groups
end
end
