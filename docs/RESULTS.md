# One database per simulation

Run `./run.sh example runs/first-tree`. Open the package's [Open simulation tab](../viewer/index.html#results), or open `runs/first-tree/viewer/index.html`, then choose `runs/first-tree/results.sqlite`. The file picker works offline. Choose `fruit_hourly` for a single row with each fruit’s growth, water and carbon exchange, peel temperature and cracking status. Choose `leaf_hourly` for leaf gas exchange, temperature and frost status. A copied database can be opened on its own in another copy of the viewer. Python 3.11+ with sqlite3 packages the observations after Julia finishes. Set `CITRUS_PYTHON` to choose the interpreter.

```text
runs/first-tree/
  results.sqlite       Queryable results, settings and source records for one run
  viewer/index.html    Offline reader for the database
  work/                Solver checkpoints and native streams for resume and figure scripts
```

CPU, Metal and CUDA lighting use the same result writer. The selected backend, requested backend, thread count, weather, model settings, thresholds and requested interval are available in the database. The five-year Namwon replay and historical paper treatments in the distributed viewer retain their original observations. The file picker opens one independent simulation.

## Recorded examples

Select one file in the viewer. Each example contains one 72-hour canopy simulation. The two irrigation runs share the 12 May 2016 bearing tree and dry soil at the start of treatment. The February run starts from a separate winter tree and its preceding temperature history.

| Database | Treatment in Namwon |
|---|---|
| [22 mm irrigation](../data/samples/results/namwon_irrigation_22mm.sqlite) | 12–14 May 2016, 22 mm over eight hours from 04:00 KST on 12 May. |
| [72 mm irrigation](../data/samples/results/namwon_irrigation_72mm.sqlite) | The same tree, soil boundary and treatment window, with 72 mm over eight hours. |
| [February frost](../data/samples/results/namwon_frost_february_minus10.sqlite) | 14–16 February 2016, hourly orchard air temperature reduced by 10 °C. Shoots and buds use the air proxy. |

With the 48-hour rind adaptation setting, 0 of 27 fruit crossed the 10% strain threshold after 22 mm, and 27 of 27 crossed it after 72 mm. The first crossing in the 72 mm treatment occurred in the hour ending at 17:00 KST on 12 May. Albedo and flavedo shared the same threshold and adaptation rule. At 24-hour adaptation neither treatment crossed; at 72-hour adaptation all 27 fruit crossed in each treatment. In the winter treatment 13 of 163 leaves died, with zero deaths among 32 buds and 13 shoots. Root temperature was unavailable for all 72 hours. These counts are model outputs for the recorded scenarios.

The same databases can be queried from SQLite outside the browser. To prepare a shareable example from a saved run, use `python3.12 tools/results_database.py example RUN NEW.sqlite`. This translates machine-specific paths in provenance records and preserves the original hashes.

## Reading the tables

`hours.hour_id` starts at 1 for the first accepted hour saved by this run. Each interval is half-open in Korean standard time (UTC+09). Join hourly tables on `hour_id` and the relevant organ ID. A tree branched from a saved checkpoint starts reporting at the intervention. Earlier history used to initialise the branch is identified in the run documents. Daily records, geometry refreshes, event records and static inputs retain their own sampling intervals.

| Table | Contents and interpretation |
|---|---|
| `run_info`, `catalog`, `fields` | Actual accepted period, requested period, outcome, backend and row counts by table. The field dictionary records SQL type, units where identified and sampling basis. A checkpoint or failed run can contain a shorter accepted prefix. |
| `settings`, `model_constants`, `documents` | Effective settings and original CLI options as typed JSON values, parameter tables, scalar constants of the loaded model modules (`run/model_constants.toml`), evidence, input fingerprints and available matching source text. Settings use JSON Pointer paths. The constants table distinguishes values read from loaded modules from scalar literals in hash-matched Julia sources. Source documents are matched to the run’s recorded SHA-256. In the packaged examples, machine paths in run documents are mapped to `package/` and `trial/`. The documents table gives both the original SHA-256 and the SHA-256 of the included text. Weather forcing for the exported hours is in `forcing` on completion. |
| `clock_hourly`, `forcing`, `radiation`, `soil_water_hourly` | Tree carbon and water balances, actual model air temperature, hourly weather, band radiation, irrigation, soil storage and water potential. `clock_hourly` is the accepted solver clock even on a stopped run. |
| `organ_hourly`, `hydraulic_hourly`, `leaf_temperature_hourly` | Stable organ/node IDs, starting and ending carbon pools, storage, mobilization, phloem exchange, maintenance or leaf respiration, growth respiration, realized growth, effective organ kinetics, hydraulic heads, leaf temperature and gas exchange. `loading_c_g` is positive for export to the phloem. Leaf WUE is net CO₂ assimilation divided by transpiration (µmol CO₂ per mol H₂O). Zero transpiration gives NULL. |
| `fruit_exchange_hourly`, `fruit_water_hourly` | Fruit and flower identity, position, dry/water/fresh mass, fruit-scale model parameters, sugar and water exchange, maintenance and growth respiration, tissue/vascular pressures and end turgor. Carbon and water ledger columns integrate the accepted substeps. Rates prefixed `last_` come from the final accepted substep evaluation. Stocks refer to fruit that exchanged water and carbon during the hour, at the end of integration before any separate organ-loss transaction. The tree clock also carries reproductive carbon and water losses when frost is active. Water budget columns in `fruit_water_hourly` are multiplied by the unit's `fruit_count`. |
| `canopy_rind_hourly`, `fruit_surface_hourly`, `fruit_surface_grid` | Peel and pulp temperatures, latent cooling, radius, albedo and flavedo strain, and threshold status for 24, 48 and 72 h rind adaptation. `temperature_C_by_cell` is an ordered JSON array; element 0 corresponds to grid cell 1. Each ID is an attached fruit unit. The field `*_first_crack_48h` in `fruit_exchange_hourly` marks a new crossing and `*_cracked_48h` persists thereafter. Both layers currently share the same adaptation rule and 10% strain threshold. These are simulated screening outcomes. |
| `organ_frost_hourly` | Organ and age, tissue temperature and its source, 500-hour conditioning history, exposure duration, mortality probability and fixed susceptibility draw when supported, injury grade, living fraction, vitality and assessment. Shoot and bud temperatures normally use the air proxy. A root lacking temperature carries `missing_tissue_temperature`. The frost assay covers leaves, shoots, buds and the root unit. Trunk and graft tissue have no assigned frost assay. |
| `reproduction_events`, `flower_hourly`, `organ_daily`, `allocation_daily`, `scene_frames`, `geometry_intervals` | Reproductive development, daily structure and allocation, saved boundary scenes and actual geometry used for the light calculation. The hour's leaf/peel temperatures and fruit radius overlay its daily canopy geometry. |

NULL identifies an unavailable value. No fruit rows in a given hour means there was no attached fruit to assess when the accepted clock has `fruit_count=0`. For a disabled module, consult the clock switches. The frost-only exposure replay has its own run type and only the organs supplied in the assay. A susceptibility probability of zero, an unassessed probability and a recorded surviving organ are distinct observations. The archive covers model inputs, accepted states and diagnostics. Rejected numerical trial states and internal ray paths are outside its time basis.

## Queries

The following query reports the number of distinct fruit IDs and the first simulated crack at the 48-hour reference, including hours before fruit set.

```sql
SELECT h.interval_start_kst, count(f.fruit_id) AS attached_fruit_ids,
       sum(coalesce(f.albedo_first_crack_48h,0)) AS new_albedo_cracks,
       sum(coalesce(f.flavedo_cracked_48h,0)) AS cracked_flavedo
FROM hours AS h LEFT JOIN fruit_exchange_hourly AS f USING (hour_id)
GROUP BY h.hour_id ORDER BY h.hour_id;
```

The frost query counts distinct organs across a treatment. A dead organ can be recorded at several successive hours.

```sql
SELECT kind, count(DISTINCT organ_id) AS assessed_or_listed,
       count(DISTINCT CASE WHEN vitality='dead' THEN organ_id END) AS dead,
       count(DISTINCT CASE WHEN assessment='missing_tissue_temperature' THEN organ_id END) AS missing_temperature
FROM organ_frost_hourly GROUP BY kind;
```

To build a fresh HTML reader for a copied database, run `./run.sh --export-only /path/to/results.sqlite --output runs/reader`. To repeat packaging of a current working tree, run `python3.12 tools/results_database.py build runs/first-tree --viewer`. The writer checks organ and fruit coverage, checks SQLite integrity and atomically replaces the report. The pinned publication renderer can use `--run runs/first-tree/work`. Named research runners and `--native-layout` retain their flat working paths for existing figure scripts. Historical runs without an accepted-hour recorder can still use their native archived viewer export.
