"""Inspect the existing effective-gradient carbon allocation at one state.

This diagnostic calls `evaluate_function(...; transport=:effective_gradient)`;
it does not change rates, choose new physiological priorities, advance time or
commit growth. Its rates remain subject to the evaluator's initial-donor and
time-step restrictions. All fluxes below are g C/h, already multiplied by fruit
count exactly once. A vegetative record already represents its entire account.

`net_import_c_g_h` is positive into an organ; `loading_c_g_h` is positive out.
`import_c_g_h` and `export_c_g_h` split this *net* transfer by sign, not measured
simultaneous gross transport. `receiving_share` is the fraction of all positive
net imports. It is not the fraction of current photosynthesis sent to that organ.

`retained_growth_c_g_h` is vegetative structural-C growth or fruit net DW-C
change (which can be negative). `positive_retained_growth_share` normalizes
only its positive part; it excludes reserve change and respiration. Both share
fields are `nothing` when their denominator is zero. No separate soluble-sugar
mass is added to fruit DW-C because Fishman's sugar is already part of DW.

The diagnostics check organ stock identities, cancellation of internal transfer,
and the whole-tree external carbon balance. They are numerical checks, not
cultivar calibration or a new source-sink allocation law.
"""
function carbon_allocation_rates(s::PlantState,f::FunctionalForcing,
        p::FunctionalParameters,dt_h::Real;leaf_cache=nothing)
    e=evaluate_function(s,f,p,dt_h;transport=:effective_gradient,leaf_cache)
    vegetative=NamedTuple[];fruits=NamedTuple[]
    for o in sort(s.organs;by=x->x.id)
        r=e.organ_rates[o.id]
        imported=-r.loading_c_g_h
        stock_change=r.structural_growth_c_g_h+r.sugar_change_c_g_h+r.starch_change_c_g_h
        expected=r.gross_c_g_h-r.respiration_c_g_h-r.growth_respiration_c_g_h+imported
        residual=stock_change-expected
        allocation_balance_check(residual,stock_change,expected,"vegetative allocation identity")
        push!(vegetative,(id=o.id,kind=o.kind,count=1,
            loading_c_g_h=r.loading_c_g_h,net_import_c_g_h=imported,
            import_c_g_h=max(imported,0.),export_c_g_h=max(-imported,0.),
            gross_assimilation_c_g_h=r.gross_c_g_h,
            maintenance_or_leaf_respiration_c_g_h=r.respiration_c_g_h,
            growth_respiration_c_g_h=r.growth_respiration_c_g_h,
            total_respiration_c_g_h=r.respiration_c_g_h+r.growth_respiration_c_g_h,
            storage_c_g_h=r.storage_c_g_h,mobilization_c_g_h=r.mobilization_c_g_h,
            structural_growth_c_g_h=r.structural_growth_c_g_h,
            sugar_change_c_g_h=r.sugar_change_c_g_h,
            starch_change_c_g_h=r.starch_change_c_g_h,
            retained_growth_c_g_h=r.structural_growth_c_g_h,
            stock_change_c_g_h=stock_change,carbon_residual_c_g_h=residual))
    end
    for fruit in sort(s.fruits;by=x->x.id)
        r=e.hydraulics.fruit_evaluations[fruit.id].rates
        factor=fruit.count*p.fruit_carbon_fraction
        active=factor*r.active_substrate_g_h
        convective=factor*r.convective_substrate_g_h
        diffusive=factor*r.diffusive_substrate_g_h
        imported=active+convective+diffusive
        respiration=factor*r.respiration_dry_g_h
        stock_change=factor*r.dry_change_g_h
        residual=stock_change-(imported-respiration)
        allocation_balance_check(residual,stock_change,imported-respiration,"fruit allocation identity")
        push!(fruits,(id=fruit.id,kind=:fruit,count=fruit.count,
            loading_c_g_h=-imported,net_import_c_g_h=imported,
            import_c_g_h=max(imported,0.),export_c_g_h=max(-imported,0.),
            active_import_c_g_h=active,convective_import_c_g_h=convective,
            diffusive_import_c_g_h=diffusive,gross_assimilation_c_g_h=0.,
            total_respiration_c_g_h=respiration,
            dry_mass_change_c_g_h=stock_change,retained_growth_c_g_h=stock_change,
            stock_change_c_g_h=stock_change,carbon_residual_c_g_h=residual))
    end
    rows=[vegetative;fruits]
    imports=sum((r.import_c_g_h for r in rows);init=0.)
    exports=sum((r.export_c_g_h for r in rows);init=0.)
    positive_growth=sum((max(r.retained_growth_c_g_h,0.) for r in rows);init=0.)
    add_shares(r)=merge(r,(receiving_share=imports==0. ? nothing : r.import_c_g_h/imports,
        positive_retained_growth_share=positive_growth==0. ? nothing :
            max(r.retained_growth_c_g_h,0.)/positive_growth))
    vegetative=map(add_shares,vegetative);fruits=map(add_shares,fruits)
    gross=sum((r.gross_assimilation_c_g_h for r in rows);init=0.)
    respiration=sum((r.total_respiration_c_g_h for r in rows);init=0.)
    stock_change=sum((r.stock_change_c_g_h for r in rows);init=0.)
    transfer_residual=imports-exports
    external_residual=stock_change-gross+respiration
    allocation_balance_check(transfer_residual,imports,exports,"internal transfer cancellation")
    allocation_balance_check(external_residual,stock_change,gross-respiration,"whole-tree allocation identity")
    totals=(gross_assimilation_c_g_h=gross,total_respiration_c_g_h=respiration,
        import_c_g_h=imports,export_c_g_h=exports,
        retained_growth_c_g_h=sum((r.retained_growth_c_g_h for r in rows);init=0.),
        positive_retained_growth_c_g_h=positive_growth,stock_change_c_g_h=stock_change,
        transfer_residual_c_g_h=transfer_residual,external_residual_c_g_h=external_residual)
    (evaluation=e,vegetative=vegetative,fruits=fruits,totals=totals,
        baseline_id="citrus_carbon_allocation_v1",physiology_decision="P073",
        within_organ_priority=(:respiration_and_positive_export,:starch_storage,:structural_growth),
        new_income_availability=:next_accepted_state,
        transport=:effective_gradient,scope=:instantaneous_rates_not_committed_growth)
end

function allocation_balance_check(residual,a,b,label)
    isfinite(residual) && abs(residual)<=1e-8*max(1.,abs(a),abs(b)) ||
        throw(DomainError(residual,"$label does not close"))
    nothing
end
