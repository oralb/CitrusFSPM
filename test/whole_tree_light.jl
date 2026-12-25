using Test, TOML, LinearAlgebra
include("../src/simulation/run_phase1.jl")
include("../src/lighting/hemisphere_light.jl")
include("../src/lighting/whole_tree_light.jl")
import PlantGeomPrimitives as G
import .WholeTreeLight as W

const LIGHT=SETTINGS["whole_tree_light"]
const HERE=G.Vec(0.,0.,1.)
surface(par,nir=par)=(;par,nir)
optic(r,t)=C.PAROptics(reflectance=r,transmittance=t,scattering=:lambertian)
# One square leaf, the smallest geometry the scene accepts.
function lone_leaf(;centre=HERE,half=.02)
    corner(x,y)=centre+G.Vec(half*x,half*y,0.)
    mesh=G.Mesh([corner(-1,-1),corner(1,-1),corner(1,1),corner(-1,-1),corner(1,1),corner(-1,1)])
    for (name,value) in ((:organ_id,[1,1]),(:organ_kind,[:leaf,:leaf]),(:cohort_count,[1,1]));G.add_property!(mesh,name,value);end
    (;mesh,leaves=[(id=1,petiole_start=centre,petiole_end=centre)],wood=NamedTuple[])
end
sky(E,n)=[C.PARBeam(kind=:diffuse,direction=p.direction,horizontal_ppfd=E*p.horizontal_weight,nrays=max(1,round(Int,n*p.horizontal_weight)))
    for p in HemisphereLight.hemisphere_patches((8,16);sky_model=:uniform_radiance)]
band(beams,leaf;range=(400.,700.))=[(id=:test,wavelength_min_nm=range[1],wavelength_max_nm=range[2],optics=Dict((:leaf,1)=>leaf),beams,provenance="test")]
trace(scene,g,bands;seed=1)=scene(C,g.mesh,bands;seed,maxiter=16,pkill=.2)

@testset "Published reflectance of soil and Tyvek" begin
    share=LIGHT["par_share_of_solar_energy"]
    # De Melo-Abreu, Snyder & Ribeiro (2002), Acta Hort. 584:73-80.
    for (name,published) in (("wet",.15),("dry",.25))
        soil=W.surface_reflectance(merge(LIGHT,Dict("ground"=>name));fruit=.63).ground
        @test share*soil.par+(1-share)*soil.nir ≈ published
        @test soil.nir ≈ 2soil.par
    end
    # Schmidt et al. (2020), Proc. SPIE 11451, 114512S: single Tyvek sheets, read off Figure 6.
    tyvek=W.surface_reflectance(merge(LIGHT,Dict("ground"=>"tyvek"));fruit=.63).ground
    @test tyvek==(par=.70,nir=.72)
    @test grounds(LIGHT)==["dry","wet","tyvek"]
end

@testset "Rind facets follow the fruit heat grid" begin
    corners,cells=W.rind_facets(3,8);grid=CanopyFruit.surface_grid()
    areas=G.areas(G.Mesh(copy(corners)))
    @test sum(areas) ≈ 4pi
    for k in 1:24
        middle=normalize(sum(sum(corners[3i-2:3i])*areas[i] for i in findall(==(k),cells)))
        @test dot(middle,grid.n[k])>.98
        @test sum(areas[cells.==k]) ≈ grid.w[k] rtol=.03
    end
    # Rays reflect to the side of the normal, so fruit and branches need normals on the outside.
    outward(corners)=all(i->dot(cross(corners[i+1]-corners[i],corners[i+2]-corners[i]),sum(corners[i:i+2])/3-G.Vec(0.,0.,sum(corners[i:i+2])[3]/3))>0,1:3:length(corners))
    tube=W.V3[];W.tube!(tube,G.Vec(0.,0.,0.),G.Vec(0.,0.,1.),.1,8)
    @test outward(tube) && outward(corners)
    @test sum(G.areas(G.Mesh(copy(tube)))) ≈ 2pi*.1
end

@testset "Light over endless ground" begin
    E=1000.
    for ground in (.2,.7)
        reflectance=(ground=surface(ground),wood=surface(.16),fruit=surface(.63))
        # A small black level leaf receives E from above and ground*E from below.
        g=lone_leaf(half=.05);scene=W.tree_scene(g,NamedTuple[],LIGHT,reflectance)
        leaf=[trace(scene,g,band(sky(E,4000),optic(0.,0.));seed)[1].result.absorbed_ppfd[1] for seed in 1:6]
        @test sum(leaf)/6 ≈ E*(1+ground) rtol=.05
        # A lone fruit has mean incident light E/2 from the sky and ground*E/2 from below.
        g=lone_leaf(centre=G.Vec(1.,1.,1.),half=.15);r=.05
        scene=W.tree_scene(g,[(id=7,centre=HERE,radius_m=r)],LIGHT,reflectance)
        traced=trace(scene,g,band(sky(E,20000),optic(.1,.1)))
        joules=W.JOULES_NM_PER_MICROMOLE/550
        incident=sum(W.fruit_energy(scene,traced)[7])/joules/((1-.63)*4pi*r^2)
        @test incident ≈ E*(1+ground)/2 rtol=.05
    end
end

@testset "Rays keep their energy and organs their optics" begin
    reflectance=W.surface_reflectance(LIGHT;fruit=.63)
    g=lone_leaf(half=.1);g=(;g...,wood=[(base=G.Vec(0.,0.,0.),tip=G.Vec(0.,0.,.9),radius_m=.01)])
    fruit=[(id=3,centre=G.Vec(.1,0.,.8),radius_m=.03)]
    scene=W.tree_scene(g,fruit,LIGHT,reflectance)
    traced=trace(scene,g,band(sky(500.,20000),optic(.1,.02)))[1].result
    @test Set(k[1] for k in keys(traced.organ_absorbed_umol_s))==Set((:leaf,:wood,:fruit,:ground))
    @test all(>(0),values(traced.organ_absorbed_umol_s))
    @test sum(values(traced.organ_absorbed_umol_s))<sum(s.emitted_umol_s for s in traced.source_metadata)
    par,nir=(W.optics(C,scene,scene.sky,only(band(sky(1.,1),optic(.1,.02);range))) for range in ((400.,700.),(700.,800.)))
    @test par[(:wood,1)].reflectance==LIGHT["wood_reflectance"]["par"] && nir[(:wood,1)].reflectance==LIGHT["wood_reflectance"]["nir"]
    @test par[(:leaf,1)]==optic(.1,.02) && par[(:ground,1)].transmittance==0
    # Same inputs, same rays. Another fruit size is another scene.
    again=trace(W.tree_scene(g,fruit,LIGHT,reflectance),g,band(sky(500.,20000),optic(.1,.02)))[1].result
    @test again.organ_absorbed_umol_s==traced.organ_absorbed_umol_s
    @test W.tree_scene(g,[(;fruit[1]...,radius_m=.031)],LIGHT,reflectance).key!=scene.key
end
