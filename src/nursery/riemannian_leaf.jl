module RiemannianLeaf

using LinearAlgebra: cross, dot, norm, normalize
import PlantGeomPrimitives as G

export BladeShape, blade_shape, blade_template, RiemannianTurtle, forward, turn, turtle_position, turtle_heading

const V3 = G.Vec{Float64}
const INSERTION_FRACTION = 0.85   # vein layout only; places each lateral insertion below its rim point

"""
Citrus leaf blade drawn by a small Riemannian L-system (Godin and Boudon 2025,
Quantitative Plant Biology 6:e38, doi:10.1017/qpb.2025.10014).

The turtle lives on a curved blade surface S(u,v). `F` follows a geodesic, the
straightest line of the surface, by solving the geodesic initial value problem.
`+` and `-` rotate the heading inside the tangent plane. The apex of the L-system
lays the midrib and leaves a pair of lateral veins at each node; the vein ends are
the leaf margin and the vein nodes become the triangles of the ray tracer.

The lengths and angles of the program are those of the existing flat blade. On a
flat surface the turtle therefore returns the same 16-sided outline; on a curved
surface the same program returns a curved leaf. The mesh is then scaled to the
leaf area already paid by the carbon balance.

Used from the paper: turtle state in surface coordinates, geodesic `F`, turning
in the tangent plane, bracketed branching. Not used: the boundary value form
(lines between two given points), surfaces that deform while the veins grow, and
NURBS patches. The surface here is an explicit formula with a bend along the
midrib, a fold on both sides of it, and a margin ripple. This file is written from
the published equations and contains no code from the authors' repository.

No citrus measurements of fold, bend or ripple were found. The shapes in
config/simulation.toml are assumptions for testing sensitivity.
"""
Base.@kwdef struct BladeShape
    fold_deg::Float64 = 0.0          # rise of each half blade from the midrib
    bend_deg::Float64 = 0.0          # turn of the midrib from base to tip, tip down
    ripple_ratio::Float64 = 0.0      # margin ripple height / half width
    ripple_waves::Float64 = 3.0      # full waves along the blade
    fold_width_ratio::Float64 = 0.05 # rounding of the fold / half width
    rim_subdivisions::Int = 2        # parts per side of the 16-sided outline
    lateral_segments::Int = 1        # vein segments between midrib and margin
    function BladeShape(fold,bend,ripple,waves,rounding,subdivisions,segments)
        all(isfinite,(fold,bend,ripple,waves,rounding)) || throw(ArgumentError("finite blade shape required"))
        0<=fold<=60 || throw(ArgumentError("fold_deg must lie in 0..60"))
        0<=bend<=180 || throw(ArgumentError("bend_deg must lie in 0..180"))
        0<=ripple<=0.5 && 0<waves<=8 || throw(ArgumentError("ripple_ratio must lie in 0..0.5 and ripple_waves in (0,8]"))
        0<rounding<=1 || throw(ArgumentError("fold_width_ratio must lie in (0,1]"))
        1<=subdivisions<=8 && 1<=segments<=16 || throw(ArgumentError("rim_subdivisions must lie in 1..8 and lateral_segments in 1..16"))
        new(fold,bend,ripple,waves,rounding,subdivisions,segments)
    end
end
triangles_per_leaf(s::BladeShape)=2*(2*(8*s.rim_subdivisions-1)*s.lateral_segments)

"Read the named shape from a `[leaf_surface]` settings table; `nothing` when disabled."
function blade_shape(table)
    isnothing(table) && return nothing
    get(table,"enabled",false) || return nothing
    name=table["shape"]
    shapes=table["shapes"]
    haskey(shapes,name) || throw(ArgumentError("unknown leaf surface shape: $name"))
    common=Dict(Symbol(k)=>v for (k,v) in table if k ∉ ("enabled","shape","shapes","status","sources"))
    BladeShape(;merge(common,Dict(Symbol(k)=>v for (k,v) in shapes[name]))...)
end

"""
Blade surface in units of the caller. u runs along the midrib, v across the blade.
S(u,v) = C(u) + v*e + h(u,v)*N(u), with C a circular arc, N its upper normal and
h the height from fold and ripple. Flat when bend, fold and ripple are zero.
"""
struct BladeSurface
    curvature::Float64
    fold_slope::Float64
    fold_width::Float64
    ripple_height::Float64
    ripple_rate::Float64
    half_width::Float64
end
function BladeSurface(shape::BladeShape,length_m,half_width)
    BladeSurface(deg2rad(shape.bend_deg)/length_m,tand(shape.fold_deg),shape.fold_width_ratio*half_width,
        shape.ripple_ratio*half_width,2pi*shape.ripple_waves/length_m,half_width)
end

"Position and first and second derivatives of a surface at (u,v)."
function jet(s::BladeSurface,u,v)
    k=s.curvature;sine,cosine=sincos(k*u)
    T=V3(cosine,0.,-sine);N=V3(sine,0.,cosine);e=V3(0.,1.,0.)
    C=iszero(k) ? V3(u,0.,0.) : V3(sine/k,0.,-(1-cosine)/k)
    x=v/s.fold_width;root=hypot(1.,x)
    q=v/s.half_width;wave,slope=sincos(s.ripple_rate*u);r=s.ripple_height
    h=s.fold_slope*s.fold_width*(root-1)+r*q^2*wave
    hu=r*q^2*s.ripple_rate*slope
    huu=-r*q^2*s.ripple_rate^2*wave
    hv=s.fold_slope*x/root+2r*q/s.half_width*wave
    huv=2r*q/s.half_width*s.ripple_rate*slope
    hvv=s.fold_slope/(s.fold_width*root^3)+2r/s.half_width^2*wave
    (S=C+v*e+h*N,u=(1+k*h)*T+hu*N,v=e+hv*N,
        uu=2k*hu*T+(huu-k*(1+k*h))*N,uv=k*hv*T+huv*N,vv=hvv*N)
end

"Coordinates of a tangent vector, solved with the metric tensor."
function coordinates(J,tangent)
    E=dot(J.u,J.u);F=dot(J.u,J.v);H=dot(J.v,J.v);det=E*H-F^2
    a=dot(J.u,tangent);b=dot(J.v,tangent)
    (H*a-F*b)/det,(E*b-F*a)/det
end

"Geodesic equation: the acceleration has no component in the tangent plane."
function geodesic_rate(surface,state)
    u,v,du,dv=state
    J=jet(surface,u,v)
    ddu,ddv=coordinates(J,-(du^2*J.uu+2du*dv*J.uv+dv^2*J.vv))
    (du,dv,ddu,ddv)
end

"Turtle on a surface: position (u,v) and unit heading (du,dv) in surface coordinates."
struct RiemannianTurtle{S}
    surface::S
    u::Float64
    v::Float64
    du::Float64
    dv::Float64
    function RiemannianTurtle(surface::S,u,v,du,dv) where {S}
        J=jet(surface,u,v);speed=norm(du*J.u+dv*J.v)
        isfinite(speed) && speed>0 || throw(ArgumentError("nonzero turtle heading required"))
        new{S}(surface,u,v,du/speed,dv/speed)
    end
end
turtle_position(t::RiemannianTurtle)=jet(t.surface,t.u,t.v).S
turtle_heading(t::RiemannianTurtle)=(J=jet(t.surface,t.u,t.v);t.du*J.u+t.dv*J.v)

"`F(distance)`: follow the geodesic from the current heading (Runge-Kutta 4)."
function forward(t::RiemannianTurtle,distance;steps=24)
    state=(t.u,t.v,t.du,t.dv);h=distance/steps
    for _ in 1:steps
        k1=geodesic_rate(t.surface,state)
        k2=geodesic_rate(t.surface,state .+ h/2 .* k1)
        k3=geodesic_rate(t.surface,state .+ h/2 .* k2)
        k4=geodesic_rate(t.surface,state .+ h .* k3)
        state=state .+ h/6 .* (k1 .+ 2 .* k2 .+ 2 .* k3 .+ k4)
    end
    RiemannianTurtle(t.surface,state...)
end

"`+(angle)`: turn left inside the tangent plane."
function turn(t::RiemannianTurtle,angle)
    J=jet(t.surface,t.u,t.v);heading=t.du*J.u+t.dv*J.v
    left=cross(normalize(cross(J.u,J.v)),heading)
    RiemannianTurtle(t.surface,t.u,t.v,coordinates(J,cos(angle)*heading+sin(angle)*left)...)
end

"Lengths and angles of the veins, measured on the flat 16-sided blade of half axes a and b."
function vein_plan(shape::BladeShape,a,b)
    corner(k)=(a*cos(k*pi/8),b*sin(k*pi/8))
    rim=Tuple{Float64,Float64}[]
    for k in 8:-1:1, j in 0:shape.rim_subdivisions-1
        f=j/shape.rim_subdivisions
        push!(rim,(1-f).*corner(k).+f.*corner(k-1))
    end
    popfirst!(rim)   # the petiole end is the axiom, not a lateral
    start=-a;laterals=NamedTuple[]
    for (x,y) in rim
        node=-a+INSERTION_FRACTION*(x+a)
        push!(laterals,(internode=node-start,angle=atan(y,x-node),length=hypot(y,x-node)))
        start=node
    end
    (laterals=laterals,tip=a-start,segments=shape.lateral_segments)
end

# L-system modules are (symbol,value). A(i) is the apex and V(l) a lateral vein.
const Module_ = Tuple{Symbol,Float64}
function produce(plan,(symbol,value)::Module_)
    if symbol===:A
        i=Int(value)
        i>length(plan.laterals) && return Module_[(:F,plan.tip)]
        l=plan.laterals[i]
        return Module_[(:F,l.internode),(:push,0.),(:turn,l.angle),(:V,l.length),(:pop,0.),
            (:push,0.),(:turn,-l.angle),(:V,l.length),(:pop,0.),(:A,i+1.)]
    elseif symbol===:V
        return fill((:F,value/plan.segments),plan.segments)
    end
    Module_[(symbol,value)]
end

"Rewrite the axiom A(1) until only turtle commands remain."
function derive(plan)
    word=Module_[(:A,1.)]
    while any(m->m[1] in (:A,:V),word)
        word=reduce(vcat,(produce(plan,m) for m in word))
    end
    word
end

"Interpret the word on a surface. Returns the vein nodes: midrib first, then left/right laterals."
function interpret(word,turtle)
    axes=[[turtle_position(turtle)]];current=1;stack=Tuple{typeof(turtle),Int}[]
    for (symbol,value) in word
        if symbol===:F
            turtle=forward(turtle,value);push!(axes[current],turtle_position(turtle))
        elseif symbol===:turn
            turtle=turn(turtle,value)
        elseif symbol===:push
            push!(stack,(turtle,current));push!(axes,[turtle_position(turtle)]);current=length(axes)
        else
            turtle,current=pop!(stack)
        end
    end
    axes
end

"""
Triangles of one blade of unit area as consecutive corners, in the leaf frame:
x along the chord from petiole to tip, y to the left, z along the upper normal.
The petiole end is the origin and the chord keeps the direction of the flat blade,
so that a bend changes the shape and not the mean direction of the leaf.
"""
function blade_template(shape::BladeShape,aspect)
    a=sqrt(aspect/(8sin(pi/8)));b=a/aspect
    plan=vein_plan(shape,a,b)
    surface=BladeSurface(shape,2a,b)
    axes=interpret(derive(plan),RiemannianTurtle(surface,0.,0.,1.,0.))
    midrib=axes[1];n=length(plan.laterals);m=shape.lateral_segments
    corners=V3[]
    for side in (1,2)
        # Counterclockwise from the upper side, as in the flat fan.
        add(p,q,r)=side==1 ? append!(corners,(p,q,r)) : append!(corners,(p,r,q))
        vein(i)=axes[1+2(i-1)+side]
        for j in 1:m
            add(midrib[1],vein(1)[j],vein(1)[j+1])
            add(midrib[end],vein(n)[j+1],vein(n)[j])
        end
        for i in 1:n-1, j in 1:m
            p,q=vein(i),vein(i+1)
            add(p[j],q[j],q[j+1]);add(p[j],q[j+1],p[j+1])
        end
    end
    sine,cosine=sincos(deg2rad(shape.bend_deg)/2)
    level(p)=V3(cosine*p[1]-sine*p[3],p[2],sine*p[1]+cosine*p[3])
    area=sum(norm(cross(corners[i+1]-corners[i],corners[i+2]-corners[i])) for i in 1:3:length(corners))/2
    corners=[level(p)/sqrt(area) for p in corners]
    length(corners)==3triangles_per_leaf(shape) || error("unexpected blade mesh size")
    (corners=corners,surface_to_flat_area=area)
end

end
