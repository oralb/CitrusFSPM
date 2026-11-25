# Parameter evidence register

Every active model parameter is retrieved by ID from `config/parameters.toml`.

|ID|Value|Unit|Evidence|Source and locator|Interpretation|
|---|---:|---|---|---|---|
|leaf_length|0.09544|m|unshiu|R4: Results leaf phenotype; Table 3; Fig 1B|Table 3 transverse/longitudinal labels conflict with prose and ratio; follow prose. Original ± type unresolved.|
|leaf_width|0.0425|m|unshiu|R4: Results leaf phenotype; Table 3; Fig 1B|Axis conflict preserved; no covariance or SD assumed.|
|leaf_sla|0.0081|m2/gDM|unshiu|R9: Table 1 footnote, p55|Whole-tree postharvest foliage relation, r2=.99; leaf-age dependence not measured in this model.|
|fruit_aspect|0.7674903722721438|1|unshiu|R4: Table 1 WT 2022|Late-stage H/D; using this aspect at all stages is an additional modelling assumption.|
|reference_fruit_fw|98.94|gFW|unshiu|R4: Table 1 WT 2022|Harvest benchmark; not a forced target.|
|reference_fruit_D|0.06232|m|unshiu|R4: Table 1 WT 2022||
|reference_fruit_H|0.04783|m|unshiu|R4: Table 1 WT 2022||
|reference_peel_thickness|0.00265|m|unshiu|R4: Table 1 WT 2022|Shell thickness is a geometric benchmark, not a tissue mass fraction.|
|initial_tree_lai|2.0|m2/m2|unshiu|R5: Table 1, greenhouse eight-year example|Initial constraint scenario; not an annual reset or a field-wide constant.|
|ground_area|6.9|m2/tree|unshiu|R5: Table 1, 3.0 x 2.3 m spacing|A greenhouse initialization case, distinct from the Jeju field phenology source.|
|initial_tree_height|2.7|m|unshiu|R5: Table 1, eight-year example||
|light_extinction|1.72|1|unshiu|R5: Table 1, greenhouse example|Effective canopy coefficient. Layered Beer approximation; not a ray-traced coefficient for every shape.|
|budburst_tb|7.6|degC|unshiu|R23: Section 3.3|Pair with GDD 109; accumulation origin unresolved.|
|budburst_gdd|109.0|degC day|unshiu|R23: Section 3.3|Threshold, not an internode elongation parameter.|
|bloom_tb|6.9|degC|unshiu|R23: Section 3.3|Pair with GDD 310.8; accumulation origin unresolved.|
|bloom_gdd|310.8|degC day|unshiu|R23: Section 3.3|Approximately 50 percent bloom / BBCH65.|
|fruit_end_tb|5.0|degC|unshiu|R23: Section 3.3|Benchmark only; not harvest.|
|fruit_end_gdd|2534.6|degC day|unshiu|R23: Section 3.3|Benchmark only; not forced fruit volume.|
|fruit_e_a_early|0.001|plot unit|unshiu|R9: Fig 1A, p50|Fit 1 only. Light/dark curve assignment not resolved; operational selection is H.|
|fruit_e_b_early|0.16|1/degC|unshiu|R9: Fig 1A, p50|Rate y=a exp(bT), ordinate in 1e-6 m3 m-3 s-1.|
|fruit_e_a_late|0.0028|plot unit|unshiu|R9: Fig 1B, p50|Fit 1 only; no independent VPD response in this empirical equation.|
|fruit_e_b_late|0.1|1/degC|unshiu|R9: Fig 1B, p50|Ordinate in 1e-6 m3 m-3 s-1.|
|fruit_r_slope_early|0.037|mmolCO2/m3/s/degC|unshiu|R9: Fig 2A, p50|Fruit-volume-normalized TOTAL dark CO2 efflux.|
|fruit_r_intercept_early|-0.29|mmolCO2/m3/s|unshiu|R9: Fig 2A, p50|Negative extrapolated values are clipped at zero, explicitly recorded.|
|fruit_r_slope_late|0.0096|mmolCO2/m3/s/degC|unshiu|R9: Fig 2B, p50|Total respiration, including growth-related costs: do not apply another fruit yield penalty.|
|fruit_r_intercept_late|0.022|mmolCO2/m3/s|unshiu|R9: Fig 2B, p50|Valid in reported 90–120 DAFB regime.|
|fruit_stage_switch|90.0|day after bloom|unshiu|R9: Fig 1–2, p50|Use early <90 and late >=90; endpoint convention stated.|
|fruit_empirical_min_age|30.0|day after bloom|unshiu|R9: Fig 1–2 captions|Earlier ages are extrapolations.|
|fruit_empirical_max_age|120.0|day after bloom|unshiu|R9: Fig 1–2 captions|Later ages are extrapolations.|
|benchmark_fruit_water_loss_fraction|0.19|1|unshiu|R8: Abstract, 71 DAFB, day/night 28/23 C|Condition-specific validation target, not a transpiration coefficient.|
|benchmark_fruit_resp_loss_fraction|0.39|1|unshiu|R8: Abstract, 71 DAFB, day/night 28/23 C|Condition-specific carbon output fraction, not growth respiration coefficient.|
|benchmark_fruit_overall_yield|0.62|1|unshiu|R9: Table 2, 30–120 DAFB|Includes all respiration; do not use as a biochemical construction efficiency.|
|vcmax25|43.21|umol/m2/s|other_citrus|R28: Table 4 average; Table 2|Fitted values in source-labeled C. tachibana / C. reticulata rootstock, not C. unshiu.|
|jmax25|75.56|umol/m2/s|other_citrus|R28: Table 4 average; Table 2|Fitted values in source-labeled C. tachibana / C. reticulata rootstock, not C. unshiu.|
|rd25|1.77|umol/m2/s|other_citrus|R28: Table 4 average; Table 2|Fitted values in source-labeled C. tachibana / C. reticulata rootstock, not C. unshiu.|
|lambda_water|1787.1|molH2O/molCO2|other_citrus|R28: Section 3.1; Table 3 median|Co-limited dataset. Used in numerical A-E/lambda optimization, not a fitted citrus-unshiu value.|
|alpha_electron|0.24|1|general|R28: Table 2 / Section 2.3.3|Preset quantum yield; not a measured citrus coefficient.|
|vc_ea|58550.0|J/mol|general|R28: Table 2 / Section 2.3.3|Generic coefficient adopted by the citrus study.|
|j_ea|29680.0|J/mol|general|R28: Table 2 / Section 2.3.3|Generic coefficient.|
|vc_entropy|629.26|J/mol/K|general|R28: Table 2 / Section 2.3.3|Generic coefficient.|
|j_entropy|631.88|J/mol/K|general|R28: Table 2 / Section 2.3.3|Generic coefficient.|
|deactivation_energy|200000.0|J/mol|general|R28: Table 2 / Section 2.3.3|Generic coefficient.|
|stomata_min|0.01|mol/m2/s|general|R28: Table 2 / Section 2.3.3|Numerical minimum from Section 2.3.3, not measured cuticular conductance.|
|kc25|404.9|umol/mol|assumed|H01: implementation hypothesis, not a published coefficient|Generic FvCB implementation assumption; fit against citrus A/Ci before application.|
|ko25|278.4|mmol/mol|assumed|H01: implementation hypothesis, not a published coefficient|Generic FvCB implementation assumption.|
|gamma25|42.75|umol/mol|assumed|H01: implementation hypothesis, not a published coefficient|Generic FvCB implementation assumption.|
|kc_ea|79430.0|J/mol|assumed|H01: implementation hypothesis, not a published coefficient|Generic kinetic temperature response; not extracted as a citrus measurement.|
|ko_ea|36380.0|J/mol|assumed|H01: implementation hypothesis, not a published coefficient|Generic kinetic temperature response.|
|gamma_ea|37830.0|J/mol|assumed|H01: implementation hypothesis, not a published coefficient|Generic kinetic temperature response.|
|rd_q10|2.0|1|assumed|H01: implementation hypothesis, not a published coefficient|Respiration temperature response provisional.|
|stomata_max|0.6|mol/m2/s|assumed|H01: implementation hypothesis, not a published coefficient|Search upper bound and hydraulic closure cap.|
|psi_close|-2.5|MPa|assumed|H01: implementation hypothesis, not a published coefficient|Leaf hydraulic response full-closure point; uncalibrated.|
|psi_open|-0.4|MPa|assumed|H01: implementation hypothesis, not a published coefficient|Leaf hydraulic response no-limitation point; uncalibrated.|
|leaf_maturation_days|35.0|day|assumed|H01: implementation hypothesis, not a published coefficient|Young-leaf source capacity ramp.|
|leaf_lifespan_days|730.0|day|assumed|H01: implementation hypothesis, not a published coefficient|Age-driven evergreen leaf abscission; no annual foliage reset.|
|leaf_shape_area_factor|0.7853981633974483|1|assumed|H01: implementation hypothesis, not a published coefficient|Elliptic outline assumption. L/W alone cannot establish true shape.|
|wood_density|600000.0|gDM/m3|assumed|H01: implementation hypothesis, not a published coefficient|No directly extracted citrus wood density; provisional .60 g/cm3.|
|carbon_fraction|0.45|gC/gDM|assumed|H01: implementation hypothesis, not a published coefficient|Provisional structural carbon fraction; not a citrus measurement.|
|sugar_carbon_fraction|0.4210630257685954|gC/g sugar|assumed|H01: implementation hypothesis, not a published coefficient|Sucrose chemical-composition conversion; soluble pool uses sucrose-equivalent DM.|
|vegetative_yield|0.75|g structural C/g substrate C|assumed|H01: implementation hypothesis, not a published coefficient|Provisional growth efficiency; accounting idea from Poplar.jl, value NOT validated for citrus.|
|wood_maintenance|4e-05|gC/gDM/day|assumed|H01: implementation hypothesis, not a published coefficient|Nonleaf maintenance; explicit hypothesis.|
|root_maintenance|0.0002|gC/gDM/day|assumed|H01: implementation hypothesis, not a published coefficient|Explicit hypothesis.|
|maintenance_q10|2.0|1|assumed|H01: implementation hypothesis, not a published coefficient|Nonleaf respiration response provisional.|
|maintenance_ref_temp|20.0|degC|assumed|H01: implementation hypothesis, not a published coefficient|Reference temperature for assumed rates.|
|root_initial_dm|1800.0|gDM|assumed|H01: implementation hypothesis, not a published coefficient|Initial root pool, not reconstructed from a measured tree.|
|root_relative_demand|0.0005|1/day|assumed|H01: implementation hypothesis, not a published coefficient|Root growth demand.|
|nsc_initial|350.0|gC|assumed|H01: implementation hypothesis, not a published coefficient|Initial finite common NSC pool; no observed initial storage available.|
|phloem_c_max|0.1|gC/g water|assumed|H01: implementation hypothesis, not a published coefficient|Saturating concentration proxy, not an explicit spatial phloem model.|
|nsc_half|100.0|gC|assumed|H01: implementation hypothesis, not a published coefficient|NSC-to-phloem concentration half point.|
|feedback_half|800.0|gC|assumed|H01: implementation hypothesis, not a published coefficient|NSC accumulation feedback on assimilation.|
|root_k|0.5|gH2O/s/MPa|assumed|H01: implementation hypothesis, not a published coefficient|Whole-root conductance; replace with rootstock-specific observations.|
|wood_specific_k|10000.0|gH2O m-1 s-1 MPa-1|assumed|H01: implementation hypothesis, not a published coefficient|K=k A/L; this is NOT outside-radius-to-the-fourth.|
|sapwood_fraction|0.4|1|assumed|H01: implementation hypothesis, not a published coefficient|Conducting area fraction.|
|fruit_kx|3e-05|gH2O/s/MPa|assumed|H01: implementation hypothesis, not a published coefficient|At reference volume; stage/geometry scaling is a hypothesis.|
|fruit_kp|1e-05|gH2O/s/MPa|assumed|H01: implementation hypothesis, not a published coefficient|Effective phloem-water boundary conductance.|
|fruit_k_internal|6e-05|gH2O/s/MPa|assumed|H01: implementation hypothesis, not a published coefficient|Effective peel-to-pulp conductance.|
|fruit_carbon_loading|2e-06|g water/s|assumed|H01: implementation hypothesis, not a published coefficient|Concentration-driven effective loading; no citrus transport Km/Vmax claimed.|
|fruit_carbon_internal|0.0002|g water/s|assumed|H01: implementation hypothesis, not a published coefficient|Effective carbon conductance peel to pulp.|
|fruit_reference_volume|2e-06|m3|assumed|H01: implementation hypothesis, not a published coefficient|Conductance normalization volume.|
|fruit_transport_exponent|0.6666666666666666|1|assumed|H01: implementation hypothesis, not a published coefficient|Surface-area-like scaling assumption.|
|fruit_other_osmotic|0.12|MPa|assumed|H01: implementation hypothesis, not a published coefficient|Unmodelled acids/ions baseline; sugar alone is not total osmolality.|
|fruit_bulk_modulus|8.0|MPa|assumed|H01: implementation hypothesis, not a published coefficient|Elastic compartment pressure.|
|fruit_yield_pressure|0.12|MPa|assumed|H01: implementation hypothesis, not a published coefficient|Lockhart threshold, not a fitted citrus coefficient.|
|fruit_wall_phi|2e-06|1/MPa/s|assumed|H01: implementation hypothesis, not a published coefficient|Wall extensibility; sensitivity analysis required.|
|fruit_structuralization|0.08|1/day|assumed|H01: implementation hypothesis, not a published coefficient|Soluble-to-structural carbon conversion; total C conserved.|
|fruit_photosynthesis_amax|0.0|umol/m2/s|assumed|H01: implementation hypothesis, not a published coefficient|Default zero until a quantitative fruit-specific curve is extracted. Can be enabled explicitly; not leaf photosynthesis reused.|
|fruit_photosynthesis_half|100.0|umol/m2/s|assumed|H01: implementation hypothesis, not a published coefficient|Inactive when fruit gross Amax is zero.|
|fruit_photo_age_scale|120.0|day|assumed|H01: implementation hypothesis, not a published coefficient|Inactive developmental attenuation.|
|fruit_initial_fw|2.0|gFW|assumed|H01: implementation hypothesis, not a published coefficient|Initial surviving fruit at set age; not a measured 30-DAFB observation.|
|fruit_initial_water_fraction|0.9|g/gFW|assumed|H01: implementation hypothesis, not a published coefficient|Initial composition assumption.|
|fruit_initial_soluble_c_fraction|0.35|g soluble C/g total C|assumed|H01: implementation hypothesis, not a published coefficient|Initial carbon partition.|
|fruit_peel_fraction|0.28|1|assumed|H01: implementation hypothesis, not a published coefficient|Effective tissue split; not inferred from shell thickness.|
|fruit_initial_turgor|0.25|MPa|assumed|H01: implementation hypothesis, not a published coefficient|Initial pressure used to set irreversible reference volume.|
|dry_density|1500000.0|gDM/m3|assumed|H01: implementation hypothesis, not a published coefficient|Effective dry-solids density.|
|fruit_set_age|30.0|day after bloom|assumed|H01: implementation hypothesis, not a published coefficient|Start surviving-fruit dynamics after early drop. Earlier fruit/flower mass dynamics not resolved.|
|fruit_set_probability|0.08|1|assumed|H01: implementation hypothesis, not a published coefficient|Flower-to-surviving-fruit fraction.|
|harvest_doy|310.0|day of year|assumed|H01: implementation hypothesis, not a published coefficient|Prescribed management date, not a phenology prediction.|
|flower_potential_per_bud|8.0|flowers|assumed|H01: implementation hypothesis, not a published coefficient|Phenomenological reproductive capacity.|
|flower_cost_c|0.001|gC/flower|assumed|H01: implementation hypothesis, not a published coefficient|Flower construction is paid into a tracked reproductive pool.|
|induction_opt_temp|15.0|degC|assumed|H01: implementation hypothesis, not a published coefficient|Representative low-temperature treatment from R24, NOT an experimentally fitted optimum.|
|induction_width|10.0|degC|assumed|H01: implementation hypothesis, not a published coefficient|Triangle width; assumption.|
|induction_days|45.0|day|assumed|H01: implementation hypothesis, not a published coefficient|Scaling constant, not a validated dose threshold.|
|induction_initial|0.7|1|assumed|H01: implementation hypothesis, not a published coefficient|Missing previous-autumn history initialized explicitly.|
|load_induction_scale|2.0|kgFW/m2 leaf|assumed|H01: implementation hypothesis, not a published coefficient|Suppression scale; mechanism motivated by R25, coefficient uncalibrated.|
|summer_flush_doy|180.0|day of year|assumed|H01: implementation hypothesis, not a published coefficient|Opportunity date; not imposed guaranteed flushing.|
|autumn_flush_doy|240.0|day of year|assumed|H01: implementation hypothesis, not a published coefficient|Opportunity date; no dormant-poplar cycle copied.|
|flush_probability|0.4|1|assumed|H01: implementation hypothesis, not a published coefficient|Bud opportunity acceptance before load/NSC constraint.|
|shoot_base_temp|8.0|degC|assumed|H01: implementation hypothesis, not a published coefficient|Not borrowed from R23 budburst base temperature.|
|shoot_nodes|5.0|nodes/GU|assumed|H01: implementation hypothesis, not a published coefficient|Potential node count.|
|node_interval_gdd|35.0|degC day|assumed|H01: implementation hypothesis, not a published coefficient|Potential node initiation interval.|
|shoot_window_gdd|400.0|degC day|assumed|H01: implementation hypothesis, not a published coefficient|No unbounded post-window catch-up growth.|
|leaf_expansion_gdd|150.0|degC day|assumed|H01: implementation hypothesis, not a published coefficient|Potential area development.|
|internode_expansion_gdd|110.0|degC day|assumed|H01: implementation hypothesis, not a published coefficient|Potential elongation development.|
|internode_target|0.03|m|assumed|H01: implementation hypothesis, not a published coefficient|Potential internode length.|
|internode_birth_length|0.002|m|assumed|H01: implementation hypothesis, not a published coefficient|Paid seed geometry.|
|internode_birth_radius|0.0008|m|assumed|H01: implementation hypothesis, not a published coefficient|Paid seed geometry.|
|leaf_birth_dm|0.002|gDM/leaf|assumed|H01: implementation hypothesis, not a published coefficient|Paid seed lamina biomass.|
|radial_relative_demand|0.0007|1/day|assumed|H01: implementation hypothesis, not a published coefficient|Potential woody radial DM demand, constrained by water and carbon.|
|branch_angle|45.0|degree|assumed|H01: implementation hypothesis, not a published coefficient|Fixed angle assumption, not observed citrus distribution.|
|phyllotaxis|137.5|degree|assumed|H01: implementation hypothesis, not a published coefficient|Illustrative organ placement; not asserted as citrus phyllotaxis.|
|initial_scaffolds|3.0|count|assumed|H01: implementation hypothesis, not a published coefficient|Three-scaffold schematic; fine topology assumed.|
|leaves_per_scaffold_cohort|8.0|cohorts|assumed|H01: implementation hypothesis, not a published coefficient|Representative leaf cohorts with explicit multiplicity, not one node per actual leaf.|
|initial_radius|0.025|m|assumed|H01: implementation hypothesis, not a published coefficient|Initial trunk radius.|
|initial_scaffold_radius|0.012|m|assumed|H01: implementation hypothesis, not a published coefficient|Initial scaffold radius.|
|initial_leaf_age|180.0|day|assumed|H01: implementation hypothesis, not a published coefficient|Evergreen initial cohort age.|
|initial_leaf_area_fraction|1.0|1|assumed|H01: implementation hypothesis, not a published coefficient|Initial area relative to geometry target.|
|cohort_new_count|12.0|axes/cohort|assumed|H01: implementation hypothesis, not a published coefficient|Parallel equivalent GU axes and leaves share this multiplicity. Count 1 gives individual new phytomers. This is an initialization/coarsening assumption.|
|bud_cohort_count|4.0|buds per scaffold|assumed|H01: implementation hypothesis, not a published coefficient|Virtual bud cohort for flush opportunities.|
|fruit_max_per_tree|50.0|fruit|assumed|H01: implementation hypothesis, not a published coefficient|Management cap in synthetic example.|
|e_curve_selection|1.0|index|assumed|H01: implementation hypothesis, not a published coefficient|Use fit 1 from Yano2013 Fig1 both light/dark; curve-label mapping unresolved. Not a reproduced day/night transpiration model.|
|gdd_origin_doy|1.0|day of year|assumed|H01: implementation hypothesis, not a published coefficient|January 1 operational convention; R23 origin unresolved.|
|fruit_age_extrapolation|1.0|boolean|assumed|H01: implementation hypothesis, not a published coefficient|Nearest regime outside 30–120 DAFB, flagged on every output row; reject by setting 0.|
|sunlight_projection|0.65|1|assumed|H01: implementation hypothesis, not a published coefficient|Diffuse/directional effective projection for layered light; not a measured leaf-angle distribution.|
|branch_maturity_days|120.0|day|assumed|H01: implementation hypothesis, not a published coefficient|Minimum age of a new terminal shoot before a later flush opportunity.|
|spring_reproductive_probability|0.85|1|assumed|H01: implementation hypothesis, not a published coefficient|Spring GU fate probability before induction weighting; not fitted to citrus bud counts.|
|leafless_reproductive_fraction|0.25|1|assumed|H01: implementation hypothesis, not a published coefficient|Conditional leafless reproductive fate fraction; not a citrus observation.|
|load_memory_days|60.0|day|assumed|H01: implementation hypothesis, not a published coefficient|Fruit-load duration memory time scale; R25 supports the mechanism, this coefficient is assumed.|
|gas_constant|8.314462618|J/mol/K|physical|SI: constant used in unit conversions|Molar mass precision is sufficient for model accounting; not a biological estimate.|
|carbon_molar_mass|12.0107|gC/mol|physical|SI: constant used in unit conversions|Molar mass precision is sufficient for model accounting; not a biological estimate.|
|water_molar_mass|18.01528|g/mol|physical|SI: constant used in unit conversions|Molar mass precision is sufficient for model accounting; not a biological estimate.|
|water_density|1000000.0|g/m3|physical|SI: constant used in unit conversions|Molar mass precision is sufficient for model accounting; not a biological estimate.|
|oxygen|210.0|mmol/mol|physical|SI: constant used in unit conversions|Molar mass precision is sufficient for model accounting; not a biological estimate.|
|gravity_mpa|0.00980665|MPa/m|physical|SI: constant used in unit conversions|Molar mass precision is sufficient for model accounting; not a biological estimate.|
|sucrose_c_per_mol|144.1284|gC/osmole|physical|SI: constant used in unit conversions|Molar mass precision is sufficient for model accounting; not a biological estimate.|

## Explicit AnnualCycle profile P057

The following registered values are consumed only by the named AnnualCycle profile. They do not replace the legacy730day lifespan or35day maturation records. Seasonal means are source observations used as deterministic cohort thresholds by user-approved assumption; SD remains metadata only.

|ID|Value|Unit|Evidence|Source and locator|Interpretation|
|---|---:|---|---|---|---|
|annual_leaf_abscission_spring_days|292.67|day|other_citrus|R30: PDF13 / printed13 / Table13 / spring flush / Sargodha / non-mined leaves|P057 user-approved cross-citrus transfer. Printed group mean is used as a deterministic cohort abscission threshold; this interpretation is a scenario assumption, not an observed individual-leaf death age. Leaf birth corresponds to sprouting. The daily scheduler removes at the first age >= this threshold. Does not replace legacy leaf_lifespan_days=730.|
|annual_leaf_abscission_summer_days|250.0|day|other_citrus|R30: PDF13 / printed13 / Table13 / summer flush / Sargodha / non-mined leaves|P057 user-approved cross-citrus transfer. Printed group mean is used as a deterministic cohort abscission threshold; this interpretation is a scenario assumption, not an observed individual-leaf death age. Leaf birth corresponds to sprouting. The daily scheduler removes at the first age >= this threshold. Does not replace legacy leaf_lifespan_days=730.|
|annual_leaf_abscission_autumn_days|201.67|day|other_citrus|R30: PDF13 / printed13 / Table13 / autumn flush / Sargodha / non-mined leaves|P057 user-approved cross-citrus transfer. Printed group mean is used as a deterministic cohort abscission threshold; this interpretation is a scenario assumption, not an observed individual-leaf death age. Leaf birth corresponds to sprouting. The daily scheduler removes at the first age >= this threshold. Does not replace legacy leaf_lifespan_days=730.|
|annual_leaf_senescence_window_days|30.0|day|assumed|H01: P057 user approval2026-11-14; explicit final30-day linear capacity-decline scenario|User-approved assumption, not a measured Nawaz2021 kinetic coefficient or fitted curve. Capacity declines linearly over the final30days. No new resorption fraction; ordinary reserve exchange remains and all remaining carbon exits as litter at abscission. Does not change legacy leaf_lifespan_days or leaf_maturation_days.|
