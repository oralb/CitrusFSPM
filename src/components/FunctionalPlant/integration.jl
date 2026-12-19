"""Integrate dlog(V) = phi * max(P-Y,0) dt + dP/epsilon for a turgid fruit.

Volume is the same constant-density water-plus-dry-matter volume used for its
radius. The logarithmic ratio is exact for the accepted mass change. Evaluate
irreversible wall extension by the trapezoid rule, solving the endpoint yield
term implicitly. Modulus is registered in MPa, Fishman pressures in bar.
"""
function advance_fruit_turgor(fruit, initial_bar, rates, dt, modulus_mpa; wall_extensibility_per_bar_h=nothing)
    if isnothing(modulus_mpa)
        isnothing(fruit.turgor_bar) || throw(ArgumentError("A fruit with stored turgor requires an elastic water model"))
        return nothing
    end
    mass=fruit.state.water_g+fruit.state.dry_mass_g
    relative_volume_change=dt*(rates.water_change_g_h+rates.dry_change_g_h)/mass
    epsilon_bar=10*modulus_mpa
    v=fruit.parameters.values
    yield_bar=v.yield_pressure_bar
    # The cell-number sink limit supplies phi; otherwise the Fishman constant applies.
    phi=isnothing(wall_extensibility_per_bar_h) ? v.wall_extensibility_per_bar_h : wall_extensibility_per_bar_h
    half_relaxation=epsilon_bar*phi*dt/2
    free_bar=initial_bar+epsilon_bar*log1p(relative_volume_change)-half_relaxation*max(initial_bar-yield_bar,0.)
    final_bar=free_bar>yield_bar ? yield_bar+(free_bar-yield_bar)/(1+half_relaxation) : free_bar
    isfinite(final_bar) && final_bar>=0 || throw(DomainError(final_bar,
        "Fruit $(fruit.id) reached the limit of the positive-turgor pressure–volume relation"))
    final_bar
end

"""Pure forward proposal. Inputs are never mutated; mass checks include every
explicit organ and fruit multiplicity. Plant water storage here is fruit water
only: vegetative hydraulics is quasi-steady with no tissue capacitance state.
"""
function propose_step(s::PlantState,f::FunctionalForcing,p::FunctionalParameters,dt_h::Real;kwargs...)
    dt=scalar(dt_h,:dt_h;positive=true)
    e=evaluate_function(s,f,p,dt;kwargs...)
    organs=VegetativeOrgan[];fruits=FruitUnit[]
    for o in s.organs
        r=e.organ_rates[o.id]
        sugar=o.sugar_c_g+dt*r.sugar_change_c_g_h
        starch=o.starch_c_g+dt*r.starch_change_c_g_h
        min(sugar,starch)>=-1e-12 || throw(DomainError(o.id,"negative vegetative donor pool"))
        push!(organs,VegetativeOrgan(id=o.id,kind=o.kind,hydraulic_node=o.hydraulic_node,
            structural_c_g=o.structural_c_g+dt*r.structural_growth_c_g_h,
            sugar_c_g=max(0.,sugar),starch_c_g=max(0.,starch),effective_water_g=o.effective_water_g,
            area_m2=o.area_m2,capacity=o.capacity))
    end
    fruit_resp=0.
    for fruit in s.fruits
        hydraulic=e.hydraulics.fruit_evaluations[fruit.id]
        r=hydraulic.rates
        water=fruit.state.water_g+dt*r.water_change_g_h
        dry=fruit.state.dry_mass_g+dt*r.dry_change_g_h
        water>0 && dry>=0 || throw(DomainError(fruit.id,"negative fruit mass proposal"))
        state=SingleFruit.MassState(water,dry)
        cells=fruit.cells;phi=nothing
        if !isnothing(f.fruit_cell_parameters)
            isnothing(cells) && throw(ArgumentError("Fruit $(fruit.id) has no cell state under the cell-number sink limit"))
            micro=get(f.fruit_environment,fruit.id,nothing)
            tissue_C=isnothing(micro) ? f.temperature_C : micro.tissue_C
            phi=SingleFruit.cell_wall_extensibility(cells,tissue_C,f.fruit_cell_parameters)
            cells=SingleFruit.advance_cells(cells,tissue_C,dt,f.fruit_cell_parameters)
        end
        turgor_bar=advance_fruit_turgor(fruit,hydraulic.fruit.Pf_bar,r,dt,f.fruit_bulk_modulus_mpa;
            wall_extensibility_per_bar_h=phi)
        push!(fruits,FruitUnit(id=fruit.id,hydraulic_node=fruit.hydraulic_node,count=fruit.count,
            state=state,bulk_density_g_cm3=fruit.bulk_density_g_cm3,parameters=fruit.parameters,
            age_offset_h=fruit.age_offset_h,time_origin_h=fruit.time_origin_h,turgor_bar=turgor_bar,cells=cells))
        fruit_resp+=fruit.count*p.fruit_carbon_fraction*r.respiration_dry_g_h
    end
    updated=PlantState(s.time_h+dt,organs,fruits)
    ledger=(gross_assimilation_c_g=dt*sum(r.gross_c_g_h for r in values(e.organ_rates)),
        respiration_c_g=dt*(fruit_resp+sum(r.respiration_c_g_h+r.growth_respiration_c_g_h for r in values(e.organ_rates))),
        root_uptake_g=dt*e.hydraulics.root_uptake_g_h,
        leaf_transpiration_g=dt*e.hydraulics.leaf_transpiration_g_h,
        fruit_transpiration_g=dt*e.hydraulics.fruit_transpiration_g_h)
    cr=carbon_stock(updated,p)-carbon_stock(s,p)-ledger.gross_assimilation_c_g+ledger.respiration_c_g
    wr=water_stock(updated)-water_stock(s)-ledger.root_uptake_g+ledger.leaf_transpiration_g+ledger.fruit_transpiration_g
    abs(cr)<=1e-8*max(1.,dt) || throw(DomainError(cr,"carbon ledger does not close"))
    abs(wr)<=1e-7*max(1.,dt) || throw(DomainError(wr,"water ledger does not close"))
    organ_ledger=Dict(id=>(gross_c_g=dt*r.gross_c_g_h,respiration_c_g=dt*r.respiration_c_g_h,
        loading_c_g=dt*r.loading_c_g_h,storage_c_g=dt*r.storage_c_g_h,
        mobilization_c_g=dt*r.mobilization_c_g_h,structural_growth_c_g=dt*r.structural_growth_c_g_h,
        growth_respiration_c_g=dt*r.growth_respiration_c_g_h) for (id,r) in e.organ_rates)
    fruit_ledger=Dict{Int,NamedTuple}()
    for fruit in s.fruits
        evaluation=e.hydraulics.fruit_evaluations[fruit.id]
        r=evaluation.rates
        factor=dt*fruit.count*p.fruit_carbon_fraction
        active=factor*r.active_substrate_g_h;convective=factor*r.convective_substrate_g_h
        diffusive=factor*r.diffusive_substrate_g_h
        fruit_ledger[fruit.id]=(net_import_c_g=active+convective+diffusive,
            active_import_c_g=active,convective_import_c_g=convective,diffusive_import_c_g=diffusive,
            maintenance_respiration_c_g=factor*evaluation.respiration.maintenance_dry_g_h,
            growth_respiration_c_g=factor*evaluation.respiration.growth_dry_g_h,
            respiration_c_g=factor*r.respiration_dry_g_h,retained_growth_c_g=factor*r.dry_change_g_h,
            vascular_water_g=dt*fruit.count*(r.xylem_g_h+r.phloem_water_approx_g_h),
            transpiration_g=dt*fruit.count*r.transpiration_g_h)
    end
    (state=updated,evaluation=e,ledger=ledger,organ_ledger=organ_ledger,fruit_ledger=fruit_ledger,
        carbon_residual_g=cr,water_residual_g=wr)
end

"""Advance constant forcing without mutating the caller. Admissibility errors
halve the numerical step; persistent lack of substrate or a missing physical
root still fails explicitly. This is not an automatic starvation mechanism.
"""
function advance_interval(s::PlantState,f::FunctionalForcing,p::FunctionalParameters,duration_h::Real;
        max_step_h::Real,min_step_h::Real,record_fruit_water::Bool=false,kwargs...)
    duration=scalar(duration_h,:duration_h;positive=true)
    maxdt=scalar(max_step_h,:max_step_h;positive=true)
    mindt=scalar(min_step_h,:min_step_h;positive=true)
    mindt<=maxdt || throw(ArgumentError("minimum step exceeds maximum"))
    target=s.time_h+duration;current=s
    isfinite(target) && target>s.time_h || throw(ArgumentError("duration cannot advance the represented time"))
    ledger=(gross_assimilation_c_g=0.,respiration_c_g=0.,root_uptake_g=0.,leaf_transpiration_g=0.,fruit_transpiration_g=0.)
    organ_ledger=Dict(o.id=>(gross_c_g=0.,respiration_c_g=0.,loading_c_g=0.,storage_c_g=0.,
        mobilization_c_g=0.,structural_growth_c_g=0.,growth_respiration_c_g=0.) for o in s.organs)
    fruit_ledger=Dict(f.id=>(net_import_c_g=0.,active_import_c_g=0.,convective_import_c_g=0.,
        diffusive_import_c_g=0.,maintenance_respiration_c_g=0.,growth_respiration_c_g=0.,
        respiration_c_g=0.,retained_growth_c_g=0.,vascular_water_g=0.,
        transpiration_g=0.) for f in s.fruits)
    fruit_water_ledger=record_fruit_water ? Dict(fruit.id=>(
        xylem_water_g=0.,phloem_water_approx_g=0.,surface_water_loss_g=0.,
        supply_xylem_psi_mean_mpa=0.) for fruit in s.fruits) : nothing
    steps=0;rejected=0;maxcr=0.;maxwr=0.;last=nothing
    while current.time_h<target
        dt=min(maxdt,target-current.time_h)
        while true
            proposal=try
                propose_step(current,f,p,dt;kwargs...)
            catch err
                err isa DomainError || rethrow()
                rejected+=1
                dt/2>=mindt || throw(DomainError(dt,sprint(showerror,err)*"; minimum step reached"))
                dt/=2
                nothing
            end
            isnothing(proposal) && continue
            proposal.state.time_h>current.time_h || throw(ArgumentError("step is too small to advance represented time"))
            # Count only accepted substeps. Rates are per fruit, whereas ledger
            # quantities describe the full cohort represented by each ID.
            if record_fruit_water
                for fruit in current.fruits
                    fruit_evaluation=proposal.evaluation.hydraulics.fruit_evaluations[fruit.id]
                    rates=fruit_evaluation.rates
                    previous=fruit_water_ledger[fruit.id]
                    cohort_hours=fruit.count*dt
                    # Px is the height-corrected xylem supply passed to Fishman.
                    # Average over accepted substeps, independent of cohort count.
                    supply_xylem_psi_mpa=fruit_evaluation.vascular.Px_bar/10
                    fruit_water_ledger[fruit.id]=(
                        xylem_water_g=previous.xylem_water_g+cohort_hours*rates.xylem_g_h,
                        phloem_water_approx_g=previous.phloem_water_approx_g+cohort_hours*rates.phloem_water_approx_g_h,
                        surface_water_loss_g=previous.surface_water_loss_g+cohort_hours*rates.transpiration_g_h,
                        supply_xylem_psi_mean_mpa=previous.supply_xylem_psi_mean_mpa+(dt/duration)*supply_xylem_psi_mpa)
                end
            end
            current=proposal.state;last=proposal.evaluation;steps+=1
            ledger=NamedTuple{keys(ledger)}(Tuple(getfield(ledger,k)+getfield(proposal.ledger,k) for k in keys(ledger)))
            for (id,old) in organ_ledger
                organ_ledger[id]=NamedTuple{keys(old)}(Tuple(getfield(old,k)+getfield(proposal.organ_ledger[id],k) for k in keys(old)))
            end
            for (id,old) in fruit_ledger
                fruit_ledger[id]=NamedTuple{keys(old)}(Tuple(getfield(old,k)+getfield(proposal.fruit_ledger[id],k) for k in keys(old)))
            end
            maxcr=max(maxcr,abs(proposal.carbon_residual_g));maxwr=max(maxwr,abs(proposal.water_residual_g))
            break
        end
    end
    cr=carbon_stock(current,p)-carbon_stock(s,p)-ledger.gross_assimilation_c_g+ledger.respiration_c_g
    wr=water_stock(current)-water_stock(s)-ledger.root_uptake_g+ledger.leaf_transpiration_g+ledger.fruit_transpiration_g
    (state=current,evaluation=last,ledger=ledger,organ_ledger=organ_ledger,fruit_ledger=fruit_ledger,
        fruit_water_ledger=fruit_water_ledger,carbon_residual_g=cr,water_residual_g=wr,
        steps=steps,rejected_steps=rejected,max_carbon_residual_g=maxcr,max_water_residual_g=maxwr)
end
