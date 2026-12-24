# CitrusFSPM v0.0.1

CitrusFSPM simulates the hourly development of a satsuma mandarin tree. It tracks canopy light, leaf temperature and gas exchange, fruit carbon and water balances, rind strain and frost exposure. The five Julia scenarios use weather records from Namwon, Korea, and Huangyan, China.

## Updated

Added to v0.0.1 on this branch:

- **19 December 2026, fruit cells:** An optional module limits fruit expansion by cell number, after [De Visser et al. (2026)](https://doi.org/10.1093/jxb/erag331). Wall extensibility follows the potential rate of cell division and cell growth in place of a constant, so the fruit wall stops stretching when its cells stop growing. The cell clock starts when a flower becomes a young fruit.
- **How to switch it on:** Set `enabled = true` under `[reproduction.fruit_cells]` in [simulation.toml](config/simulation.toml). It needs the default `--fruit-water-model elastic`. It is off by default, and the results then equal those of `main`.
- **Limits:** The values are provisional. The expansion curve was fitted to five published fruit masses from Huangyan in 2000, and no full season has been compared with measurements yet.

## Run the 48-hour example

Use **Julia 1.12.7** and a system SQLite library. From the repository root, run the following commands. The first command installs the dependencies pinned in [Manifest.toml](Manifest.toml).

```sh
julia run.jl setup
julia run.jl check
julia run.jl smoke
```

The example starts on 1 March 2015 at 00:00 KST and simulates 48 hours on the CPU. Each run creates a new directory under `runs/`. On macOS, double-click [Run.command](Run.command) after setup to start the same example. Set `CITRUS_JULIA` to the Julia 1.12.7 executable if the launcher cannot find it. Set `CITRUS_SQLITE_LIBRARY` to the path of the native library if your system cannot locate it.

## Read the results

Open `viewer/index.html` in the new run directory, select **Open simulation file** and choose `results.sqlite` from that directory. The viewer works offline. In the 48-hour example, select a leaf in the canopy to see its net assimilation alongside horizontal light. Click either chart to inspect the same hour in the tree and the tables.

For fruit-bearing runs, select a first crossing in **Fruit by hour** or follow a single fruit through time. **Compare fruit runs** overlays two compatible branches after checking their starting tree, clocks and organ identities. **Save selection** exports the selected and adjacent records with file hashes. See the [viewer guide and SQL examples](docs/RESULTS.md).

Use the viewer command below to inspect an older database with the current reader. It creates a new HTML file and leaves the original run intact.

Julia verifies the database against the recorded simulation hours, native tables, scene frames and input snapshots before removing intermediate files. Add `--keep-work` before starting a run if you need the original CSV files or a checkpoint for a later experiment. Interrupted runs and checkpoint-based treatment branches retain their working files.

```sh
julia run.jl smoke --keep-work
julia run.jl viewer path/to/results.sqlite
```

## Select a scenario

Run `julia run.jl list` to see the available scenarios. A named scenario uses its full configured period unless you request an input check or preparation only. Review the [weather catalogue](data/README.md) before changing locations or time windows.

| Scenario | Purpose | Command to check or prepare inputs |
|---|---|---|
| [namwon_march_five_years](scenarios/namwon_march_five_years.jl) | March planting with a five-year horizon | `julia run.jl namwon_march_five_years --check-inputs` |
| [namwon_organ_reference](scenarios/namwon_organ_reference.jl) | January planting for leaf and fruit temperature comparisons | `julia run.jl namwon_organ_reference --check-inputs` |
| [namwon_frost](scenarios/namwon_frost.jl) | December or February cold treatment | `julia run.jl namwon_frost february -10 --check-inputs` |
| [namwon_rind_trial](scenarios/namwon_rind_trial.jl) | Paired 22 mm and 72 mm irrigation treatments | `julia run.jl namwon_rind_trial --prepare-only` |
| [huangyan](scenarios/huangyan.jl) | Fruit development in 1999–2000 | `julia run.jl huangyan --check-inputs` |

Remove the final check or preparation flag to start the simulation. Some long scenarios write only the database after verification. Use `julia run.jl viewer path/to/results.sqlite` to generate a reader later.

## Configure and verify the model

- Run `julia run.jl options` for the available settings. Use `julia run.jl run` followed by model options to create a timestamped output directory. For an explicit output directory or to resume an incomplete run, pass the model flags directly to `julia run.jl`.
- Edit [TOML settings](config/). Plant and optical data are in [data](data/). The [parameter ledger](evidence/parameter_ledger.json) identifies sources and assumptions.
- The default example uses the CPU. For GPU ray tracing, instantiate the matching [Metal](environments/metal/) or [CUDA](environments/cuda/) project with Julia 1.12.7 and select the backend with `--light-backend` in a custom run.
- Run `julia run.jl test` for numerical and integration checks. Run `julia --project=. tools/data/verify_inputs.jl` to verify the input files. These checks do not establish biological validity.
- To use the package from Julia, start `julia --project=.` and enter `using CitrusFSPM`. Call `CitrusFSPM.run_canopy(["--help"])` to list model options.

## License and research citation

Sun Woo Chung licenses the original code under the [MIT License](LICENSE). See [CITATION.cff](CITATION.cff) for citation information and [NOTICE.md](NOTICE.md) for third-party attribution and data sources.
