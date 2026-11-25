"Quasi-steady xylem tree; gravity included in total heads. No stem capacitance in v0.1."
function hydraulic_matrix(t::Tree,p::Parameters,forcing::Forcing)
    n=length(t.wood); a=spzeros(n,n); rootk=par(p,"root_k")
    a[1,1]+=rootk
    for (i,w) in enumerate(t.wood)
        if !w.alive; a[i,i]=1.; continue; end
        w.parent==0 && continue
        k=par(p,"wood_specific_k")*par(p,"sapwood_fraction")*pi*w.radius^2/w.length*w.count
        j=w.parent;a[i,i]+=k;a[j,j]+=k;a[i,j]-=k;a[j,i]-=k
    end
    kx=zeros(length(t.fruits));kp=copy(kx)
    for (i,f) in enumerate(t.fruits)
        f.alive || continue
        scale=(fruit_geometry(f,p).volume/par(p,"fruit_reference_volume"))^par(p,"fruit_transport_exponent")
        kx[i]=par(p,"fruit_kx")*scale;kp[i]=par(p,"fruit_kp")*scale
        a[f.parent,f.parent]+=(kx[i]+kp[i])*f.count
    end
    (factor=lu(a),matrix=a,kx=kx,kp=kp,rootk=rootk,soil=forcing.soil_psi)
end

function hydraulic_heads(t::Tree,p::Parameters,cache,water_leaf,temp)
    b=-copy(water_leaf);b[1]+=cache.rootk*cache.soil
    for (i,f) in enumerate(t.fruits)
        f.alive || continue
        psi=tissue_state(f.peel,p,temp).psi + par(p,"gravity_mpa")*t.wood[f.parent].tip[3]
        b[f.parent]+=(cache.kx[i]+cache.kp[i])*f.count*psi
    end
    for (i,w) in enumerate(t.wood); !w.alive && (b[i]=0.); end
    h=cache.factor\b
    all(isfinite,h) || error("Non-finite hydraulic solution")
    h
end

function coupled_canopy(t::Tree,p::Parameters,f::Forcing,I,cache)
    h=length(t.heads)==length(t.wood) ? copy(t.heads) : fill(f.soil_psi,length(t.wood))
    open=par(p,"psi_open");closed=par(p,"psi_close");span=open-closed
    gravity=[par(p,"gravity_mpa")*w.tip[3] for w in t.wood]
    # Potential gs is independent of Psi; the specified hydraulic cap is a
    # piecewise-linear multiplier. Cache that potential once per interval, then
    # solve the same coupled equations with an active-set linearization.
    potential=canopy_exchange(t,p,f,I,gravity .+ open).water
    base=cache.matrix*hydraulic_heads(t,p,cache,zeros(length(t.wood)),f.temperature)
    response(head)=clamp.((head .- gravity .- closed)./span,0.,1.)
    residual(head)=cache.matrix*head-base+potential.*response(head)
    for iteration in 1:50
        a=copy(cache.matrix);b=copy(base)
        for i in eachindex(h)
            x=(h[i]-gravity[i]-closed)/span
            if 0<x<1
                q=potential[i]/span;a[i,i]+=q;b[i]+=q*(gravity[i]+closed)
            elseif x>=1
                b[i]-=potential[i]
            end
        end
        next=a\b
        if norm(residual(next),Inf)<1.e-9
            return (heads=next,gas=canopy_exchange(t,p,f,I,next))
        end
        before=norm(residual(h),Inf)
        for _ in 1:20
            norm(residual(next),Inf)<=before && break
            next=(next+h)/2
        end
        h=next
    end
    error("Leaf stomata/hydraulic coupling did not converge; no zero-flux fallback")
end

function fruit_water_step!(t::Tree,p::Parameters,f::Forcing,cache,leafwater,dt)
    h=hydraulic_heads(t,p,cache,leafwater,f.temperature)
    jwph=zeros(length(t.fruits)); changes=Tuple{Int,Float64,Float64,Float64,Float64,Float64,Float64}[]
    transp=sum(leafwater);signed_fruit=0.
    for (i,fruit) in enumerate(t.fruits)
        fruit.alive || continue
        peel=tissue_state(fruit.peel,p,f.temperature); pulp=tissue_state(fruit.pulp,p,f.temperature)
        g=fruit_geometry(fruit,p);age=Dates.value(t.time-fruit.bloom)/86400000
        pot=peel.psi + par(p,"gravity_mpa")*t.wood[fruit.parent].tip[3]
        jx=cache.kx[i]*(h[fruit.parent]-pot)
        # sigma=1; P_ph=Psi_stem+pi_ph. Osmotic terms cancel to a total-potential
        # expression. This is an explicit simplifying boundary assumption.
        jp=cache.kp[i]*(h[fruit.parent]-pot)
        scale=(g.volume/par(p,"fruit_reference_volume"))^par(p,"fruit_transport_exponent")
        internal=par(p,"fruit_k_internal")*scale*(peel.psi-pulp.psi)
        ef=fruit_empirical_rates(p,f.temperature,age,g.volume).water
        wp=fruit.peel.water+dt*(jx+jp-internal-ef)
        wq=fruit.pulp.water+dt*internal
        min(wp,wq)>0 || return nothing
        push!(changes,(i,wp,wq,ef,jx,jp,internal)); jwph[i]=jp
        transp+=fruit.count*ef;signed_fruit+=fruit.count*(jx+jp)
    end
    root=cache.rootk*(cache.soil-h[1])
    abs(root-sum(leafwater)-signed_fruit)<1.e-7 || error("Hydraulic node balance failed")
    for (i,wp,wq,ef,jx,jp,internal) in changes
        fruit=t.fruits[i];fruit.peel.water=wp;fruit.pulp.water=wq
        flux=get!(FruitFlux,t.fruit_fluxes,fruit.id)
        flux.xylem_water+=jx*dt;flux.phloem_water+=jp*dt
        flux.internal_water+=internal*dt;flux.transpiration+=ef*dt
        for tissue in (fruit.peel,fruit.pulp)
            state=tissue_state(tissue,p,f.temperature)
            tissue.reference_volume*=exp(par(p,"fruit_wall_phi")*max(state.pressure-par(p,"fruit_yield_pressure"),0.)*dt)
        end
    end
    t.ledger.root_water+=root*dt;t.ledger.transpired_water+=transp*dt;t.heads=h
    jwph
end
