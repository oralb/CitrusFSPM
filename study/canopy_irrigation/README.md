# Irrigation and cracking in attached Namwon fruit

The canopy calculates soil storage, xylem and phloem water flow, evaporation, elastic fruit turgor and rind strain during each run. Organ IDs and irreversible event flags survive the split into treatments. The 10% radial-strain threshold, the common reference geometry for albedo and flavedo and the 24, 48 and 72 hour adaptation times are model assumptions. The paired treatments use Namwon weather and an imposed volcanic-ash soil-water boundary. The resulting incidences are scenario outputs.

The tree is conditioned at volumetric soil water content 0.330 on 9 May 2016. On 12 May at 00:00 KST the substrate is set to 0.250 with 12 fruit attached. Four hours later, 22 or 72 mm enters as irrigation over eight hours. Follow-up ends at 00:00 on 15 May.

At the beginning of irrigation, 19 fruit were attached in both arms of the bearing-fruit experiment. Twelve were present at the dry-soil boundary and seven set before the first dose. At the proposed 10% threshold and 48 h adaptation, 19 of 19 fruit crossed in the 72 mm arm and 0 of 19 in the 22 mm arm. At 24 h adaptation both arms had zero first crossings. At 72 h adaptation all 19 crossed in each arm.

The paired runner uses Python 3.9 or newer and the pinned Julia package. It first grows the January 2015 tree to the April reference state with the historical frost setting, then enables the release frost mode and runs every treated interval with the current coupled crop solver. Each branch uses the same accepted tree and meteorology. The release defaults to CPU light tracing. The figure used 2,000 rays per spectral band with the Metal backend. On Apple silicon, set `CITRUS_LIGHT_BACKEND=metal` to select it.

```sh
CITRUS_THREADS=4 python3 scenarios/namwon_rind_trial.py runs/bearing-irrigation
python3 scenarios/namwon_rind_trial.py runs/irrigation-inputs --prepare-only
```

Each arm exports `trial_start.toml`, `soil_water_hourly.csv`, `fruit_water_hourly.csv`, `canopy_rind_hourly.csv` and a run receipt. The initial boundary records the common tree hash and attached count. The portable input recipe can also start from an existing April checkpoint by passing `--april-checkpoint PATH`. The first-season tree in the manuscript came from the archived January planting. The individual event times and compact data for Figure 8 are in the [figure archive](../figure_source_data.zip).
