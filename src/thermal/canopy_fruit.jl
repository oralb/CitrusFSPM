"""Hourly energy and rind deformation of a fruit attached to the simulated canopy."""
module CanopyFruit
using Dates, LinearAlgebra, TOML
import PlantGeomPrimitives as G
import PlantRayTracer as RT
import ..Phase1ReproductiveGeometry: canopy_obstacles, fruit_display_placement
import ..Baseline.FunctionalPlant.SingleFruit: saturation_vapour_pressure_bar
include("rind_mechanics.jl")
include("fruit_weather_input.jl")
using .FruitWeatherInput: read_weather
import .RindMechanics: equivalent_radius_mm, rind_strain
const CONFIG=normpath(joinpath(@__DIR__,"../../config"))
const MATERIAL=joinpath(CONFIG,"orange_fruit_thermal.toml")
const PEEL=joinpath(dirname(CONFIG),"data/plant/huangyan_peel_mass_fraction.csv")
const V3=G.Vec{Float64}
const TAUS=(24.,48.,72.)
const SIGMA=5.670374419e-8
const RV=461.52

function surface_grid(nlat=3,nlon=8)
    n=V3[];w=Float64[];edges=Tuple{Int,Int,Float64}[]
    dtheta=pi/nlat;dphi=2pi/nlon
    for i in 1:nlat,j in 1:nlon
        k=(i-1)*nlon+j;theta=(i-.5)*dtheta;phi=(j-.5)*dphi
        push!(n,V3(sin(theta)*sin(phi),sin(theta)*cos(phi),cos(theta)))
        push!(w,dphi*(cos((i-1)*dtheta)-cos(i*dtheta)))
        push!(edges,(k,(i-1)*nlon+mod1(j+1,nlon),dtheta/(sin(theta)*dphi)))
        i<nlat && push!(edges,(k,k+nlon,sin(i*dtheta)*dphi/dtheta))
    end
    # Hemisphere quadrature, with separate normalization against unobstructed
    # sky/ground view factors on each surface. Directions also feed VPL rays.
    dirs=[V3(sqrt(1-z*z)*sin(a),sqrt(1-z*z)*cos(a),z) for z in (-.75,-.25,.25,.75) for a in (.5:1:7.5).*(2pi/8)]
    (;n,w,edges,dirs,nlat,nlon)
end

driver(path::AbstractString; options...) = driver(read_weather(path); options...)
function driver(weather::AbstractDict;solar,nlat=3,nlon=8,detail_date=nothing)
    peel=[(Date(split(l,',')[1]),parse(Float64,last(split(l,',')))) for l in readlines(PEEL)[2:end]]
    (;weather,solar,grid=surface_grid(nlat,nlon),p=TOML.parsefile(MATERIAL),peel,detail_date)
end
function peel_fraction(table,date)
    # Same month and day seasonal transfer to other simulation years.
    t=Date(2000,month(date),day(date))
    t<=first(table)[1] && return first(table)[2]
    t>=last(table)[1] && return last(table)[2]
    j=findfirst(x->x[1]>=t,table);(a,b),(c,d)=table[j-1],table[j]
    b+(d-b)*Dates.value(t-a)/Dates.value(c-a)
end
struct OrganState
    T::Vector{Float64}
    reference_mm::NTuple{3,Float64}
    albedo::NTuple{3,Bool}
    flavedo::NTuple{3,Bool}
end
radius_m(f)=cbrt(3*(f.state.water_g+f.state.dry_mass_g)/(4pi*f.bulk_density_g_cm3))/100
initial(f,n,air)=OrganState(fill(air,n+1),ntuple(_->1000radius_m(f),3),(false,false,false),(false,false,false))

function placements(g,repro,sites,fruits)
    byid=Dict(f.id=>f for f in fruits);wood=Dict(w.id=>w for w in g.wood)
    obstacles=canopy_obstacles(g);placed=NamedTuple[];locations=Dict{Int,V3}()
    for flower in sort(collect(values(repro.flowers));by=f->f.id)
        flower.status===:fruit || continue
        site=sites[flower.id];s=wood["axis$(site.shoot_id)/node$(flower.node_rank)"]
        radius=radius_m(byid[flower.fruit_id])
        place=fruit_display_placement(g.axes[site.shoot_id].frame,flower.node_rank,s,radius,placed;obstacles)
        push!(placed,merge(place,(radius_m=radius,)));locations[flower.fruit_id]=place.centre
    end
    length(locations)==length(fruits) || error("Missing fruit attachments")
    locations
end

function cylinder!(verts,a,b,r)
    d=b-a;norm(d)>0 || return
    n=normalize(d);u=normalize(cross(n,abs(n[3])>.98 ? V3(1.,0.,0.) : V3(0.,0.,1.)));v=cross(n,u)
    ring=[r*(cospi(k/4)*u+sinpi(k/4)*v) for k in 0:7]
    for i in 1:8
        x,y=ring[i],ring[mod1(i+1,8)]
        append!(verts,(a+x,a+y,b+y,a+x,b+y,b+x,a,a+y,a+x,b,b+x,b+y))
    end
end
function cast_context(g)
    verts=isnothing(g.mesh) ? V3[] : collect(G.vertices(g.mesh))
    for w in g.wood;cylinder!(verts,w.base,w.tip,w.radius_m);end
    for l in g.leaves;cylinder!(verts,l.petiole_start,l.petiole_end,.0006);end
    isempty(verts) && return nothing
    tris=RT.Triangle(G.Mesh(verts));ids=collect(eachindex(tris));rule=RT.AvgSplit(5,18)
    acc=RT.BVH(tris,ids,rule)
    length(acc.tris)==1 ? RT.Naive(tris,ids,rule) : acc
end

function open_ray(origin,d,acc,neighbors)
    for (c,r) in neighbors
        v=c-origin;t=dot(v,d)
        if t>0 && dot(v,v)-t^2<r*r;return false;end
    end
    isnothing(acc) && return true
    hit,_,_=intersect(RT.Ray(origin,d),acc,Int[],Float64[],Inf);!hit
end
function day_scene(g,repro,sites,fruits,grid)
    pos=placements(g,repro,sites,fruits);acc=cast_context(g);patches=Dict{Int,NamedTuple}()
    for f in fruits
        centre=pos[f.id];r=radius_m(f)
        origins=[centre+(r+1e-7)*n for n in grid.n]
        neighbors=[(pos[b.id],radius_m(b)) for b in fruits if b.id!=f.id]
        sky=Float64[];ground=Float64[]
        for (o,n) in zip(origins,grid.n)
            for (upper,out) in ((true,sky),(false,ground))
                directions=filter(d->(d[3]>0)==upper,grid.dirs)
                weights=[max(0.,dot(n,d)) for d in directions]
                total=sum(weights);full=(1+(upper ? n[3] : -n[3]))/2
                seen=sum(w for (w,d) in zip(weights,directions) if w>0 && open_ray(o,d,acc,neighbors);init=0.)
                push!(out,total>0 ? full*seen/total : 0.)
            end
        end
        patches[f.id]=(;centre,origins,neighbors,sky,ground)
    end
    (;acc,patches)
end
sat_density(C)=saturation_vapour_pressure_bar(C+273.15;model=:ashrae_hyland_wexler)*1e5/(RV*(C+273.15))
# `traced_W` is the shortwave energy absorbed by each heat cell in the optional module
# whole_tree_light. It replaces the visibility estimate, including the ground term up_sw.
function physics(f,old,env,scene,ctx,stamp,air,rh,substeps;traced_W=nothing)
    grid=ctx.grid;p=ctx.p;n=length(grid.n);rr=scene.patches[f.id];sun=ctx.solar(stamp)
    direction=V3(sun...);cosine=max.(0.,dot.(grid.n,Ref(direction)))
    normbeam=dot(grid.w,cosine)
    normbeam>0 && (cosine .*=pi/normbeam)
    beamhor=max(0.,env.global_W_m2-env.diffuse_W_m2)
    dni=direction[3]>0 ? beamhor/direction[3] : 0.
    visibility=[c>0 && dni>0 && open_ray(o,direction,scene.acc,rr.neighbors) for (c,o) in zip(cosine,rr.origins)]
    direct=dni.*cosine.*visibility
    incoming=direct+rr.sky.*env.diffuse_W_m2+rr.ground.*env.up_sw_W_m2
    isnothing(traced_W) || (incoming=traced_W./((1-p["shortwave_reflectance"])*radius_m(f)^2 .*grid.w))
    lw=rr.sky.*env.down_lw_W_m2+rr.ground.*env.up_lw_W_m2+(1 .-rr.sky.-rr.ground).*(SIGMA*(air+273.15)^4)
    mass=(f.state.water_g+f.state.dry_mass_g)/1000;r=radius_m(f);fraction=peel_fraction(ctx.peel,Date(stamp))
    vskin=fraction/p["rind_density"];vcore=(1-fraction)/p["pulp_density"]
    ri=r*cbrt(vcore/(vcore+vskin));rm=.75*(r^4-ri^4)/(r^3-ri^3);rc=.75ri
    area=grid.w.*r^2;cap=vcat(grid.w./(4pi).*(mass*fraction*p["rind_cp"]),mass*(1-fraction)*p["pulp_cp"])
    H=zeros(n+1,n+1)
    function edge(i,j,k)
        H[i,i]+=k;H[j,j]+=k;H[i,j]-=k;H[j,i]-=k
    end
    for (i,j,shape) in grid.edges;edge(i,j,p["rind_k"]*(r-ri)*shape);end
    for i in 1:n;edge(i,n+1,grid.w[i]/((1/ri-1/rm)/p["rind_k"]+(1/rc-1/ri)/p["pulp_k"]));end
    mu(K)=1.716e-5*(K/273.15)^1.5*(273.15+111)/(K+111)
    K=air+273.15;pr=.71;vis=mu(K);re=(101325/(287.05*K))*env.wind_2m_m_s*2r/vis
    h=(2+(.4sqrt(re)+.06re^(2/3))*pr^.4*(vis/mu(dot(grid.w,old.T[1:n])/(4pi)+273.15))^.25)*(1006vis/pr)/(2r)
    fish=f.parameters.values
    cut_area=fish.area_coefficient*(mass*1000)^fish.area_exponent/1e4
    exchange=grid.w./(4pi).*(cut_area*1000*.01fish.vapour_conductance_cm_h)
    ambient=rh*sat_density(air);absorb=area.*((1-p["shortwave_reflectance"]).*incoming+p["emissivity"].*lw)
    T=copy(old.T);dt=3600/substeps;total_loss=latent_J=mean_core=mean_pi=reverse_g=maxerr=0.
    base=H+Diagonal(cap./dt+vcat(area.*h,0.));site=similar(T)
    for j in 1:substeps
        prev=copy(T)
        for iter in 1:10
            skin=T[1:n];kelvin=skin.+273.15
            vapor=fish.internal_rh.*sat_density.(skin)
            signed=exchange.*(vapor.-ambient);loss=max.(0.,signed)
            lambda=2.501e6 .- 2361 .*skin;latent=lambda.*loss./3.6e6
            emission=p["emissivity"]*SIGMA.*area.*kelvin.^4
            flux=absorb+area.*h.*air-emission-latent
            site.=base*T-cap./dt.*prev-vcat(flux,0.)
            if maximum(abs,site)<1e-9
                residual=sum(cap.*(T-prev))-dt*sum(flux-area.*h.*skin)
                maxerr=max(maxerr,abs(residual));total_loss+=sum(loss)/substeps
                reverse_g+=sum(max.(0.,.-signed))/substeps;latent_J+=sum(latent)*dt
                mean_core+=T[end]/substeps;mean_pi+=dot(grid.w,skin)/(4pi*substeps)
                break
            end
            iter==10 && error("Fruit heat solver failed at $stamp fruit $(f.id)")
            # Exact radiative derivative; the smooth vapour-pressure term uses
            # its local numerical derivative in K, with a one-sided dry surface boundary.
            devap=fish.internal_rh.*(sat_density.(skin.+.001).-sat_density.(skin.-.001))./.002
            jac=4p["emissivity"]*SIGMA.*area.*kelvin.^3 + (signed.>0).*(lambda.*exchange.*devap.-2361 .*loss)./3.6e6
            T.-=cholesky(Symmetric(base+Diagonal(vcat(jac,0.))))\site
        end
    end
    maxerr<1e-4 || error("Fruit heat closure exceeded at $stamp")
    (;T,mean_core,mean_rind=mean_pi,loss=total_loss,reverse_g,latent_J,maxerr,
        sw_W_m2=dot(grid.w,incoming)/(4pi),sunlit=dot(grid.w,cosine.*visibility)/pi,peel_fraction=fraction)
end

function accepted(f,state,thermal)
    r=1000radius_m(f)
    # Exact exponential approach to the accepted endpoint radius. Both layers use
    # the same evidence level. No ordering of layer fracture has been imposed.
    prev=state.reference_mm
    refs=ntuple(i->prev[i]+(-expm1(-1/TAUS[i]))*(r-prev[i]),3)
    volume=(f.state.water_g+f.state.dry_mass_g)/f.bulk_density_g_cm3
    strain=ntuple(i->rind_strain(volume;relaxed_albedo_radius_mm=refs[i],relaxed_flavedo_radius_mm=refs[i]).albedo_strain,3)
    a=ntuple(i->state.albedo[i] || strain[i]>=.10,3)
    b=ntuple(i->state.flavedo[i] || strain[i]>=.10,3)
    (;state=OrganState(thermal.T,refs,a,b),radius_mm=r,strain)
end
end
