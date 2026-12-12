# Observations only. Each clock row commits the preceding accepted hour.
const RESULT_STREAMS = ("clock_hourly.csv", "organ_hourly.csv", "hydraulic_hourly.csv",
    "fruit_exchange_hourly.csv", "flower_hourly.csv", "geometry_intervals.jsonl", "fruit_surface_grid.csv", "fruit_surface_hourly.csv")

result_row(io, row) = write_result_fields(io, pairs(row))

function write_result_fields(io, fields)
    position(io)==0 && println(io, join((string(k) for (k,_) in fields), ','))
    for (i, (_,value)) in enumerate(fields)
        i>1 && write(io, ',')
        if isnothing(value) || ismissing(value)
            continue
        elseif value isa AbstractString || value isa Symbol
            write(io, '"', replace(string(value), '"'=>"\"\""), '"')
        else
            print(io, value)
        end
    end
    write(io, '\n')
end

function record_organ_exchange(streams, stamp, before, step, parameters, forcing, meta)
    water = step.evaluation.hydraulics
    network = parameters.network
    gravity = C.parameter(parameters.leaf_parameters, "gravity_mpa")
    for node in eachindex(water.heads_mpa)
        result_row(streams["hydraulic_hourly.csv"], (;interval_start_kst=stamp, node,
            parent_node=network.parent[node], height_m=network.height_m[node],
            edge_conductance_g_h_mpa=network.edge_k_g_h_mpa[node], root_conductance_g_h_mpa=network.root_k_g_h_mpa,
            head_mpa=water.heads_mpa[node], water_potential_mpa=water.heads_mpa[node]-gravity*network.height_m[node],
            residual_g_h=water.node_residual_g_h[node]))
    end
    for (initial, organ) in zip(before.state.organs, step.state.organs)
        id=organ.id
        rates = step.evaluation.organ_rates[id]
        ledger = step.organ_ledger[id]
        gas = get(water.leaf_rates, id, nothing)
        kinetic = parameters.organ_kinetics[id]
        local_psi = water.heads_mpa[organ.hydraulic_node] - gravity*network.height_m[organ.hydraulic_node]
        area = organ.area_m2
        scale = 12.0107e-6 * 3600 * area
        gross = !isnothing(gas) && scale>0 ? gas.gross_c_g_h/scale : nothing
        resp = !isnothing(gas) && scale>0 ? gas.respiration_c_g_h/scale : nothing
        transp = !isnothing(gas) && area>0 ? gas.transpiration_g_h/(18.01528*3600*area) : nothing
        origin=before.provenance[id]
        result_row(streams["organ_hourly.csv"], (;interval_start_kst=stamp,organ_id=id,kind=organ.kind,
            shoot_id=get(meta[id],:shoot_id,nothing),node_rank=get(meta[id],:node_rank,nothing),parent_id=origin.parent_id,
            hydraulic_node=organ.hydraulic_node, age_days_at_start=FP.organ_age_days(before,id),
            structural_start_c_g=initial.structural_c_g,sugar_start_c_g=initial.sugar_c_g,starch_start_c_g=initial.starch_c_g,
            structural_c_g=organ.structural_c_g,sugar_c_g=organ.sugar_c_g,starch_c_g=organ.starch_c_g,
            effective_water_g=organ.effective_water_g,area_m2=area,capacity=organ.capacity,
            water_potential_mpa=local_psi, absorbed_ppfd_umol_m2_s=get(forcing.absorbed_ppfd,id,nothing),
            gs_mol_m2_s=isnothing(gas) ? nothing : gas.gs, transpiration_mol_m2_s=transp,
            gross_assimilation_umol_m2_s=gross, leaf_respiration_umol_m2_s=resp,
            net_assimilation_umol_m2_s=isnothing(gross) ? nothing : gross-resp,
            wue_umol_co2_mol_water=isnothing(transp) || transp<=0 ? nothing : (gross-resp)/transp,
            ledger..., rates..., (;(k=>getfield(kinetic,k) for k in fieldnames(typeof(kinetic)))...)...))
    end
end

"""Keep the terminal accepted rate evaluation and integrated carbon fluxes in separate columns."""
function record_fruit_exchange(io, stamp, fruit, step, old, evolved, heat, centre, flower)
    values = step.evaluation.hydraulics.fruit_evaluations[fruit.id]
    fields = Pair{Symbol,Any}[]
    for name in keys(values)
        v=values[name]
        if v isa Real || isnothing(v)
            push!(fields,Symbol("last_",name)=>v)
        else
            for k in fieldnames(typeof(v))
                push!(fields,Symbol("last_",name,"_",k)=>getfield(v,k))
            end
        end
    end
    for (i,horizon) in pairs((24,48,72))
        push!(fields,Symbol("reference_radius_mm_",horizon,"h")=>evolved.state.reference_mm[i])
        for layer in (:albedo,:flavedo)
            was = getfield(old,layer)[i]; now = getfield(evolved.state,layer)[i]
            push!(fields,Symbol(layer,"_cracked_",horizon,"h")=>now,
                  Symbol(layer,"_first_crack_",horizon,"h")=>(now && !was))
        end
    end
    # Save each constant in the actual per-fruit parameter set, including Vmax overrides.
    recipe = fruit.parameters.values
    identity=(;interval_start_kst=stamp,fruit_id=fruit.id,fruit_count=fruit.count,hydraulic_node=fruit.hydraulic_node,
        flower_id=isnothing(flower) ? nothing : flower.id, parent_id=isnothing(flower) ? nothing : flower.parent_id,
        node_rank=isnothing(flower) ? nothing : flower.node_rank,
        dafb=isnothing(flower) || isnothing(flower.full_bloom_on) ? nothing : Dates.value(Date(stamp)-flower.full_bloom_on),
        water_g=fruit.state.water_g,dry_mass_g=fruit.state.dry_mass_g,fresh_mass_g=fruit.state.water_g+fruit.state.dry_mass_g,
        bulk_density_g_cm3=fruit.bulk_density_g_cm3,time_origin_h=fruit.time_origin_h,age_offset_h=fruit.age_offset_h,
        end_turgor_bar=fruit.turgor_bar,x_m=isnothing(centre) ? nothing : centre[1],
        y_m=isnothing(centre) ? nothing : centre[2],z_m=isnothing(centre) ? nothing : centre[3],
        reverse_surface_water_g=isnothing(heat) ? nothing : heat.reverse_g)
    row=Pair{Symbol,Any}[pairs(identity)...]
    append!(row,pairs(step.fruit_ledger[fruit.id]))
    append!(row,fields)
    for (k,v) in pairs(recipe)
        push!(row,Symbol("parameter_",k)=>v)
    end
    write_result_fields(io,row)
end

function record_flower_states(io, stamp, reproduction, sites)
    for flower in values(reproduction.flowers)
        flower.status in (:bud,:flower,:ovary,:fruit) || continue
        result_row(io,(;interval_start_kst=stamp,flower_id=flower.id,
            shoot_id=haskey(sites,flower.id) ? sites[flower.id].shoot_id : nothing,
            (;(k=>getfield(flower,k) for k in fieldnames(typeof(flower)) if k!=:id)...)...))
    end
end

"""Snapshot named scalar constants in the loaded model modules, including evaluated expressions."""
function record_model_constants(path, scope)
    found=Dict{String,Any}()
    visited=Set{Module}()
    function collect_module(m)
        m in visited && return
        push!(visited,m)
        values=Dict{String,Any}()
        for key in names(m;all=true,imported=false)
            startswith(string(key),"#") && continue
            isdefined(m,key) && isconst(m,key) || continue
            x=getfield(m,key)
            if x isa Module && x!==m && parentmodule(x)===m
                collect_module(x)
            elseif x isa Union{Int,Float64,Float32,Bool} && isfinite(x)
                values[string(key)]=x
            end
        end
        isempty(values) || (found[string(m)]=values)
    end
    for name in (:C,:FP,:R,:Baseline,:CanopyFruit,:OrganFrost,:FrostCrop,:LeafTemperatureRuntime,
            :LeafEnergyBalance,:CitrusThermalCache,:LeafThermalRadiation,:HemisphereLight,:RootZoneWater)
        isdefined(scope,name) && collect_module(getfield(scope,name))
    end
    open(io->TOML.print(io,found;sorted=true),path,"w")
end

"""Keep the exact parameter and code snapshots needed when a run is rebuilt elsewhere."""
function record_source_inputs(path, root, sources)
    snapshots=Dict{String,String}()
    for (relative,expected) in sources
        label=replace(relative,'\\'=>'/')
        code=startswith(label,"src/") && endswith(label,".jl")
        input=any(prefix -> startswith(label, prefix), ("config/", "evidence/", "data/plant/", "data/optics/")) &&
            any(ext->endswith(label,ext),(".toml",".json",".csv"))
        code || input || endswith(label,".toml") || continue
        bytes=read(joinpath(root,relative))
        bytes2hex(sha256(bytes))==expected || error("Source changed during initialization: $relative")
        snapshots[expected]=String(bytes)
    end
    open(io->J.print(io,snapshots),path,"w")
end
