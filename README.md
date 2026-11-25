# CitrusFSPM
Sun Woo Chung · Version 0.1.0 · 23 November 2026 · Julia 1.12.7

An hourly functional–structural model of an unpruned ‘Miyagawa Wase’ satsuma mandarin. The tree retains the identities of expanding leaves, reproductive sites and attached fruit. Each leaf can have its own radiation load, temperature and gas exchange. Each fruit has its own sugar and water budget, peel and pulp temperatures, turgor and rind-strain history.

**Explore the Namwon tree hour by hour.** Extract the complete package and open the [offline 3D viewer](viewer/index.html). Choose a Korean date and hour from 1 January 2015 to the closing boundary on 1 January 2020. Step through time, rotate the canopy or locate one fruit to follow its radius, dry mass and water mass. The viewer loads the selected month from the adjacent `months/` folder. It covers all 43,824 hourly intervals and the initial state.

The [unified offline viewer](viewer/index.html) opens new SQLite results in **Open simulation**. Its **Hourly canopy**, **Seasonal scenes**, **Frost injury** and **Ray-traced plates** tabs contain the recorded study examples.

The hourly view replays the historical January-planted tree with its original fruit-water equations. Branch and leaf geometry updates daily. Attached fruit size and mass follow accepted hourly states. The [seasonal scenes and daily records](viewer/index.html#daily-growth) preserve that tree from 2015 through 2019. The March planting in the revised manuscript uses the 0.1.0 elastic fruit-water model. [Viewer data and provenance](viewer/README.md)

## Run a new tree

From the extracted source folder, use Julia 1.12.7 and a new output directory. Setup downloads the pinned dependencies on the first installation. Set `CITRUS_JULIA` to the Julia 1.12.7 executable if the default Julia on your PATH is a different version. On Apple silicon the launcher also recognizes an existing private installation at `~/Library/Caches/CitrusFSPM/0.1.0/`.

```sh
./run.sh setup
./run.sh verify-release
./run.sh verify-inputs
./run.sh example runs/first-tree
```

Each run produces one portable `results.sqlite` with its hourly tree, organ, fruit cracking and frost results, applied parameters and source fingerprints. Results packaging uses Python 3.11+ with sqlite3. Open [Open simulation](viewer/index.html#results) or the run’s `viewer/index.html` and select the database. Solver checkpoints and native streams are in `work/`. [Tables and SQL examples](docs/RESULTS.md). This example covers 48 hours beginning 1 January 2015 and starts with a nursery tree. On Windows the same example runs with `julia --project=. examples/namwon_48h.jl runs/first-tree` after `julia --project=. -e "using Pkg; Pkg.instantiate()"`.

Open a [packaged SQLite example](docs/RESULTS.md#recorded-examples) to explore fruit cracking or winter injury without running Julia.

The default canopy run includes organ frost injury. A living leaf's solved temperature drives both photosynthesis and respiration. Cold extrapolation from −5 to −12 °C and the use of hourly air temperature for a shoot or flower bud are recorded in the output. Explore the twelve Namwon winter treatments by organ and hour in the [Frost injury section (Figure 5)](viewer/index.html#frost). The [cold-response documentation](docs/FROST.md) gives the equations, assumptions and outputs.

## Use as a Julia package

After running the setup command above to install the simulation's pinned dependencies, point `Pkg.develop` from your own Julia 1.12.7 project to the extracted folder. The package UUID and dependency versions are in the [Julia project](Project.toml) and [pinned manifest](Manifest.toml).

```julia
using Pkg
Pkg.develop(path="/path/to/CitrusFSPM")
using CitrusFSPM
CitrusFSPM.run_canopy(["--help"])
include(joinpath(pkgdir(CitrusFSPM), "examples", "namwon_48h.jl"))
```

The included example writes to a new `runs/example` directory in the caller's working directory when no output argument is supplied. The exported `run_canopy` launches the same pinned hourly crop runner as the CLI. Named [scenarios](scenarios/) supply the paper's joint fruit-transport settings, including the Namwon orchard forcing and the Huangyan weather proxy. From a Julia project with CitrusFSPM installed, use `Pkg.test("CitrusFSPM")` for the numerical and integration tests. From the source folder, use `./run.sh script test/runtests.jl`.

## Find model inputs and results

| Task | Entry point |
|---|---|
| Choose site, dates, time zone and matching weather files | [Weather catalogue](data/weather_catalog.csv) and [data guide](data/README.md) |
| Understand equations, transfers and assumptions | [Model description](docs/MODEL.md), [fruit equations](docs/FRUIT_EQUATIONS.txt), [parameter ledger](evidence/parameter_ledger.json) |
| Locate a mechanism, file or output column | [File tree and code map](docs/FILE_MAP.md) and [run options](docs/RUNS.md) |
| Inspect the published canopy, BBCH and organ-development plates | [Offline ray-traced gallery](viewer/index.html#plates) and [rendering commands](study/visualization/README.md) |
| Reuse the eight manuscript figures | [Figure source archive](study/figure_source_data.zip) · [experiment provenance and scenarios](study/README.md) |
| Automate a model run | [Repository instructions](AGENTS.md) and [agent skill](.agents/skills/run-citrus-fspm/SKILL.md) |
| Check the tested platform, package installation and example output | [Release verification](docs/VERIFICATION.md) |
| Cite or reuse the software and third-party inputs | [Citation](CITATION.cff) and [attributions](NOTICE.md) |

The Huangyan fit uses five dry-mass observations. The tree counts, temperatures and rind-threshold crossings in the Namwon figures are simulated. Figure source data identify the model configuration and numerical horizon used for each series.

## License and research citation

The original CitrusFSPM code is copyright © 2026 Sun Woo Chung and is distributed under the [MIT License](LICENSE). When redistributing copies or substantial portions of the code, retain the copyright and permission notices. The [attribution notice](NOTICE.md) identifies third-party software, weather and other source material.

**If you use CitrusFSPM in research, please cite both the package and the companion manuscript.**

1. Chung, Sun Woo (2026). *CitrusFSPM: a functional–structural model of satsuma mandarin*, version 0.1.0. Julia software.
2. Chung, Sun Woo (2026). *CitrusFSPM links canopy microclimate to individual fruit carbon and water exchange in satsuma mandarin*. Manuscript.

The [machine-readable citation record](CITATION.cff) includes both works. Please also credit the original sources of any weather or observations used in your analysis.
