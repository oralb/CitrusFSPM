# Optional modules, switched on or off in [modules] of config/simulation.toml.
const OPTIONAL_MODULES = ("fruit_cells", "curved_leaves", "whole_tree_light")

"Return the on/off state of every optional module. A module that is not listed is off."
function module_switches(settings)
    given = get(settings, "modules", Dict{String,Any}())
    for (name, value) in given
        name in OPTIONAL_MODULES || throw(ArgumentError(
            "unknown module \"$name\" in [modules]; the modules are $(join(OPTIONAL_MODULES, ", ", " and "))"))
        value isa Bool || throw(ArgumentError("[modules] $name must be true or false"))
    end
    Dict{String,Any}(name => get(given, name, false) for name in OPTIONAL_MODULES)
end

"Settings table of one optional module, or `nothing` while the module is off."
module_settings(settings, name) = module_switches(settings)[name] ? settings[name] : nothing

"Names that `ground` in [whole_tree_light] can take: the listed soils and Tyvek."
grounds(light) = [sort!(collect(keys(light["soil_reflectance"]))); "tyvek"]
