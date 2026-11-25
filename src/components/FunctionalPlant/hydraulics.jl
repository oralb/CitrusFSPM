const HydraulicLeafRates = NamedTuple{(:gross_c_g_h,:respiration_c_g_h,
    :transpiration_g_h,:gs),NTuple{4,Float64}}
const OpenLeafResult = NamedTuple{(:leaves,:demands,:leaf_water),
    Tuple{Dict{Int,HydraulicLeafRates},Vector{Float64},Float64}}

"Private prepared inputs for one immutable-state carbon evaluation."
struct HydraulicContext{Cache<:AbstractLeafExchangeCache}
    state::PlantState
    forcing::FunctionalForcing
    network::HydraulicNetwork
    leaf_cache::Cache
    gravity_mpa_per_m::Float64
    node_count::Int
    conductance_matrix::Matrix{Float64}
    soil_boundary::Vector{Float64}
    fruit_representatives::Vector{Int}
    reuse_identical_fruits::Bool
    leaf_nodes::Vector{Int}
    open_leaf_result::Base.RefValue{Union{Nothing,OpenLeafResult}}
end

"""First representative index for fruits with exactly equal evaluator inputs.

The map lives for one hydraulic call. Forcing and trial pressure are shared
within each node in that call; ID and count do not enter fishman_evaluate.
Count is still applied for each original account, in its original order.
"""
function _identical_fruit_representatives(state::PlantState)
    isempty(state.fruits) && return Int[]
    seen=Dict{Any,Int}()
    representatives=Vector{Int}(undef,length(state.fruits))
    firstfruit=first(state.fruits)
    firstage=state.time_h-firstfruit.time_origin_h+firstfruit.age_offset_h
    for (i,f) in enumerate(state.fruits)
        age=state.time_h-f.time_origin_h+f.age_offset_h
        # The usual seasonal cohort is identical. Exact isbits equality avoids
        # repeatedly hashing all23parameters; heterogeneous inputs still use
        # the complete key below, without rounding or parameter omission.
        if f.hydraulic_node==firstfruit.hydraulic_node && f.state===firstfruit.state &&
                f.bulk_density_g_cm3===firstfruit.bulk_density_g_cm3 &&
                f.parameters===firstfruit.parameters && f.turgor_bar===firstfruit.turgor_bar && age===firstage
            representatives[i]=1
            continue
        end
        key=(hydraulic_node=f.hydraulic_node,water_g=f.state.water_g,
            dry_mass_g=f.state.dry_mass_g,bulk_density_g_cm3=f.bulk_density_g_cm3,
            parameters=f.parameters.values,elapsed_h=age,turgor_bar=f.turgor_bar)
        representatives[i]=get!(seen,key,i)
    end
    representatives
end

"""
Evaluate a quasi-steady xylem network with local leaf gas exchange and Fishman
fruit boundaries. Heads include gravity; each organ receives the local pressure
potential `head - gravity * height`.

All xylem conductances are g H2O h^-1 MPa^-1. Fishman's source-solution phloem
flow is counted as approximate water under its original dilute-solution scheme.
The common local stem boundary feeds both fruit vascular flows; this is an
effective supply boundary, not an independently resolved phloem water network.

`Cp_sugar_ratio` is g specified sugar / g water. Fruit count is applied once to
network demands, while each returned Fishman evaluation remains per fruit.
Exactly equal fruit evaluator inputs reuse a result only within the current
pressure trial. No time-step, concentration or forcing result is carried into
another call, and original count multiplication and accumulation order remain.
`reuse_identical_fruits=false` retains the separate-evaluation reference path.
Leaf `capacity` is applied once through the existing biochemical response;
leaf fluxes are integrated over `area_m2`, without another capacity multiplier.
Optional within-account light samples evaluate each nonlinear leaf response
before area-weighted summation. Their leaves share the account's capacity and
hydraulic potential. A prepared cache is exact for this contract; the opening
plateau reuses its weighted flux sum and stress retains each sample response.

This is a pure state evaluation: it does not spend reserves, grow organs or
accept a time step. The existing leaf parameter object's usage audit may be
updated by Citrus.parameter, but plant states and supplied inputs are unchanged.

A damped Newton solve with a forward finite-difference Jacobian is intended for
small networks. It finds one local solution and does not certify global
uniqueness. Invalid initial Fishman pressure states, failed line searches and
unresolved nodal balances are explicit failures, never zero-flux fallbacks.
"""
function _prepare_hydraulic_context(state::PlantState, forcing::FunctionalForcing,
        network::HydraulicNetwork, leaf_parameters::Citrus.Parameters;
        leaf_cache=nothing,reuse_identical_fruits::Bool=true)
    node_count = length(network.parent)
    node_count > 0 || throw(ArgumentError("Hydraulic network must contain a root node"))
    length(network.height_m) == node_count == length(network.edge_k_g_h_mpa) ||
        throw(ArgumentError("Hydraulic network vector lengths differ"))
    network.parent[1] == 0 || throw(ArgumentError("Node one must be the hydraulic root"))
    all(isfinite, network.height_m) || throw(ArgumentError("Node heights must be finite"))
    isfinite(network.root_k_g_h_mpa) && network.root_k_g_h_mpa > 0 ||
        throw(ArgumentError("Root conductance must be finite and positive"))
    for i in 2:node_count
        1 <= network.parent[i] < i || throw(ArgumentError("Hydraulic parents must precede their children"))
        isfinite(network.edge_k_g_h_mpa[i]) && network.edge_k_g_h_mpa[i] > 0 ||
            throw(ArgumentError("Connected axial conductances must be finite and positive"))
    end
    ids = [organ.id for organ in state.organs]
    fruit_ids = [fruit.id for fruit in state.fruits]
    length(unique(vcat(ids, fruit_ids))) == length(ids) + length(fruit_ids) ||
        throw(ArgumentError("Vegetative organs and fruits need distinct unique IDs"))
    all(organ -> 1 <= organ.hydraulic_node <= node_count, state.organs) ||
        throw(ArgumentError("Vegetative organ references an absent hydraulic node"))
    all(fruit -> 1 <= fruit.hydraulic_node <= node_count, state.fruits) ||
        throw(ArgumentError("Fruit references an absent hydraulic node"))
    leaf_ids = Set(organ.id for organ in state.organs if organ.kind == :leaf)
    Set(keys(forcing.absorbed_ppfd)) == leaf_ids ||
        throw(ArgumentError("Absorbed PAR must cover exactly the explicit leaf IDs"))
    all(x -> isfinite(x) && x >= 0, values(forcing.absorbed_ppfd)) ||
        throw(ArgumentError("Absorbed PAR must be finite and nonnegative"))
    leaf_cache=isnothing(leaf_cache) ? prepare_leaf_exchange(state,forcing,leaf_parameters) : leaf_cache
    leaf_cache isa AbstractLeafExchangeCache || throw(ArgumentError("invalid leaf exchange cache"))
    check_leaf_cache(leaf_cache,state,forcing,leaf_parameters)
    all(isfinite, (forcing.temperature_C, forcing.ambient_rh, forcing.vpd_kpa,
                   forcing.co2_ppm, forcing.pressure_kpa, forcing.soil_psi_mpa)) ||
        throw(ArgumentError("Forcing scalars must be finite"))
    0 <= forcing.ambient_rh <= 1 && forcing.vpd_kpa >= 0 &&
        forcing.co2_ppm > 0 && forcing.pressure_kpa > 0 ||
        throw(ArgumentError("Humidity, VPD, CO2 or pressure is outside its physical domain"))

    gravity_mpa_per_m = Citrus.parameter(leaf_parameters, "gravity_mpa")
    isfinite(gravity_mpa_per_m) && gravity_mpa_per_m >= 0 || throw(ArgumentError("Gravity coefficient must be nonnegative"))
    conductance_matrix = zeros(node_count, node_count)
    conductance_matrix[1, 1] = network.root_k_g_h_mpa
    for i in 2:node_count
        j = network.parent[i]
        k = network.edge_k_g_h_mpa[i]
        conductance_matrix[i, i] += k
        conductance_matrix[j, j] += k
        conductance_matrix[i, j] -= k
        conductance_matrix[j, i] -= k
    end
    soil_boundary = zeros(node_count)
    soil_boundary[1] = network.root_k_g_h_mpa * forcing.soil_psi_mpa
    if !isempty(forcing.fruit_environment)
        Set(keys(forcing.fruit_environment))==Set(f.id for f in state.fruits) || error("Missing or stale fruit microclimate IDs")
        reuse_identical_fruits=false
    end
    fruit_representatives=reuse_identical_fruits ? _identical_fruit_representatives(state) :
        collect(eachindex(state.fruits))
    leaf_nodes=unique([organ.hydraulic_node for organ in state.organs if organ.kind==:leaf])
    # This context never leaves one immutable-state carbon evaluation. Do not
    # eagerly evaluate the open plateau: an extreme stressed state can have
    # finite realized rates even if its unused open rates would overflow.
    HydraulicContext(state,forcing,network,leaf_cache,gravity_mpa_per_m,node_count,conductance_matrix,soil_boundary,
        fruit_representatives,reuse_identical_fruits,leaf_nodes,
        Ref{Union{Nothing,OpenLeafResult}}(nothing))
end

function evaluate_hydraulics(state::PlantState, forcing::FunctionalForcing,
        network::HydraulicNetwork, leaf_parameters::Citrus.Parameters,
        Cp_sugar_ratio::Real; tol::Real=1e-8, maxiter::Integer=40,leaf_cache=nothing,
        reuse_identical_fruits::Bool=true)
    concentration = Float64(Cp_sugar_ratio)
    isfinite(concentration) && concentration >= 0 || throw(DomainError(Cp_sugar_ratio,
        "Phloem concentration must be finite and nonnegative (g sugar/g water)"))
    isfinite(tol) && tol > 0 || throw(ArgumentError("Hydraulic residual tolerance must be positive"))
    maxiter > 0 || throw(ArgumentError("Hydraulic iteration limit must be positive"))
    # Public calls always validate current inputs, including mutable light and
    # parameter dictionaries. Only the private Cp scan reuses prepared context.
    context=_prepare_hydraulic_context(state,forcing,network,leaf_parameters;
        leaf_cache=leaf_cache,reuse_identical_fruits=reuse_identical_fruits)
    _evaluate_hydraulic_context(context,concentration;tol=tol,maxiter=maxiter)
end

function _evaluate_hydraulic_context(context,Cp_sugar_ratio::Real;
        tol::Real=1e-8,maxiter::Integer=40)
    concentration=Float64(Cp_sugar_ratio)
    isfinite(concentration) && concentration>=0 || throw(DomainError(Cp_sugar_ratio,
        "Phloem concentration must be finite and nonnegative (g sugar/g water)"))
    isfinite(tol) && tol>0 || throw(ArgumentError("Hydraulic residual tolerance must be positive"))
    maxiter>0 || throw(ArgumentError("Hydraulic iteration limit must be positive"))
    (;state,forcing,network,leaf_cache,gravity_mpa_per_m,node_count,conductance_matrix,soil_boundary,fruit_representatives,
        reuse_identical_fruits,leaf_nodes,open_leaf_result)=context

    function evaluate(heads)
        all(isfinite, heads) || throw(DomainError(heads, "Nonfinite hydraulic trial heads"))
        demands = zeros(node_count)
        leaves = Dict{Int,HydraulicLeafRates}()
        fruits = Dict{Int,Any}()
        fruit_results = reuse_identical_fruits ? Vector{Any}(undef,length(state.fruits)) : nothing
        leaf_water = 0.0
        fruit_water = 0.0
        fruit_surface = 0.0
        # The standard cache has an exact open plateau. A custom evaluator is
        # called for every head trial so it can resolve its own dependencies.
        all_open=leaf_cache isa LeafExchangeCache && all(node->clamp((heads[node]-gravity_mpa_per_m*network.height_m[node]-leaf_cache.psi_close)/
            (leaf_cache.psi_open-leaf_cache.psi_close),0.,1.)==1.,leaf_nodes)
        if all_open && !isnothing(open_leaf_result[])
            open=open_leaf_result[]
            leaves=open.leaves;demands=copy(open.demands);leaf_water=open.leaf_water
        else
            # Preserve the original per-organ arithmetic and summation order,
            # including every partially/fully closed stomatal branch.
            for organ in state.organs
                organ.kind == :leaf || continue
                isfinite(organ.area_m2) && organ.area_m2 >= 0 &&
                    isfinite(organ.capacity) && organ.capacity >= 0 ||
                    throw(ArgumentError("Leaf area and capacity must be finite and nonnegative"))
                local_psi = heads[organ.hydraulic_node] - gravity_mpa_per_m * network.height_m[organ.hydraulic_node]
                gas = cached_leaf_exchange(leaf_cache,organ.id,local_psi)
                # Leaf A/R are micromol CO2 m^-2 s^-1; E is mol H2O m^-2 s^-1.
                gross = gas.agross * organ.area_m2 * 12.0107e-6 * 3600
                respiration = gas.resp * organ.area_m2 * 12.0107e-6 * 3600
                water = gas.E * organ.area_m2 * 18.01528 * 3600
                all(isfinite, (gross, respiration, water, gas.gs)) ||
                    throw(DomainError(organ.id, "Nonfinite leaf carbon/water rates"))
                leaves[organ.id] = (gross_c_g_h=gross, respiration_c_g_h=respiration,
                                transpiration_g_h=water, gs=gas.gs)
                demands[organ.hydraulic_node] += water
                leaf_water += water
            end
            # Cache only an actually evaluated successful plateau; the copy
            # excludes subsequent fruit additions to each trial's demands.
            all_open && (open_leaf_result[]=(leaves=leaves,demands=copy(demands),leaf_water=leaf_water))
        end
        for (i,fruit) in enumerate(state.fruits)
            fruit.count > 0 || throw(ArgumentError("Fruit count must be positive"))
            isfinite(fruit.bulk_density_g_cm3) && fruit.bulk_density_g_cm3 > 0 ||
                throw(ArgumentError("Explicit whole-fruit bulk density must be positive"))
            representative=fruit_representatives[i]
            result = if representative==i
                volume = (fruit.state.water_g + fruit.state.dry_mass_g) / fruit.bulk_density_g_cm3
                local_psi = heads[fruit.hydraulic_node] - gravity_mpa_per_m * network.height_m[fruit.hydraulic_node]
                micro=get(forcing.fruit_environment,fruit.id,nothing)
                boundary = SingleFruit.FishmanForcing(
                    temperature_K=(isnothing(micro) ? forcing.temperature_C : micro.tissue_C) + 273.15,
                    coupled_surface_loss_g_h=isnothing(micro) ? nothing : micro.evaporation_g_h,
                    ambient_rh=forcing.ambient_rh,
                    stem_water_potential_bar=10 * local_psi,
                    phloem_sugar_g_g_water=concentration,
                    saturation_pressure_model=forcing.fruit_saturation_pressure_model)
                SingleFruit.fishman_evaluate(fruit.state, boundary, fruit.parameters;
                    elapsed_h=state.time_h - fruit.time_origin_h + fruit.age_offset_h,
                    volume_cm3=volume, excluded_tissue_fresh_mass_g=0.0,active_clock=forcing.fruit_active_clock,
                    turgor_bar=fruit.turgor_bar)
            else
                fruit_results[representative]
            end
            isnothing(fruit_results) || (fruit_results[i]=result)
            fruits[fruit.id] = result
            vascular = fruit.count * (result.rates.xylem_g_h + result.rates.phloem_water_approx_g_h)
            surface = fruit.count * result.rates.transpiration_g_h
            demands[fruit.hydraulic_node] += vascular
            fruit_water += vascular
            fruit_surface += surface
        end
        residual = conductance_matrix * heads - soil_boundary + demands
        all(isfinite, residual) || throw(DomainError(residual, "Nonfinite hydraulic residual"))
        root_water = network.root_k_g_h_mpa * (forcing.soil_psi_mpa - heads[1])
        (heads_mpa=copy(heads), leaf_rates=leaves, fruit_evaluations=fruits,
         root_uptake_g_h=root_water, leaf_transpiration_g_h=leaf_water,
         fruit_transpiration_g_h=fruit_surface, fruit_vascular_inflow_g_h=fruit_water,
         node_residual_g_h=residual, max_node_residual_g_h=maximum(abs, residual))
    end

    # An equipotential total-head state is the no-demand solution, including gravity.
    heads = fill(forcing.soil_psi_mpa, node_count)
    current = evaluate(heads)
    current.max_node_residual_g_h <= tol && return merge(current, (iterations=0,))
    for iteration in 1:maxiter
        jacobian = copy(conductance_matrix)
        for j in 1:node_count
            delta = 1e-6 * max(1.0, abs(heads[j]))
            perturbed = copy(heads)
            perturbed[j] += delta
            shifted = evaluate(perturbed)
            jacobian[:, j] = (shifted.node_residual_g_h - current.node_residual_g_h) / delta
        end
        step = try
            -(jacobian \ current.node_residual_g_h)
        catch err
            err isa LinearAlgebra.SingularException || rethrow()
            error("Singular coupled hydraulic Jacobian; no fallback solution")
        end
        all(isfinite, step) || error("Nonfinite coupled hydraulic Newton step")
        damping = 1.0
        accepted = nothing
        for _ in 1:30
            trial_heads = heads + damping * step
            trial = try
                evaluate(trial_heads)
            catch err
                # A Newton proposal may cross Fishman's unsupported pressure domain.
                # Backtracking stays on the original physical branch; it changes no state.
                err isa DomainError || rethrow()
                nothing
            end
            if !isnothing(trial) && (trial.max_node_residual_g_h <= tol ||
                    trial.max_node_residual_g_h < current.max_node_residual_g_h)
                accepted = trial
                break
            end
            damping /= 2
        end
        isnothing(accepted) && error("Coupled hydraulic line search failed; no admissible decreasing-residual trial")
        current = accepted
        heads = current.heads_mpa
        current.max_node_residual_g_h <= tol && return merge(current, (iterations=iteration,))
    end
    error("Coupled hydraulic solve did not converge in $maxiter iterations; maximum nodal residual=$(current.max_node_residual_g_h) g/h")
end
