# Working in CitrusFSPM

- The hourly organ-resolved crop entry points are `CitrusFSPM.run_canopy(args)` and `run.jl`. Use [the file map](docs/FILE_MAP.md) to select the relevant module. The small base API in `src/CitrusFSPM.jl` also exposes lower-level experiments.
- Use Julia 1.12.7 and the root Manifest. The [run skill](.agents/skills/run-citrus-fspm/SKILL.md) covers a fresh run, a receipt check and the offline viewer. Give each new run its own output folder. Resume only with matching inputs, source and options.
- Query `results.sqlite` as the canonical result. Match records by accepted KST hour and organ ID. See [the data contract](docs/RESULTS.md) for interval boundaries, units, missing values and module coverage.
- Resolve weather companions, local time and coverage from `data/weather_catalog.csv`. Paper scenarios are in `scenarios/`. Their fruit transport pair is 0.00515 and 0.025. The generic CLI exposes other clocks for explicit experiments.
- Use `config/parameters.toml` and `evidence/parameter_ledger.json` for the parameter registry. Active component settings also live in `config/functional.toml` and scenario arguments. Ask before changing a physiological mechanism, transferring a coefficient, interpreting ambiguous evidence or selecting new calibration targets.
- Use the saved organ ID and timestamp to join output. The test.25 five-year viewer, version 0.1.0 March growth series and January-planted experiments have distinct run provenance. Keep calibration, independent observations, model scenarios and software checks identifiable.
- Run `./run.sh script test/runtests.jl` for model changes. For a distribution, generate a new checksum inventory after accepted source changes. Local files under `runs/` and platform-specific `.runtime/` stay outside the portable source.

- For publication plates use the [pinned VirtualPlantLab and Mitsuba renderer](study/visualization/README.md). Figure 3a embeds the approved PNGs and verifies their source geometry. Reuse the recorded camera, materials, seeds and crop regions when redrawing the same states.

- To reproduce manuscript results, follow [reproduction/README.md](reproduction/README.md). Select the named source profile and keep regenerated data and figures in new output directories.
