# Reproduce the citrus experiments

The manuscript uses the joint Huangyan transport fit (maximum uptake 0.00515 g substrate per g dry mass per hour, transport-clock scale 0.025), a fixed maintenance coefficient and separate Namwon scenarios. The [figure source archive](figure_source_data.zip) contains the observations, numerical tables, organ geometry and source records for Figures 1–8.

| Manuscript figure | Experiment and interpretation |
|---|---|
| 1 | Model organization, fruit exchange and rind mechanics, organ cold responses. |
| 2 | [Huangyan calibration](zhejiang_2000/README.md). Five field dry masses from 2000. Fresh and derived water mass come from the same samples. |
| 3 | One March 2015 planting under 0.1.0 supplies the growth series, stage views and organ temperatures for the requested five-year horizon. Integration reached 14 November 2016 at 04:00 KST (14,980 h of 43,848). Shoot 114 could no longer fund maintenance respiration from its own soluble sugar. The panel-b leaf-area series runs through 31 October 2016 (611 daily values). The final midnight inventory included 26 attached fruit, 11 days before the scheduled harvest. The `canopy_planting_years.csv` table gives requested and accepted hours for each March-to-March year and a harvest count for complete intervals. |
| 4 | All 3,912 leaf-hours on a separate January-planted tree in June 2016. |
| 5 | Namwon controls and four relative air-cooling treatments on 25–27 December and 14–16 February, plus an absolute day/night challenge. Individual leaves, shoots and registered floral sites retain separate temperature sources and injury records. |
| 6 | A complete 366-day carbon accounting window for the January-planted tree, through 31 July 2016. |
| 7 | Development and heat, carbon and water exchange of the two fruit ranked by direct light on 12 August in a separate archived run. |
| 8 | [Paired irrigation of developing fruit](canopy_irrigation/README.md). The same fruit IDs are followed through the first crossing of the proposed rind threshold. |

The current Huangyan and Namwon launchers solve organ temperature over the full run by default. Archived fruit-exchange and calibration simulations used selected-day individual leaf coupling. Figure source data preserve these settings and the original outputs.

The [hourly canopy](../viewer/index.html) replays the historical 2015–2019 tree from release 0.1.0-test.25, with its replay comparison and monthly checksums embedded in the page metadata. The [original scenes and daily series](../viewer/index.html#seasonal) retain the archived experiment. The June organ-temperature and winter experiments have separate data in the figure archive.

## Launch a scenario

Pass a new output directory. The scenarios use the bundled forcing and parameter files. Their requested horizon can extend beyond the last numerically accepted step. For a short input check, append `--check-inputs`. Research scenarios skip routine viewer export. Completed runs can be rendered separately using `./run.sh --export-only runs/NAME --output runs/NAME-viewer`.

```sh
CITRUS_THREADS=4 ./run.sh script scenarios/huangyan.jl --output runs/huangyan
CITRUS_THREADS=4 ./run.sh script scenarios/namwon_organ_reference.jl --output runs/namwon-reference
CITRUS_THREADS=4 ./run.sh script scenarios/namwon_frost.jl february -10 runs/february-minus-10
CITRUS_THREADS=4 python3 scenarios/namwon_rind_trial.py runs/paired-fruit
CITRUS_THREADS=4 ./run.sh script scenarios/namwon_march_five_years.jl --output runs/march-tree
```

For the documented floral-bud proxy replay, use `./run.sh --frost-replay study/inputs/flower_bud_proxy_assay.csv --frost-mode january --output runs/bud-assay`. The all-bud chamber response applied to flower buds is an explicit assumption. [Soil sources](site_soils.toml) · [Organ development](organ_development.md) · [Rind thermal properties](provenance/orange_thermal_sources.json)

The [publication gallery](../viewer/index.html#plates) includes the four Figure 3a ray-traced canopy plates, the five-stage organ series and the two daylight camera views. The [rendering guide](visualization/README.md) identifies the source runs and fixed image settings.
