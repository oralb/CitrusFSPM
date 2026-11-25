const OrganCarbonRates = NamedTuple{(:gross_c_g_h,:respiration_c_g_h,
    :storage_c_g_h,:mobilization_c_g_h,:loading_c_g_h,:structural_growth_c_g_h,
    :growth_respiration_c_g_h,:sugar_change_c_g_h,:starch_change_c_g_h),NTuple{9,Float64}}

wood_maintenance_c_g_h(o, k, temperature_C) =
    o.structural_c_g * k.maintenance_per_h * k.maintenance_q10^((temperature_C-k.maintenance_reference_C)/10)

"""Approved P045 effective reserve exchange, in g C/h. The target and rates
are explicit scenario parameters, not textbook measurements. Gross withdrawals
are limited by the initial donor pools; new inputs are usable at the next step.
"""
function reserve_exchange_rates(o::VegetativeOrgan,k::OrganKinetics,dt_h::Real;
        reserved_sugar_c_g_h=0.)
    dt=scalar(dt_h,:dt_h;positive=true)
    reserved=scalar(reserved_sugar_c_g_h,:reserved_sugar_c_g_h)
    available=o.sugar_c_g/dt-reserved
    available>=-1e-12 || throw(DomainError(o.id,"initial sugar cannot fund respiration"))
    target=k.sugar_target_per_structural_c*o.structural_c_g
    storage=min(k.storage_per_h*max(o.sugar_c_g-target,0.),max(available,0.))
    mobilization=min(k.mobilization_per_h*max(target-o.sugar_c_g,0.),o.starch_c_g/dt)
    (storage_c_g_h=storage,mobilization_c_g_h=mobilization)
end

"""Find one detected transit-balance root in an explicit interval. The grid is
a diagnostic, not a mathematical proof of uniqueness. Invalid source domains
are recorded and split the interval: a root is never bracketed across a gap.
No root or multiple detected roots is an explicit failure, with no chosen fallback.
The absolute concentration-width guard defaults to Float64 epsilon: a steep
whole-canopy balance can require more refinement than 1e-12 g sugar/g water to
meet the unchanged carbon-residual tolerance. Explicit user-supplied width
tolerances retain their original failure semantics.
The evaluator returns `(residual, payload)`; payload may be any inspectable value.
"""
function solve_transit(evaluator,lo::Real,hi::Real;scan_points::Integer=17,
        residual_tol=1e-10,concentration_tol=eps(Float64),maxiter=100)
    isfinite(lo) && isfinite(hi) && 0<=lo<hi || throw(ArgumentError("invalid transit interval"))
    scan_points>=3 || throw(ArgumentError("at least three scan points required"))
    residual_tol>0 && concentration_tol>0 && maxiter>0 || throw(ArgumentError("invalid solver controls"))
    cache=Dict{Float64,Any}();invalid=Dict{Float64,String}()
    function evaluate(x)
        haskey(cache,x) && return cache[x]
        result=evaluator(x)
        isfinite(result.residual) || throw(DomainError(result.residual,"nonfinite transit residual"))
        cache[x]=result
    end
    grid=collect(range(Float64(lo),Float64(hi);length=scan_points))
    valid=Bool[]
    for x in grid
        try
            evaluate(x);push!(valid,true)
        catch err
            err isa DomainError || rethrow()
            invalid[x]=sprint(showerror,err);push!(valid,false)
        end
    end
    exact=[grid[i] for i in eachindex(grid) if valid[i] && abs(cache[grid[i]].residual)<=residual_tol]
    brackets=Tuple{Float64,Float64}[]
    for i in 1:length(grid)-1
        valid[i] && valid[i+1] || continue
        a,b=grid[i],grid[i+1]
        abs(cache[a].residual)>residual_tol && abs(cache[b].residual)>residual_tol || continue
        signbit(cache[a].residual)!=signbit(cache[b].residual) && push!(brackets,(a,b))
    end
    length(exact)+length(brackets)==1 || throw(DomainError(
        (exact_roots=length(exact),brackets=length(brackets),invalid_points=length(invalid)),
        "transit balance requires one detected root; do not silently select or extrapolate"))
    if !isempty(exact)
        x=only(exact);result=cache[x]
        return (root=x,residual=result.residual,payload=result.payload,
            evaluations=length(cache),invalid_scan_points=invalid,iterations=0)
    end
    a,b=only(brackets);fa=cache[a].residual
    for i in 1:maxiter
        x=(a+b)/2;result=evaluate(x)
        if abs(result.residual)<=residual_tol
            return (root=x,residual=result.residual,payload=result.payload,
                evaluations=length(cache),invalid_scan_points=invalid,iterations=i)
        end
        b-a>concentration_tol || throw(DomainError(result.residual,
            "transit bracket narrowed without meeting mass-balance tolerance"))
        a<x<b || throw(DomainError(result.residual,
            "transit bracket cannot be refined at Float64 precision"))
        if signbit(result.residual)==signbit(fa)
            a=x;fa=result.residual
        else
            b=x
        end
    end
    throw(DomainError(maxiter,"transit root iteration limit exceeded"))
end

"""Evaluate carbon and water at one immutable state. `:prescribed` uses an
explicit signed organ loading schedule (positive: organ to phloem). It is a
boundary condition, not a measured flux or an organ transport mechanism.
`:effective_gradient` (P047) uses G_i*(S_i/W_i - fC*Cp), in g C/h, with explicit
effective water scales and exchange conductances. It permits loading and
unloading but does not resolve axial phloem pressure flow. No extra prescribed
loading is accepted in that mode. Common concentration is solved so total
loading equals Fishman net import, with no hidden transit-carbon reservoir.

Respiration, reserve storage and prescribed loading spend only initial soluble
carbon. Growth uses the remaining initial sugar. Assimilation, mobilization and
incoming carbon enter the next state, preventing hidden within-step borrowing.
Failure to fund loading or respiration rejects the step; rates are not clipped.
Donor constraints are checked at the solved root, outside the concentration
scan. They cannot remove a valid root's neighbours or make Cp depend on dt.

Without fruits the effective-gradient balance is linear in Cp. It is solved
analytically and hydraulics is evaluated once; the same rates, donor checks and
explicit concentration bracket remain in force. This removes repeated hydraulic
solves from an annual nursery run without changing the allocation mechanism.
"""
function evaluate_function(state::PlantState,forcing::FunctionalForcing,parameters::FunctionalParameters,
        dt_h::Real;transport=:prescribed,prescribed_loading_c_g_h=nothing,leaf_cache=nothing)
    step_hours=scalar(dt_h,:dt_h;positive=true);validate_mapping(state,forcing,parameters)
    transport in (:prescribed,:effective_gradient) || throw(ArgumentError("unknown organ transport mode"))
    if transport==:prescribed
        isnothing(prescribed_loading_c_g_h) && throw(ArgumentError("supply a signed loading rate for every vegetative organ"))
        Set(keys(prescribed_loading_c_g_h))==Set(organ.id for organ in state.organs) ||
            throw(ArgumentError("prescribed loading IDs must match organs exactly"))
        all(isfinite,values(prescribed_loading_c_g_h)) || throw(ArgumentError("nonfinite loading input"))
        isempty(state.fruits) && throw(ArgumentError("without fruit demand the common phloem concentration is not identifiable in prescribed mode"))
    else
        isnothing(prescribed_loading_c_g_h) || throw(ArgumentError("gradient and prescribed loading cannot be combined"))
    end
    leaf_cache=isnothing(leaf_cache) ? prepare_leaf_exchange(state,forcing,parameters.leaf_parameters) : leaf_cache
    hydraulic_context=Ref{Union{Nothing,HydraulicContext}}(nothing)
    function candidate(concentration)
        # Lazy preparation stays inside the candidate so DomainErrors retain
        # the existing scan's invalid-point and root-selection semantics.
        if isnothing(hydraulic_context[])
            hydraulic_context[]=_prepare_hydraulic_context(state,forcing,parameters.network,parameters.leaf_parameters;leaf_cache=leaf_cache)
        end
        hydraulics=_evaluate_hydraulic_context(hydraulic_context[],concentration)
        loading=Dict{Int,Float64}(organ.id=>(transport==:prescribed ?
            Float64(prescribed_loading_c_g_h[organ.id]) :
            parameters.organ_kinetics[organ.id].exchange_g_water_h*(organ.sugar_c_g/organ.effective_water_g-parameters.fruit_carbon_fraction*concentration))
            for organ in state.organs)
        fruit_import=0.
        for fruit in state.fruits
            rates=hydraulics.fruit_evaluations[fruit.id].rates
            fruit_import+=fruit.count*parameters.fruit_carbon_fraction*(
                rates.active_substrate_g_h+rates.convective_substrate_g_h+rates.diffusive_substrate_g_h)
        end
        (residual=sum(values(loading))-fruit_import,payload=(loading=loading,hydraulics=hydraulics))
    end
    lower_concentration,upper_concentration=parameters.phloem_bracket_sugar_g_g_water
    analytic_nofruit=transport==:effective_gradient && isempty(state.fruits)
    solved=if analytic_nofruit
        sum_g=sum((parameters.organ_kinetics[organ.id].exchange_g_water_h for organ in state.organs);init=0.)
        sum_g>0 && isfinite(sum_g) || throw(DomainError(sum_g,
            "without fruit, positive total exchange conductance is required to identify Cp"))
        weighted=sum((parameters.organ_kinetics[organ.id].exchange_g_water_h*
            (organ.sugar_c_g/organ.effective_water_g) for organ in state.organs);init=0.)
        concentration=weighted/(sum_g*parameters.fruit_carbon_fraction)
        isfinite(concentration) || throw(DomainError(concentration,"nonfinite analytical no-fruit Cp"))
        # Preserve the existing endpoint residual tolerance. If the exact root
        # lies outside the explicit bracket by more than that tolerance, fail.
        bounded_concentration=clamp(concentration,lower_concentration,upper_concentration)
        result=candidate(bounded_concentration)
        abs(result.residual)<=1e-10 || throw(DomainError(concentration,
            "analytical no-fruit Cp lies outside its bracket or fails the carbon residual tolerance"))
        (root=bounded_concentration,residual=result.residual,payload=result.payload,evaluations=1,
            invalid_scan_points=Dict{Float64,String}(),iterations=0)
    else
        solve_transit(candidate,lower_concentration,upper_concentration;scan_points=parameters.root_scan_points)
    end
    hydraulics=solved.payload.hydraulics
    organ_rates=Dict{Int,OrganCarbonRates}()
    for organ in state.organs
        kinetics=parameters.organ_kinetics[organ.id]
        organ.kind==:leaf && kinetics.maintenance_per_h!=0 && throw(ArgumentError(
            "leaf respiration is already supplied by gas exchange; extra maintenance would double count"))
        gross=organ.kind==:leaf ? hydraulics.leaf_rates[organ.id].gross_c_g_h : 0.
        respiration=organ.kind==:leaf ? hydraulics.leaf_rates[organ.id].respiration_c_g_h :
            wood_maintenance_c_g_h(organ,kinetics,forcing.temperature_C)
        loading=solved.payload.loading[organ.id]
        mandatory=respiration+max(loading,0.)
        reserves=reserve_exchange_rates(organ,kinetics,step_hours;reserved_sugar_c_g_h=mandatory)
        available=max(0.,organ.sugar_c_g/step_hours-mandatory-reserves.storage_c_g_h)
        growth=min(kinetics.potential_growth_c_g_h,available/(1+kinetics.growth_respiration_per_structural_c))
        growth_resp=growth*kinetics.growth_respiration_per_structural_c
        sugar_change=gross-respiration-loading-reserves.storage_c_g_h+
            reserves.mobilization_c_g_h-growth-growth_resp
        organ_rates[organ.id]=(gross_c_g_h=gross,respiration_c_g_h=respiration,
            storage_c_g_h=reserves.storage_c_g_h,mobilization_c_g_h=reserves.mobilization_c_g_h,
            loading_c_g_h=loading,structural_growth_c_g_h=growth,
            growth_respiration_c_g_h=growth_resp,sugar_change_c_g_h=sugar_change,
            starch_change_c_g_h=reserves.storage_c_g_h-reserves.mobilization_c_g_h)
    end
    for fruit in state.fruits
        fruit_evaluation=hydraulics.fruit_evaluations[fruit.id];rates=fruit_evaluation.rates
        # Gross outgoing components cannot spend more than initial soluble sugar.
        gross_out=max(-rates.convective_substrate_g_h,0.)+max(-rates.diffusive_substrate_g_h,0.)
        gross_out*step_hours<=fruit_evaluation.soluble_sugar_g+1e-12 || throw(DomainError(fruit.id,
            "fruit gross outgoing substrate exceeds initial soluble sugar"))
    end
    (phloem_sugar_g_g_water=solved.root,transit_residual_c_g_h=solved.residual,
        organ_rates=organ_rates,hydraulics=hydraulics,
        root_diagnostics=(evaluations=solved.evaluations,iterations=solved.iterations,
            invalid_scan_points=solved.invalid_scan_points,interval=(lower_concentration,upper_concentration),
            method=analytic_nofruit ? :analytical_no_fruit : :scanned_nonlinear))
end
