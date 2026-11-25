"""Load an explicitly opted-in, uncalibrated functional scenario. The existing
production parameter authority is read, never overwritten or rebuilt.
"""
function load_scenario(path;accept_assumptions=false)
    accept_assumptions || throw(ArgumentError("this scenario includes uncalibrated assumptions; explicit opt-in required"))
    config=TOML.parsefile(path)
    organs=VegetativeOrgan[];kinetics=Dict{Int,OrganKinetics}()
    for o in config["organs"]
        args=Dict(Symbol(k)=>v for (k,v) in o if k!="kinetics")
        args[:kind]=Symbol(args[:kind]);push!(organs,VegetativeOrgan(;args...))
        kinetics[o["id"]]=OrganKinetics(;Dict(Symbol(k)=>v for (k,v) in o["kinetics"])...)
    end
    fruits=FruitUnit[]
    fruit_records=get(config,"fruits",Any[])
    # A no-fruit establishment scenario does not need unrelated fruit kinetics.
    # An actual fruit record still requires all original explicit Fishman inputs.
    fishman=isempty(fruit_records) ? nothing :
        SingleFruit.FishmanParameters(;Dict(Symbol(k)=>v for (k,v) in config["fishman"])...)
    for f in fruit_records
        push!(fruits,FruitUnit(id=f["id"],hydraulic_node=f["hydraulic_node"],count=f["count"],
            state=SingleFruit.MassState(f["water_g"],f["dry_mass_g"]),bulk_density_g_cm3=f["bulk_density_g_cm3"],
            parameters=fishman,age_offset_h=f["age_offset_h"],time_origin_h=get(f,"time_origin_h",0.)))
    end
    n=config["network"];m=config["model"]
    network=HydraulicNetwork(n["parent"],n["height_m"],n["edge_k_g_h_mpa"],n["root_k_g_h_mpa"])
    parameters=FunctionalParameters(network=network,leaf_parameters=Citrus.load_parameters(;allow_assumptions=true),
        organ_kinetics=kinetics,fruit_carbon_fraction=m["fruit_carbon_fraction"],
        phloem_bracket_sugar_g_g_water=Tuple(m["phloem_bracket_sugar_g_g_water"]),
        root_scan_points=m["root_scan_points"])
    (state=PlantState(0.,organs,fruits),parameters=parameters,config=config)
end
