# Publication rendering

Open the [offline canopy and organ gallery](../../viewer/index.html#plates) to inspect the 21 full-resolution PNGs. It contains the four views in manuscript Figure 3a, five stages each of bud, leaf and fruit development, and two preharvest daylight views. Every photograph and stage plate is a model rendering.

## Geometry and image formation

The Julia renderer uses VirtualPlantLab 1.0.2 and PlantGeomPrimitives to build each organ from its saved ID, coordinates and dimensions. Each blade retains its recorded one-sided area. Buds at BBCH 51, 55, 56 and 59 have stage-specific geometry. Open flowers at BBCH 60 include petals, calyx, stamens and pistil. After petal fall the tree scene uses the remaining ovary and calyx. The fruit surface uses the stored radius and peel colour. The [organ-development notes](../organ_development.md) give the physiology and evidence.

Mitsuba 3.9.1 renders these meshes. The manuscript studio view uses a fixed orthographic direction (30° azimuth, 12° elevation), a common 1.34221 m field, five directional lights, four samples per pixel and seed 7819. Each canopy image is 2400 by 2400 pixels. Each developmental stage is 840 by 840 pixels and the scale is shared within each organ series. The daylight views use a perspective camera, saved solar geometry, the hourly diffuse fraction, 256 samples per pixel and seed 2401. The peel relief, leaf veins and lighting materials are visualization choices. The manuscript's false-colour temperature maps encode the numerical temperature of each recorded organ.

The [studio settings](../../tools/visualization/studio.json), [Julia environment](../../tools/visualization/vpl/Project.toml) and [Python requirements](../../tools/visualization/requirements.txt) travel with the package. The [reference inventory](reference.json) pins the inputs, renderer and approved PNGs. A manuscript redraw reads the four saved PNGs and checks both their hashes and the hash of each accepted organ state before placing an inset. Rendering a changed tree keeps the studio framing fixed.

## Reproduce the gallery images

The gallery and reference check work offline after extracting the package. To generate new meshes and images, install Julia 1.12.7 and Python 3.12. From the distribution directory on macOS or Linux run

```sh
./run.sh render verify
./run.sh render setup
./run.sh render canopy --output runs/figure3-studio
./run.sh render organs --output runs/organ-development
./run.sh render camera --output runs/daylight-camera
```

Setup installs the pinned Julia rendering environment and a private Python environment under `.runtime/render-python`. A first setup needs the packages installed or an internet connection. Set `CITRUS_JULIA` and `CITRUS_PYTHON312` to choose the Julia and Python executables. Use `CITRUS_RENDER_PYTHON` to run with an existing Python environment containing the pinned packages. Set `CITRUS_RENDER_DEPOT` when the Julia visualization packages use a separate depot.

The same commands accept saved crop runs. Select exact stored dates or a recorded daylight hour. Use a new output directory for each series.

```sh
./run.sh render canopy --run runs/my-tree --dates 2016-04-16 2016-07-25 --output runs/my-studio
./run.sh render organs --run runs/my-tree --output runs/my-organ-series
./run.sh render camera --run runs/my-tree --time 2016-07-25T12:00:00 --output runs/my-camera
```

The organ-series command follows the same IDs through five leaf ages, five BBCH stages and five fruit ages. It reports missing stages if the run does not cover the required dates. The daylight camera uses the saved daily geometry for that date and the selected hourly light. A custom, date-keyed scene file is also supported by `render canopy --scenes FILE --dates ...`.

From Julia use `CitrusFSPM.render_publication(["verify"])` or pass the same rendering arguments after setup. On Windows, instantiate `tools/visualization/vpl` with Julia, install `tools/visualization/requirements.txt` in a Python 3.12 environment and pass its executable with the Julia method's `python` keyword.

## Source runs

The four Figure 3a plates use the accepted March-planted 0.1.0 trajectory in Namwon. [Canopy receipt](canopy_receipt.json)

The organ and daylight plates reproduce the earlier January-planted Namwon development experiment. The leaf, flower and fruit retain IDs 10201, 2000001 and 1000001. Its original transport settings and stream checksums are recorded alongside the selected values. The five flower stages describe morphology. The original experiment did not measure a complete series of bud dimensions at those stages. [Organ-stage measurements and model output](inputs/organ_stages.json) · [Daily carbon and development](inputs/organ_development.csv) · [Run provenance](inputs/development_provenance.json)
