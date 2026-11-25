# Weather inputs

The [machine-readable catalogue](weather_catalog.csv) gives each shipped meteorological file, first and last hourly labels, number of rows, matching provenance and SHA-256. Column names retain their source units. The CLI reads the clock in the `timestamp_kst` field as UTC+09:00. The Huangyan meteorology is also stored on that model clock. Subtract one hour for Chinese civil-time observations.

| Site | Files and use |
|---|---|
| Namwon, Jeju | [48-hour sample](samples/) for the CPU example. [2015–2025 hourly files](optional/weather/) include the original series, a precipitation extension, leaf wind and longwave input, and fruit/organ radiation and wind. The `optional` directory name is the native runner's lookup path. These files are shipped with the release. |
| Huangyan, Zhejiang | [Crop and organ forcing](huangyan/) for the 1999–2000 tree. Files include boundary hours. See the supplied source metadata and use the [Huangyan scenario](../scenarios/huangyan.jl) to apply the calibration settings. |
| Namwon irrigation pair | The [paired irrigation scenario](../scenarios/namwon_rind_trial.py) writes the rain-shelter forcing, soil profiles and both eight-hour irrigation schedules (22 and 72 mm) for Figure 8 from the Namwon data. |

The datasets are gridded forcings. NASA POWER supplies the Namwon meteorological and solar series. Huangyan combines ERA5, Open-Meteo and NASA POWER data; the sidecar JSON files record coordinates, products, requests, time conversions and derivations. See [NASA POWER referencing](https://power.larc.nasa.gov/docs/referencing/), [the ERA5 dataset description](https://doi.org/10.1002/qj.3803) and [Open-Meteo attribution](https://open-meteo.com/en/terms). Source data keep their original terms. Reused solar spectra retain their separate [attribution](../config/optics/astmg173_pvlib_v0.15.0.provenance.json).

Run `./run.sh verify-inputs` to check pinned input bytes and `./run.sh verify-release` for the whole source distribution. To check coverage on your actual scenario, add `--check-inputs` to its command.

## Portable simulation examples

The three files in [samples/results](samples/results/) contain complete 72-hour Namwon experiments with organ-level output. Choose one in the offline viewer’s **Open simulation** tab. The [results guide](../docs/RESULTS.md#recorded-examples) gives treatment dates and units.
