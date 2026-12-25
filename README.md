# CitrusFSPM v0.0.1

CitrusFSPM simulates the hourly development of a satsuma mandarin tree. It tracks canopy light, leaf temperature and gas exchange, fruit carbon and water balances, rind strain and frost exposure. The five Julia scenarios use weather records from Namwon, Korea, and Huangyan, China.

## Updated

Added to v0.0.1 on this branch. All three modules are off by default, and with all of them off the results equal those of `main`.

- **25 December 2026, whole-tree light:** An optional module traces rays through branches, petioles, fruit and the ground as well as leaves, so light scattered by one surface reaches the others. Switch it on with `whole_tree_light = true` or `--whole-tree-light on`.
- **25 December 2026, Tyvek mulch:** The ground of the whole-tree light can be wet soil, dry soil or Tyvek, the reflective mulch that Korean satsuma growers use. Choose with `ground` in `[whole_tree_light]` or `--ground wet|dry|tyvek`. Soil reflectance is 0.15 (wet) and 0.25 (dry), from an apple orchard study (De Melo-Abreu, Snyder & Ribeiro 2002, Acta Hort. 584:73-80). Tyvek reflectance is 0.70 in PAR and 0.72 in near infrared, from measured sheets ([Schmidt et al. 2020](https://doi.org/10.1117/12.2562759)).
- **24 December 2026, curved leaves:** An optional module draws folded, bent leaf blades with a Riemannian L-system, after [Godin & Boudon (2025)](https://doi.org/10.1017/qpb.2025.10014), and traces light on them in place of flat blades. Switch it on with `curved_leaves = true` or `--curved-leaves on`.
- **24 December 2026, module switches:** The modules are switched under `[modules]` in [simulation.toml](config/simulation.toml), or for one run with an `on|off` option.
- **19 December 2026, fruit cells:** An optional module limits fruit expansion by cell number, after [De Visser et al. (2026)](https://doi.org/10.1093/jxb/erag331). Wall extensibility follows the potential rate of cell division and cell growth in place of a constant, so the fruit wall stops stretching when its cells stop growing. Switch it on with `fruit_cells = true` or `--fruit-cells on`.
- **Limits:** Leaf fold and bend are assumptions, the fruit cell values are provisional, the reflectances of soil, Tyvek and bark were not measured in citrus orchards, and no full season has been compared with measurements yet.

[Switch the optional modules](#switch-the-optional-modules) explains them in more detail.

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

## Switch the optional modules

Three modules extend the original model. All are off by default, and with all of them off the results equal those of the original model. Each works alone or together with the others.

| Module | What it changes | In [simulation.toml](config/simulation.toml) | For one run |
|---|---|---|---|
| Fruit cells | Cell number limits fruit expansion ([De Visser et al. 2026](https://doi.org/10.1093/jxb/erag331)) | `fruit_cells = true` | `--fruit-cells on` |
| Curved leaves | A Riemannian L-system draws folded, bent blades in place of flat ones ([Godin & Boudon 2025](https://doi.org/10.1017/qpb.2025.10014)) | `curved_leaves = true` | `--curved-leaves on` |
| Whole-tree light | Branches, petioles, fruit and the ground (soil or Tyvek) are ray traced together with the leaves | `whole_tree_light = true` | `--whole-tree-light on` |

Set the switches under `[modules]` in the settings file. A run option overrides the file for that run, and `off` switches a module off again. The next command runs two modules for two days.

```sh
julia run.jl run --start-date 2015-03-01 --days 2 --fruit-cells on --curved-leaves on
```

To put Tyvek under the tree, use this command.

```sh
julia run.jl run --start-date 2015-03-01 --days 2 --whole-tree-light on --ground tyvek
```

Each run prints which modules are on and stores the choice with its results.

- Curved leaves use the `slight` shape. Add `--leaf-shape strong` for a deeper fold and bend. Leaf area stays the same, and the viewer keeps drawing its own leaf shape. A run with curved leaves takes about three times as long.
- Fruit cells act only after a tree has set fruit, and need the default `--fruit-water-model elastic`.
- Whole-tree light uses wet soil. Add `--ground dry` for dry soil or `--ground tyvek` for Tyvek mulch. The choice covers all of the ground for the whole run and does not follow the soil water balance. The module needs leaf temperature, which is on by default. It has been run on the CPU only. Runs over Tyvek take longer than runs over soil, because more light comes up from the ground.
- Tyvek changes only the light. The mulch also keeps rain out of the soil, which the model does not represent, so rain in the weather file still reaches the roots.
- The model grows one tree on wide, open ground. Neighbouring trees shade the ground of an orchard, so soil and Tyvek return less light there.
- Soil reflectance comes from an apple orchard study, for total solar radiation (De Melo-Abreu, Snyder & Ribeiro 2002). Tyvek reflectance is the mean of three new single sheets that are not of the farm grade (Schmidt et al. 2020). The supplier of the farm grade states more than 0.90, and dirt lowers the value in the field. Bark reflectance is the tree stem value of the land model CLM5. Fruit keeps the reflectance of its heat balance, 0.63, which is not specific to green fruit. Set them in `[whole_tree_light]` and [orange_fruit_thermal.toml](config/orange_fruit_thermal.toml) when you have measurements.
- The values in `[fruit_cells]` and `[curved_leaves]` are provisional. Fold and bend are assumptions, not citrus measurements.

## Configure and verify the model

- Run `julia run.jl options` for the available settings. Use `julia run.jl run` followed by model options to create a timestamped output directory. For an explicit output directory or to resume an incomplete run, pass the model flags directly to `julia run.jl`.
- Edit [TOML settings](config/). Plant and optical data are in [data](data/). The [parameter ledger](evidence/parameter_ledger.json) identifies sources and assumptions.
- The default example uses the CPU. For GPU ray tracing, instantiate the matching [Metal](environments/metal/) or [CUDA](environments/cuda/) project with Julia 1.12.7 and select the backend with `--light-backend` in a custom run.
- Run `julia run.jl test` for numerical and integration checks. Run `julia --project=. tools/data/verify_inputs.jl` to verify the input files. These checks do not establish biological validity.
- To use the package from Julia, start `julia --project=.` and enter `using CitrusFSPM`. Call `CitrusFSPM.run_canopy(["--help"])` to list model options.

## License and research citation

Sun Woo Chung licenses the original code under the [MIT License](LICENSE). See [CITATION.cff](CITATION.cff) for citation information and [NOTICE.md](NOTICE.md) for third-party attribution and data sources.
