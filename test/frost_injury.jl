using Dates, Test, Serialization
include("../src/pipeline/weather_input.jl")
include("../src/frost/organ_frost.jl")
include("../src/frost/frost_input.jl")
const F=OrganFrost
const start=DateTime(2018,1,25)
ex(kind,id,temp;kwargs...) = F.Exposure(;kind,id,temperature=temp,source="software fixture",kwargs...)

function pulse(state,x,hours;at=start)
    [F.assess!(state,at+Hour(i),x) for i in 0:hours-1]
end
function prime(state,n;at=start)
    for i in 500:-1:1
        F.record_air!(state,at-Hour(i),i<=n ? 4. : 16.)
    end
    state
end

@testset "Assumed floral-bud response on the seven published treatments" begin
    path = joinpath(@__DIR__, "../study/inputs/flower_bud_proxy_assay.csv")
    schedule = FrostInput.read_exposures(path)
    hours = sort(collect(keys(schedule)))
    @test length(hours) == 4
    @test all(length(rows) == 7 for rows in values(schedule))
    @test hours[end] - hours[1] == Hour(3)
    for (key, bud) in schedule[hours[2]]
        @test bud.cohort == "flower_bud_proxy"
        @test schedule[hours[1]][key].temperature == schedule[hours[4]][key].temperature == 0
        @test schedule[hours[3]][key].temperature == bud.temperature
        curve = F.TABLE["bud"][bud.stage]
        point = only(findall(==(bud.temperature), curve["temperature"]))
        original = ex(:bud, bud.id, bud.temperature; stage=bud.stage)
        floral = pulse(F.State("january"), bud, 2; at=hours[2])
        all_buds = pulse(F.State("january"), original, 2; at=hours[2])
        @test isnothing(first(floral).death_probability)
        @test last(floral).death_probability == last(all_buds).death_probability == curve["probability"][point]
        @test last(floral).susceptibility_draw == first(floral).susceptibility_draw == last(all_buds).susceptibility_draw
        @test last(floral).vitality == last(all_buds).vitality
        @test last(floral).reference == last(all_buds).reference * "_assumed_for_floral_bud"
    end
end

@testset "Printed Miyagawa controls and support" begin
    for mode in ("november","december","january")
        table=F.TABLE["winter"][mode]
        for (kind,age_class,name) in [(:leaf,"old","leaf_old"),(:leaf,"new","leaf_new"),(:shoot,"","shoot")]
            for (i,T) in enumerate(table["temperature"])
                r=last(pulse(F.State(mode),ex(kind,101,T;cohort=age_class),4))
                @test r.death_probability==table[name][i]
            end
        end
    end
    @test last(pulse(F.State("january"),ex(:shoot,1,-15.),4)).death_probability===nothing
    @test last(pulse(F.State("january"),ex(:leaf,1,-15.;cohort="new"),4)).vitality=="dead"
    @test last(pulse(F.State("january"),ex(:leaf,1,-2.;cohort="old"),4)).assessment=="outside_supported_response"
    @test last(pulse(F.State("january"),ex(:leaf,1,-8.),4)).assessment=="leaf_cohort_unresolved"
end

@testset "History, duration, exposure continuity and stable random draws" begin
    x=ex(:leaf,17,-8.;cohort="new")
    @test last(pulse(F.State("history"),x,4)).assessment=="incomplete_500h_history"
    for (n,p) in [(0,1.),(125,.75),(250,.5),(375,.25),(500,0.)]
        state=prime(F.State("history"),n)
        rows=pulse(state,x,4)
        @test last(rows).death_probability==p
        @test all(r->r.prior_cool_hours_500==n,rows)
        @test length(unique(r.susceptibility_draw for r in rows))==1
        @test all(isnothing(r.death_probability) for r in rows[1:3])
    end
    s=prime(F.State("history"),500)
    for i in 0:499
        F.record_air!(s,start+Hour(i),20.)
    end
    @test last(pulse(s,x,4;at=start+Hour(500))).death_probability==1
    s=F.State("january")
    temps=[-6.,-10.,-10.,-6.]
    a=[F.assess!(s,start+Hour(i-1),ex(:leaf,2,t;cohort="new")) for (i,t) in enumerate(temps)]
    @test last(a).sustained_temperature_C == -6
    @test last(a).death_probability == 0
    u=first(a).susceptibility_draw
    @test F.assess!(s,start+Hour(4),ex(:leaf,2,nothing;cohort="new")).assessment=="missing_tissue_temperature"
    b=F.assess!(s,start+Hour(5),ex(:leaf,2,-10.;cohort="new"))
    @test b.cold_hours==1 && b.susceptibility_draw!=u
    state=prime(F.State("history"),250); a=pulse(state,x,2)
    copy=deserialize(IOBuffer((io=IOBuffer();serialize(io,state);take!(io))))
    @test isequal(pulse(copy,x,2;at=start+Hour(2)),pulse(state,x,2;at=start+Hour(2)))
    for ids in ([1,2,3],[3,1,2])
        s=prime(F.State("history"),250)
        for i in ids
            r=last(pulse(s,ex(:leaf,i,-8.;cohort="new"),4))
            @test (r.vitality=="dead") == (F.susceptibility(F.DEFAULT_SEED,(:leaf,i),start)<.5)
        end
    end
end

@testset "Developmental stage, sublethal injury and mortality" begin
    for stage in ("short","long","late")
        tab=F.TABLE["bud"][stage]
        for (t,p) in zip(tab["temperature"],tab["probability"])
            @test last(pulse(F.State("history"),ex(:bud,9,t;stage,parent=4,rank=2),2)).death_probability==p
        end
    end
    @test F.bud_stage(10.)==""
    @test F.bud_stage(6.)==""
    @test F.bud_stage(4.)=="short"
    @test F.bud_stage(9.)=="long"
    s=F.State("sugiyama-winter")
    @test last(pulse(s,ex(:shoot,10,-8.8;flush="autumn"),3)).injury_grade==3
    @test last(pulse(F.State("sugiyama-winter"),ex(:leaf,10,-8.8;flush="spring"),3)).vitality=="injured"
    @test last(pulse(F.State("sugiyama-winter"),ex(:leaf,10,-8.8;flush="autumn"),3)).vitality=="dead"
    x=ex(:shoot,10,4.;fraction=.6,fraction_source="measured living length",last_live_node=2)
    r=F.assess!(s,start+Hour(3),x)
    @test r.living_fraction==.6 && r.last_live_node==2
    @test r.vitality=="injured"
    @test_throws ErrorException F.assess!(s,start+Hour(4),ex(:leaf,11,1.;fraction=.4))
    @test_throws ErrorException F.assess!(s,start,ex(:leaf,12,Inf))
end

@testset "Root evidence and root-zone age and temperature" begin
    x=ex(:root,1,-6.;age=40.,cohort="fine",depth=.2)
    @test last(pulse(F.State("january"),x,5)).assessment=="root_mortality_evidence_unavailable"
    @test_throws ErrorException F.assess!(F.State("january"),start,ex(:root,1,-4.))
    # Artificial root curves for wiring only. They are not distributed as biological coefficients.
    profile=Dict("tissue"=>"fine","age_days"=>[0.,100.],"duration_h"=>2,"temperature"=>[-6.,-2.],
        "november"=>[1.,0.],"january"=>[.2,0.],"taxon"=>"fixture","source"=>"test","locator"=>"test",
        "conditioning_window_h"=>3,"conditioning_threshold_C"=>5.,"conditioning_source"=>"test")
    s=prime(F.State("history"),500)
    for i in 3:-1:1
        F.assess!(s,start-Hour(i),ex(:root,1,10.;age=40.,cohort="fine",depth=.2);root_profiles=[profile])
    end
    F.assess!(s,start,x;root_profiles=[profile])
    r=F.assess!(s,start+Hour(1),x;root_profiles=[profile])
    @test r.conditioning_cool_hours==0 && isnothing(r.prior_cool_hours_500)
    @test r.death_probability==1 && r.vitality=="dead"
    @test isnothing(F.root_profile(ex(:root,2,-4.;age=200.,cohort="fine",depth=.2),[profile]))
end
