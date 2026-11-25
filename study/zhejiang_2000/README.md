# Huangyan fruit simulation

Five sample dates in 2000 provided the target dry masses. The [observations](../inputs/chen_observations.csv), [digitization](../provenance/chen_fig1.json), [tested pairs](../calibration/fit_profile.csv) and [fitted pair](../calibration/fit_result.json) accompany the site forcing. The hourly weather time convention of the model is KST. China civil time is one hour earlier. The [scenario launcher](../../scenarios/huangyan.jl) resolves the entire run from this folder.

```sh
CITRUS_THREADS=4 ./run.sh script scenarios/huangyan.jl --output runs/huangyan
```
