# Run CitrusFSPM

Use Julia 1.12.7 and the root Manifest. See [the two-day run](../README.md#run-a-new-tree) for package setup, [the data guide](../data/README.md) for long runs, and `julia +1.12.7 --startup-file=no run.jl --help` for supported flags.

## Simulation output

The portable result is `results.sqlite`. See [the database guide](RESULTS.md) for the schema, paths, offline reader and interrupted runs. Python 3.11+ with the standard sqlite3 module is required for results packaging.

## Dates and inputs

- `--start-date` with one of `--days`, `--years` or `--end-date` selects whole calendar days. Endpoints are exclusive.
- `--start-datetime` and `--end-datetime` select exact whole hours in KST. Provide complete weather on both boundary dates to compute daily thermal means.
- Each new run starts a nursery plant at the selected origin. Use a new `--output` directory such as `runs/experiment`.
- The default Namwon selector uses the 2015–2025 data pack. Pass `--weather PATH` to choose your own hourly CSV or the small example. Date coverage and missing source values are checked before growth calculations.

## Logged runs and checkpoints

```sh
julia +1.12.7 --startup-file=no run_logged.jl \
  --mode check --log-dir runs/example-check -- \
  --weather data/samples/namwon_2015-01-01_48h.csv \
  --start-date 2015-01-01 --days 2 --rays 120 --light-backend cpu
```

`plan` records the requested command, `check` checks the input, and `run` executes when given the same options plus a new `--output`. Each invocation takes a new `--log-dir`. See the [change journal](../tools/run_log/CHANGE_JOURNAL_FORMAT.md) and [example](../tools/run_log/change_journal_example.toml) for recording choices. Inspect [the named result files](FILE_MAP.md) before reporting completion.

Resume an incomplete run with `--resume`, the same `--output`, and matching options, input bytes, sources, Julia and GPU environment. Use `--export-only RUN_DIR --output NEW_VIEWER_DIR` to regenerate the viewer from a completed saved run.

## Integrated fruit viewer

For a new crop run, use the file picker in [Open simulation](../viewer/index.html#results). Choose a fruit measure and ID for its trajectory. The `fruit_hourly` table brings growth, sugar import, maintenance and growth respiration, water fluxes, peel temperature and cracking into one row per fruit and hour. The historical seasonal viewer retains its Fruit tab.

The Bearing branch column uses the saved shoot ID. The summary counts the branches carrying fruit at the playback time; separate nodes on one shoot count as one branch. The viewer receipt records fruit counts by shoot for every saved frame. After changing bud allocation, create a new simulation and export its results. Re-exporting an earlier run preserves that run's recorded attachments.

In `results.sqlite`, `fruit_hourly` gives vascular inflow, peel evaporation, sugar import, respiration, radius, albedo and flavedo strains, and first crossings for 24, 48 and 72 h rind adaptation. The daily crop table counts attached fruit that crossed the 10% threshold in each scenario. With fruit thermal coupling enabled, each hourly fruit record includes latent heat and the temperatures of the 24 peel cells. The default Namwon data pack and the supplied Huangyan companion provide the required forcing. With custom weather, supply aligned shortwave, longwave and wind using `--fruit-weather FILE`. The optional `--fruit-map-date YYYY-MM-DD` also writes a detailed native per-cell table for that date. [Seasonal fruit method](../study/zhejiang_2000/README.md) · [Irrigation conditions](../study/canopy_irrigation/README.md)

Older runs can still display a previously saved water-supply demonstration via `--fruit-cracking-csv FILE` on export.

### Reproduce the Huangyan fruit settings

The manuscript fruit simulations used `--fruit-active-clock s2_miyagawa --fruit-vmax 0.00515 --fruit-clock-scale 0.025 --reserve-trunk-maintenance`. The full site, weather and root-zone options are supplied by the [Huangyan driver](../study/zhejiang_2000/README.md) and the [paired Namwon driver](../study/canopy_irrigation/README.md). Select **Fruit cracking · 48 h** in the canopy layer menu. The time-series menu shows layer strain for each fruit. The `fruit_hourly` table includes all three adaptation periods and their first crossings.

## Organ frost injury

The default [organ frost calculation](FROST.md) uses the solved temperature of each leaf. Supplied shoot and bud temperatures take precedence over their labelled air-temperature proxy. Hourly leaf output includes assimilation, respiratory release and the cold-extrapolation flag. The module can also replay freezing experiments.

## Local dashboard and GPU

```sh
julia +1.12.7 --startup-file=no --project=tools/dashboard -e 'using Pkg; Pkg.instantiate()'
julia +1.12.7 --startup-file=no --project=tools/dashboard tools/dashboard/serve.jl
```

Open `http://127.0.0.1:8765`. To use the small sample, enter its path in the weather field and select 2015-01-01 and two days. The default weather selector uses the optional data pack. After a simulation completes, choose **Download results.sqlite**, then **Open results viewer** and select that file.

Use `--light-backend cpu` for CPU runs. Apple Silicon Metal uses the pinned environment at `tools/gpu/metal`. NVIDIA CUDA uses `tools/gpu/cuda`. Instantiate the selected project with Julia 1.12.7. With `--light-backend auto`, inspect the recorded backend and any CPU fallback. Backend choice and workgroup size are part of checkpoint identity.

## Optional model paths

- Every simulated hour uses the coupled temperature, gas exchange and local hydraulic state of each living leaf. Each attached fruit uses its own 24 peel cells and pulp temperature. The default Namwon series and the bundled short sample select matched weather automatically. Other sites can supply `--fruit-weather PATH` for both fruit forcing and leaf wind/longwave, or a separate `--thermal-weather PATH` for leaves. The checker requires all requested hours. `--fruit-map-date` selects extra cell-level output for a date; the fruit energy balance runs throughout development. For explicit legacy comparisons, `--no-leaf-temperature` and `--no-fruit-temperature` switch off the corresponding heat balance. Historical leaf experiments can restrict coupling with `--leaf-temperature-date` and optionally `--leaf-temperature-end-date`. Outside an explicit legacy interval, leaf exchange uses air temperature. [Data requirements](../data/README.md)
- `--soil-type NAME --soil-profile PATH` uses the named soil table and weather with precipitation. Historical aliases are `volcanic-ash` and `non-volcanic-ash`. Supply a sparse hourly schedule with `--irrigation PATH` or a daily fraction of the field-capacity deficit with `--irrigation-fc FRACTION`. The latter is applied at 06:00 KST. `--soil-water-potential PATH` supplies the root-zone potential directly. [Site evidence](../study/site_soils.toml)

The nursery canopy study uses the top-level `run.jl`, the logged launcher or the dashboard. They share the same default leaf and fruit heat calculations. The older `simulate!(tree, parameters, weather)` API in the base Julia package uses its own tree and forcing types and does not run this nursery canopy experiment.
