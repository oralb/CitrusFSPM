---
name: run-citrus-fspm
description: Run the pinned CitrusFSPM Julia canopy model, choose the correct orchard weather and companion inputs, inspect run receipts, or open a saved tree and its fruit in the offline viewer.
---

Execute commands from the package root. Open `viewer/index.html` to explore any hour in the 2015–2019 Namwon replay. Keep the `viewer/months/` directory alongside the HTML. Use `viewer/index.html#seasonal` for the historical test.25 daily series and 77 archived scenes. The closing state is 1 January 2020 at 00:00 KST. See `viewer/hourly.json` for the source comparison and `viewer/source.json` for the original settings.

1. Match the task to an entry point. Use `./run.sh example runs/NAME` for the 48-hour nursery example or `./run.sh script scenarios/huangyan.jl --output runs/NAME` for the Huangyan study. Use `./run.sh script scenarios/namwon_frost.jl february -10 runs/february` for three days of canopy air cooling. The March planting and paired irrigation commands are in [the study guide](../../../study/README.md).
2. Check the Julia version and release inputs with `./run.sh verify-release` and `./run.sh verify-inputs`. For custom forcing, use [the catalogue](../../../data/weather_catalog.csv) and `./run.sh --help` to match crop and organ weather over the complete requested period. Use a new output directory.
3. Query `results.sqlite` and read the native `work/run_receipt.toml` and `work/daily.csv` for actual elapsed hours and the last accepted date. If integration stops, report that date and the recorded reason from `failure.txt`. Count distinct organ IDs when reporting leaves or fruit. A threshold event is a simulated crack.
4. Open the new run's `viewer/index.html` or the package's `viewer/index.html#results` and select its `results.sqlite`. See [the database schema](../../../docs/RESULTS.md). Named research scenarios may omit the viewer to reduce storage. For a completed run, `./run.sh --export-only runs/NAME --output runs/NAME-viewer` exports it separately.

5. Use `./run.sh render verify` to check the [publication gallery](../../../viewer/index.html#plates). Use `./run.sh render canopy --run RUN/work --dates DATE --output NEW_DIRECTORY` for a new accepted date with the publication camera. The [rendering guide](../../../study/visualization/README.md) also covers staged organs and the daylight camera.

For manuscript reproduction use the [figure-to-run map](../../../reproduction/README.md) and run `python reproduction/reproduce.py check` before plotting.
