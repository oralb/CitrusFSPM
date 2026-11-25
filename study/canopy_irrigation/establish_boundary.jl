# Establish a short experiment from an accepted Namwon tree. Preserve organ IDs,
# carbon, fruit turgor, developmental clocks and all irreversible rind histories.
using Dates, TOML, SHA
package, pointer, target, substrate, met = ARGS
include(joinpath(package,"src/simulation/run_phase1.jl"))
include(joinpath(package,"src/pipeline/weather_input.jl"))
include(joinpath(package,"src/frost/organ_frost.jl"))
include(joinpath(package,"src/frost/frost_input.jl"))
source=TOML.parsefile(pointer)
destination=TOML.parsefile(joinpath(target,"checkpoints/latest.toml"))
@assert destination["completed_days"]==0 && !isfile(joinpath(target,"run_receipt.toml"))
binary=joinpath(dirname(pointer),source["file"])
@assert bytes2hex(open(sha256,binary))==source["sha256"]
for k in ("fruit_bulk_modulus_mpa","fruit_initial_turgor","fruit_vmax_g_gDW_h","fruit_clock_scale","fruit_active_clock")
    @assert source["identity"][k]==destination["identity"][k]
end
@assert source["identity"]["runtime_options"]["start_date"]==destination["identity"]["runtime_options"]["start_date"]=="2015-01-01"
payload=Phase1Checkpoint.deserialize(binary)
start=DateTime(2015,1,1)+Day(payload.completed_days)
@assert payload.plant.state.time_h==24*payload.completed_days
if !hasproperty(payload,:frost) || isnothing(payload.frost)
    # Archived reference tree has no injury state. Begin this prospective
    # spring experiment with its living organs and measured preceding weather.
    frost=OrganFrost.State("history")
    FrostInput.prime!(frost,FrostInput.air_temperatures(met,start-Hour(500),start-Hour(1)),start)
    global payload=merge(payload,(;frost))
end
if substrate!="carry"
    profile=RootZoneWater.load_soil_profile(substrate,"volcanic")
    # This is a soil boundary treatment. Attached fruit keep their turgor,
    # water, age and irreversible rind flags from the day of the split.
    global payload=merge(payload,(soil_state=RootZoneWater.initial_state(profile),
        soil_totals=Dict(k=>0. for k in keys(payload.soil_totals)),max_soil_residual_mm=0.))
end
# A trial exports its own stream interval. Prior records and the hash of the
# established tree are retained by the donor, with absolute clocks in the state.
streams=Dict(name=>open(joinpath(target,name),"a") for name in keys(destination["stream_offsets"]))
try
    save_checkpoint(target,payload,destination["identity"],streams)
finally
    foreach(close,values(streams))
end
open(joinpath(target,"trial_start.toml"),"w") do io
    TOML.print(io,Dict("start_kst"=>string(start),"tree_sha256"=>source["sha256"],
        "substrate_at_boundary"=>substrate=="carry" ? "carried orchard water" : basename(substrate),
        "soil_water_mm"=>payload.soil_state.water_mm,"living_fruit_at_boundary"=>length(payload.plant.state.fruits),
        "exported_interval_begins_at_this_boundary"=>true);sorted=true)
end
