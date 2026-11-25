const LeafBiochemistry = NamedTuple{(:vc,:j,:rd,:gamma,:km),NTuple{5,Float64}}
const LeafGasExchange = NamedTuple{(:anet,:agross,:resp,:gs,:ci,:E),NTuple{6,Float64}}
const WeightedLeafExchange = NamedTuple{(:agross,:resp,:gs,:E),NTuple{4,Float64}}
const PreparedLeafLight = NamedTuple{(:light,:weight,:b,:open,:nonpositive_potential),
    Tuple{Float64,Float64,LeafBiochemistry,LeafGasExchange,Bool}}
const LeafExchangeAccount = NamedTuple{(:samples,:open),
    Tuple{Vector{PreparedLeafLight},WeightedLeafExchange}}

"""Leaf exchange prepared for a forcing interval.

Implement `check_leaf_cache` for input identity and `cached_leaf_exchange`
for the gas exchange at a trial leaf water potential.
"""
abstract type AbstractLeafExchangeCache end

"""Exact gas-exchange preparation for fixed forcing/capacity and leaf parameters.
No PPFD averaging, interpolation or new response equation is introduced. The
original leaf routine supplies the unconstrained stomatal optimum; only the
existing hydraulic multiplier and final assimilation solve are repeated.
Account area and hydraulic node are deliberately not cached: they are applied
from the current state at every hydraulic evaluation.
"""
struct LeafExchangeCache <: AbstractLeafExchangeCache
    signature::Any
    accounts::Dict{Int,LeafExchangeAccount}
    psi_open::Float64
    psi_close::Float64
    vpd_kpa::Float64
    co2_ppm::Float64
    pressure_kpa::Float64
end

function leaf_cache_signature(state::PlantState,forcing::FunctionalForcing,parameters::Citrus.Parameters)
    validate_light_samples(forcing)
    leaves=sort([organ for organ in state.organs if organ.kind==:leaf];by=organ->organ.id)
    # Preserve actual values, not object identity: mutable input dictionaries and
    # parameter overrides must invalidate an explicitly reused cache.
    parameter_values=[(id,parameters.entries[id]["value"],parameters.entries[id]["status"]) for id in sort(collect(keys(parameters.entries)))]
    light=[(organ.id,organ.capacity,forcing.absorbed_ppfd[organ.id],
        copy(get(forcing.leaf_light_samples,organ.id,LeafLightSample[]))) for organ in leaves]
    (forcing.temperature_C,forcing.vpd_kpa,forcing.co2_ppm,forcing.pressure_kpa,
        forcing.allow_temperature_extrapolation,forcing.frost_temperature_extrapolation,parameters.allow_assumptions,parameter_values,light)
end

function check_leaf_cache(cache::LeafExchangeCache,state::PlantState,forcing::FunctionalForcing,parameters::Citrus.Parameters)
    isequal(cache.signature,leaf_cache_signature(state,forcing,parameters)) || throw(ArgumentError(
        "leaf exchange cache is stale; prepare it again after changing light, capacity, forcing or leaf parameters"))
    nothing
end

function prepare_leaf_exchange(state::PlantState,forcing::FunctionalForcing,parameters::Citrus.Parameters)
    signature=leaf_cache_signature(state,forcing,parameters)
    psi_open=Citrus.parameter(parameters,"psi_open");psi_close=Citrus.parameter(parameters,"psi_close")
    psi_open>psi_close || throw(ArgumentError("leaf hydraulic opening potential must exceed closure potential"))
    # Concrete records preserve the original values and order while allowing
    # Julia to specialize repeated stressed and fully open leaf evaluations.
    accounts=Dict{Int,LeafExchangeAccount}()
    for organ in state.organs
        organ.kind==:leaf || continue
        rows=get(forcing.leaf_light_samples,organ.id,
            [(absorbed_ppfd=forcing.absorbed_ppfd[organ.id],area_fraction=1.)])
        prepared=map(rows) do sample
            biochemistry=Citrus.biochemical(parameters,forcing.temperature_C,sample.absorbed_ppfd,organ.capacity)
            gas_exchange=Citrus.leaf_exchange(parameters,forcing.temperature_C,sample.absorbed_ppfd,forcing.vpd_kpa,
                forcing.co2_ppm,forcing.pressure_kpa,psi_open;capacity=organ.capacity)
            (light=sample.absorbed_ppfd,weight=sample.area_fraction,b=biochemistry,open=gas_exchange,
             nonpositive_potential=first(Citrus.net_at_ci(biochemistry,forcing.co2_ppm))<=0)
        end
        total=(agross=sum(sample.weight*sample.open.agross for sample in prepared),
            resp=sum(sample.weight*sample.open.resp for sample in prepared),
            gs=sum(sample.weight*sample.open.gs for sample in prepared),
            E=sum(sample.weight*sample.open.E for sample in prepared))
        accounts[organ.id]=(samples=prepared,open=total)
    end
    LeafExchangeCache(signature,accounts,psi_open,psi_close,forcing.vpd_kpa,forcing.co2_ppm,forcing.pressure_kpa)
end

function cached_leaf_exchange(cache::LeafExchangeCache,leaf_id::Int,water_potential::Real)
    account=cache.accounts[leaf_id]
    hydraulic=clamp((water_potential-cache.psi_close)/(cache.psi_open-cache.psi_close),0.,1.)
    hydraulic==1. && return account.open
    gross=0.;resp=0.;gs_total=0.;water=0.
    for sample in account.samples
        gs=sample.open.gs*hydraulic
        agross=if sample.light<=0
            0.
        elseif sample.nonpositive_potential
            realized=Citrus.assimilation_at_gs(sample.b,max(gs,1.e-12),cache.co2_ppm)
            max(0.,realized.a+sample.b.rd)
        elseif gs<1.e-12
            0.
        else
            realized=Citrus.assimilation_at_gs(sample.b,gs,cache.co2_ppm)
            max(0.,realized.a+sample.b.rd)
        end
        # Original productive-leaf branch sets sub-1e-12 gs exactly to zero.
        sample.light>0 && !sample.nonpositive_potential && gs<1.e-12 && (gs=0.)
        gross+=sample.weight*agross;resp+=sample.weight*sample.b.rd
        gs_total+=sample.weight*gs
        water+=sample.weight*gs*max(cache.vpd_kpa,0.)/cache.pressure_kpa
    end
    (agross=gross,resp=resp,gs=gs_total,E=water)
end
