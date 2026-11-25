# Organ frost injury

Ordinary canopy runs solve each leaf's energy balance and assess organ freezing by default. The default history mode writes the organs for freezing hours, the closing hour of each episode and hours with supplied observations. The air history advances every hour. For a warm hour omitted from the event log, the shoot and floral-site proxy is the value of `air_temperature_C` at that timestamp in `forcing.csv`. Use `--frost-mode history` for a complete hourly organ log or `--no-frost` for an explicit historical comparison.

During daylight and darkness the same leaf temperature enters transpiration, stomatal conductance, biochemical assimilation and Q10 respiration. The thermal solver first tries the original interval from −5 to 49.85 °C. If the root is colder, it can continue to −12 °C. Hourly leaf output records `cold_response_extrapolated=true` below −5 °C and reports gross assimilation and respiration per unit leaf area. The cold extension reuses the published package equations as a scenario. ‘Miyagawa Wase’ gas exchange was not calibrated in this range. The solver reports a numerical endpoint if it cannot close the energy balance within the approved interval. Each leaf sees the original upper and lower longwave hemispheres. Nighttime temperatures of equally sized leaves can be nearly identical.

The live canopy follows the nodes registered as prospective floral sites, then the same IDs after swelling. At a prospective site both biological age and measured flush length can be unknown. It uses effective hourly air temperature for shoots and flower buds when organ measurements are unavailable. The `temperature_source` column then records `air_temperature_proxy`. A supplied organ temperature and its provenance take precedence. No shoot or bud heat balance is fitted. Observation and simulated bud IDs may differ; observations are matched at the parent stem and node. A floral bud needs a matched experimental stage for a direct mortality estimate. An unresolved stage is recorded and support loss through its shoot remains active. Roots require a depth-specific temperature. The standalone exposure replay uses only the supplied tissue temperatures.

`--frost-mode november`, `december` and `january` reproduce separate irrigated Miyagawa treatment tables. In `history`, the weight of the January response is the fraction of the previous 500 consecutive air-temperature hours at or below 10 °C. The November weight is the complement. The weight is fixed at each organ's first subzero hour until thaw. This exploratory adaptation updates with warm spells. The studies did not measure organ-specific deacclimation rate constants. A missing history yields a blank blended probability. An untreated control without a temperature is never inserted as a 0 °C treatment.

The terminal event in the mortality tables is assessed once per organ and freeze episode with a repeatable percentile, keyed by seed, organ kind, ID and onset. Set `--frost-seed N` for another realization. Within each episode use the warmest temperature in a consecutive assay-length window. As a colder qualifying window arrives, compare the maximum risk so far with the same percentile. Hourly telemetry is an approximation to continuous chamber temperature. Thaw or a gap ends continuity. The assessment field distinguishes missing observations, unsupported temperatures, insufficient duration and a measured zero response.

## Inputs

Use `--frost-organs FILE.csv` alongside a crop run to supply branch, bud or root temperatures, or observed leaf temperatures. A measured leaf temperature takes precedence for the injury assessment. The live leaf energy balance supplies the temperature used for assimilation, stomatal conductance, transpiration and respiration. Root-zone water storage provides no soil temperature. Supply a soil measurement at the relevant depth. There is no air-to-soil or leaf-to-bud substitution.

| CSV column | Interpretation |
|---|---|
| `timestamp_kst,kind,organ_id,temperature_C,temperature_source` | One record per organ per whole hour. Kinds are `leaf`, `shoot`, `bud` and `root`. Document how temperature was obtained. The crop uses its documented fallback where available. A replay leaves blank temperatures unassessed. |
| `age_days,cohort,flush` | Biological organ age, leaf class `new` or `old`, and flush `spring`, `summer` or `autumn`. In the crop winter scenario, dated model-born leaf cohorts from the current growing season are assigned to the new group. Initial leaves of unresolved flush origin require an explicit cohort. Root and old-wood ages stay unknown unless supplied. |
| `bud_length_mm,bud_stage,parent_id,node_rank` | Shoot bud at a documented stage. `short` is 3–5 mm, `long` is 8–10 mm and `late` is 10–15 mm. At exactly 10 mm choose the experimental stage explicitly. The live crop requires an existing parent stem and node; elapsed days alone do not establish bud length. |
| `soil_depth_m` | Positive depth of the root-temperature observation. The coupled nursery has one aggregate trifoliate root account. The replay can distinguish individual root IDs. |
| `living_fraction,fraction_source,last_live_node` | Optional measured green area / total leaf area, or measured living length / total shoot length. Supply the measurement source. A measured last living node additionally identifies distal sites lost after dieback. |

The root interface accepts `--frost-root-profile FILE.toml`. Each `[[profile]]` must specify `taxon`, `tissue`, `source`, `locator`, `endpoint = "root_mortality"`, `thermal_basis = "root_zone"`, `age_days = [lower,upper]` with exclusive upper bound, integer `duration_h`, an ascending `temperature` vector and aligned decreasing `november` and `january` death fractions. A `december` curve is optional. The history scenario additionally requires a root-specific `conditioning_window_h`, `conditioning_threshold_C`, `conditioning_source` and a complete prior series for that root ID. Select evidence for the same root tissue. The water-balance root can accept an `aggregate` curve only. The release has no fitted root mortality curve.

In the coupled run a dead aggregate root ends the trajectory and saves `frost_terminal.toml`. Individual fine-root loss can be examined in exposure replay. Include the full measured root-conditioning period in the run window for a root history scenario. The crop's hydraulic network has a shared stem pathway. A living-length fraction scales local shoot activity, while the last living node identifies which attachments lose support. A measured living length of zero removes support from all nodes on that shoot. The model has no measured dieback-to-xylem-conductance curve.

## Responses

- The main winter curves use Yamada et al. Table 3. Between printed temperatures the probability is interpolated linearly. Beyond a terminal probability of 1 on the cold side or 0 on the warm side saturation is a stated monotonicity assumption. Other extrapolations remain unresolved. The four-hour exposure is taken from the preceding protocol cited by Yamada et al. Stems are shoot-level accounts. The measurements do not resolve fine versus coarse wood within a shoot. [Yamada et al. 1987](https://doi.org/10.2503/jjshs.56.273) · [Yamada et al. 1985](https://doi.org/10.2503/jjshs.53.419)
- Buds use the two-hour response at their observed developmental stage. Dying buds cannot initiate a scheduled shoot or flower at their node. Later adventitious shoots in the source did not bear flowers that season. No compensatory yield is assumed. [Nakagawa et al. 1975](https://doi.org/10.2480/agrmet.31.149)
- `sugiyama-winter` is a separate cultivar-transfer comparison using the three-hour, midwinter spring/summer/autumn flush injury grades. The grades describe scorch and dieback. Intermediate grades retain ordinal meaning; a tabulated grade 6 is the killed endpoint. A measured green fraction scales whole-leaf exchange. Living shoot length scales local growth, reserve exchange and respiration as a scenario assuming comparable activity per unit length. A measured last living node excludes its distal attachments. Independent measurements can update a surviving tissue's fraction. Death is irreversible. [Konakahara and Sakai 1967](https://doi.org/10.2503/jjshs.36.170)
- Standing dead vegetative tissue retains its carbon and physical geometry. Dead leaves cease photosynthesis, respiration and active transpiration in the next interval. Dead shoots cease local metabolism and supply to their attachments. A flower or fruit losing its supporting shoot leaves the active inventory with explicit carbon and water accounting. Standing leaf area and functioning leaf area are reported separately. The original age-based shedding schedule still removes leaves. The latency to frost-induced shedding and compensatory regrowth are uncalibrated.

## Floral bud assumption

Nakagawa et al. reported mortality of all flushing buds on wetted Miyagawa Wase plants. They also counted later flowers. The floral-bud scenario uses the all-bud probability for an identified floral bud at the same length class, temperature and exposure duration. Use `kind=bud,cohort=flower_bud_proxy` and the length or explicit stage. A matched result carries `_assumed_for_floral_bud` in `reference`. The winter setting on the CLI selects the winter organ table. Spring buds always use the two-hour length-specific table. [Nakagawa et al., Tables 1–2](https://doi.org/10.2480/agrmet.31.149) · [Assay input](../study/inputs/flower_bud_proxy_assay.csv)

For an orchard event, classify reproductive bud identity before exposure using identified nodes. Supply measured bud temperatures where available and identify any use of the air-temperature proxy. Report the initially living eligible count, assessable count, and direct deaths divided by the assessable count. List missing temperature or stage and buds lost with a dead supporting shoot separately. Identify the parent and node to follow surviving buds to flowering. Apply one susceptibility draw per bud and freeze episode, including the floral subset only once.

## Running and checking

The December and February scenarios subtract 0, 1, 3, 5 or 10 °C from the Namwon hourly air forcing for three days. This launcher retains the weather file and invokes the same organ-aware crop entry point from the January 2015 planting.

```sh
CITRUS_THREADS=4 ./run.sh script scenarios/namwon_frost.jl february -10 runs/february_minus10
CITRUS_THREADS=4 ./run.sh script scenarios/namwon_frost.jl december day0-night-10 runs/december_day_night
```


```sh
julia --project=. run.jl --frost-replay data/samples/frost_assay.csv \
  --frost-mode january --threads 1 --output runs/frost-assay
julia --project=. test/frost_injury.jl
julia --project=. test/frost_coupling.jl
```

For a history replay supply `--weather PATH` with hourly KST air temperature, including the preceding 500 hours. Replays can also read an exported `leaf_temperature_hourly.csv` directly; supply cohort columns when needed. Crop runs emit `organ_frost_hourly.csv`, functional summaries in `daily.csv`, and per-organ status in `organ_daily.csv`. The checkpoint includes freeze episode, susceptibility, damage and thermal history. Source panels and PDF checksums are in [the frost evidence ledger](../evidence/frost_response.toml).

Select the run database in the [integrated viewer](../viewer/index.html#results). The `organ_frost_hourly` table includes warm hours, stage and temperature coverage, probabilities, injury and persistent vitality. The twelve published winter treatments are available in the Frost injury tab.
