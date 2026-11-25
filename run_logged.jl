#!/usr/bin/env julia
# Record, validate, or execute a CitrusFSPM request from the release root.
include("tools/run_log/run_logged.jl")
exit(LoggedCitrusRun.main())
