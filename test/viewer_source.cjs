// Optional integration checks, Node 22.13+ and Julia 1.12.7.
// node --test test/viewer_source.cjs  (or set VIEWER_HTML to a freshly built page)
"use strict";
const {test} = require("node:test");
const assert = require("node:assert/strict");
const {DatabaseSync} = require("node:sqlite");
const {execFileSync} = require("node:child_process");
const {createHash} = require("node:crypto");
const {mkdtempSync,readFileSync,rmSync} = require("node:fs");
const {tmpdir} = require("node:os");
const {join} = require("node:path");
const vm = require("node:vm");

const root = join(__dirname,"..");
const html = process.env.VIEWER_HTML ? readFileSync(process.env.VIEWER_HTML,"utf8") :
  execFileSync(process.env.CITRUS_JULIA || "julia", ["--startup-file=no","--project=.","-e",
    'include("src/results/database.jl"); print(CitrusResults.render_viewer())'],
    {cwd:root,encoding:"utf8",maxBuffer:8*1024*1024});
const source = readFileSync(join(root,"src/viewer/database/source.js"),"utf8");
const records = readFileSync(join(root,"src/viewer/database/records.js"),"utf8");
assert.ok(html.includes(source) && html.includes(records), "Rebuild the viewer before testing it.");
const viewer = vm.runInNewContext(records+"\nViewerRecords");
const assets = html.match(/<script id="sqliteAssets" type="application\/json">([^<]+)<\/script>/)[1];
const workerCode = Buffer.from(JSON.parse(assets)["worker.js"],"base64").toString();

// Shim browser transport only. The real bundled VFS, WASM engine and queries run here.
class Worker {
  constructor() {
    const ctx = {console,WebAssembly,TextDecoder,TextEncoder,atob,btoa,performance,setTimeout,clearTimeout,
      URL,location:{href:"file:///viewer.html"},importScripts(){throw Error("External request");},
      FileReaderSync:class {readAsArrayBuffer(blob){return blob.arrayBuffer();}},
      postMessage:data=>this.onmessage({data})};
    ctx.self=ctx;
    vm.runInNewContext(workerCode,ctx);
    this.ctx=ctx;
  }
  postMessage(data){setImmediate(()=>this.ctx?.onmessage({data}));}
  terminate(){this.ctx=null;}
}
const api = vm.runInNewContext(source+"\nViewerSource",{
  Worker,Blob,URL,atob,DOMException,document:{getElementById:()=>({textContent:assets})}
});

function fixture(t,change="") {
  const dir = mkdtempSync(join(tmpdir(),"citrus-viewer-"));
  t.after(()=>rmSync(dir,{recursive:true,force:true}));
  const path = join(dir,"data.sqlite"), db = new DatabaseSync(path);
  try {
    db.exec(`
      PRAGMA application_id=0x4353504D;
      PRAGMA user_version=1;
      CREATE TABLE run_info(key TEXT,value TEXT);
      INSERT INTO run_info VALUES ('hours','25'),('run_kind','canopy'),('branch_tree_sha256','${"a".repeat(64)}'),
        ('first_kst','2016-05-12T00:00:00'),('end_exclusive_kst','2016-05-13T01:00:00');
      CREATE TABLE catalog(name TEXT,row_count INTEGER);
      INSERT INTO catalog VALUES ('hours',25),('fruit_exchange_hourly',25),('forcing',25);
      CREATE TABLE hours AS WITH RECURSIVE h(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM h WHERE i<25)
        SELECT i AS hour_id,strftime('%Y-%m-%dT%H:%M:%S','2016-05-12',(i-1)||' hours') AS interval_start_kst,
          strftime('%Y-%m-%dT%H:%M:%S','2016-05-12',i||' hours') AS interval_end_kst FROM h;
      CREATE TABLE clock_hourly AS SELECT *,1 AS fruit_count,3 AS organ_count,0 AS frost_enabled,
        20 AS temperature_C,NULL AS gross_assimilation_c_g,NULL AS soil_psi_mpa FROM hours;
      CREATE TABLE forcing AS SELECT hour_id,100 AS horizontal_ppfd FROM hours;
      CREATE TABLE organ_frost_hourly(hour_id,kind,organ_id,temperature_C,death_probability,vitality,assessment);
      CREATE TABLE organ_hourly AS WITH organs(kind,organ_id,parent_id,shoot_id,node_rank) AS
        (VALUES ('stem',3,1,2,1),('leaf',5,3,2,1),('leaf',6,3,2,2))
        SELECT hour_id,organs.*,NULL AS net_assimilation_umol_m2_s,NULL AS absorbed_ppfd_umol_m2_s,
          NULL AS water_potential_mpa,NULL AS structural_c_g,NULL AS sugar_c_g,NULL AS starch_c_g
        FROM hours CROSS JOIN organs;
      CREATE TABLE fruit_exchange_hourly AS SELECT hour_id,8 AS fruit_id,7 AS flower_id,3 AS parent_id,
        1 AS node_rank,NULL AS strain,0 AS x_m,0 AS y_m,1 AS z_m,25 AS fresh_mass_g,20 AS water_g,
        5 AS dry_mass_g,NULL AS albedo_first_crack_48h,NULL AS albedo_cracked_48h FROM hours;
      CREATE TABLE flower_hourly AS SELECT *,2 AS shoot_id FROM fruit_exchange_hourly;
    ` + change);
  } finally { db.close(); }
  const bytes = readFileSync(path);
  const file = {name:"data.sqlite",size:bytes.length,slice:(i,j)=>({
    arrayBuffer:()=>Uint8Array.from(bytes.subarray(i,j)).buffer
  })};
  return {file,hash:createHash("sha256").update(bytes).digest("hex")};
}

test("frost replay without geometry or irrigation retains missing observations",async t=>{
  const s=await api.open(fixture(t,`
    UPDATE run_info SET value='frost exposure replay' WHERE key='run_kind';
    DELETE FROM clock_hourly;
    DELETE FROM organ_hourly;
    DELETE FROM flower_hourly;
    DELETE FROM fruit_exchange_hourly;
    UPDATE catalog SET row_count=0 WHERE name='fruit_exchange_hourly';
    INSERT INTO catalog VALUES ('organ_frost_hourly',1);
    INSERT INTO organ_frost_hourly VALUES (1,'leaf',5,-2,NULL,NULL,'unassessed');
  `).file);
  t.after(()=>s.close());
  await viewer.prepare(s);
  assert.equal(s.choices.get("leaf")[0].field,"temperature_C");
  const {clock,geo,frost}=await viewer.snapshot(s,1);
  assert.equal(clock.irrigation_mm,null);
  assert.equal(clock.frost_enabled,null);
  assert.equal(geo,null);
  assert.equal(frost.n,1);
});

test("snapshots keep fruit rows without temperatures and use the latest geometry at or before interval start",async t=>{
  const s=await api.open(fixture(t,`
    CREATE TABLE canopy_rind_hourly(hour_id,fruit_id,radius_mm,rind_C,albedo_strain_pct_48h,fruit_turgor_end_mpa);
    CREATE TABLE leaf_temperature_hourly(hour_id,leaf_id,leaf_temperature_C);
    CREATE TABLE geometry_intervals AS SELECT interval_start_kst AS timestamp_kst,
      '{"hour":'||hour_id||'}' AS frame_json FROM hours WHERE hour_id IN (1,3,5);
    INSERT INTO catalog VALUES ('geometry_intervals',3);
  `).file);
  t.after(()=>s.close());
  await viewer.prepare(s);
  for(const hour of [3,4]){
    const {geo,fruits}=await viewer.snapshot(s,hour);
    assert.equal(geo.frame.hour,3);
    assert.equal(fruits.length,1);
    const [h,id,,,,radius,mass,rind]=fruits[0];
    assert.deepEqual([h,id,radius,mass,rind],[hour,8,null,25,null]);
  }
});

test("paired SQLite workers retain NULL, stream SHA-256 and close independently", async t=>{
  const {file,hash} = fixture(t,"CREATE TABLE extra AS SELECT zeroblob(1048576);");
  const a=await api.open(file), b=await api.open(fixture(t,"UPDATE fruit_exchange_hourly SET strain=0;").file);
  t.after(()=>{a.close();b.close();});
  assert.equal(await api.validatePair(a,b),true);
  assert.equal(await a.hash(),hash);
  const sql = "SELECT strain FROM fruit_exchange_hourly WHERE hour_id=?";
  assert.equal((await a.query(sql,[25]))[0].strain,null);
  const pending = a.query(sql,[1]);
  a.close();
  await assert.rejects(pending,{name:"AbortError"});
  assert.equal((await b.query(sql,[25]))[0].strain,0);
});

test("pairing rejects mismatched identities and intervals across the day boundary",async t=>{
  const a=await api.open(fixture(t).file);
  t.after(()=>a.close());
  for(const [change,reason] of [
    ["DELETE FROM run_info WHERE key='branch_tree_sha256'",/parent tree/],
    ["UPDATE hours SET interval_start_kst='invalid' WHERE hour_id=25",/Clock/],
    ["UPDATE fruit_exchange_hourly SET flower_id=9 WHERE hour_id=25",/fruit lineage/],
    ["UPDATE organ_hourly SET node_rank=2 WHERE kind='leaf' AND hour_id=25",/leaf lineage/],
    ["UPDATE flower_hourly SET parent_id=4 WHERE hour_id=25",/flower lineage/],
    ["UPDATE organ_hourly SET parent_id=9 WHERE kind='stem' AND hour_id=25",/stem lineage/],
    ["INSERT INTO organ_hourly(hour_id,kind,organ_id) VALUES (25,'root',1)",/root coverage/],
    [`INSERT INTO catalog VALUES ('organ_frost_hourly',1);
      INSERT INTO organ_frost_hourly VALUES (25,'bud',11,NULL,NULL,NULL,NULL)`,/frost bud coverage/],
    ["UPDATE organ_hourly SET organ_id=5,node_rank=1 WHERE organ_id=6 AND hour_id=25",/Duplicate/]
  ]) {
    const b=await api.open(fixture(t,change).file);
    try {await assert.rejects(api.validatePair(b,a),reason);}
    finally {b.close();}
  }
});
