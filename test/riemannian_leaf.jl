using Test, LinearAlgebra, TOML
module NurseryModel
include("../src/nursery/run_year.jl")
end
include("../src/simulation/reproductive_geometry.jl")
const AG=NurseryModel.AnnualGeometry
const RL=AG.RiemannianLeaf
const G=AG.G
const RG=Phase1ReproductiveGeometry
const TABLE=TOML.parsefile(joinpath(@__DIR__,"../config/simulation.toml"))["leaf_surface"]
named(shape;extra...)=AG.blade_shape(merge(TABLE,Dict("enabled"=>true,"shape"=>shape),Dict(string(k)=>v for (k,v) in extra)))

# Sphere of radius R as a test surface with known geodesics (great circles).
struct Sphere;R::Float64;end
function RL.jet(s::Sphere,u,v)
    su,cu=sincos(u);sv,cv=sincos(v);p=G.Vec
    (S=s.R*p(cv*cu,cv*su,sv),u=s.R*p(-cv*su,cv*cu,0.),v=s.R*p(-sv*cu,-sv*su,cv),
     uu=s.R*p(-cv*cu,-cv*su,0.),uv=s.R*p(sv*su,-sv*cu,0.),vv=-s.R*p(cv*cu,cv*su,sv))
end

@testset "Turtle follows geodesics and turns inside the surface" begin
    R=.7;ball=Sphere(R);start=RL.RiemannianTurtle(ball,.3,.2,.8,.5)
    once=RL.forward(start,2pi*R;steps=2000)
    @test norm(RL.turtle_position(once)-RL.turtle_position(start))<1e-8
    # Three right angles close a triangle on a sphere. The plane needs four.
    t=start
    for _ in 1:3;t=RL.turn(RL.forward(t,pi*R/2;steps=2000),pi/2);end
    @test norm(RL.turtle_position(t)-RL.turtle_position(start))<1e-8
    @test norm(RL.turtle_heading(t)-RL.turtle_heading(start))<1e-8
    # A bend without fold can be unrolled, so its geodesics are straight on the sheet.
    sheet=RL.BladeSurface(AG.BladeShape(bend_deg=70.),2.,.4)
    t=RL.turn(RL.RiemannianTurtle(sheet,.5,0.,1.,0.),.6);far=RL.forward(t,.35)
    @test far.u≈.5+.35cos(.6) && far.v≈.35sin(.6)
    # On the strongly curved blade a vein keeps unit speed and can be walked back.
    blade=RL.BladeSurface(named("strong"),2.,.4)
    t=RL.turn(RL.RiemannianTurtle(blade,.5,0.,1.,0.),1.)
    back=RL.forward(RL.turn(RL.forward(t,.35;steps=200),pi),.35;steps=200)
    @test norm(RL.turtle_heading(back))≈1
    @test norm(RL.turtle_position(back)-RL.turtle_position(t))<1e-6
    @test norm(RL.turtle_position(RL.forward(t,.35))-RL.turtle_position(RL.forward(t,.35;steps=400)))<1e-4
    # The midrib stays on the crease, also with fold and ripple.
    @test RL.forward(RL.RiemannianTurtle(blade,0.,0.,1.,0.),2.).v==0
end

shoots=[(id=1,parent_id=0,node_rank=0,length_m=.2,radius_m=.004,polar_deg=0.,azimuth_deg=0.,node_count=6)]
leaves=[(id=100+i,shoot_id=1,node_rank=i,area_m2=.0004*i,capacity=1.) for i in 1:6]
fan=AG.build_connected_geometry(shoots,leaves)
corners(g,id)=[G.vertices(g.mesh)[3(i-1)+j] for i in eachindex(G.properties(g.mesh)[:organ_id]) if G.properties(g.mesh)[:organ_id][i]==id for j in 1:3]
mesh_area(p)=sum(norm(cross(p[i+1]-p[i],p[i+2]-p[i])) for i in 1:3:length(p))/2
up(p)=sum(cross(p[i+1]-p[i],p[i+2]-p[i]) for i in 1:3:length(p))/2

@testset "The same program on a flat surface is the existing leaf" begin
    @test isnothing(AG.blade_shape(TABLE)) && isnothing(AG.blade_shape(nothing))
    @test length(corners(fan,101))==48
    flat=AG.build_connected_geometry(shoots,leaves;leaf_shape=named("flat"))
    @test flat.leaves==fan.leaves
    for l in fan.leaves
        old=corners(fan,l.id);new=corners(flat,l.id)
        @test length(new)==3RL.triangles_per_leaf(named("flat"))
        rim=unique(old[k] for k in 2:3:48)
        @test all(p->minimum(norm(p-q) for q in new)<1e-12,rim)
        @test mesh_area(new)≈l.area_m2
        @test up(new)≈up(old)
    end
    # Same outline, same rays: the tracer returns the same light on both meshes.
    C=NurseryModel.C
    optics=Dict((:leaf,l.id)=>C.PAROptics(reflectance=.1,transmittance=.05,scattering=:lambertian) for l in fan.leaves)
    beam=[C.PARBeam(kind=:direct,direction=(.3,.1,-1.),horizontal_ppfd=1000.,nrays=60_000)]
    trace(g)=C.raytrace_par(g.mesh,beam,optics;seed=7).absorbed_ppfd
    @test all(isapprox.(trace(flat),trace(fan);rtol=.03))
end

@testset "Curved blades keep area, attachment and direction" begin
    for name in ("slight","strong")
        g=AG.build_connected_geometry(shoots,leaves;leaf_shape=named(name))
        @test g.leaves==fan.leaves
        for l in g.leaves
            p=corners(g,l.id);normal=normalize(cross(l.major,l.minor));chord=normalize(l.major)
            @test mesh_area(p)≈l.area_m2
            @test minimum(norm(q-l.petiole_end) for q in p)<1e-12
            @test isapprox(normalize(up(p)),normal;atol=.01)
            tip=p[argmax([dot(q-l.petiole_end,chord) for q in p])]
            @test norm(cross(tip-l.petiole_end,chord))<1e-9
            @test dot(up(p),normal)<.98l.area_m2
        end
    end
    lift(name)=maximum(q[3] for q in RL.blade_template(named(name),AG.LEGACY_ASPECT).corners)
    @test 0==lift("flat")<lift("slight")<lift("strong")
    # Geodesics on a doubly curved blade no longer enclose the flat area.
    @test abs(RL.blade_template(named("strong"),AG.LEGACY_ASPECT).surface_to_flat_area-1)>.01
end

@testset "Mesh is fine enough for the assumed shapes" begin
    directions=[normalize([cos(p)*sin(z),sin(p)*sin(z),cos(z)]) for z in deg2rad.(10:20:70) for p in 0:pi/6:2pi-.1]
    silhouette(shape)=(p=RL.blade_template(shape,AG.LEGACY_ASPECT).corners;
        [sum(abs(dot(cross(p[i+1]-p[i],p[i+2]-p[i]),d)) for i in 1:3:length(p))/2 for d in directions])
    for name in ("slight","strong")
        coarse=silhouette(named(name));fine=silhouette(named(name;rim_subdivisions=4,lateral_segments=8))
        @test isapprox(sum(coarse),sum(fine);rtol=2e-3)
        @test all(isapprox.(coarse,fine;rtol=.03))
    end
end

@testset "Fruit keep clear of a curved blade" begin
    g=AG.build_connected_geometry(shoots,leaves;leaf_shape=named("strong"))
    obstacles=RG.canopy_obstacles(g)
    @test length(obstacles.blades)==length(leaves)*RL.triangles_per_leaf(named("strong"))
    @test length(RG.canopy_obstacles(fan).blades)==length(leaves)
    node=only(w for w in g.wood if w.shoot_id==1 && w.node_rank==2);r=.012
    place=RG.fruit_display_placement(g.axes[1].frame,2,node,r,[];obstacles)
    @test all(b->!RG.touches_blade(place.centre,r,b),obstacles.blades)
    @test RG.touches_blade(corners(g,103)[1],r,obstacles.blades[1+2*RL.triangles_per_leaf(named("strong"))])
end

@testset "Invalid shapes are rejected" begin
    @test_throws ArgumentError named("missing")
    @test_throws ArgumentError named("slight";fold_width_ratio=0.)
    @test_throws ArgumentError AG.BladeShape(bend_deg=200.)
    @test_throws ArgumentError AG.BladeShape(fold_deg=NaN)
end
