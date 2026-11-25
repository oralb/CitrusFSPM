# File tree and entry points

Paths are relative to the package root. Source code, data used as model inputs, saved figure evidence, and generated runs have separate locations.

```text
CitrusFSPM/
  Project.toml, Manifest.toml        Julia package identity and dependency environment
  README.md, AGENTS.md               Human quick start and repository-specific instructions
  .agents/skills/run-citrus-fspm/    Task-specific SKILL.md
  LICENSE, NOTICE.md, CITATION.cff   MIT code license, third-party attribution and research citations
  SHA256SUMS                         Verification inventory of the portable release
  run.jl, run.sh, run_logged.jl      CLI, launcher and recorded-run entry points
  examples/namwon_48h.jl             Small CPU example called by the launcher
  scenarios/                         Huangyan, Namwon reference, winter, irrigation, March planting
  src/CitrusFSPM.jl                  Importable Julia package
  src/core/                          Parameter registry, evidence access and result writers
  src/tree/                          Tree-level API for organ state, exchange, growth and simulation
  src/vpl/                           Separate VirtualPlantLab geometry and ray-tracing adapters
  src/nursery/                       Initial plant state and nursery geometry
  src/pipeline/, src/simulation/     Inputs, time stepping, architecture, reproduction and receipts
  src/components/                    FunctionalPlant, SingleFruit, architecture and carbon routines
  src/lighting/, src/thermal/        Light capture, leaf and fruit energy, rind strain
  src/soil/, src/frost/              Soil water, thermal history and organ injury
  src/viewer/                        Viewer exporter, templates and locally bundled graphics
  config/, evidence/                 Model settings, parameter evidence, sources and assay tables
  src/results/                       Accepted-hour observations and database schema
  tools/results_database.py          Assemble one SQLite database and its offline HTML reader
  src/viewer/database/               Browser queries, charts and SQLite runtime
  data/weather_catalog.csv           Site, coverage, clock, forcing role, SHA-256 and provenance
  data/samples/                      Included 48-hour weather and organ-weather example
  data/optional/weather/             Complete Namwon hourly series and thermal companions
  data/huangyan/                     Huangyan crop and organ forcing for calibration
  reproduction/                      Data, source versions, simulations and plots for Figures 1–8
  study/calibration/                 Tested transport pairs and chosen fit
  study/figure_source_data.zip       Source data grouped by manuscript figure
  study/inputs/, study/provenance/   Observations, source extractions and assumptions
  study/namwon_figure3_replay_sources.zip  Historical solver source for recomputing the hourly replay
  viewer/index.html                  One offline viewer for hourly canopy, seasonal records, frost and plates
  viewer/months/                     60 offline files with geometry and hourly fruit and weather
  viewer/hourly.json                 Replay settings, checksums and historical source comparison
  tools/, test/                      Input checks, viewer export, optional dashboard and tests
  runs/                              Local results generated after installation
```

## Follow a calculation

All 66 Julia files under `src/` are reachable from the package module or the hourly CLI, including optional backends. The historical checkpoint source layouts are stored in the reproduction archive.

1. The public Julia module [CitrusFSPM.jl](../src/CitrusFSPM.jl) exports the tree-level API, `run_canopy` and `render_publication`. The hourly CLI enters through [run.jl](../run.jl).
2. The [pipeline](../src/pipeline/run.jl) reads weather and management options and builds the organ temperature and radiation drivers. The [canopy simulator](../src/simulation/run_phase1.jl) advances plant state, posts organ fluxes and writes checkpoints. The [nursery](../src/nursery/run_year.jl) provides initial organ IDs and state.
3. [FunctionalPlant](../src/components/FunctionalPlant/FunctionalPlant.jl) computes tree carbon allocation and organ water transport. [SingleFruit](../src/components/SingleFruit/SingleFruit.jl) advances an individual fruit. [Canopy fruit exchange](../src/thermal/canopy_fruit.jl) connects temperature, water and [rind mechanics](../src/thermal/rind_mechanics.jl). [Frost response](../src/frost/organ_frost.jl) assesses exposure by organ.
4. [VPL adapters](../src/vpl/) construct graph, geometry and ray-tracing representations. The [publication mesh exporters](../tools/visualization/vpl/) and [GPU lighting code](../src/lighting/) retain their separate implementations and dependencies.
5. The [run viewer exporter](../src/viewer/viewer.jl) builds a viewer from recorded outputs. The [release viewer builder](../tools/build_viewer_example.py) assembles the distributed historical and winter records, daily series and ray-traced plates. The [reproduction guide](../reproduction/README.md) restores original source layouts for historical checkpoints.

| Question | Code or file |
|---|---|
| How do I reproduce the published canopy and organ stages? | [Rendering guide](../study/visualization/README.md), [renderer](../tools/visualization/render.py) and [locked images](../viewer/index.html#plates) |
| Which maintenance rates does the hourly canopy use? | [Organ-specific rates](MODEL.md#maintenance-respiration-in-the-hourly-canopy) |
| How are new leaves and flower buds funded? | [Organ development](../src/simulation/organ_development.jl) and [source decisions](../study/organ_development.md) |
| Where are sugar import, water flux and turgor calculated? | [Fruit balance](../src/components/SingleFruit/fishman_scheme.jl), [hydraulics](../src/components/FunctionalPlant/hydraulics.jl), [units and equations](FRUIT_EQUATIONS.txt) |
| How are temperature, transpiration and strain connected? | [Canopy fruit](../src/thermal/canopy_fruit.jl) and [leaf thermal exchange](../src/thermal/leaf_temperature_runtime.jl) |
| What does a cold-exposure flag mean? | [Frost guide](FROST.md) and [chamber evidence](../evidence/frost_response.toml) |
| Which series belongs to a manuscript panel? | [Figure-by-figure reproducibility guide](../reproduction/README.md) and [study guide](../study/README.md) |
| Where are true run bounds and failure reasons? | `run_receipt.toml` for completed runs, and `failure.txt`, checkpoints and partial tables for stopped runs. |

## Basis for the layout

The root project, matching module filename and test entry point follow the Julia package specification. The README links to the executable example, data catalogue and test command. Named inputs and checksums make independently copied results auditable. [Julia Pkg documentation](https://pkgdocs.julialang.org/v1/creating-packages/) · [Wilson et al., Good enough practices in scientific computing](https://doi.org/10.1371/journal.pcbi.1005510)

Repository instructions contain local facts that affect a decision. The detailed run procedure is loaded from the task-specific skill. Gloaguen et al. found that extra repository context did not generally improve coding-agent performance across their evaluated tasks. Here, each long procedure has one maintained location. [AGENTS.md format](https://agents.md/) · [Agent Skills specification](https://agentskills.io/specification) · [Gloaguen et al., 2026](https://arxiv.org/abs/2602.11988)

The root citation file exposes machine-readable author and version metadata. [GitHub citation-file documentation](https://docs.github.com/en/repositories/managing-your-repositorys-settings-and-features/customizing-your-repository/about-citation-files)

To build a new portable ZIP from an unchanged checkout, use `python tools/package_release.py --zip ../CitrusFSPM-source.zip`. A maintainer can record reviewed file changes with `--write-inventory`.
