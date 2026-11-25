# Reproduce the Namwon hourly canopy

The distributed [hourly viewer](../viewer/index.html) works offline after extraction. Its 60 month files carry all 43,824 simulated hours and the initial state. [Hourly source and comparison](../viewer/hourly.json) · [Original Figure 3 records](../viewer/index.html#seasonal)

## Rebuild or export the distributed data

Run these commands from the CitrusFSPM package with Python 3.11 or later. Use new destinations. Rebuilding the pages and writing the portable HTML use the Python standard library.

```sh
python3 tools/build_viewer_example.py viewer runs/rebuilt-five-year-viewer
python3 tools/build_hourly_canopy.py single-html viewer runs/Namwon-hourly.html
```

The single HTML opens directly with the 60 months embedded. The package entry page reads the corresponding files from its adjacent `months/` directory. Both decompress the selected months as needed.

## Recompute the historical experiment

The five-year viewer replays the January-planted CitrusFSPM 0.1.0-test.25 tree. Figure 3 in the current paper uses the separate March 2015 planting. The package includes the [historical model source and pinned projects](../study/namwon_figure3_replay_sources.zip), the actual Namwon weather file and the completed replay.

From the release root, make a working directory from these bundled files. The helper verifies the source and weather checksums, then installs the output recorders.

```sh
python3 tools/prepare_historical_canopy_replay.py /path/to/work/replay-source
```

From that directory, use Julia 1.12.7 with the historical crop project and Metal environment on an Apple silicon Mac. On a fresh installation, instantiate both included Julia projects first.

```sh
cd /path/to/work/replay-source
export CITRUS_GPU_PROJECT="$PWD/gpu/metal"
/path/to/julia-1.12.7/bin/julia --startup-file=no --threads=8 --project=model/CitrusFSPM \
  -L Phase1/interactive/run.jl -e 'main(ARGS; export_viewer=false,record_leaf_light_hourly=false)' -- \
  --start-date 2015-01-01 --years 5 --weather 2015_2025 --light-backend metal --threads 8 \
  --rays 256 --sky-zenith-bands 2 --sky-azimuth-sectors 4 --checkpoint-days 60 \
  --output /path/to/work/namwon-run
```

The additional streams capture day-start structure and accepted hourly fruit stocks. They share the solver's checkpoint handling. The ordinary midnight geometry and whole-tree balance also remain available. The hourly fruit radius is the historical model's sphere-equivalent radius computed from fresh mass and bulk density. The renderer preserves that radius and the recorded attachment location.

From the current release root, use Python 3.11+ with NumPy to compress the raw 3D data. Assemble the integrated viewer with the standard library.

```sh
python3 tools/build_hourly_canopy.py pack /path/to/work/namwon-run viewer /path/to/work/new-months
python3 tools/build_viewer_example.py viewer /path/to/work/new-viewer --hourly /path/to/work/new-months
```

The packer checks all hourly timestamps and fruit IDs, compares each midnight fruit radius and mass against the ordinary daily export, and compares organ counts and mass across all 1,827 days of the archived run. It also checks the available positions, radii and IDs on its 77 saved 3D dates. The new manifest reports absolute differences. Every browser month has a checksum and lossless 64-bit coordinates. A WebGL browser reads the appropriate day-boundary pose and the selected hour's fruit radius and stock directly. [Archive comparison and verification samples](../viewer/hourly.json)
