# Emit the original VirtualPlantLab solids from accepted organ states for the ray renderer.
using JSON, LinearAlgebra, VirtualPlantLab
VERSION == v"1.12.7" || error("The publication renderer requires Julia 1.12.7")
include("organ_meshes.jl")
include("stage_meshes.jl")

function export_scene(frame, profile, output)
    pieces = StageMeshes.canopy_organs(frame, profile; detailed_flowers=true)
    blades = filter(p -> p.kind == "leaves", pieces)
    area = sum(p -> sum(PaperOrganMeshes.G.areas(p.mesh)), blades; init=0.0)
    recorded = sum(leaf -> leaf["area_m2"], frame["leaves"]; init=0.0)
    isapprox(area, recorded; atol=1e-10, rtol=1e-10) || error("Saved leaf area does not match the VPL mesh")
    for kind in ("leaves","flowers","buds","ovaries","fruits")
        drawn = Set(p.id for p in pieces if p.kind == kind)
        drawn == Set(o["id"] for o in get(frame,kind,[])) || error("Lost $kind IDs during mesh export")
    end
    open(io -> JSON.print(io, StageMeshes.pack.(pieces)), output, "w")
end

function main(mode, input, output)
    profile = JSON.parsefile(joinpath(@__DIR__,"../../../config/flower_geometry.json"))
    data = JSON.parsefile(input)
    mkpath(output)
    if mode == "canopy"
        for date in sort(collect(keys(data)))
            export_scene(data[date], profile, joinpath(output, date*".json"))
        end
    elseif mode == "organs"
        development = StageMeshes.development(data, profile)
        for kind in ("leaf","flower","fruit")
            open(io -> JSON.print(io,development[kind]),joinpath(output,kind*".json"),"w")
        end
    else
        error("Choose canopy or organs")
    end
    println("VirtualPlantLab ",pkgversion(VirtualPlantLab),", Julia ",VERSION)
end
main(ARGS...)
