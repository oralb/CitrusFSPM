# One database per simulation

From the repository root, use `julia run.jl` to compute the two-day run. Open its viewer/index.html, choose **Open simulation file** and select results.sqlite from that same run. The reader works offline.

```text
runs/first-tree/
  results.sqlite       Queryable results, settings and source records for one run
  viewer/index.html    Offline reader for the database
```

The SQLite file is the primary analysis output. To inspect which CSV streams were saved and how many accepted rows each contributed, run this query against the database.

```sql
SELECT native_source, name, row_count
FROM catalog
WHERE native_source LIKE '%.csv'
ORDER BY name;
```

## Explore a run

Open or drop a schema 1 database into the reader. The HTML contains the rendering code, SQLite engine and licenses. It reads the chosen file locally in read-only mode. The [historical five-year Namwon replay](https://github.com/oralb/CitrusFSPM/tree/edf4097e2b03188c74d7ce85d63f356082787035/viewer) remains a separate study with its own files.

1. **Select an organ.** Click a leaf, stem or fruit, or use the type and ID menus. Drag to orbit, scroll to zoom, use **Locate** to centre the selection and **Fit tree** to return to the canopy. Change the variable to follow the same ID. The reader uses a projected view when WebGL is unavailable. A replay without geometry still has charts and tables.
2. **Select a time.** Step, play, enter an accepted hour or click a chart. The canopy uses the latest saved geometry at or before the interval start. Fruit positions and available radii come from that hour. Display lighting and enlarged markers are illustrative. For runs over 550 hours the lines summarize means and ranges in time bins. The cursor and adjacent records always use exact hours.
3. **Check coverage.** The 48-hour example pairs leaf assimilation with horizontal PPFD. Fruit records show root-zone water potential alongside the selected variable. Frost replays use the available assessment or temperature records. A dash means the value or record is absent. Select **First record** to jump to an organ that is absent at the chosen hour. A fruit stays in the results when a thermal measurement is missing.
4. **Inspect the source.** Use **Selected records** to check the preceding, selected and following intervals. **Save selection** writes JSON with field names, units, organ ID, KST intervals, geometry timestamps, full-precision values and SHA-256 of each selected database. Hashing large files can take time. **Data tables** includes the field dictionary, settings and documents. Expand a document or geometry cell to read it.

### Fruit events and comparisons

**Fruit by hour** shows up to 30 IDs and 96 hours per page. Select a cell or a first-crossing event to move the canopy, plots and table together. A new crossing can also have the persistent flag set in the same hour. Count only first crossings to avoid counting the same fruit again. The 48 h label refers to the rind relaxation time. These model flags alone cannot establish damage or a safe irrigation rate.

For a fruit branch with a recorded parent tree hash, select **Compare fruit runs** and choose another branch. The reader checks the parent tree SHA-256, every accepted interval, hourly fruit counts, unique organ IDs and lineage, including flower, parent, shoot and node links. An incompatible second file leaves the first run open.

The first file is A (solid), the second B (dashed). The difference is always A minus B. For percentages it is in percentage points. **Displayed run** changes which file supplies the canopy, event matrix, summaries and data tables. Numeric canopy layers share a colour scale. The two plots and adjacent rows retain both runs. Check **Data sources** and each file’s settings before attributing any difference to a treatment.

## Retention after completion

For a completed tree or frost replay, Julia reopens the published database read-only, checks integrity, foreign keys and the full receipt clock, then compares the native CSV fields in row order using the writer's type and missing-value rules. It also compares JSONL frames, documents and input snapshots. Only verified runs release their intermediate files and final checkpoints. The optional viewer must be written first. Full manuscript scenarios can publish the database without a viewer.

Use `julia run.jl smoke --keep-work` or append `--keep-work` to a scenario command to retain raw CSV formatting, standalone files and checkpoints. Choose this before running a future donor tree. The lower-level `--native-layout` flag also retains native files beside the database. The SQLite file cannot resume a tree or provide a binary checkpoint. Run documents can be read with `SELECT path, content FROM documents WHERE path LIKE 'run/%'`.

Keep the full working set for interrupted or failed jobs. Intermediate stops, root death, branches initialized at a trial boundary, and evidence of missing or unmatched records keep their working files. Trial inputs remain outside the cleanup scope. Logged runs verify the native artifacts before cleanup. The journal records their hashes as observed at that time. Input checks, preparation, manual database rebuilds and viewer-only exports never clean a source run.

CPU, Metal and CUDA lighting use the same result writer. The selected backend, requested backend, thread count, weather, model settings, thresholds and requested interval are available in the database.

The simulation and result writer use Julia 1.12.7. Julia calls the native SQLite library. Set CITRUS_SQLITE_LIBRARY to the absolute library path if your platform does not provide libsqlite3. The browser runs the packaged JavaScript and SQLite WebAssembly locally.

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

## Reopening a saved run

From the repository root, use `julia run.jl viewer path/to/results.sqlite` to make a new HTML reader. To rebuild a database from retained native tables (use `--keep-work` when running), select a fresh destination with `julia --project=. tools/results_database.jl build RUN --destination-dir NEW_DIR --viewer`. The example subcommand accepts a saved run and a new SQLite filename and converts absolute metadata paths to portable names.

## Reader checks

`julia run.jl test` checks the offline HTML package and database handling. For additional tests of the embedded SQLite worker and paired queries, use Node.js 22.13 or later and run `node --test test/viewer_source.cjs`. Set `CITRUS_JULIA` to the Julia 1.12.7 executable or `VIEWER_HTML` to a newly generated reader. These tests use temporary synthetic databases. Node.js is optional for development and is unnecessary to view a run.
