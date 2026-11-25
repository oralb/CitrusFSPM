"use strict";
const $ = id => document.getElementById(id);
const asset = JSON.parse($("sqliteAssets").textContent);
const bytes = key => Uint8Array.from(atob(asset[key]), c => c.charCodeAt(0));
const source = key => new TextDecoder().decode(bytes(key));
const entry=URL.createObjectURL(new Blob([source("worker.js")],{type:"text/javascript"}));
let worker, sequence=0, generation=0, renderVersion=0, tableVersion=0, plotVersion=0, records={}, meta={}, page=0, total=0;
let currentScene, currentLeaves=[], currentFruit=[], currentFrost=[], turn=0.4, pitch=0.14, drag, geometryCache={};
const pending=new Map(), pageSize=35;
function request(obj) {
  return new Promise((resolve,reject) => { const id=++sequence; pending.set(id,{resolve,reject}); worker.postMessage({...obj,id}); });
}
const query=(sql,params=[])=>request({op:"query",sql,params});
function setOptions(el, pairs) {
  el.replaceChildren(...pairs.map(([value,label])=>{const o=document.createElement("option"); o.value=value; o.textContent=label; return o;}));
}
const show = v => v==null ? "—" : typeof v==="number" && !Number.isInteger(v) ? Number(v.toPrecision(7)).toString() : String(v);
function errorMessage(err) { if (err.message==="File changed") return; $("status").className="error"; $("status").textContent=err.message; }
const watch=fn=>(...args)=>Promise.resolve(fn(...args)).catch(errorMessage);
function selectedHour() { return Number($("hour").value); }
const metrics=[
  ["Total tree carbon (g C)","clock_hourly","total_c_g"],["Gross carbon assimilation (g C per hour)","clock_hourly","gross_assimilation_c_g"],
  ["Leaf temperature (°C)","leaf_temperature_hourly","leaf_temperature_C","leaf_id"],
  ["Leaf net photosynthesis (µmol m⁻² s⁻¹)","organ_hourly","net_assimilation_umol_m2_s","organ_id","kind='leaf'"],
  ["Stomatal conductance (mol m⁻² s⁻¹)","organ_hourly","gs_mol_m2_s","organ_id","kind='leaf'"],
  ["Leaf water-use efficiency (µmol mol⁻¹)","organ_hourly","wue_umol_co2_mol_water","organ_id","kind='leaf'"],
  ["Fruit dry mass (g)","fruit_exchange_hourly","dry_mass_g","fruit_id"],["Fruit water mass (g)","fruit_exchange_hourly","water_g","fruit_id"],
  ["Fruit fresh mass (g)","fruit_exchange_hourly","fresh_mass_g","fruit_id"],["Mean peel temperature (°C)","canopy_rind_hourly","rind_C","fruit_id"],
  ["Net fruit sugar import (g C per hour)","canopy_rind_hourly","net_sugar_c_g","fruit_id"],
  ["Xylem water inflow (g per hour)","fruit_water_hourly","xylem_water_g","fruit_id"],["Fruit turgor (MPa)","canopy_rind_hourly","fruit_turgor_mpa","fruit_id"],
  ["Albedo strain, 48 h (%)","canopy_rind_hourly","albedo_strain_pct_48h","fruit_id"],["Flavedo strain, 48 h (%)","canopy_rind_hourly","flavedo_strain_pct_48h","fruit_id"],
  ["Leaf frost death probability","organ_frost_hourly","death_probability","organ_id","kind='leaf'"],
  ["Bud frost death probability","organ_frost_hourly","death_probability","organ_id","kind='bud'"],
  ["Preceding cool hours / 500","organ_frost_hourly","prior_cool_hours_500","organ_id","kind='leaf'"],
  ["Shoot frost death probability","organ_frost_hourly","death_probability","organ_id","kind='shoot'"],
  ["Root frost death probability","organ_frost_hourly","death_probability","organ_id","kind='root'"],
  ["Fruit surface water loss (g per hour)","fruit_water_hourly","surface_water_loss_g","fruit_id"],
  ["Fruit maintenance respiration (g C per hour)","canopy_rind_hourly","maintenance_c_g","fruit_id"],
  ["Fruit growth respiration (g C per hour)","canopy_rind_hourly","growth_respiration_c_g","fruit_id"],
  ["Root-zone water potential (MPa)","clock_hourly","soil_psi_mpa"]
];
async function openFile(file) {
  if (!file) return;
  const g=++generation;
  if (worker) worker.terminate();
  pending.forEach(p=>p.reject(Error("File changed"))); pending.clear();
  worker=new Worker(entry);
  worker.onmessage=({data:m})=>{const p=pending.get(m.id);if(!p)return; pending.delete(m.id); m.error?p.reject(Error(m.error)):p.resolve(m.value);};
  worker.onerror=e=>{if (g!==generation) return; pending.forEach(p=>p.reject(Error(e.message || "The database engine could not start."))); pending.clear();};
  $("workspace").hidden=true; $("status").className=""; $("status").textContent="Reading the database…";
  geometryCache={}; currentScene=null; page=0;
  await request({op:"open",file,wasm:bytes("wa-sqlite.wasm")});
  const [info, tables]=await Promise.all([query("SELECT * FROM run_info"),query("SELECT * FROM catalog ORDER BY name")]);
  if (g!==generation) return;
  meta=Object.fromEntries(info.map(r=>[r.key,r.value])); records=Object.fromEntries(tables.map(r=>[r.name,r]));
  total=Number(meta.hours);
  $("status").textContent=[file.name,meta.status,total+" hours",meta.light_backend_selected,
      meta.first_kst && (meta.first_kst+" to "+meta.end_exclusive_kst+" KST (end exclusive)")].filter(Boolean).join(" · ");
  $("workspace").hidden=false;
  setOptions($("tables"),tables.map(r=>[r.name,r.name+" ("+r.row_count.toLocaleString()+")"]));
  $("tables").value=meta.run_kind==="frost exposure replay" ? "organ_frost_hourly" : "clock_hourly";
  $("hour").max=$("hourNumber").max=Math.max(total,1); $("hour").value=$("hourNumber").value=1;
  const available=metrics.flatMap((m,i)=>records[m[1]]?.row_count?[[i,m[0]]]:[]);
  setOptions($("metric"),available);
  await updateMetric(); await changeHour(1);
}
async function updateMetric() {
  const chosen=$("metric").value, g=generation;
  const metric=chosen===""?null:metrics[Number(chosen)];
  $("idLabel").hidden=!metric?.[3];
  if (metric?.[3]) {
    const [,table,,id,filter]=metric;
    const ids=await query("SELECT DISTINCT "+id+" AS id FROM "+table+(filter?" WHERE "+filter:"")+" ORDER BY "+id);
    if (g!==generation || $("metric").value!==chosen) return;
    setOptions($("entity"),ids.map(r=>[r.id,r.id]));
  }
  await renderPlot();
}
function svgElement(name,attr,text) {
  const node=document.createElementNS("http://www.w3.org/2000/svg",name);
  for (const [k,v] of Object.entries(attr)) node.setAttribute(k,v);
  if (text!=null) node.textContent=text;
  return node;
}
async function renderPlot() {
  const token=++plotVersion, s=$("plot"); s.replaceChildren(); $("chartNote").textContent="";
  const choice=$("metric").value;
  if (choice==="") return;
  const [,table,col,id,filter]=metrics[Number(choice)];
  const conditions=[col+" IS NOT NULL"]; const params=[];
  if (id) { conditions.push(id+"=?"); params.push(Number($("entity").value)); }
  if (filter) conditions.push(filter);
  const stride=Math.max(1, Math.ceil(total/550));
  const points=await query("SELECT min(hour_id) h, avg("+col+") y, min("+col+") low, max("+col+") high FROM "+table+
    " WHERE "+conditions.join(" AND ")+" GROUP BY CAST((hour_id-1)/"+stride+" AS INTEGER) ORDER BY h",params);
  if(token!==plotVersion) return;
  if(!points.length){$("chartNote").textContent="No recorded value for this selection."; return;}
  const w=500,h=213,l=65,r=13,t=17,b=28; s.setAttribute("viewBox","0 0 "+w+" "+h);
  let ymin=Math.min(...points.map(p=>p.low)), ymax=Math.max(...points.map(p=>p.high));
  if(ymin===ymax){const pad=Math.max(.01,Math.abs(ymin)*.08);ymin-=pad;ymax+=pad;}
  const X=v=>l+(v-1)/Math.max(1,total-1)*(w-l-r),Y=v=>h-b-(v-ymin)/(ymax-ymin)*(h-b-t);
  for (let i=0;i<=3;i++){
    const v=ymin+(ymax-ymin)*i/3,y=Y(v);
    s.append(svgElement("line",{x1:l,x2:w-r,y1:y,y2:y,stroke:"#dce5dc"}),svgElement("text",{x:l-5,y:y+4,"text-anchor":"end"},Number(v.toPrecision(3))));
  }
  for(const n of new Set([1,total])) s.append(svgElement("text",{x:X(n),y:h-8,"text-anchor":n===1?"start":"end"},"h "+n));
  let d="",prev=null;
  for(const p of points){
    d+=(prev!=null && p.h-prev<=stride ? " L" : " M")+X(p.h)+" "+Y(p.y); prev=p.h;
    if(stride>1) s.append(svgElement("line",{x1:X(p.h),x2:X(p.h),y1:Y(p.low),y2:Y(p.high),stroke:"#9abab0"}));
    if(points.length===1) s.append(svgElement("circle",{cx:X(p.h),cy:Y(p.y),r:3,fill:"#226248"}));
  }
  s.append(svgElement("path",{d,fill:"none",stroke:"#226248","stroke-width":2}),
    svgElement("line",{id:"cursor",x1:X(selectedHour()),x2:X(selectedHour()),y1:t,y2:h-b,stroke:"#ac601e","stroke-dasharray":"3 3"}));
  $("chartNote").textContent=stride===1?"Hourly values. The dashed line marks the selected hour.":"Mean and range within "+stride+"-hour bins. The dashed line marks the selected hour.";
}
function setCanvas() {
  const canvas=$("tree"), ratio=Math.min(devicePixelRatio||1,2), w=canvas.clientWidth,h=canvas.clientHeight;
  canvas.width=w*ratio;canvas.height=h*ratio;const c=canvas.getContext("2d");c.scale(ratio,ratio); return {c,w,h};
}
function drawTree() {
  const {c,w,h}=setCanvas(), leaves=currentScene?.leaves||[], wood=currentScene?.wood||[];
  if(!leaves.length&&!wood.length){c.fillStyle="#526358";c.fillText("No canopy geometry in this run.",15,30);$("tempScale").textContent="";return;}
  const layer=$("layer").value;
  const frostLeaves=new Map(currentFrost.filter(r=>r.kind==="leaf").map(r=>[r.organ_id,r]));
  const frostShoots=new Map(currentFrost.filter(r=>r.kind==="shoot").map(r=>[r.shoot_id,r]));
  const vitality=r=>!r || r.assessment==="missing_tissue_temperature" ? "#a2aaa7" :
    ({dead:"#ac332c",support_lost:"#78548a",injured:"#d69534",no_confirmed_injury:"#40785d"}[r.vitality]||"#a2aaa7");
  const lookup=new Map(currentLeaves.map(a=>[a.leaf_id,a.leaf_temperature_C]));
  const temps=[...lookup.values(),...currentFruit.map(f=>f.rind_C)].filter(Number.isFinite);
  const lo=temps.length?Math.min(...temps):0,hi=temps.length?Math.max(...temps):0;
  const palette=[[100,66,148],[50,154,155],[236,199,93],[207,88,47]];
  function colour(v){if(v==null)return "#919d93"; const t=hi===lo?.5:Math.max(0,Math.min(1,(v-lo)/(hi-lo)));const k=Math.min(2,Math.floor(t*3)),f=t*3-k;return "rgb("+palette[k].map((a,i)=>Math.round(a+(palette[k+1][i]-a)*f)).join(",")+")";}
  $("tempScale").textContent=temps.length?lo.toFixed(2)+" to "+hi.toFixed(2)+" °C at selected hour":"No tissue temperatures recorded";
  $("ramp").hidden=layer!=="temperature";
  if(layer==="frost") $("tempScale").textContent="Green · no confirmed injury   Amber · injured   Red · dead   Purple · support lost   Grey · unavailable";
  if(layer==="cracking") $("tempScale").textContent="Fruit: red · cracked   Ochre · below threshold   Grey · unavailable";
  function project([a,b,z]){const x=a*Math.cos(turn)-b*Math.sin(turn),y=a*Math.sin(turn)+b*Math.cos(turn);return [x,z*Math.cos(pitch)-y*Math.sin(pitch),y*Math.cos(pitch)+z*Math.sin(pitch)];}
  const items=[...wood.map(a=>({kind:"wood",a,p:project(a.tip)})),...leaves.map(a=>({kind:"leaf",a,p:project(a.centre)})),...currentFruit.filter(f=>f.x_m!=null).map(a=>({kind:"fruit",a,p:project([a.x_m,a.y_m,a.z_m])}))];
  if(!items.length)return;
  const all=items.map(i=>i.p).concat(wood.map(a=>project(a.base)));
  const xl=Math.min(...all.map(p=>p[0])),xr=Math.max(...all.map(p=>p[0])),zb=Math.min(...all.map(p=>p[1])),zt=Math.max(...all.map(p=>p[1]));
  const scale=Math.min((w-32)/Math.max(.05,xr-xl),(h-30)/Math.max(.05,zt-zb)), X=p=>w/2+(p[0]-(xr+xl)/2)*scale,Y=p=>h/2-(p[1]-(zt+zb)/2)*scale;
  for(const {kind,a,p} of items.sort((u,v)=>u.p[2]-v.p[2])){
    if(kind==="wood"){const b=project(a.base);c.beginPath();c.moveTo(X(b),Y(b));c.lineTo(X(p),Y(p));c.lineWidth=Math.max(1,2*a.radius_m*scale);c.strokeStyle=layer==="frost"?vitality(frostShoots.get(a.shoot_id)):"#786c57";c.stroke();continue;}
    c.beginPath();
    if(kind==="fruit"){c.arc(X(p),Y(p),Math.max(2,a.radius_mm/1000*scale),0,2*Math.PI);c.fillStyle=layer==="cracking"?(a.albedo_crossed_48h==null?"#a2aaa7":a.albedo_crossed_48h?"#ac332c":"#d7aa55"):layer==="frost"?"#a2aaa7":colour(a.rind_C);c.fill();c.strokeStyle=a.albedo_crossed_48h?"#ac311a":"#603d17";c.lineWidth=1.3;c.stroke();}
    else {const size=Math.max(1,Math.sqrt(a.area_m2)*scale*.62);const d=project(a.major);c.ellipse(X(p),Y(p),size,Math.max(.8,size*.4),Math.atan2(-d[1],d[0]),0,Math.PI*2);c.fillStyle=layer==="frost"?vitality(frostLeaves.get(a.id)):layer==="cracking"?"#b8c6b9":colour(lookup.get(a.id));c.fill();}
  }
}
async function changeHour(value) {
  const ver=++renderVersion, h=Math.max(1,Math.min(total||1,Number(value)||1));
  $("hour").value=$("hourNumber").value=h;
  $("previous").disabled=h<=1;$("next").disabled=h>=total;
  const cursor=$("cursor");if(cursor){const x=65+(h-1)/Math.max(1,total-1)*422;cursor.setAttribute("x1",x);cursor.setAttribute("x2",x);}
  const result=await Promise.all([
    query("SELECT * FROM hours WHERE hour_id=?",[h]),
    query("SELECT timestamp_kst FROM geometry_intervals WHERE timestamp_kst<=(SELECT interval_start_kst FROM hours WHERE hour_id=?) ORDER BY timestamp_kst DESC LIMIT 1",[h]),
    query("SELECT leaf_id,leaf_temperature_C FROM leaf_temperature_hourly WHERE hour_id=?",[h]),
    query("SELECT e.fruit_id,e.x_m,e.y_m,e.z_m,r.radius_mm,r.rind_C,r.albedo_crossed_48h,e.albedo_first_crack_48h FROM fruit_exchange_hourly e JOIN canopy_rind_hourly r USING(hour_id,fruit_id) WHERE e.hour_id=?",[h]),
    query("SELECT f.kind,f.organ_id,f.assessment,f.vitality,o.shoot_id FROM organ_frost_hourly f LEFT JOIN organ_hourly o ON f.hour_id=o.hour_id AND f.organ_id=o.organ_id WHERE f.hour_id=?",[h]),
    query("SELECT organ_count,frost_enabled,fruit_count FROM clock_hourly WHERE hour_id=?",[h])]);
  if(ver!==renderVersion)return;
  const [[clock],[geometry],leaves,fruits,frost,[crop]]=result;
  if (geometry && geometryCache.stamp!==geometry.timestamp_kst) {
    const [frame]=await query("SELECT frame_json FROM geometry_intervals WHERE timestamp_kst=?",[geometry.timestamp_kst]);if(ver!==renderVersion)return;
    geometryCache={stamp:geometry.timestamp_kst,frame:JSON.parse(frame.frame_json)};
  }
  currentScene=geometry?geometryCache.frame:null;currentLeaves=leaves;currentFruit=fruits;currentFrost=frost;drawTree();
  $("time").textContent=clock?clock.interval_start_kst.replace("T"," ")+" KST":"No accepted intervals";
  const frostN=frost.length, num=pred=>frost.filter(pred).length;
  const kpis=[
    ["Organs",crop?.organ_count??"—"],["Attached fruit IDs",crop?.fruit_count??"—"],
    ["Cracked fruit · 48 h",fruits.length?fruits.filter(f=>f.albedo_crossed_48h).length+" / "+fruits.length:"No attached fruit"],
    ["First cracks this hour · 48 h",fruits.length?fruits.filter(f=>f.albedo_first_crack_48h).length:"—"],
    ["Frost organ records",frostN||((crop&&!crop.frost_enabled)?"Module off":"No exposure records")],
    ["Dead / temperature unavailable",frostN?num(r=>r.vitality==="dead")+" / "+num(r=>r.assessment==="missing_tissue_temperature"):"—"]];
  $("kpis").replaceChildren(...kpis.map(([k,v])=>{const item=document.createElement("div"),b=document.createElement("strong");b.textContent=v;item.append(k,b);return item;}));
  if($("onlyHour").checked) page=0;
  await drawTable();
}
async function drawTable() {
  const ver=++tableVersion, name=$("tables").value;
  if (!records[name]) return;
  const byHour=["hour","hour end","accepted interval","assay clock"].includes(records[name].cadence);
  $("onlyHour").disabled=!byHour;
  const filter=byHour&&$("onlyHour").checked, params=filter?[selectedHour()]:[];
  const searchable={settings:["document","path"],documents:["path","role"],fields:["table_name","column_name"],run_info:["key"]}[name];
  $("filterWrap").hidden=!searchable;
  let where=filter?" WHERE hour_id=?":"";
  if(searchable && $("filter").value.trim()){
    where=" WHERE "+searchable.map(k=>k+" LIKE ?").join(" OR ");
    params.push(...searchable.map(()=>"%"+$("filter").value.trim()+"%"));
  }
  const quoted='"'+name.replaceAll('"','""')+'"';
  const rows=await query("SELECT * FROM "+quoted+where+" LIMIT ? OFFSET ?",[...params,pageSize+1,page*pageSize]);
  if(ver!==tableVersion)return;
  $("back").disabled=page===0;$("forward").disabled=rows.length<=pageSize;
  $("pageInfo").textContent=rows.length?(page*pageSize+1)+"–"+(page*pageSize+Math.min(rows.length,pageSize)):"0 rows";
  const root=$("grid");root.replaceChildren();
  if(!rows.length){root.textContent=filter?"No rows for this hour.":"No rows recorded.";return;}
  const table=document.createElement("table"),head=table.createTHead().insertRow(),body=table.createTBody();
  for(const col of Object.keys(rows[0])){const th=document.createElement("th");th.textContent=col;head.append(th);}
  for(const row of rows.slice(0,pageSize)){const tr=body.insertRow();for(const v of Object.values(row)){
    const td=tr.insertCell(),str=show(v);if(str.length>140){const details=document.createElement("details"),summary=document.createElement("summary"),pre=document.createElement("pre");summary.textContent=str.slice(0,84)+"…";pre.textContent=str;details.append(summary,pre);td.append(details);}else td.textContent=str;}}
  root.append(table);
}
$("layer").onchange=drawTree;
$("file").onchange=watch(e=>openFile(e.target.files[0]));
$("hour").onchange=watch(e=>changeHour(e.target.value));$("hourNumber").onchange=$("hour").onchange;
$("previous").onclick=watch(()=>changeHour(selectedHour()-1));$("next").onclick=watch(()=>changeHour(selectedHour()+1));
$("metric").onchange=watch(updateMetric);$("entity").onchange=watch(renderPlot);
$("tables").onchange=$("onlyHour").onchange=watch(()=>{page=0;return drawTable();});
$("filter").oninput=watch(()=>{page=0;return drawTable();});
$("back").onclick=watch(()=>{page=Math.max(0,page-1);return drawTable();});$("forward").onclick=watch(()=>{page++;return drawTable();});
$("tree").onpointerdown=e=>{drag=[e.clientX,e.clientY];$("tree").setPointerCapture(e.pointerId);};
$("tree").onpointermove=e=>{if(!drag)return;turn+=(e.clientX-drag[0])*.016;pitch=Math.max(-1,Math.min(1,pitch+(e.clientY-drag[1])*.008));drag=[e.clientX,e.clientY];drawTree();};
$("tree").onpointerup=$("tree").onpointercancel=()=>{drag=null;};
addEventListener("resize",()=>{if(!$("workspace").hidden)drawTree();});
