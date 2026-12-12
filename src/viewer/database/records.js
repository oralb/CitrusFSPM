"use strict";

// Only fixed field names and table names enter SQL. User selections bind as values.
const ViewerRecords = (() => {
  const fields = {
    fruit: [
      ["albedo_strain_pct_48h","Albedo strain · 48 h","%"],
      ["flavedo_strain_pct_48h","Flavedo strain · 48 h","%"],
      ["fresh_mass_g","Fresh mass","g"],["dry_mass_g","Dry mass","g"],["water_g","Water mass","g"],
      ["radius_mm","Radius","mm"],["rind_C","Mean peel temperature","°C"],["core_C","Core temperature","°C"],
      ["fruit_turgor_mpa","Fruit turgor","MPa"],["fruit_turgor_end_mpa","End turgor","MPa"],
      ["net_sugar_c_g","Net sugar import","g C per hour"],["xylem_water_g","Xylem water inflow","g per hour"],
      ["surface_water_loss_g","Surface water loss","g per hour"],
      ["maintenance_c_g","Maintenance respiration","g C per hour"],
      ["growth_respiration_c_g","Growth respiration","g C per hour"]
    ],
    leaf: [
      ["net_assimilation_umol_m2_s","Net assimilation","µmol CO₂ m⁻² s⁻¹"],
      ["leaf_temperature_C","Leaf temperature","°C"],["gs_mol_m2_s","Stomatal conductance","mol m⁻² s⁻¹"],
      ["wue_umol_co2_mol_water","Water-use efficiency","µmol CO₂ mol⁻¹ H₂O"],
      ["absorbed_ppfd_umol_m2_s","Absorbed PPFD","µmol m⁻² s⁻¹"],
      ["water_potential_mpa","Leaf water potential","MPa"]
    ],
    tree: [
      ["total_c_g","Tree carbon","g C"],["gross_assimilation_c_g","Gross assimilation","g C per hour"],
      ["respiration_c_g","Respiration","g C per hour"],["soil_psi_mpa","Root-zone potential","MPa"],
      ["temperature_C","Air temperature","°C"],["leaf_transpiration_g","Leaf transpiration","g per hour"]
    ],
    stem: [
      ["sugar_c_g","Soluble sugar","g C"],["starch_c_g","Starch","g C"],
      ["structural_c_g","Structural carbon","g C"],["water_potential_mpa","Water potential","MPa"]
    ],
    flower: [
      ["flower_dry_mass_g","Flower dry mass","g"],["retained_c_g","Retained carbon","g C"],
      ["ovary_retained_c_g","Ovary carbon","g C"],["bbch","BBCH stage","code"]
    ],
    frost: [
      ["death_probability","Death probability","fraction"],["temperature_C","Tissue temperature","°C"],
      ["cold_hours","Exposure","h"],["prior_cool_hours_500","Preceding cool hours","h"],
      ["living_fraction","Living fraction","fraction"]
    ],
    light: [["horizontal_ppfd","Horizontal PPFD","µmol m⁻² s⁻¹"]]
  };

  function definition(kind,table,key,where,group) {
    return fields[group].map(([field,name,unit])=>({kind,table,key,where,field,name,unit}));
  }
  const tree = definition("tree","clock_hourly",null,"","tree");
  const light = definition("tree","forcing",null,"","light")[0];
  const frostKinds = ["leaf","root","bud","shoot"];
  const frost = kind => definition(kind,"organ_frost_hourly","organ_id","kind='"+kind+"'","frost");
  const populated = (s,table) => s.records[table]?.row_count > 0;

  async function prepare(s) {
    const has = table => populated(s,table);
    const choices = new Map(), cache = new Map(), frames = new Map();
    const replay = s.meta.run_kind === "frost exposure replay";
    const frostGroups = has("organ_frost_hourly") ? await s.query(
      "SELECT kind, count(death_probability) assessed, count(temperature_C) with_temp FROM organ_frost_hourly GROUP BY kind") : [];
    const exposure = replay || frostGroups.some(r=>r.assessed>0);
    if (has("fruit_exchange_hourly")) {
      const available = definition("fruit","fruit_hourly","fruit_id","","fruit").filter(m=>{
        if (["fresh_mass_g","dry_mass_g","water_g"].includes(m.field)) return true;
        if (["xylem_water_g","surface_water_loss_g"].includes(m.field)) return has("fruit_water_hourly");
        return has("canopy_rind_hourly");
      });
      choices.set("fruit",available);
    }
    if (has("leaf_hourly")) {
      choices.set("leaf",definition("leaf","leaf_hourly","leaf_id","","leaf")
        .filter(m=>has("leaf_temperature_hourly") || m.field!=="leaf_temperature_C"));
    }
    if (has("organ_hourly")) {
      for (const kind of ["stem","root"]) {
        const test=await s.query("SELECT 1 FROM organ_hourly WHERE kind=? LIMIT 1",[kind]);
        if(test.length) choices.set(kind,definition(kind,"organ_hourly","organ_id","kind='"+kind+"'","stem"));
      }
    }
    for(const kind of frostKinds) {
      if(!frostGroups.some(r=>r.kind===kind))continue;
      const base=choices.get(kind)||[], winter=frost(kind);
      const group=frostGroups.find(row=>row.kind===kind);
      if(!group.assessed)winter.unshift(...winter.splice(group.with_temp?1:2,1));
      choices.set(kind, exposure ? winter.concat(base) : base.concat(winter));
    }
    if(has("flower_hourly")) choices.set("flower",definition("flower","flower_hourly","flower_id","","flower"));
    if(has("clock_hourly")) choices.set("tree",tree);

    const layers=[["natural","Structure"]];
    if(has("leaf_temperature_hourly")||has("canopy_rind_hourly")) layers.push(["temp","Tissue temperature"]);
    if(choices.has("leaf")&&!replay)layers.push(["light","Leaf PPFD"]);
    if(choices.has("stem"))layers.push(["carbon","Stored stem carbon"]);
    if(choices.has("fruit"))layers.push(["cross","Albedo · 48 h"]);
    if(frostGroups.length)layers.push(["frost","Frost vitality"]);
    // Irrigation is an optional native forcing column in schema 1.
    const hasWater = (await s.query("PRAGMA table_info(forcing)")).some(c=>c.name==="irrigation_mm");
    const [rain] = hasWater && has("forcing") ? await s.query("SELECT sum(irrigation_mm) mm FROM forcing") : [];
    const [cross] = choices.has("fruit") ? await s.query(
      "SELECT fruit_id id,hour_id hour FROM fruit_exchange_hourly WHERE albedo_first_crack_48h=1 ORDER BY hour_id,fruit_id LIMIT 1") : [];
    const [injury] = exposure ? await s.query(
      "SELECT kind,organ_id id,hour_id hour FROM organ_frost_hourly WHERE death_probability IS NOT NULL ORDER BY vitality='dead' DESC,hour_id,organ_id LIMIT 1") : [];
    const kind=choices.has("fruit")?"fruit":(injury?.kind && choices.has(injury.kind)?injury.kind:choices.keys().next().value);
    const highlight=kind==="fruit"?cross:injury;
    const layer=kind==="fruit"?"cross":exposure?"frost":has("leaf_temperature_hourly")?"temp":"natural";
    Object.assign(s,{choices,layers,frames,cache,exposure,hasWater,irrigation:rain?.mm,
      initial:{kind,id:highlight?.id,hour:highlight?.hour||1,layer}});
    return s;
  }

  async function ids(s,kind){
    if(kind==="tree")return [];
    const cacheKey="ids/"+kind;
    if(!s.cache.has(cacheKey)){
      const parts=new Set();
      for(const m of s.choices.get(kind)){
        // Avoid expanding the temperature, frost and surface joins just to list IDs.
        if(m.table==="leaf_hourly")parts.add("SELECT organ_id id FROM organ_hourly WHERE kind='leaf'");
        else if(m.table==="fruit_hourly")parts.add("SELECT fruit_id id FROM fruit_exchange_hourly");
        else parts.add("SELECT "+m.key+" id FROM "+m.table+(m.where?" WHERE "+m.where:""));
      }
      const rows=await s.query("SELECT DISTINCT id FROM ("+[...parts].join(" UNION ALL ")+") WHERE id IS NOT NULL ORDER BY id");
      s.cache.set(cacheKey,rows.map(r=>r.id).filter(Number.isSafeInteger));
    }
    return s.cache.get(cacheKey);
  }

  function context(s,m){
    if (m.table==="organ_frost_hourly") return frost(m.kind)[m.field==="temperature_C"?2:1];
    if (m.kind==="fruit") return tree[3];
    if (m.kind==="leaf" && populated(s,"forcing")) return light;
    return tree[m.field==="gross_assimilation_c_g"?0:1];
  }

  function predicate(m,id){
    const filter=m.where?[m.where]:[];
    if(m.key)filter.push(m.key+"=?");
    return {filter,params:m.key?[id]:[]};
  }

  async function series(s,m,id,stride){
    const {filter,params}=predicate(m,id);
    filter.push(m.field+" IS NOT NULL");
    return s.query(`SELECT min(hour_id) h,avg(${m.field}) y,min(${m.field}) low,max(${m.field}) high,
      count(${m.field}) n FROM ${m.table} WHERE ${filter.join(" AND ")}
      GROUP BY CAST((hour_id-1)/? AS INTEGER) ORDER BY h`,[...params,stride]);
  }

  // At most three exact records accompany a plot, independent of its display bins.
  async function around(s,m,id,h){
    const {filter,params}=predicate(m,id);
    filter.push("hour_id BETWEEN ? AND ?");
    const selected = new Set(["hour_id",m.field]);
    if(m.key)selected.add(m.key);
    const provenance={
      fruit_hourly:"flower_id parent_id node_rank albedo_strain_pct_48h albedo_first_crack_48h albedo_cracked_48h fresh_mass_g radius_mm rind_C",
      leaf_hourly:"shoot_id node_rank leaf_temperature_C net_assimilation_umol_m2_s absorbed_ppfd_umol_m2_s",
      organ_frost_hourly:"kind temperature_C death_probability vitality assessment",
      flower_hourly:"shoot_id parent_id node_rank status fruit_id",organ_hourly:"kind shoot_id sugar_c_g starch_c_g"
    };
    for(const field of (provenance[m.table]||"").split(" ")) if(field)selected.add(field);
    return s.query(`SELECT ${[...selected].join(",")} FROM ${m.table} WHERE ${filter.join(" AND ")} ORDER BY hour_id`,
      [...params,h-1,h+1]);
  }

  async function geometry(s,t){
    if(!populated(s,"geometry_intervals"))return null;
    const [r]=await s.query("SELECT timestamp_kst stamp FROM geometry_intervals WHERE timestamp_kst<=? ORDER BY timestamp_kst DESC LIMIT 1",[t]);
    if(!r)return null;
    if(!s.frames.has(r.stamp)){
      const [record]=await s.query("SELECT frame_json FROM geometry_intervals WHERE timestamp_kst=?",[r.stamp]);
      if(s.frames.size>=2)s.frames.delete(s.frames.keys().next().value);
      s.frames.set(r.stamp,JSON.parse(record.frame_json));
    }
    return {stamp:r.stamp,frame:s.frames.get(r.stamp)};
  }

  async function snapshot(s,h){
    const time=await s.query(`SELECT h.*, c.temperature_C, c.gross_assimilation_c_g, c.soil_psi_mpa,
      c.fruit_count, c.organ_count, c.frost_enabled, f.horizontal_ppfd, ${s.hasWater?"f.irrigation_mm":"NULL"} AS irrigation_mm
      FROM hours h LEFT JOIN clock_hourly c USING(hour_id) LEFT JOIN forcing f USING(hour_id)
      WHERE h.hour_id BETWEEN ? AND ? ORDER BY h.hour_id`,[h-1,h+1]);
    const clock=time.find(r=>r.hour_id===h);
    if(!clock)throw Error("Missing accepted interval h"+h);
    const geo=await geometry(s,clock.interval_start_kst);
    const fruit=populated(s,"fruit_exchange_hourly")?await s.query(`SELECT e.hour_id,e.fruit_id,e.x_m,e.y_m,e.z_m,
      r.radius_mm,e.fresh_mass_g,r.rind_C,r.albedo_strain_pct_48h,e.albedo_first_crack_48h,e.albedo_cracked_48h,
      r.fruit_turgor_end_mpa,e.flower_id,e.parent_id,e.node_rank,e.water_g,e.dry_mass_g,o.shoot_id
      FROM fruit_exchange_hourly e LEFT JOIN canopy_rind_hourly r USING(hour_id,fruit_id)
      LEFT JOIN organ_hourly o ON o.hour_id=e.hour_id AND o.kind='stem' AND o.organ_id=e.parent_id
      WHERE e.hour_id=? ORDER BY e.fruit_id`,[h]):[];
    const leaves=geo?await s.query(`SELECT o.hour_id,o.organ_id,l.leaf_temperature_C,o.net_assimilation_umol_m2_s,
      o.absorbed_ppfd_umol_m2_s,o.water_potential_mpa,f.death_probability,f.vitality,f.assessment
      FROM organ_hourly o LEFT JOIN leaf_temperature_hourly l ON l.hour_id=o.hour_id AND l.leaf_id=o.organ_id
      LEFT JOIN organ_frost_hourly f ON f.hour_id=o.hour_id AND f.kind='leaf' AND f.organ_id=o.organ_id
      WHERE o.kind='leaf' AND o.hour_id=?`,[h]):[];
    const shoots=geo?await s.query(`SELECT o.organ_id,o.shoot_id,o.structural_c_g,o.sugar_c_g,o.starch_c_g,f.vitality,f.assessment
      FROM organ_hourly o LEFT JOIN organ_frost_hourly f ON f.hour_id=o.hour_id AND f.kind='shoot' AND f.organ_id=o.organ_id
      WHERE o.kind='stem' AND o.hour_id=?`,[h]):[];
    const [frost]=await s.query(`SELECT count(*) n,sum(vitality='dead') dead,
      sum(assessment='missing_tissue_temperature') unavailable FROM organ_frost_hourly WHERE hour_id=?`,[h]);
    return {time,clock,geo,fruits:fruit.map(Object.values),leaves:leaves.map(Object.values),shoots:shoots.map(Object.values),frost};
  }

  // With paired simulations the two domains are combined before colour mapping.
  async function domain(s,layer){
    const sql={
      temp:"SELECT min(leaf_temperature_C) lo,max(leaf_temperature_C) hi FROM leaf_temperature_hourly UNION ALL SELECT min(rind_C),max(rind_C) FROM canopy_rind_hourly",
      light:"SELECT min(absorbed_ppfd_umol_m2_s) lo,max(absorbed_ppfd_umol_m2_s) hi FROM organ_hourly WHERE kind='leaf'",
      carbon:"SELECT min(sugar_c_g+starch_c_g) lo,max(sugar_c_g+starch_c_g) hi FROM organ_hourly WHERE kind='stem'"
    }[layer];
    if(!sql)return [];
    if(!s.cache.has(layer))s.cache.set(layer,(await s.query(sql)).flatMap(r=>[r.lo,r.hi]).filter(Number.isFinite));
    return s.cache.get(layer);
  }
  return {prepare,ids,context,series,around,snapshot,domain,populated};
})();
