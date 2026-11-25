module CitrusFSPM

using Dates, LinearAlgebra, Random, SHA, TOML, SparseArrays
import PlantGraphs
import PlantGeomPrimitives
import PlantGeomTurtle

include("core/parameters.jl")
include("tree/structure.jl")
include("tree/leaf_exchange.jl")
include("tree/fruit.jl")
include("tree/hydraulics.jl")
include("tree/development.jl")
include("vpl/vpl.jl")
include("vpl/raytracing.jl")
include("vpl/spectral_raytracing.jl")
include("vpl/radiation.jl")
include("vpl/virtual_canopy.jl")
include("vpl/connected_architecture.jl")
include("tree/simulation.jl")
include("core/output.jl")

"""
    run_canopy(arguments::AbstractVector{<:AbstractString})

Run the hourly organ-resolved crop model with the same options as `run.jl`.
The simulation runs in the package's pinned project, retaining the caller's
working directory for relative inputs and output. Returns on successful exit.
Pass `["--help"]` to list the available arguments.
"""
function run_canopy(arguments::AbstractVector{<:AbstractString})
    root = pkgdir(@__MODULE__)
    launcher = joinpath(root, "run.jl")
    run(`$(Base.julia_cmd()) --startup-file=no --project=$root $launcher $arguments`)
    return nothing
end

"""
    render_publication(arguments; python=nothing)

Render saved canopy, developmental or daylight views with the publication cameras.
Use `["verify"]` to check the distributed images or `["--help"]` for the options.
The renderer reads existing simulation results and resolves relative paths from the caller.
"""
function render_publication(arguments::AbstractVector{<:AbstractString}; python=nothing)
    root = pkgdir(@__MODULE__)
    venv = joinpath(root, ".runtime", "render-python", Sys.iswindows() ? "Scripts" : "bin",
                    Sys.iswindows() ? "python.exe" : "python")
    executable = isnothing(python) ? get(ENV, "CITRUS_RENDER_PYTHON",
        isfile(venv) ? venv : (Sys.iswindows() ? "python" : "python3")) : python
    entry = joinpath(root, "tools", "visualization", "render.py")
    julia = joinpath(Sys.BINDIR, Base.julia_exename())
    run(addenv(`$executable $entry $arguments`, "CITRUS_JULIA" => julia))
    return nothing
end

export Parameters, load_parameters, parameter, override!, evidence_report, initialize_tree,
       Forcing, synthetic_weather, load_weather, simulate!, write_results,
       carbon_stock, water_stock, total_leaf_area, fruit_geometry, tissue_state,
       leaf_exchange, fruit_empirical_rates, grow_wood!, prune!, to_vpl_graph,
       write_obj, vpl_scene, write_evidence, default_parameter_path
export PARBeam, PAROptics, raytrace_par, LeafLightSamples, LayeredBeer,
       RayTracedPAR, radiation_at_step, VirtualCanopyGeometry, virtual_leaf_scene
export SpectralPARBand, raytrace_spectral_par, SpectralRayTracedPAR
export parent_frame, parent_relative_direction, ExplicitLeafPose, connected_leaf_scene
export AttachedLeafPose, resolve_attached_leaf_poses, attached_leaf_scene
export SimulationSession, record_development_state
export run_canopy, render_publication

end
