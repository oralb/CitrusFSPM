"""R9 Figs 1–2. V is m3; respiration mmolCO2/m3/s, water 1e-6 m3/m3/s."""
function fruit_empirical_rates(p::Parameters,temp,age,volume)
    extrapolated=age<par(p,"fruit_empirical_min_age") || age>par(p,"fruit_empirical_max_age") || temp<10 || temp>40
    extrapolated && par(p,"fruit_age_extrapolation")==0 && error("Fruit empirical rates outside documented age/temperature domain")
    early=age<par(p,"fruit_stage_switch")
    a=par(p,early ? "fruit_e_a_early" : "fruit_e_a_late")
    b=par(p,early ? "fruit_e_b_early" : "fruit_e_b_late")
    slope=par(p,early ? "fruit_r_slope_early" : "fruit_r_slope_late")
    intercept=par(p,early ? "fruit_r_intercept_early" : "fruit_r_intercept_late")
    par(p,"e_curve_selection")==1 || error("Only the explicitly documented first regression is supported")
    e=a*exp(b*temp)*1.e-6*volume*par(p,"water_density")
    r=max(0.,slope*temp+intercept)*1.e-3*volume*par(p,"carbon_molar_mass")
    (water=e,respiration_c=r,extrapolated=extrapolated)
end

function phloem_concentration(t::Tree,p::Parameters)
    par(p,"phloem_c_max")*t.nsc/(t.nsc+par(p,"nsc_half"))
end

function new_fruit!(t::Tree,p::Parameters,parent,count,bloom)
    count>0 || return 0
    fw=par(p,"fruit_initial_fw"); w=fw*par(p,"fruit_initial_water_fraction")
    alpha=par(p,"fruit_initial_soluble_c_fraction")
    # alpha partitions carbon, while geometry reconstructs dry mass using
    # separate sugar and structural carbon fractions. Invert that same relation.
    c=(fw-w)/(alpha/par(p,"sugar_carbon_fraction")+(1-alpha)/par(p,"carbon_fraction"))
    soluble=c*alpha
    yield=par(p,"vegetative_yield")
    # Establishment construction cost is paid once. Subsequent fruit total respiration
    # is empirical, so it does not receive a second growth-yield penalty.
    count=min(count,floor(Int,t.nsc/(c/yield)))
    count>0 || return 0
    frac=par(p,"fruit_peel_fraction")
    tissues=Tissue[]
    for q in (frac,1-frac)
        nbackground=par(p,"fruit_other_osmotic")*1.e6*(w*q/par(p,"water_density"))/(par(p,"gas_constant")*298.15)
        x=Tissue(w*q,soluble*q,(c-soluble)*q,1.,nbackground)
        x.reference_volume=tissue_volume(x,p)/(1+par(p,"fruit_initial_turgor")/par(p,"fruit_bulk_modulus"))
        push!(tissues,x)
    end
    id=newid!(t);push!(t.fruits,Fruit(id,parent,bloom,count,tissues[1],tissues[2],true))
    cost=c*count/yield;t.nsc-=cost;t.ledger.growth_resp_c+=cost-c*count
    t.ledger.seed_water+=w*count
    event!(t,:fruit_set,id;carbon=cost,water=w*count,note="Paid 30-DAFB surviving-fruit initialization; establishment water charged to external supply")
    count
end

function fruit_loading_demand(t::Tree,p::Parameters,f::Fruit,water_phloem)
    cph=phloem_concentration(t,p)
    cp=f.peel.soluble_c/f.peel.water
    scale=(fruit_geometry(f,p).volume/par(p,"fruit_reference_volume"))^par(p,"fruit_transport_exponent")
    par(p,"fruit_carbon_loading")*scale*max(cph-cp,0.) + max(water_phloem,0.)*cph
end

function fruit_carbon_step!(t::Tree,p::Parameters,f::Fruit,temp,ppfd,dt,water_phloem,budget)
    g=fruit_geometry(f,p); age=Dates.value(t.time-f.bloom)/86400000
    rates=fruit_empirical_rates(p,temp,age,g.volume)
    # The driver freezes all fruit requests at the substep start and allocates
    # simultaneously; do not recompute concentrations in vector order here.
    import_c=min(max(budget,0.)/f.count,max(t.nsc,0.)/f.count)
    t.nsc-=import_c*f.count;f.peel.soluble_c+=import_c
    photo=par(p,"fruit_photosynthesis_amax")*ppfd/(ppfd+par(p,"fruit_photosynthesis_half"))*
        exp(-max(age,0.)/par(p,"fruit_photo_age_scale"))*g.area*par(p,"carbon_molar_mass")*1.e-6*dt
    f.peel.soluble_c+=photo;t.ledger.gross_c+=photo*f.count
    q=par(p,"fruit_carbon_internal")*(g.volume/par(p,"fruit_reference_volume"))^par(p,"fruit_transport_exponent")*
        (f.peel.soluble_c/f.peel.water-f.pulp.soluble_c/f.pulp.water)*dt
    q=clamp(q,-f.pulp.soluble_c,f.peel.soluble_c)
    f.peel.soluble_c-=q; f.pulp.soluble_c+=q
    r_actual=0.
    for (x,frac) in ((f.peel,par(p,"fruit_peel_fraction")),(f.pulp,1-par(p,"fruit_peel_fraction")))
        demand=rates.respiration_c*frac*dt
        actual=min(demand,x.soluble_c)
        actual+1.e-12<demand && (t.ledger.respiration_limited+=1)
        x.soluble_c-=actual;r_actual+=actual
        converted=x.soluble_c*(-expm1(-par(p,"fruit_structuralization")*dt/86400))
        x.soluble_c-=converted;x.structural_c+=converted
    end
    t.ledger.fruit_resp_c+=r_actual*f.count
    flux=get!(FruitFlux,t.fruit_fluxes,f.id)
    flux.carbon_import+=import_c;flux.carbon_internal+=q
    flux.respiration+=r_actual;flux.photosynthesis+=photo
    rates.extrapolated && (t.ledger.empirical_extrapolations+=1)
    import_c*f.count
end
