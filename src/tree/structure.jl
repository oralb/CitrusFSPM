const V3 = NTuple{3,Float64}
vadd(a::V3,b::V3) = ntuple(i->a[i]+b[i],3)
vscale(a::V3,s::Real) = ntuple(i->a[i]*s,3)
vdot(a::V3,b::V3) = sum(a[i]*b[i] for i in 1:3)
vnorm(a::V3) = sqrt(vdot(a,a))

mutable struct Wood
    id::Int
    parent::Int                 # wood vector index, zero for root
    gu::Int
    born::DateTime
    length::Float64             # m
    radius::Float64             # m
    dm::Float64                 # g dry matter
    count::Float64              # parallel equivalent axes in this cohort
    direction::V3
    base::V3
    tip::V3
    alive::Bool
end

mutable struct Leaf
    id::Int
    parent::Int                 # wood index
    born::DateTime
    area::Float64               # m2 one-sided per representative leaf
    dm::Float64                 # gDM per leaf
    count::Float64              # explicit cohort multiplicity
    age_at_start::Float64       # day
    position_fraction::Float64  # position along supporting wood segment
    alive::Bool
end

mutable struct Tissue
    water::Float64              # g H2O
    soluble_c::Float64          # g C
    structural_c::Float64       # g C
    reference_volume::Float64   # m3 irreversible rest volume
    background_osmoles::Float64 # conserved effective non-sugar osmoles
end

mutable struct Fruit
    id::Int
    parent::Int
    bloom::DateTime
    count::Int                  # identical fruit cohort
    peel::Tissue
    pulp::Tissue
    alive::Bool
end

mutable struct GrowthUnit
    id::Int
    parent::Int
    born::DateTime
    season::Symbol
    fate::Symbol
    thermal_time::Float64
    node_indices::Vector{Int}
    leaf_indices::Vector{Int}
    multiplicity::Float64
    direction::V3
    alive::Bool
end

mutable struct SeasonalState
    year::Int
    bud_gdd::Float64
    bloom_gdd::Float64
    induction::Float64          # Oct-Jan accumulation for induction_year's spring
    induction_last::Float64     # signal frozen when the most recent spring starts
    induction_year::Int         # target spring year, not the calendar accumulation year
    spring_done::Bool
    bloomed::Bool
    set_done::Bool
    summer_done::Bool
    autumn_done::Bool
    bloom_time::Union{Nothing,DateTime}
    flowers::Int
    reproductive_c::Float64
    crop_memory::Float64
end

Base.@kwdef mutable struct Ledger
    gross_c::Float64=0.0
    leaf_resp_c::Float64=0.0
    nonleaf_resp_c::Float64=0.0
    fruit_resp_c::Float64=0.0
    growth_resp_c::Float64=0.0
    removed_c::Float64=0.0
    root_water::Float64=0.0
    transpired_water::Float64=0.0
    removed_water::Float64=0.0
    seed_water::Float64=0.0
    empirical_extrapolations::Int=0
    respiration_limited::Int=0
end

Base.@kwdef mutable struct FruitFlux
    xylem_water::Float64=0.
    phloem_water::Float64=0.
    internal_water::Float64=0.
    transpiration::Float64=0.
    carbon_import::Float64=0.
    carbon_internal::Float64=0.
    respiration::Float64=0.
    photosynthesis::Float64=0.
end

mutable struct Tree
    time::DateTime
    wood::Vector{Wood}
    leaves::Vector{Leaf}
    fruits::Vector{Fruit}
    gus::Vector{GrowthUnit}
    nsc::Float64
    root_dm::Float64
    seasonal::SeasonalState
    ledger::Ledger
    events::Vector{NamedTuple}
    rng::MersenneTwister
    seed::Int
    next_id::Int
    heads::Vector{Float64}
    fruit_fluxes::Dict{Int,FruitFlux}
end
newid!(t::Tree) = (t.next_id+=1; t.next_id)

struct Forcing
    time::DateTime
    temperature::Float64        # degC; leaf temperature assumed equal to air in v0.1
    ppfd::Float64               # incident umol photons/m2/s
    vpd::Float64                # kPa
    co2::Float64                # umol/mol
    pressure::Float64           # kPa
    soil_psi::Float64           # MPa prescribed boundary
end

"Absorbed PAR for explicit radiation leaves, mapped to physiological leaf IDs."
struct LeafLightSamples
    owner_ids::Vector{Int}
    area_m2::Vector{Float64}
    absorbed_ppfd::Vector{Float64}
    function LeafLightSamples(owner_ids,area_m2,absorbed_ppfd)
        n=length(owner_ids)
        length(area_m2)==n==length(absorbed_ppfd) || throw(ArgumentError("light sample lengths differ"))
        all(x->x isa Integer && x>0,owner_ids) || throw(ArgumentError("light owners must be positive leaf IDs"))
        all(x->isfinite(x) && x>0,area_m2) || throw(ArgumentError("sample leaf areas must be positive and finite"))
        all(x->isfinite(x) && x>=0,absorbed_ppfd) || throw(ArgumentError("absorbed PAR must be finite and nonnegative"))
        new(Int.(owner_ids),Float64.(area_m2),Float64.(absorbed_ppfd))
    end
end

function event!(t::Tree, kind::Symbol, id::Int; carbon=0.0, water=0.0, note="")
    push!(t.events,(time=t.time,event=kind,organ_id=id,carbon_gC=carbon,water_g=water,note=note))
end

function total_leaf_area(t::Tree)
    sum((l.area*l.count for l in t.leaves if l.alive); init=0.0)
end

function carbon_stock(t::Tree,p::Parameters)
    fc=par(p,"carbon_fraction")
    t.nsc + fc*(t.root_dm + sum((w.dm*w.count for w in t.wood if w.alive);init=0.0) +
        sum((l.dm*l.count for l in t.leaves if l.alive);init=0.0)) + t.seasonal.reproductive_c +
        sum((f.count*(f.peel.soluble_c+f.peel.structural_c+f.pulp.soluble_c+f.pulp.structural_c)
              for f in t.fruits if f.alive);init=0.0)
end
water_stock(t::Tree) = sum((f.count*(f.peel.water+f.pulp.water) for f in t.fruits if f.alive);init=0.0)

function initialize_tree(p::Parameters; start=DateTime(2025,10,1),seed=20261108)
    prior=month(start)>6
    initial_induction=par(p,"induction_initial")
    # Before October the previous autumn is unobserved; retain the existing
    # initialization assumption and add any January forcing supplied by the run.
    induction=month(start)>=10 ? 0. : initial_induction
    induction_year=year(start)+(month(start)>=10)
    s=SeasonalState(year(start),0.,0.,induction,initial_induction,induction_year,prior,prior,prior,
        dayofyear(start)>par(p,"summer_flush_doy"),dayofyear(start)>par(p,"autumn_flush_doy"),nothing,0,0.,0.)
    t=Tree(start,Wood[],Leaf[],Fruit[],GrowthUnit[],par(p,"nsc_initial"),par(p,"root_initial_dm"),s,Ledger(),NamedTuple[],MersenneTwister(seed),seed,0,Float64[],Dict{Int,FruitFlux}())
    height=par(p,"initial_tree_height"); rho=par(p,"wood_density")
    len=height/2; r=par(p,"initial_radius"); id=newid!(t)
    push!(t.wood,Wood(id,0,0,start,len,r,rho*pi*r*r*len,1.,(0.,0.,1.),(0.,0.,0.),(0.,0.,len),true))
    n=Int(par(p,"initial_scaffolds")); nl=Int(par(p,"leaves_per_scaffold_cohort"))
    leafarea=par(p,"leaf_shape_area_factor")*par(p,"leaf_length")*par(p,"leaf_width")
    target=par(p,"initial_tree_lai")*par(p,"ground_area")
    count=target/(n*nl*leafarea)
    for j in 1:n
        az=2pi*(j-1)/n; angle=deg2rad(par(p,"branch_angle"))
        dir=(sin(angle)*cos(az),sin(angle)*sin(az),cos(angle))
        len2=(height-len)/cos(angle); r2=par(p,"initial_scaffold_radius")
        b=t.wood[1].tip; tip=vadd(b,vscale(dir,len2)); wi=length(t.wood)+1
        push!(t.wood,Wood(newid!(t),1,0,start,len2,r2,rho*pi*r2*r2*len2,1.,dir,b,tip,true))
        for k in 1:nl
            push!(t.leaves,Leaf(newid!(t),wi,start,leafarea,leafarea/par(p,"leaf_sla"),count,par(p,"initial_leaf_age")*k/nl,k/(nl+1),true))
        end
    end
    t.heads=fill(-.3,length(t.wood))
    event!(t,:initialize,0;note="Literature-constrained effective canopy; explicit cohort multiplicity. Fine branching is assumed.")
    t
end

function event_rng(t::Tree,parent::Int,season::Symbol,tag::String)
    key=string(t.seed,":",t.wood[parent].id,":",year(t.time),":",season,":",tag)
    seed=parse(UInt64,bytes2hex(sha256(key))[1:16];base=16)
    MersenneTwister(seed)
end

function tissue_volume(x::Tissue,p::Parameters)
    x.water/par(p,"water_density") + (x.structural_c/par(p,"carbon_fraction")+
        x.soluble_c/par(p,"sugar_carbon_fraction"))/par(p,"dry_density")
end

function tissue_state(x::Tissue,p::Parameters,temp::Real)
    volume=tissue_volume(x,p)
    pressure=max(0.,par(p,"fruit_bulk_modulus")*(volume/x.reference_volume-1))
    osmolality=(x.soluble_c/par(p,"sucrose_c_per_mol")+x.background_osmoles)/(x.water/par(p,"water_density"))
    osmotic=par(p,"gas_constant")*(temp+273.15)*osmolality/1.e6
    (volume=volume,pressure=pressure,osmotic=osmotic,psi=pressure-osmotic)
end

function fruit_geometry(f::Fruit,p::Parameters)
    v=tissue_volume(f.peel,p)+tissue_volume(f.pulp,p); q=par(p,"fruit_aspect")
    d=cbrt(6v/(pi*q)); h=q*d
    a=d/2; c=h/2
    if abs(q-1)<1.e-9
        area=4pi*a*a
    elseif q<1
        e=sqrt(1-q*q); area=2pi*a*a*(1+(1-e*e)*atanh(e)/e)
    else
        e=sqrt(1-q^-2); area=2pi*a*a*(1+q*asin(e)/e)
    end
    dm=(f.peel.structural_c+f.pulp.structural_c)/par(p,"carbon_fraction")+
       (f.peel.soluble_c+f.pulp.soluble_c)/par(p,"sugar_carbon_fraction")
    (volume=v,diameter=d,height=h,area=area,dm=dm,fw=dm+f.peel.water+f.pulp.water,
     soluble_c=f.peel.soluble_c+f.pulp.soluble_c)
end

function update_positions!(t::Tree)
    for w in t.wood
        w.alive || continue
        w.base=w.parent==0 ? (0.,0.,0.) : t.wood[w.parent].tip
        w.tip=vadd(w.base,vscale(w.direction,w.length))
    end
end

leaf_position(t::Tree,l::Leaf) = vadd(t.wood[l.parent].base,vscale(t.wood[l.parent].direction,t.wood[l.parent].length*l.position_fraction))

"Layered Beer approximation; actual geometry controls layer assignment and leaf area."
function absorbed_ppfd(t::Tree,p::Parameters,f::Forcing)
    values=zeros(length(t.leaves))
    layers=Dict{Float64,Vector{Int}}()
    for (i,l) in enumerate(t.leaves)
        l.alive || continue
        z=round(leaf_position(t,l)[3];digits=6)
        push!(get!(layers,z,Int[]),i)
    end
    above=0.; k=par(p,"light_extinction"); ground=par(p,"ground_area")
    projection=par(p,"sunlight_projection")
    for z in sort(collect(keys(layers));rev=true)
        inds=layers[z]
        area=sum(t.leaves[i].area*t.leaves[i].count for i in inds);lai=area/ground
        # Area-average absorption in this layer, conserving intercepted photons.
        intercepted=f.ppfd*ground*exp(-k*above)*(-expm1(-k*lai))
        for i in inds;values[i]=projection*intercepted/max(area,eps());end
        above+=lai
    end
    values
end
