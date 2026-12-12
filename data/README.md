# Model inputs

- [Plant](plant/) holds structural and initial carbon records, flower geometry and the Huangyan peel mass series. JSON retains explicit unknown values.
- [Optics](optics/) holds the spectral reference and its attribution, optical measurements and representative wavelengths. The model settings in [spectral_inputs.toml](../config/spectral_inputs.toml) include the wavelength file digest.
- [Samples](samples/) includes small weather records and frost assays. The [flower bud proxy](samples/flower_bud_proxy_assay.csv) is used by the frost regression tests.
- The paths in [inputs.toml](inputs.toml) are relative to the model directory. The [parameter ledger](../evidence/parameter_ledger.json) documents the parameter registry.

## Weather inputs

The [machine-readable catalogue](weather_catalog.csv) gives each shipped meteorological file, first and last hourly labels, number of rows, matching provenance and SHA-256. Column names retain their source units. The CLI reads the clock in the `timestamp_kst` field as UTC+09:00. The Huangyan meteorology is also stored on that model clock. Subtract one hour for Chinese civil-time observations.

| Site | Files and use |
|---|---|
| Namwon, Jeju | [48-hour sample](samples/) for the CPU example. [2015–2025 hourly files](optional/weather/) include the original series, a precipitation extension, leaf wind and longwave input, and fruit/organ radiation and wind. The `optional` directory name is the native runner's lookup path. These files are shipped with the release. |
| Huangyan, Zhejiang | [Crop and organ forcing](huangyan/) for the 1999–2000 tree. Files include boundary hours. See the supplied source metadata and use the [Huangyan scenario](../scenarios/huangyan.jl) to apply the calibration settings. |
| Namwon irrigation pair | The [paired irrigation scenario](../scenarios/namwon_rind_trial.jl) writes the rain-shelter forcing, soil profiles and both eight-hour irrigation schedules (22 and 72 mm) for Figure 8 from the Namwon data. |

The datasets are gridded forcings. NASA POWER supplies the Namwon meteorological and solar series. Huangyan combines ERA5, Open-Meteo and NASA POWER data; the sidecar JSON files record coordinates, products, requests, time conversions and derivations. See [NASA POWER referencing](https://power.larc.nasa.gov/docs/referencing/), [the ERA5 dataset description](https://doi.org/10.1002/qj.3803) and [Open-Meteo attribution](https://open-meteo.com/en/terms). Source data keep their original terms. Reused solar spectra retain their separate [attribution](optics/astmg173_pvlib_v0.15.0.provenance.json).

From the repository root, run `julia run.jl check` to verify the package and `julia --project=. tools/data/verify_inputs.jl` to check the input pins.
