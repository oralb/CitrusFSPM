module AnnualGeometry

using LinearAlgebra
import PlantGeomPrimitives as G
include("riemannian_leaf.jl")
using .RiemannianLeaf: BladeShape, blade_shape, blade_template

export build_connected_geometry, geometry_frame, blade_shape

# Existing source-labelled nursery geometry, not new anatomical measurements.
# research/evergreen_cycle_20261114/scenario.json, initial_geometry/new_leaf_geometry.
const LEGACY_ASPECT = 2.245647058823529
const LEGACY_PETIOLE_M = 0.024844185639515393
const LEGACY_WEIGHTS = [0.0478685257122646,0.03676176112939589,0.028232059818556476,
    0.021681474910656685,0.01665079903211508,0.012787373070805873,0.009820364160097633,
    0.007541779824748035,0.005791887347323281,0.0044480162274167494,0.0034159587666197106]

function checked(x,name;positive=false,nonnegative=false)
    x isa Real && !(x isa Bool) && isfinite(x) || throw(ArgumentError("finite $name required"))
    (!positive || x>0) && (!nonnegative || x>=0) || throw(ArgumentError("invalid $name"))
    Float64(x)
end

function axis_frame(parent,polar,azimuth)
    θ=deg2rad(checked(polar,"branch polar"));φ=deg2rad(checked(azimuth,"branch azimuth"))
    0<=θ<=pi || throw(ArgumentError("branch polar outside 0..180 degrees"))
    u,v,w=parent.u,parent.v,parent.w
    radial=cos(φ)*u+sin(φ)*v;tangent=-sin(φ)*u+cos(φ)*v
    (u=cos(θ)*radial-sin(θ)*w,v=tangent,w=sin(θ)*radial+cos(θ)*w)
end

"""Pure paid-size geometry. All coordinates are metres and areas square metres.

Shoots require id,parent_id,node_rank,length_m,radius_m,polar_deg,azimuth_deg,
node_count. One parent_id==0 initial axis is required. Records may arrive in any
order. Initial internodes are uniform; child11-node axes reuse the explicit
legacy taper unless the caller supplies `internode_weights`. Leaves require
id,shoot_id,node_rank,area_m2,capacity; optional born_on/age_days/season are retained.
Zero-area leaves remain absent from the optical mesh. All positive areas use
16 equal-angle triangles with EXACT polygon area, not an ellipse approximation.
An optional `leaf_shape` replaces that flat fan with a curved blade of the same
paid area drawn by the Riemannian L-system in `riemannian_leaf.jl`. The leaf record
(centre, major, minor) stays the flat reference frame in both cases, so blade
height, width and attachment do not change with the shape.

This function does not infer growth, biomass, organ birth, leaf age or hydraulics.
The caller supplies already-paid lengths/radii/areas. Rootstock is a labelled
display attachment, not a reconstructed root architecture. Optical mesh is leaf
only: branch/fruit shading remains outside the reused radiation approximation.
"""
function build_connected_geometry(shoots,leaves; base_z_m=0.10,
        rootstock_radius_m=0.006,leaf_polar_deg=60.,phyllotaxis_deg=135.,
        petiole_m=LEGACY_PETIOLE_M,aspect_ratio=LEGACY_ASPECT,leaf_shape=nothing)
    basez=checked(base_z_m,"rootstock length";positive=true)
    rootr=checked(rootstock_radius_m,"rootstock radius";positive=true)
    petiole=checked(petiole_m,"petiole length";nonnegative=true)
    aspect=checked(aspect_ratio,"leaf aspect";positive=true)
    polar=deg2rad(checked(leaf_polar_deg,"leaf polar"));0<=polar<=pi || error("invalid leaf polar")
    divergence=deg2rad(checked(phyllotaxis_deg,"phyllotaxis"))
    ids=[s.id for s in shoots]
    length(ids)==length(unique(ids)) && all(i->i isa Integer&&!(i isa Bool)&&i>0,ids) || error("duplicate/invalid shoot IDs")
    roots=filter(s->s.parent_id==0,shoots);length(roots)==1 || error("one initial axis required")
    leafids=[l.id for l in leaves]
    length(leafids)==length(unique(leafids)) && all(i->i isa Integer&&!(i isa Bool)&&i>0,leafids) || error("duplicate/invalid leaf IDs")
    sites=[(l.shoot_id,l.node_rank) for l in leaves]
    length(sites)==length(unique(sites)) || error("legacy topology allows one leaf per physical node")
    wood=NamedTuple[(id="rootstock",parent_id="",shoot_id=0,node_rank=0,
        base=G.Vec(0.,0.,0.),tip=G.Vec(0.,0.,basez),length_m=basez,radius_m=rootr)]
    axes=Dict{Int,Any}();nodes=Dict{Tuple{Int,Int},Any}();pending=collect(shoots)
    while !isempty(pending)
        ready=filter(s->s.parent_id==0||haskey(axes,s.parent_id),pending)
        isempty(ready) && error("cyclic or missing parent shoot")
        for s in sort(ready;by=x->x.id)
            n=s.node_count;n isa Integer&&n>0 || error("positive node count required")
            len=checked(s.length_m,"paid shoot length";positive=true)
            radius=checked(s.radius_m,"paid shoot radius";positive=true)
            if s.parent_id==0
                frame=(u=G.Vec(1.,0.,0.),v=G.Vec(0.,1.,0.),w=G.Vec(0.,0.,1.))
                base=G.Vec(0.,0.,basez);parent_id="rootstock"
            else
                haskey(nodes,(s.parent_id,s.node_rank)) || error("child attachment node not found")
                base=nodes[(s.parent_id,s.node_rank)].tip
                parent_id=nodes[(s.parent_id,s.node_rank)].id
                frame=axis_frame(axes[s.parent_id].frame,s.polar_deg,s.azimuth_deg)
            end
            weights=hasproperty(s,:internode_weights) ? s.internode_weights :
                s.parent_id==0 ? ones(n) : n==11 ? LEGACY_WEIGHTS :
                throw(ArgumentError("explicit weights required for nonlegacy node count"))
            length(weights)==n && all(x->x isa Real&&isfinite(x)&&x>0,weights) || error("invalid internode weights")
            start=base;denom=sum(weights)
            for rank in 1:n
                length_m=len*weights[rank]/denom;tip=start+length_m*frame.w
                id="axis$(s.id)/node$rank"
                row=(id=id,parent_id=parent_id,shoot_id=Int(s.id),node_rank=rank,
                    base=start,tip=tip,length_m=length_m,radius_m=radius)
                push!(wood,row);nodes[(s.id,rank)]=row
                start=tip;parent_id=id
            end
            axes[s.id]=(id=Int(s.id),base=base,tip=start,frame=frame,length_m=len,
                node_count=n,parent_id=s.parent_id,attachment_node_rank=s.node_rank)
        end
        readyids=Set(s.id for s in ready);filter!(s->!(s.id in readyids),pending)
    end
    blade=isnothing(leaf_shape) ? nothing : blade_template(leaf_shape,aspect).corners
    records=NamedTuple[];vertices=G.Vec{Float64}[];triangle_ids=Int[]
    for l in sort(collect(leaves);by=x->x.id)
        haskey(nodes,(l.shoot_id,l.node_rank)) || error("leaf attachment node not found")
        area=checked(l.area_m2,"paid leaf area";nonnegative=true)
        capacity=checked(l.capacity,"leaf capacity";nonnegative=true)
        capacity<=1 || error("leaf capacity exceeds one")
        area==0 && continue
        axis=axes[l.shoot_id];node=nodes[(l.shoot_id,l.node_rank)]
        φ=(l.node_rank-1)*divergence
        radial=cos(φ)*axis.frame.u+sin(φ)*axis.frame.v
        tangent=-sin(φ)*axis.frame.u+cos(φ)*axis.frame.v
        direction=cos(polar)*axis.frame.w+sin(polar)*radial
        a=sqrt(area*aspect/(8sin(pi/8)));b=a/aspect
        major=a*direction;minor=b*tangent
        petiole_end=node.tip+petiole*direction;centre=petiole_end+major
        rim=[centre+cos(k*pi/8)*major+sin(k*pi/8)*minor for k in 0:15]
        if isnothing(blade)
            for k in 1:16
                append!(vertices,(centre,rim[k],rim[k==16 ? 1 : k+1]));push!(triangle_ids,l.id)
            end
        else
            normal=cross(direction,tangent);side=sqrt(area)
            for p in blade
                push!(vertices,petiole_end+side*(p[1]*direction+p[2]*tangent+p[3]*normal))
            end
            append!(triangle_ids,fill(l.id,length(blade)÷3))
        end
        row=(id=Int(l.id),shoot_id=Int(l.shoot_id),node_rank=Int(l.node_rank),
            parent_wood_id=node.id,petiole_start=node.tip,petiole_end=petiole_end,
            centre=centre,major=major,minor=minor,area_m2=area,capacity=capacity,
            centre_x=centre[1],centre_y=centre[2],centre_z=centre[3],
            major_x=major[1],major_y=major[2],major_z=major[3],
            minor_x=minor[1],minor_y=minor[2],minor_z=minor[3],
            born_on=hasproperty(l,:born_on) ? string(l.born_on) : "",
            age_days=hasproperty(l,:age_days) ? l.age_days : -1.,
            season=hasproperty(l,:season) ? string(l.season) : "unknown")
        push!(records,row)
    end
    mesh=isempty(vertices) ? nothing : G.Mesh(vertices)
    if !isnothing(mesh)
        G.add_property!(mesh,:organ_id,triangle_ids)
        G.add_property!(mesh,:organ_kind,fill(:leaf,length(triangle_ids)))
        G.add_property!(mesh,:cohort_count,ones(Int,length(triangle_ids)))
        isapprox(sum(G.areas(mesh)),sum(l.area_m2 for l in records);atol=1e-12,rtol=1e-11) || error("mesh area mismatch")
    end
    bywood=Dict(w.id=>w for w in wood);gaps=Float64[0.]
    for w in wood
        isempty(w.parent_id)||push!(gaps,norm(w.base-bywood[w.parent_id].tip))
    end
    for l in records
        push!(gaps,norm(l.petiole_start-bywood[l.parent_wood_id].tip),norm(l.petiole_end-(l.centre-l.major)))
    end
    maximum(gaps)<=1e-12 || error("disconnected paid geometry")
    (mesh=mesh,leaves=records,wood=wood,axes=axes,leaf_shape=leaf_shape,
        attachment_residual_m=maximum(gaps),total_leaf_area_m2=sum((l.area_m2 for l in records);init=0.))
end

"""Serializable viewer frame from the same geometry used by the ray tracer."""
function geometry_frame(g;date,time_h)
    plain(r)=Dict(string(k)=>(v isa G.Vec ? collect(v) : v) for (k,v) in pairs(r))
    Dict("date"=>string(date),"time_h"=>time_h,"wood"=>plain.(g.wood),
        "leaves"=>plain.(g.leaves),"attachment_residual_m"=>g.attachment_residual_m,
        "total_leaf_area_m2"=>g.total_leaf_area_m2)
end

end
