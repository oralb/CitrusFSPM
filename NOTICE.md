# Attribution

This model was newly authored for Sun Woo Chung's citrus modelling project. It borrows published modelling ideas; it does not claim that Poplar.jl, V-Mango or GrapevineXL already implement this citrus model. The Poplar reference is the public vcorcoro/Poplar.jl repository at commit 3412d1cbb624399dc7f24da344e53a252d8b4bc3.

Julia/VPL dependencies retain their own licenses. Exact versions are in Manifest.toml. Papers retain their respective copyrights and licenses. The package records metadata, factual parameter transcriptions and source locations; it does not redistribute full publisher articles/PDFs.

Sun Woo Chung licenses the original CitrusFSPM code under the [MIT License](LICENSE), copyright © 2026 Sun Woo Chung. The companion manuscript and third-party inputs have their own terms. The project requests citation of both the package and the manuscript when used in research. [Research citation](README.md#license-and-research-citation)

The supplied meteorological series contain NASA POWER data and, for the Huangyan and organ-energy inputs, ERA5-derived and Open-Meteo data. Use the provider acknowledgements and request metadata linked in [the weather catalogue](data/weather_catalog.csv). Weather, upstream reference spectra, published observations and previously published articles have their own attribution and use terms. The included Three.js viewer bundle carries its [MIT notice](src/viewer/assets/THREE_LICENSE.txt) and [version provenance](src/viewer/assets/asset_provenance.json). The original figure-data archive retains its source attributions.

## Offline SQLite reader

The database viewer includes wa-sqlite 1.0.0 by Roy T. Hashimoto under the MIT license. The five runtime files under `src/viewer/database/vendor/` come from the npm distribution. Its archive SHA-256 is `adc6492cf5778e08b03c46a0afcdb7aa24b1752446b00505a1047a71820447c7`. The HTML builder packages the modules into a local worker. [Upstream project](https://github.com/rhashimoto/wa-sqlite) · [License](src/viewer/database/vendor/LICENSE)
