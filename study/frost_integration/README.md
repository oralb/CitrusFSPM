# Canopy frost integration in 0.1.0

Open the [hourly winter viewer](../../viewer/index.html#frost) in a browser to inspect each of the twelve treatments. Select a leaf, shoot or floral site to see its temperature source, hourly exposure and injury assessment.

The Namwon winter experiment applies three-day air offsets of 0, −1, −3, −5 and −10 °C in late December and mid-February. Air temperature is the experimental intervention. Relative humidity, incident radiation and wind follow the same Namwon record. An additional challenge uses 0 °C during daylight and −10 °C at night. The tree keeps its recipient organs, previous hours of acclimation and irreversible damage state within each treatment.

Run the [seasonal launcher](../../scenarios/namwon_frost.jl) with the pinned Julia environment. Read [the tissue temperature sources and assay limits](../../docs/FROST.md) before interpreting incidence. The [software regression receipt](regression.json) includes the independent nursery smoke run. Its 25 leaves differ from the 163-leaf tree in the manuscript. The preprint uses the thermal equation inherited from the January cold-night diagnostic and calls the ordinary canopy gas-exchange model at the solved leaf temperature in daylight and darkness.

The compact tables under Fig5 in the [figure data archive](../figure_source_data.zip) report the numerical dose responses. December and February use distinct accepted seasonal trees from the same January planting. All treatments within one seasonal window start with the same tree, root-zone water, organ IDs and 500 hours of preceding air temperature. Direct losses among recorded stages and unassessed organs have separate columns.
