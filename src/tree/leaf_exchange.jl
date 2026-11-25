"""Peaked Arrhenius response. R28 Table 2 constants are generic preset values."""
function peaked(k25,ea,entropy,hd,temp,R)
    tk=temp+273.15; ref=298.15
    k25*exp(ea*(tk-ref)/(R*tk*ref)) *
        (1+exp((ref*entropy-hd)/(R*ref))) / (1+exp((tk*entropy-hd)/(R*tk)))
end
arrhenius(k25,ea,temp,R)=k25*exp(ea*(temp-25)/(R*(temp+273.15)*298.15))

function biochemical(p::Parameters,temp,I,capacity)
    R=par(p,"gas_constant"); hd=par(p,"deactivation_energy")
    vc=peaked(par(p,"vcmax25"),par(p,"vc_ea"),par(p,"vc_entropy"),hd,temp,R)*capacity
    jm=peaked(par(p,"jmax25"),par(p,"j_ea"),par(p,"j_entropy"),hd,temp,R)*capacity
    rd=par(p,"rd25")*par(p,"rd_q10")^((temp-25)/10)
    gamma=arrhenius(par(p,"gamma25"),par(p,"gamma_ea"),temp,R)
    kc=arrhenius(par(p,"kc25"),par(p,"kc_ea"),temp,R)
    ko=arrhenius(par(p,"ko25"),par(p,"ko_ea"),temp,R)
    km=kc*(1+par(p,"oxygen")/ko)
    q=par(p,"alpha_electron")*max(I,0.)
    # Explicit v0.1 electron-transport closure (rectangular hyperbola), not a claim
    # to reproduce the complete OSC formulation of Fan et al.
    j=q+jm>0 ? q*jm/(q+jm) : 0.
    (vc=vc,j=j,rd=rd,gamma=gamma,km=km)
end

function net_at_ci(b,ci)
    ac=b.vc*(ci-b.gamma)/(ci+b.km)
    aj=b.j/4*(ci-b.gamma)/(ci+2b.gamma)
    if ac<aj
        (ac-b.rd,b.vc*(b.km+b.gamma)/(ci+b.km)^2)
    else
        (aj-b.rd,(b.j/4)*3b.gamma/(ci+2b.gamma)^2)
    end
end

function assimilation_at_gs(b,gs,ca)
    lo=0.; hi=ca+max(50.,1.6b.rd/max(gs,1.e-12))
    for _ in 1:35
        ci=(lo+hi)/2; a,_=net_at_ci(b,ci)
        a > gs/1.6*(ca-ci) ? (hi=ci) : (lo=ci)
    end
    ci=(lo+hi)/2; a,_=net_at_ci(b,ci)
    (a=a,ci=ci)
end

"Numerical maximization of A - E/lambda, with consistent mol/mol units."
function leaf_exchange(p::Parameters,temp,I,vpd,ca,pressure,psi; capacity=1.)
    b=biochemical(p,temp,I,capacity)
    hydraulic=clamp((psi-par(p,"psi_close"))/(par(p,"psi_open")-par(p,"psi_close")),0.,1.)
    gmin=par(p,"stomata_min"); gmax=par(p,"stomata_max")
    if I<=0
        gs=gmin*hydraulic
        return (anet=-b.rd,agross=0.,resp=b.rd,gs=gs,ci=ca,E=gs*max(vpd,0.)/pressure)
    end
    if first(net_at_ci(b,ca))<=0
        gs=gmin*hydraulic
        realized=assimilation_at_gs(b,max(gs,1.e-12),ca)
        return (anet=realized.a,agross=max(0.,realized.a+b.rd),resp=b.rd,gs=gs,ci=realized.ci,E=gs*max(vpd,0.)/pressure)
    end
    k=1.6e6*max(vpd,0.)/(pressure*par(p,"lambda_water"))
    lo=0.; hi=ca-1.e-7
    for _ in 1:32
        ci=(lo+hi)/2; a,da=net_at_ci(b,ci)
        derivative=da*(1-k/(ca-ci))-a*k/(ca-ci)^2
        if a<=0 || derivative>0; lo=ci; else; hi=ci; end
    end
    ci=(lo+hi)/2; a,_=net_at_ci(b,ci)
    gs=clamp(1.6max(a,0.)/(ca-ci),gmin,gmax)*hydraulic
    if gs<1.e-12
        return (anet=-b.rd,agross=0.,resp=b.rd,gs=0.,ci=ca,E=0.)
    end
    realized=assimilation_at_gs(b,gs,ca)
    (anet=realized.a,agross=max(0.,realized.a+b.rd),resp=b.rd,gs=gs,ci=realized.ci,E=gs*max(vpd,0.)/pressure)
end

function canopy_exchange(t::Tree,p::Parameters,f::Forcing,I,heads)
    length(I)==length(t.leaves) || throw(ArgumentError("one PAR value required per leaf cohort"))
    samples=((l,I[i],l.area*l.count) for (i,l) in enumerate(t.leaves) if l.alive)
    canopy_exchange_samples(t,p,f,samples,heads)
end

function canopy_exchange(t::Tree,p::Parameters,f::Forcing,I::LeafLightSamples,heads)
    # Vectors can be edited after construction; validate at the physiology boundary.
    length(I.owner_ids)==length(I.area_m2)==length(I.absorbed_ppfd) ||
        throw(ArgumentError("radiation sample vector lengths differ"))
    all(x->isfinite(x) && x>0,I.area_m2) && all(x->isfinite(x) && x>=0,I.absorbed_ppfd) ||
        throw(ArgumentError("radiation areas must be positive and PAR finite/nonnegative"))
    live=Dict(l.id=>l for l in t.leaves if l.alive)
    Set(I.owner_ids)==Set(keys(live)) || throw(ArgumentError("radiation owners must cover exactly the live physiological leaves"))
    represented=Dict(id=>0.0 for id in keys(live))
    for (id,area) in zip(I.owner_ids,I.area_m2);represented[id]+=area;end
    for (id,l) in live
        isapprox(represented[id],l.area*l.count;rtol=1.e-10,atol=1.e-12) ||
            throw(ArgumentError("radiation area does not conserve cohort leaf area for leaf $id"))
    end
    samples=((live[I.owner_ids[k]],I.absorbed_ppfd[k],I.area_m2[k]) for k in eachindex(I.owner_ids))
    canopy_exchange_samples(t,p,f,samples,heads)
end

function canopy_exchange_samples(t::Tree,p::Parameters,f::Forcing,samples,heads)
    gross=0.; resp=0.; sink=zeros(length(t.wood)); gs_sum=0.; area=0.
    feedback=par(p,"feedback_half")/(par(p,"feedback_half")+t.nsc)
    for (l,irradiance,a_leaf) in samples
        age=Dates.value(t.time-l.born)/86400000 + l.age_at_start
        capacity=clamp(age/par(p,"leaf_maturation_days"),0.,1.)*feedback
        psi=heads[l.parent]-par(p,"gravity_mpa")*t.wood[l.parent].tip[3]
        a=leaf_exchange(p,f.temperature,irradiance,f.vpd,f.co2,f.pressure,psi;capacity=capacity)
        gross+=a.agross*a_leaf*par(p,"carbon_molar_mass")*1.e-6
        resp+=a.resp*a_leaf*par(p,"carbon_molar_mass")*1.e-6
        sink[l.parent]+=a.E*a_leaf*par(p,"water_molar_mass")
        gs_sum+=a.gs*a_leaf; area+=a_leaf
    end
    (gross=gross,resp=resp,water=sink,mean_gs=area>0 ? gs_sum/area : 0.)
end
