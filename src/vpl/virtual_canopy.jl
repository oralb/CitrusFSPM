"""
Explicit virtual geometry scenario, not a measured three-dimensional tree.

Leaf centres are uniform in the upper half of an ellipsoid. Leaf normals follow
a spherical distribution (uniform cos(inclination), uniform azimuth). Required
sizes and position must be supplied with provenance; there are no physical defaults.
`obstacles=:explicit_organs` retains current wood/fruit meshes only when their
count is one. `:none` is an explicitly declared leaf-only diagnostic.
"""
struct VirtualCanopyGeometry
    centre::V3
    radii::V3
    seed::Int
    segments::Int
    obstacles::Symbol
    provenance::String
    function VirtualCanopyGeometry(;centre,radii,seed::Integer,segments::Integer=16,
                                    obstacles::Symbol,provenance::AbstractString)
        length(centre)==3==length(radii) || throw(ArgumentError("canopy centre/radii require three coordinates"))
        c=Tuple(Float64.(centre));r=Tuple(Float64.(radii))
        all(isfinite,c) && all(x->isfinite(x) && x>0,r) || throw(ArgumentError("invalid canopy dimensions"))
        segments>=8 || throw(ArgumentError("leaf polygon requires at least eight segments"))
        obstacles in (:explicit_organs,:none) || throw(ArgumentError("declare explicit organ obstacles or leaf-only diagnostic"))
        isempty(strip(provenance)) && throw(ArgumentError("geometry provenance is required"))
        new(c,r,Int(seed),Int(segments),obstacles,String(provenance))
    end
end

function virtual_leaf_scene(t::Tree,p::Parameters,g::VirtualCanopyGeometry)
    G=PlantGeomPrimitives
    vertices=G.Vec{Float64}[]
    ids=Int[];kinds=Symbol[];counts=Float64[]
    owners=Dict{Int,Int}();leaf_records=NamedTuple[]
    aspect=par(p,"leaf_length")/par(p,"leaf_width")
    isfinite(aspect) && aspect>0 || throw(ArgumentError("invalid leaf shape aspect"))
    rayid=0
    for l in sort([x for x in t.leaves if x.alive];by=x->x.id)
        isfinite(l.count) && l.count>0 && isfinite(l.area) && l.area>0 || throw(ArgumentError("invalid physiological leaf area/count"))
        replicas=ceil(Int,l.count)
        area=l.area*l.count/replicas
        a=sqrt(2area*aspect/(g.segments*sin(2pi/g.segments)));b=a/aspect
        for replica in 1:replicas
            rayid+=1;owners[rayid]=l.id
            digest=bytes2hex(sha256(string(g.seed,":",l.id,":",replica)))
            rng=MersenneTwister(parse(UInt64,digest[1:16];base=16))
            d=randn(rng,3);d/=norm(d);d[3]=abs(d[3]);d*=cbrt(rand(rng))
            centre=G.Vec((g.centre[i]+g.radii[i]*d[i] for i in 1:3)...)
            mu=rand(rng);az=2pi*rand(rng)
            normal=G.Vec(sqrt(1-mu^2)*cos(az),sqrt(1-mu^2)*sin(az),mu)
            ref=abs(normal[3])>.9 ? G.Vec(1.,0.,0.) : G.Vec(0.,0.,1.)
            u=normalize(cross(ref,normal));v=cross(normal,u)
            spin=2pi*rand(rng);major=cos(spin)*u+sin(spin)*v;minor=cross(normal,major)
            rim=[centre+a*cos(2pi*k/g.segments)*major+b*sin(2pi*k/g.segments)*minor for k in 0:g.segments-1]
            for k in 1:g.segments
                append!(vertices,(centre,rim[k],rim[k==g.segments ? 1 : k+1]))
                push!(ids,rayid);push!(kinds,:leaf);push!(counts,1.)
            end
            push!(leaf_records,(radiation_leaf_id=rayid,physiological_leaf_id=l.id,replica=replica,
                x=centre[1],y=centre[2],z=centre[3],nx=normal[1],ny=normal[2],nz=normal[3],
                area_m2=area,physiological_parent_wood_id=t.wood[l.parent].id))
        end
    end
    if g.obstacles==:explicit_organs
        all(w->!w.alive || w.count==1,t.wood) && all(f->!f.alive || f.count==1,t.fruits) ||
            throw(ArgumentError("wood/fruit cohort geometry is unresolved: provide individual obstacles; no overlapping copies or silent omission"))
        original=vpl_scene(t,p);props=G.properties(original);xyz=G.vertices(original)
        for i in 1:G.ntriangles(original)
            props[:organ_kind][i]==:leaf && continue
            append!(vertices,xyz[3i-2:3i]);push!(ids,props[:organ_id][i])
            push!(kinds,props[:organ_kind][i]);push!(counts,1.)
        end
    end
    isempty(vertices) && throw(ArgumentError("virtual scene has no surfaces"))
    mesh=G.Mesh(vertices)
    G.add_property!(mesh,:organ_id,ids);G.add_property!(mesh,:organ_kind,kinds)
    G.add_property!(mesh,:cohort_count,counts)
    metadata=Dict{String,Any}("geometry"=>"virtual leaf centres in upper half ellipsoid",
        "spatial_distribution"=>"uniform volume, scenario assumption",
        "leaf_normal_distribution"=>"spherical, uniform azimuth, scenario assumption",
        "centre_m"=>collect(g.centre),"radii_m"=>collect(g.radii),"seed"=>g.seed,
        "segments"=>g.segments,"obstacles"=>String(g.obstacles),"provenance"=>g.provenance,
        "total_leaf_area_m2"=>sum(r.area_m2 for r in leaf_records),
        "allocation"=>"ceil(count) virtual leaves per cohort, equal areas; exact cohort total area preserved",
        "hydraulic_attachment"=>"original physiological parent retained; sampled positions do not reconstruct fine branches",
        "structural_validation"=>"not a measured canopy reconstruction",
        "implementation_sha256"=>bytes2hex(sha256(read(@__FILE__))))
    (mesh=mesh,owner_ids=owners,metadata=metadata,leaf_records=leaf_records)
end
