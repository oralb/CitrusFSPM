function _connected_vector(x,name)
    length(x)==3 || throw(ArgumentError("$name requires three coordinates"))
    v=Tuple(Float64.(x))
    all(isfinite,v) || throw(ArgumentError("$name must be finite"))
    v
end

function _connected_unit(x,name)
    v=_connected_vector(x,name); n=norm(collect(v))
    isfinite(n) && n>0 || throw(ArgumentError("$name must be nonzero with finite norm"))
    vscale(v,inv(n))
end

_connected_cross(a,b)=Tuple(cross(collect(a),collect(b)))
_connected_close(a,b)=all(isapprox(a[i],b[i];rtol=1.e-10,atol=1.e-12) for i in 1:3)

"""
    parent_frame(axis, radial_reference)

Return a right-handed orthonormal frame `(u,v,w)`, with `w` along the supplied
parent axis. `u` is the projection of the explicitly supplied radial reference
onto its perpendicular plane, and `v = w × u`. No global azimuth, branching
angle, phyllotaxis or species-specific orientation is inferred. A parallel or
numerically indistinguishable reference is rejected.
"""
function parent_frame(axis,radial_reference)
    w=_connected_unit(axis,"parent axis")
    reference=_connected_unit(radial_reference,"radial reference")
    projected=vadd(reference,vscale(w,-vdot(reference,w)))
    norm(collect(projected))>1.e-12 || throw(ArgumentError("radial reference is parallel to parent axis"))
    u=_connected_unit(projected,"projected radial reference")
    v=_connected_cross(w,u)
    (u=u,v=v,w=w)
end

"""
    parent_relative_direction(frame; polar_rad, azimuth_rad)

Pure coordinate transform: polar angle is measured from the parent `w` axis,
and azimuth runs from `u` toward `v`. Both angles are required, in radians.
The function does not modify a Tree or select a biological angle.
"""
function parent_relative_direction(frame;polar_rad::Real,azimuth_rad::Real)
    all(k->hasproperty(frame,k),(:u,:v,:w)) || throw(ArgumentError("frame requires u, v and w"))
    u=_connected_vector(frame.u,"frame u");v=_connected_vector(frame.v,"frame v")
    w=_connected_vector(frame.w,"frame w")
    all(x->isapprox(vdot(x,x),1.;rtol=1.e-10), (u,v,w)) &&
        all(x->abs(x)<=1.e-10,(vdot(u,v),vdot(v,w),vdot(w,u))) &&
        _connected_close(_connected_cross(u,v),w) ||
        throw(ArgumentError("frame must be orthonormal and right-handed"))
    theta=Float64(polar_rad);phi=Float64(azimuth_rad)
    isfinite(theta) && 0<=theta<=pi && isfinite(phi) ||
        throw(ArgumentError("polar_rad must be in [0, pi] and azimuth_rad finite"))
    vadd(vadd(vscale(u,sin(theta)*cos(phi)),vscale(v,sin(theta)*sin(phi))),vscale(w,cos(theta)))
end

"""
An explicit absolute-world leaf pose for one frozen geometry snapshot, in metres.

`attachment_m` and `parent_wood_id` record the expected physiological attachment:
the scene builder checks them against `leaf_position(t,l)` and its parent ID.
`lamina_base_m` is the proximal end of the lamina, connected to that attachment
by an explicit straight petiole *record*. `major_direction` points from the
lamina base toward the distal tip. It must be perpendicular to `normal`.
Both vectors are normalized; roundoff in an already orthogonal pair is removed.
`aspect_ratio` is lamina length/width. Area comes from the individual Leaf state.

These are absolute poses, not a growth or tropism rule. Re-supply poses when
attachments move. A changed parent orientation with an unchanged attachment is
not detectable as staleness: absolute orientation remains caller-prescribed.
No petiole radius, optical surface, carbon stock or hydraulic edge is created.
"""
struct ExplicitLeafPose
    leaf_id::Int
    parent_wood_id::Int
    attachment_m::V3
    lamina_base_m::V3
    major_direction::V3
    normal::V3
    aspect_ratio::Float64
    provenance::String
    function ExplicitLeafPose(;leaf_id::Integer,parent_wood_id::Integer,attachment_m,
                              lamina_base_m,major_direction,normal,aspect_ratio::Real,
                              provenance::AbstractString)
        leaf_id>0 && parent_wood_id>0 || throw(ArgumentError("leaf and parent IDs must be positive"))
        a=_connected_vector(attachment_m,"attachment_m")
        b=_connected_vector(lamina_base_m,"lamina_base_m")
        m=_connected_unit(major_direction,"major direction");n=_connected_unit(normal,"leaf normal")
        abs(vdot(m,n))<=1.e-10 || throw(ArgumentError("major direction and leaf normal must be orthogonal"))
        m=_connected_unit(vadd(m,vscale(n,-vdot(m,n))),"orthogonal major direction")
        aspect=Float64(aspect_ratio)
        isfinite(aspect) && aspect>0 || throw(ArgumentError("aspect ratio must be positive and finite"))
        isempty(strip(provenance)) && throw(ArgumentError("leaf pose provenance is required"))
        new(Int(leaf_id),Int(parent_wood_id),a,b,m,n,aspect,String(provenance))
    end
end

function _connected_tree_contract(t::Tree,obstacles)
    isempty(t.wood) && throw(ArgumentError("connected scene needs a root wood segment"))
    ids=[w.id for w in t.wood]
    append!(ids,(l.id for l in t.leaves));append!(ids,(f.id for f in t.fruits))
    all(>(0),ids) && length(unique(ids))==length(ids) || throw(ArgumentError("organ IDs must be positive and unique"))
    t.wood[1].alive && t.wood[1].parent==0 || throw(ArgumentError("wood index 1 must be the live root"))
    for (i,w) in enumerate(t.wood)
        w.alive || continue
        w.count==1 || throw(ArgumentError("connected scene requires individual wood count == 1"))
        all(x->isfinite(x) && x>0,(w.length,w.radius)) || throw(ArgumentError("wood length/radius must be positive and finite"))
        base=_connected_vector(w.base,"wood base");tip=_connected_vector(w.tip,"wood tip")
        direction=_connected_vector(w.direction,"wood direction")
        isapprox(vdot(direction,direction),1.;rtol=1.e-10) || throw(ArgumentError("wood direction must be unit length"))
        _connected_close(tip,vadd(base,vscale(direction,w.length))) || throw(ArgumentError("wood tip disagrees with base, direction and length"))
        if i!=1
            1<=w.parent<i || throw(ArgumentError("wood parents must precede children; cycles, extra roots and dangling parents are invalid"))
            t.wood[w.parent].alive || throw(ArgumentError("live wood cannot descend from dead wood"))
            _connected_close(base,t.wood[w.parent].tip) || throw(ArgumentError("child wood base is disconnected from parent tip"))
        end
    end
    for l in t.leaves
        l.alive || continue
        l.count==1 || throw(ArgumentError("connected scene requires individual leaf count == 1; no automatic cohort expansion"))
        isfinite(l.area) && l.area>0 || throw(ArgumentError("leaf area must be positive and finite"))
        1<=l.parent<=length(t.wood) && t.wood[l.parent].alive || throw(ArgumentError("leaf parent must be live wood"))
        isfinite(l.position_fraction) && 0<=l.position_fraction<=1 || throw(ArgumentError("leaf position_fraction must lie in [0,1]"))
    end
    for f in t.fruits
        f.alive || continue
        1<=f.parent<=length(t.wood) && t.wood[f.parent].alive || throw(ArgumentError("fruit parent must be live wood"))
        obstacles==:explicit_organs && f.count!=1 && throw(ArgumentError("explicit fruit obstacles require count == 1"))
    end
    nothing
end

"""
    connected_leaf_scene(t, p, poses; segments, obstacles, provenance)

Build a read-only radiation scene from a connected, individual-organ Tree and
one ExplicitLeafPose per live Leaf. `segments` must be even and at least eight;
polygon scaling preserves each leaf's exact one-sided physiological area.
`obstacles=:explicit_organs` includes the existing wood/fruit surfaces;
`:none` explicitly selects a leaf-only diagnostic. Neither option adds petiole
surfaces. All optical coefficients remain the responsibility of the caller.

Returned owner_ids map radiation IDs directly to physiological leaf IDs.
attachment_records contain straight petiole endpoints for display/QA only.
No mass, water, hydraulic edge, organ birth or Tree field is modified. This does
not reconstruct missing axes, expand cohorts or adopt a species architecture.
The existing hydraulic attachment/gravity convention is unchanged.
"""
function connected_leaf_scene(t::Tree,p::Parameters,poses::Union{AbstractVector,Tuple};
                              segments::Integer,obstacles::Symbol,provenance::AbstractString)
    segments>=8 && iseven(segments) || throw(ArgumentError("leaf segments must be even and at least eight"))
    obstacles in (:explicit_organs,:none) || throw(ArgumentError("declare :explicit_organs or :none obstacles"))
    isempty(strip(provenance)) && throw(ArgumentError("connected scene provenance is required"))
    all(x->x isa ExplicitLeafPose,poses) || throw(ArgumentError("every pose must be an ExplicitLeafPose"))
    _connected_tree_contract(t,obstacles)
    leaves=sort([l for l in t.leaves if l.alive];by=l->l.id)
    poseids=[x.leaf_id for x in poses]
    length(unique(poseids))==length(poseids) || throw(ArgumentError("duplicate leaf pose ID"))
    Set(poseids)==Set(l.id for l in leaves) || throw(ArgumentError("poses must cover exactly the live physiological leaves"))
    byid=Dict(x.leaf_id=>x for x in poses)
    G=PlantGeomPrimitives;vertices=G.Vec{Float64}[]
    ids=Int[];kinds=Symbol[];counts=Float64[]
    owners=Dict{Int,Int}();leaf_records=NamedTuple[];attachment_records=NamedTuple[]
    for l in leaves
        pose=byid[l.id];parent=t.wood[l.parent];attachment=leaf_position(t,l)
        pose.parent_wood_id==parent.id || throw(ArgumentError("leaf $(l.id) pose has a stale or incorrect parent ID"))
        _connected_close(pose.attachment_m,attachment) || throw(ArgumentError("leaf $(l.id) attachment moved: re-supply the absolute leaf pose for the current snapshot"))
        a=sqrt(2l.area*pose.aspect_ratio/(segments*sin(2pi/segments)));b=a/pose.aspect_ratio
        all(x->isfinite(x) && x>0,(a,b)) || throw(ArgumentError("leaf polygon dimensions are nonfinite or degenerate"))
        major=G.Vec(pose.major_direction...);normal=G.Vec(pose.normal...)
        minor=cross(normal,major);base=G.Vec(pose.lamina_base_m...);centre=base+a*major
        rim=[k==segments÷2 ? base : centre+a*cos(2pi*k/segments)*major+b*sin(2pi*k/segments)*minor
             for k in 0:segments-1]
        firstvertex=length(vertices)+1
        for k in 1:segments
            append!(vertices,(centre,rim[k],rim[k==segments ? 1 : k+1]))
            push!(ids,l.id);push!(kinds,:leaf);push!(counts,1.)
        end
        area=sum(G.areas(G.Mesh(vertices[firstvertex:end])))
        isapprox(area,l.area;rtol=1.e-10,atol=0.) || throw(ArgumentError("leaf area cannot be represented accurately at the supplied coordinates"))
        owners[l.id]=l.id
        push!(leaf_records,(radiation_leaf_id=l.id,physiological_leaf_id=l.id,
            physiological_parent_wood_id=parent.id,attachment_m=attachment,
            lamina_base_m=pose.lamina_base_m,centre_m=Tuple(centre),
            major_direction=pose.major_direction,normal=pose.normal,aspect_ratio=pose.aspect_ratio,
            area_m2=area,provenance=pose.provenance))
        push!(attachment_records,(leaf_id=l.id,parent_wood_id=parent.id,
            position_fraction=l.position_fraction,proximal_m=attachment,distal_m=pose.lamina_base_m,
            length_m=norm(base-G.Vec(attachment...)),representation="line segment metadata only"))
    end
    if obstacles==:explicit_organs
        turtle=PGT.Turtle(Float64)
        for w in sort([w for w in t.wood if w.alive];by=w->w.id)
            PGT.feed!(turtle,VPLWood(w.id,w.base,w.direction,w.length,w.radius,1.),nothing)
        end
        for f in sort([f for f in t.fruits if f.alive];by=f->f.id)
            g=fruit_geometry(f,p)
            PGT.feed!(turtle,VPLFruit(f.id,t.wood[f.parent].tip,g.diameter,g.height,1.),nothing)
        end
        original=G.Mesh(turtle);props=G.properties(original)
        append!(vertices,G.vertices(original));append!(ids,props[:organ_id])
        append!(kinds,props[:organ_kind]);append!(counts,props[:cohort_count])
    end
    isempty(vertices) && throw(ArgumentError("connected scene has no surfaces"))
    mesh=G.Mesh(vertices)
    G.add_property!(mesh,:organ_id,ids);G.add_property!(mesh,:organ_kind,kinds)
    G.add_property!(mesh,:cohort_count,counts)
    all(v->all(isfinite,v),G.vertices(mesh)) && all(x->isfinite(x) && x>0,G.areas(mesh)) ||
        throw(ArgumentError("connected scene contains invalid triangles"))
    metadata=Dict{String,Any}("geometry"=>"connected Tree axes and explicit absolute leaf poses",
        "geometry_units"=>"m","segments"=>Int(segments),"obstacles"=>String(obstacles),
        "provenance"=>String(provenance),"pose_coordinates"=>"absolute world snapshot; re-supply after attachment motion",
        "leaf_area_convention"=>"single lamina, one-sided; exact individual Leaf.area",
        "total_leaf_area_m2"=>sum((r.area_m2 for r in leaf_records);init=0.),
        "petioles"=>"attachment line records only; no optical surface, carbon mass or hydraulic edge",
        "hydraulic_attachment"=>"unchanged physiological parent index; existing parent-tip gravity convention",
        "physiological_mutation"=>false,"structural_validation"=>"input consistency only; not biological validation",
        "implementation_sha256"=>bytes2hex(sha256(read(@__FILE__))))
    (mesh=mesh,owner_ids=owners,metadata=metadata,leaf_records=leaf_records,attachment_records=attachment_records)
end

"""
    AttachedLeafPose(; leaf_id, parent_wood_id, petiole_offset_local_m,
                       major_local, normal_local, aspect_ratio, provenance)

Caller-specified leaf orientation and petiole offset in the supporting wood's
local frame. Resolving this record uses the current attachment and Leaf.area;
it does not retain stale world coordinates as the wood elongates or rotates.
The local offset is fixed until the caller explicitly changes it. This is a
coordinate/attachment contract, not a petiole growth, tropism or bud rule.
No orientation, organ count, birth/death policy, or biological coefficient is
inferred. New leaves require new explicit records; removed leaves require the
caller to remove their records. Physiological cohorts are not expanded.
"""
struct AttachedLeafPose
    leaf_id::Int
    parent_wood_id::Int
    petiole_offset_local_m::V3
    major_local::V3
    normal_local::V3
    aspect_ratio::Float64
    provenance::String
    function AttachedLeafPose(;leaf_id::Integer,parent_wood_id::Integer,
                              petiole_offset_local_m,major_local,normal_local,
                              aspect_ratio::Real,provenance::AbstractString)
        checked=ExplicitLeafPose(;leaf_id,parent_wood_id,attachment_m=(0.,0.,0.),
            lamina_base_m=petiole_offset_local_m,major_direction=major_local,
            normal=normal_local,aspect_ratio,provenance)
        new(checked.leaf_id,checked.parent_wood_id,checked.lamina_base_m,
            checked.major_direction,checked.normal,checked.aspect_ratio,checked.provenance)
    end
end

"""
Resolve parent-local poses for the current live leaves without modifying Tree.
`frame_provider(t, parent_wood)` is required and must be read-only. Its frame
must be right-handed, orthonormal, and aligned with the current parent axis;
the caller supplies the radial/twist convention. The returned ExplicitLeafPose
values belong only to this instant. Call again after growth or attachment motion.
"""
function resolve_attached_leaf_poses(t::Tree,poses::Union{AbstractVector,Tuple};frame_provider)
    all(x->x isa AttachedLeafPose,poses) || throw(ArgumentError("every attached pose must be an AttachedLeafPose"))
    leaves=sort([l for l in t.leaves if l.alive];by=l->l.id)
    ids=[pose.leaf_id for pose in poses]
    length(unique(ids))==length(ids) || throw(ArgumentError("duplicate attached leaf pose ID"))
    Set(ids)==Set(l.id for l in leaves) || throw(ArgumentError("attached poses must cover exactly the current live leaves, including new births"))
    byid=Dict(pose.leaf_id=>pose for pose in poses)
    resolved=ExplicitLeafPose[]
    for leaf in leaves
        1<=leaf.parent<=length(t.wood) || throw(ArgumentError("leaf parent index is invalid"))
        parent=t.wood[leaf.parent];pose=byid[leaf.id]
        parent.alive && parent.id==pose.parent_wood_id || throw(ArgumentError("attached leaf pose has a dead or changed parent"))
        frame=frame_provider(t,parent)
        # Reuse the strict frame validation; zero polar returns its w axis.
        axis=parent_relative_direction(frame;polar_rad=0.,azimuth_rad=0.)
        _connected_close(axis,_connected_unit(parent.direction,"parent axis")) ||
            throw(ArgumentError("supplied local frame is not aligned with the current supporting wood"))
        transform(v)=vadd(vadd(vscale(Tuple(Float64.(frame.u)),v[1]),
                              vscale(Tuple(Float64.(frame.v)),v[2])),vscale(axis,v[3]))
        attachment=leaf_position(t,leaf)
        push!(resolved,ExplicitLeafPose(;leaf_id=leaf.id,parent_wood_id=parent.id,
            attachment_m=attachment,lamina_base_m=vadd(attachment,transform(pose.petiole_offset_local_m)),
            major_direction=transform(pose.major_local),normal=transform(pose.normal_local),
            aspect_ratio=pose.aspect_ratio,provenance=pose.provenance))
    end
    resolved
end

"""
Build a fresh connected radiation scene from current organ states and explicit
local poses. Local frames are re-evaluated on every call, lamina area follows the
physiological Leaf.area, and parent links follow the current Tree. All count-one
and optical-obstacle contracts of connected_leaf_scene remain in force. This
adapter supplies moving geometry; it does not decide where new leaves appear.
"""
function attached_leaf_scene(t::Tree,p::Parameters,poses::Union{AbstractVector,Tuple};
                             frame_provider,segments::Integer,obstacles::Symbol,
                             provenance::AbstractString)
    resolved=resolve_attached_leaf_poses(t,poses;frame_provider)
    scene=connected_leaf_scene(t,p,resolved;segments,obstacles,provenance)
    scene.metadata["geometry"]="connected Tree axes with explicitly supplied parent-local leaf poses"
    scene.metadata["pose_coordinates"]="resolved afresh from current parent frame and attachment; area from Leaf.area"
    scene.metadata["local_pose_policy"]="caller-specified fixed local offsets/orientations; no growth, tropism, birth or cohort-expansion rule inferred"
    scene
end
