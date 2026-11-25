#!/usr/bin/env julia
# The distribution root is the entry point. The runner selects the local
# pinned project and requested Julia thread count before loading the model.
include("src/pipeline/run.jl")
main()
