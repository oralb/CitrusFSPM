"Thermal history and reproductive census of one flowering season, retained in checkpoints."
Base.@kwdef mutable struct FloralSeason
    bud_gdd::Float64=0.
    bloom_gdd::Float64=0.
    bloom_gdd_at_swelling::Union{Nothing,Float64}=nothing
    first_open::Union{Nothing,Date}=nothing
    full_bloom::Union{Nothing,Date}=nothing
    eligible::Int=0
end

function flower_stage(fraction,profile)
    fraction>=1. && return 60
    index=searchsortedlast(profile["thermal_fractions"],fraction)
    index==0 ? 51 : profile["intermediate_codes"][index]
end

"Bud, construction and respiratory costs share one finite donor, allocated in proportion to unpaid demand."
function fund_flower_buds!(plant,reproduction,ids,budget,target,date,profile,donor_id; reserve_c_g=0.)
    target=clamp(target,0.,1.)
    retained=budget["flower_retained_c_g"]
    respiration=budget["flower_growth_respiration_c_g"]+budget["flower_nongrowth_respiration_c_g"]
    total=retained+respiration
    buds=[reproduction.flowers[id] for id in ids if haskey(reproduction.flowers,id) && reproduction.flowers[id].status==:bud]
    gap=[max(0.,target-f.retained_c_g/retained) for f in buds]
    required=sum(gap)*total
    donor=only(o for o in plant.state.organs if o.id==donor_id)
    paid=min(required,max(0.,donor.sugar_c_g-reserve_c_g))
    scale=required>0 ? paid/required : 0.
    before=R.total_carbon_stock(FP,plant,reproduction)
    if paid>0
        debit=R.debit_sugar(FP,plant,donor_id,paid)
        isnothing(debit.organs) && error("Floral payment exceeded donor sugar")
        state=FP.PlantState(plant.state.time_h,debit.organs,plant.state.fruits)
        plant=FP.update_planting_state(plant,state,plant.parameters)
    end
    rows=NamedTuple[]
    for (f,deficit) in zip(buds,gap)
        fraction=clamp(f.retained_c_g/retained+scale*deficit,0.,1.)
        # Exact endpoints when the entire deficit was paid. Do not round a near-full unpaid bud up.
        scale==1 && (fraction=max(target,f.retained_c_g/retained))
        f.retained_c_g=retained*fraction
        f.ovary_retained_c_g=budget["ovary_retained_c_g"]*fraction
        f.flower_dry_mass_g=budget["flower_dry_mass_g"]*fraction
        old=f.bbch
        f.bbch=flower_stage(fraction,profile)
        if f.bbch==60
            f.status=:flower
            f.flowering_on=date
            f.transition_on=date+Day(budget["transition_days"])
            while f.harvest_on<=f.transition_on
                f.harvest_on+=Year(1) # next scheduled harvest after this fruit actually exists
            end
        end
        if f.bbch!=old
            push!(reproduction.events,(event_id="bbch_$(f.id)_$(f.bbch)",event=:bbch_transition,
                flower_id=f.id,bbch=f.bbch,date=string(date),time_h=plant.state.time_h))
        end
        push!(rows,(date=string(date),flower_id=f.id,parent_id=f.parent_id,node_rank=f.node_rank,bbch=f.bbch,
            thermal_fraction=target,paid_fraction=fraction,paid_today_c_g=scale*deficit*total,
            retained_c_g=f.retained_c_g,growth_respiration_today_c_g=scale*deficit*budget["flower_growth_respiration_c_g"],
            nongrowth_respiration_today_c_g=scale*deficit*budget["flower_nongrowth_respiration_c_g"],
            donor_id=donor_id,donor_sugar_before_g=donor.sugar_c_g))
    end
    resp=paid*(respiration/total)
    R.check_residual(R.total_carbon_stock(FP,plant,reproduction)-before+resp,before,"daily bud funding")
    (;plant,resp,rows)
end

function advance_flower_season!(plant,repro,sites,plan,season,day_mean,date,development,budget,profile,donor_id,can_survive; reserve_c_g=0.)
    season.bud_gdd+=max(0.,day_mean-development["budburst_base_C"])
    season.bloom_gdd+=max(0.,day_mean-development["full_bloom_base_C"])
    if isnothing(season.bloom_gdd_at_swelling)
        season.bud_gdd>=development["budburst_gdd"] || return (;plant,resp=0.,rows=NamedTuple[])
        season.bloom_gdd_at_swelling=season.bloom_gdd
        for id in plan.flower_ids
            site=sites[id]
            if !can_survive(site)
                sites[id]=merge(site,(status=:frost_ineligible,bloom_evaluated_on=string(date)))
                continue
            end
            R.parent_stem(plant,site.parent_id)
            harvest=Date(site.flowering_year,budget["harvest_month"],budget["harvest_day"])
            repro.flowers[id]=R.FlowerRecord(id,site.parent_id,site.node_rank,site.flower_type,0.,0.,0.,
                nothing,nothing,nothing,harvest,site.source_profile,"Daily thermal and sugar-funded floral development",
                :bud,nothing,nothing,nothing,date,51)
            sites[id]=merge(site,(status=:developing,))
            season.eligible+=1
            push!(repro.events,(event_id="bbch_$(id)_51",event=:bbch_transition,flower_id=id,bbch=51,date=string(date),time_h=plant.state.time_h))
        end
    end
    span=development["full_bloom_gdd"]-season.bloom_gdd_at_swelling
    target=span>0 ? clamp((season.bloom_gdd-season.bloom_gdd_at_swelling)/span,0.,1.) : 1.
    result=fund_flower_buds!(plant,repro,plan.flower_ids,budget,target,date,profile,donor_id;reserve_c_g)
    opened=[repro.flowers[id] for id in plan.flower_ids if haskey(repro.flowers,id) && !isnothing(repro.flowers[id].flowering_on)]
    for f in opened
        if f.flowering_on==date
            sites[f.id]=merge(sites[f.id],(status=:flower_created,bloom_evaluated_on=string(date)))
        end
    end
    if !isempty(opened) && isnothing(season.first_open)
        season.first_open=date
    end
    if season.eligible>0 && 2length(opened)>=season.eligible && isnothing(season.full_bloom)
        season.full_bloom=date
        for id in plan.flower_ids
            haskey(repro.flowers,id) && (repro.flowers[id].full_bloom_on=date)
        end
    end
    result
end
