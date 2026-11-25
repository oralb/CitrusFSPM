# Run a newly planted Namwon tree and write its hourly and daily output.
using CitrusFSPM

root = pkgdir(CitrusFSPM)
output = abspath(isempty(ARGS) ? joinpath("runs", "example") : only(ARGS))
sample = joinpath(root, "data", "samples", "namwon_2015-01-01_48h.csv")
CitrusFSPM.run_canopy([
    "--weather", sample, "--start-date", "2015-01-01", "--days", "2",
    "--light-backend", "cpu", "--rays", "120", "--threads", string(Threads.nthreads()),
    "--reserve-trunk-maintenance", "--fruit-active-clock", "s2_miyagawa",
    "--fruit-vmax", "0.00515", "--fruit-clock-scale", "0.025",
    "--fruit-water-model", "elastic", "--output", output,
])
