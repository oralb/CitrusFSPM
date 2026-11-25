using Test, LinearAlgebra
include("../src/simulation/reproductive_geometry.jl")
import .Phase1ReproductiveGeometry as R
const V=R.G.Vec
@testset "Fruit cannot penetrate the middle or edge of a blade" begin
    frame=(u=V(1.,0.,0.),v=V(0.,1.,0.),w=V(0.,0.,1.))
    parent=(base=V(0.,0.,-.07),tip=V(0.,0.,0.),radius_m=.001)
    r=.012
    before=R.fruit_display_placement(frame,1,parent,r,[])
    c=before.centre
    # All rim vertices are outside the sphere, while the centre of the blade traverses the fruit.
    a=V(.05,0.,0.);b=V(0.,.023,0.)
    leaf=(centre=c,major=a,minor=b,petiole_start=c-1.3a,petiole_end=c-a)
    obstacles=R.canopy_obstacles((leaves=[leaf],wood=[parent]))
    blade=only(obstacles.blades)
    @test all(v->norm(v-c)>r,blade.rim)
    @test R.touches_blade(c,r,blade)
    @test R.touches_blade(c+a+V(.5r,0.,0.),r,blade)
    @test !R.touches_blade(c+V(0.,0.,.05),r,blade)
    after=R.fruit_display_placement(frame,1,parent,r,[];obstacles)
    @test after.centre != before.centre
    @test after.pedicel_base==before.pedicel_base
    @test norm(after.centre-after.pedicel_tip)≈r
    @test after==R.fruit_display_placement(frame,1,parent,r,[];obstacles)
    @test !R.touches_blade(after.centre,r,blade)
    placed=[merge(after,(radius_m=r,))]
    bpose=R.fruit_display_placement(frame,2,parent,.009,placed;obstacles)
    @test norm(bpose.centre-after.centre)>r+.009
    @test sqrt(R.segment_distance2(after.centre,bpose.pedicel_base,bpose.pedicel_tip))>r+R.pedicel_radius(.009)
    @test sqrt(R.segment_distance2(bpose.centre,after.pedicel_base,after.pedicel_tip))>.009+R.pedicel_radius(r)
end
