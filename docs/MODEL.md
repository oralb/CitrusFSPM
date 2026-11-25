# Model and evidence

The starting plant represents a grafted `Miyagawa-wase` nursery tree. The initial inventory is 76 g dry mass and 25 leaves. Phase1 advances vegetative accounts with hourly forcing and exports geometry at accepted daily boundaries. Optical traces use the current leaf mesh. The viewer uses the saved geometry and its own surface materials. [Initial inventory](../config/initial_carbon_inventory.json) · [Simulation](../src/simulation/run_phase1.jl)

New leaves accumulate hourly heat above 8 °C. Soluble sugar pays structural growth and its respiratory cost during the 150 degree-day expansion window. The ceiling for one new leaf is 31.86 cm². [Organ development and evidence](../study/organ_development.md)

## Temperatures of individual organs

The default canopy run solves one hourly energy balance per living leaf. The solved leaf temperature enters photosynthesis, respiration and vapour-pressure deficit. The existing leaf equations extend to −12 °C in the frost scenario, with temperatures below −5 °C flagged. Its absorbed PAR and near-infrared radiation, leaf width, orientation and hydraulic potential enter that leaf's calculation. Reference wind, ambient air and incoming longwave forcing come from site weather. Each attached fruit has its own canopy position, radiation, evaporative loss, 24 peel temperatures and one pulp temperature. Its own carbon and water exchanges feed back on mass and size. Leaf expansion and shoot and bud development retain their existing air-temperature clocks. Frost assessment uses simulated leaf temperature, measured shoot or bud temperature where supplied, and hourly air as a labelled shoot/bud proxy otherwise. The root account requires a temperature at a specified soil depth. The crop contains one root-zone water compartment.

## Reproduction and fruit

The first calendar year is fruit-free. The selected Table 6 density applies to the previous year's spring mother shoots, with candidate counts allocated by each shoot's number of nodes. The prescribed profiles are `high` at 97.6, `reference` at 47.3 and `low` at 14.9 flowers per 100 mother nodes. These observations came from mature Okitsu Wase trees and enter this model as transferred scenarios. Individual node ranks and the order of the carbon payments are deterministic allocation choices. [Yahata et al. 2006, Table 6](https://www.jstage.jst.go.jp/article/jjshs/75/1/75_1_32/_pdf#page=4) · [Table extraction](../evidence/Yahata2006_Table6.csv)

The cohort total is rounded once and divided among mother shoots by node count and largest remainder. Every eligible shoot receives a candidate when the total permits. Developing flower buds share the available donor sugar in proportion to outstanding demand. Each fruit keeps its paid flower's original branch and node. The saved geometry separates fruit spheres along pedicels attached to those nodes.

From BBCH 51 to individual opening, visible development depends on both seasonal thermal progress and the fraction of the floral carbon budget already paid. Opening dates and tree full bloom are recorded separately. Each flower sheds its petals after three days and retains its ovary. From day 25 after individual opening, the ovary can establish a fruit account using the young-fruit mass proxy. Unfunded ovaries retry daily through cohort DAFB 27 and abscise as day 28 begins. The November 25 harvest date represents the borrowed late-November harvest period. Fishman–Génard fruit dynamics track water and dry mass. Scene fruit radii derive from mass and density, and pedicel placements avoid the surrounding organs. Dated fruits carry their Aoshima-derived CCI and display colour. [Scenario](../config/simulation.toml) · [Active functional settings](../config/functional.toml) · [Fruit equations](FRUIT_EQUATIONS.txt)

Each attached fruit pays maintenance respiration at its current temperature and dry mass. Growth respiration costs `q_g` per unit of positive dry growth. When net sugar import falls to or below maintenance, growth respiration is zero and dry mass changes by the signed difference between import and maintenance. This lower bound extends the published Fishman–Génard formulation. The daily fruit allocation rows give net import, maintenance respiration, growth respiration and retained growth in g C for the attached crop. [Equations and units](FRUIT_EQUATIONS.txt)

The ordinary bearing-tree calculation retains a separate water, carbon and rind-strain history for each fruit ID. Shortwave exposure depends on the fruit's position among the leaves, shoots and neighbouring fruit. The fruit heat balance partitions heat storage between 24 rind surfaces and a pulp core. The water evaporating from the rind removes both water and latent heat in the same hour. Pulp temperature affects vascular exchange, active sugar import and respiration. The resulting change in fruit radius is tested against stress-free rind radii that adapt on 24, 48 and 72 h time scales. The 10% threshold and the shared albedo and flavedo adaptation law are screening assumptions. [Fruit coupling and irrigation](../study/canopy_irrigation/README.md) · [Field mass fractions and calibration](../study/zhejiang_2000/README.md)

The default ASHRAE/Hyland–Wexler relation covers the saturation pressure of water and ice from −50 to 50 °C. Whole-plant forcing has its own temperature bounds. Fruit physiology at low temperature uses provisional coefficients. [Pressure provenance](../evidence/fruit_temperature_provenance.toml)

## Paper scenario

The study adapts the transport time multiplier from de Visser et al. (2026), Supplementary Protocol S2, for the active component of fruit sugar import. The joint fit uses Vmax = 0.005224 g substrate per g DW per hour and s = 0.1886. The study inputs are five mature-orchard dry masses matched by calendar date. Fresh mass is an unfitted paired outcome. The general CLI uses the Fishman–Génard age equation by default. Select the study options explicitly. [Study settings](../study/README.md)

## Light, soil and leaf temperature

The hemisphere light model uses the supplied weather PAR or light input and the inherited spectrum. The default per-leaf thermal calculation combines ray-traced PAR with a non-PAR optical proxy and open-sky longwave inputs. The optical readings are from mature sweet-orange leaves and are transferred provisionally. The soil water option is an exploratory root-zone balance. [Spectral inputs](../config/optics/spectral_inputs.toml) · [Leaf optics provenance](../evidence/gausman_fig1_provenance.json) · [Soil profiles](../config/soil_profiles.toml)

Use the registry and ledger to check the value, units, source locator and transfer status of each setting. The software checks cover geometry, data alignment and numerical conservation. Independent biology and sim-to-real validation are pending. [Registry](../config/parameters.toml) · [Ledger](../evidence/parameter_ledger.json) · [References](../evidence/references.bib)

## Cold acclimation and frost injury

The default canopy frost calculation follows individual organs and their supporting shoots. Miyagawa chamber measurements distinguish old and new leaves and flushing bud stages. Shoots have a winter mortality curve with ages pooled. Living green area and surviving shoot length can be supplied after partial injury. The previous 500 hours of temperature can weight separate November and January responses in a sensitivity scenario. The branch and root temperature inputs, limits of the tissue evidence, and reproducible example are in the [frost guide](FROST.md).

## Maintenance respiration in the hourly canopy

The organ-resolved canopy uses the following rates before scaling for any lost living tissue. The temperature multiplier is Q10 = 2.0 for the leaf, wood, root and fruit rates.

| Organ | Reference rate in this canopy | Quantity and temperature used |
|---|---|---|
| Leaf | 1.77 µmol CO₂ m⁻² s⁻¹ at 25 °C | Leaf-area rate from gas exchange at the individual leaf temperature, scaled by functional area. Separate mass-based maintenance is zero to avoid double counting. The registered reference value is a transfer from another citrus experiment. |
| Trunk and shoots | 0.00005 h⁻¹ at 20 °C | Applied to structural carbon (g C). All shoot ages use the same coefficient. |
| Root | 0.00010 h⁻¹ at 20 °C | Applied to root structural carbon (g C). Wood and root respiratory temperature uses canopy air forcing. |
| Fruit | 0.00030 h⁻¹ at 293 K (19.85 °C) | Applied to whole-fruit dry mass. The organ-coupled canopy uses its mean core temperature and converts the resulting dry-mass flux to carbon with the fruit carbon fraction of 0.4. |
| Developing floral bud and flower | 0.030960 g C of nongrowth respiration over completed floral development | Each flower pays in increments during stage progression. Construction respiration adds 0.014712 g C per flower. This floral budget does not use a separate hourly Q10 maintenance coefficient. |

Wood and root rates in this table are the active hourly functional settings. The compact lower-level tree API has separate daily dry-mass-based registry entries. The leaf-area rate and the three mass-based rates have different denominators. The fruit study adjusted sugar transport capacity and timing while retaining respiratory parameters. [Functional configuration](../config/functional.toml) · [Leaf biochemistry](../src/tree/leaf_exchange.jl) · [Floral budget](../config/simulation.toml)

The [respiration temperature evidence review](../reproduction/evidence/respiration_temperature.md) documents the implemented equations, woody-organ age evidence and shoot 114 at the March run boundary.

## Structural carbon and organ dimensions

The active shoot geometry uses the paid stem carbon, the existing elongation ceiling and a radius rule that preserves its volume proxy. Leaf expansion has a thermal and carbohydrate budget and a maximum area. The integrated recorder stores each organ's starting and ending structural carbon and the realized hourly structural increment. [Shoot geometry](../src/simulation/architecture.jl) · [Organ development](../src/simulation/organ_development.jl) · [Hourly data](RESULTS.md)

An earlier optional adapter named `CarbonGeometry` is preserved in the [historical source archive](../reproduction/simulations/historical/model_sources.zip) under `baseline/src/components/FunctionalPlant/CarbonGeometry.jl`. It relates paid carbon to leaf area using structural leaf mass per area or a measured carbon-to-area reference. For stems it uses structural dry density, carbon fraction and an explicit partition between elongation and thickening. Its accounting checks operate between states with the same organs. A useful prospective test is to compare predicted increments with measured leaf area, shoot length and radius by age and flush. Extending this mapping to control growth requires independent organ measurements and a consistent leaf-capacity basis.
