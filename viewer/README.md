# Five years of satsuma growth in Namwon

To view a new run, select [Open simulation](index.html#results) and choose its `results.sqlite`. The database carries its own dates, parameters, organ temperatures, frost exposure and fruit cracking results. See the [database guide](../docs/RESULTS.md).

Open the [hourly canopy](index.html) after extracting the complete package. It opens on 15 November 2019 at noon, ten days before the scheduled harvest. Choose the date and hour in Korean standard time, step by one hour or play through the season. Select an attached fruit by ID and use **Locate fruit** to follow its size and mass. **Fit tree** returns to the whole canopy.

| View | Temporal coverage |
|---|---|
| Hourly 3D replay | 43,824 one-hour advances and the initial state. The first time is 1 January 2015 at 00:00 KST. The last is 1 January 2020 at 00:00 KST. |
| Leaf and branch positions | The historical solver synchronizes canopy geometry at the daily boundary. Within the day it uses that geometry until the next synchronization. The scene at midnight includes the previous interval's endpoint. Scheduled bud, shoot, flower and fruit events for the new day affect the first completed hour. |
| Attached fruit | Individual hourly radius, dry mass and water mass from the accepted crop state. Each radius determines the distance from the attachment point to the fruit centre. Peel colour illustrates age using the package display profile. |
| Environment | The model's temperature, relative humidity, horizontal PPFD and solar direction for the hour beginning at the displayed time. The closing state has no subsequent weather interval. |
| [Historical January planting](index.html#daily-growth) | The original 1,827 daily records and annual summaries, with 0, 9, 10, 14 and 18 fruit harvested per tree in 2015–2019. |
| [Original seasonal scenes](index.html#seasonal) | The 77 monthly and reproductive-event 3D snapshots and 51 fruit IDs archived with the January-planted test.25 run. |

The hourly view uses a replay of the historical January-planted scenario with the historical code, the Namwon weather file, Julia 1.12.7 and the recorded Metal lighting settings. The original archive contains no within-day organ geometry stream. The replay exports the geometry used at day start and midnight and each attached fruit's accepted hourly state. Individual leaf and peel temperatures and rind strain were outside the historical experiment's outputs. Replay comparison metrics and monthly chunk checksums are embedded directly in `index.html`.

All 1,827 daily leaf counts, leaf areas, flower counts, attached fruit counts and harvest counts agreed with the original series. The largest absolute difference in whole-tree dry mass was 0.25503 g (6 November 2019).

The browser opens one of 60 local month files on demand and keeps up to two decoded months. The files store lossless 64-bit coordinates. Keep `months/` beside `index.html` when copying the viewer. [Three.js license](../src/viewer/assets/THREE_LICENSE.txt) · [Attributions](../NOTICE.md)

The [Frost injury section](index.html#frost) contains two separate three-day winter experiments. The twelve treatments use their own saved trees, weather interventions and organ temperatures. Choose a treatment and an organ to inspect its exposure and injury history. The [ray-traced plates](index.html#plates) include 21 images from the March and January plantings.

For recording a fresh replay of the historical code, see the [replay procedure](../docs/HOURLY_CANOPY.md). For running new simulations and exporting their viewers with the current model, see the [run guide](../docs/RUNS.md).

