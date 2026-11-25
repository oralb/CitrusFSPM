(() => {
  "use strict";
  const data=JSON.parse(document.getElementById("frost-data").textContent);
  const el=id=>document.getElementById(id);
  const names={leaf:"Leaf",shoot:"Shoot",bud:"Bud",root:"Root system"};
  const states={
    dead:["Dead","#a44643"], injured:["Partial injury","#db9a32"], support_lost:["Support lost","#795b87"],
    alive:["Assessed alive","#348474"], warm:["No subzero exposure","#8ab79b"],
    pending:["Assessment pending","#9da9ac"], absent:["No record","#d3d9d5"]
  };
  const reasons={
    above_freezing:"Organ temperature was at least 0 °C during this interval.",
    missing_tissue_temperature:"No tissue temperature input was supplied for this organ.",
    leaf_cohort_unresolved:"Leaf emergence year is unknown, so cohort-specific mortality cannot be assessed.",
    bud_stage_unresolved:"Bud length or developmental stage is unknown.",
    shorter_than_assay:"Continuous exposure has not reached the duration of the freezing assay for this organ.",
    mortality_assessed:"Survival was assessed using the assay mortality probability.",
    already_dead:"Mortality was recorded in an earlier interval.",
    outside_supported_response:"Mortality probability is unknown at this temperature.",
    incomplete_500h_history:"The 500-hour air temperature history before this cold event is incomplete.",
    root_mortality_evidence_unavailable:"Root mortality data are unavailable for this age and tissue.",
    incomplete_root_temperature_history:"The required root temperature history is incomplete.",
    root_conditioning_unavailable:"The conditions for root acclimation are unknown.",
    observed_ordinal_grade:"The reported injury grade was recorded for this temperature treatment.",
    ordinal_lower_bound:"This is the minimum injury grade observed at the assay temperature reached.",
    outside_ordinal_range:"No injury grade is available at this temperature.",
    flush_cohort_unresolved:"Records do not distinguish spring, summer and autumn flushes.",
    carried_death:"No organ record is available at this time. Previously recorded mortality is shown."
  };
  const keyOf=r=>r.kind+"/"+r.organ_id;
  const nameOf=key=>{const [kind,id]=key.split("/");return (names[kind]||kind)+" "+id;};
  const pct=v=>v==null?"—":Number((100*v).toFixed(1))+"%";
  const temp=v=>v==null?"—":v.toFixed(2);
  const dateText=t=>t.slice(0,10).replaceAll("-",".");
  const shortTime=t=>t.slice(5,10).replace("-","/")+" "+t.slice(11,16);
  const endTime=t=>new Date(Date.parse(t+"Z")+3600000).toISOString().slice(0,19);
  const recorded=(r)=>r?.temperature_C!=null;
  function status(r) {
    if(!r)return "absent";
    if(["dead","injured","support_lost"].includes(r.vitality))return r.vitality;
    if(r.assessment==="mortality_assessed" || r.injury_grade===1)return "alive";
    return r.assessment==="above_freezing"?"warm":"pending";
  }
  function source(r) {
    if(!recorded(r))return "No temperature record";
    if(r.temperature_source==="modeled_leaf_energy_balance")return "Individual leaf energy balance";
    if(r.temperature_source==="air_temperature_proxy")return "Hourly air temperature proxy";
    if(r.temperature_source==="protocol test only" || r.temperature_source==="illustrative assay replay")return "Illustrative freezing treatment";
    return "Supplied organ temperature · "+(r.temperature_source||"Unspecified source");
  }
  const cache=new Map();
  async function unpack(item) {
    if(cache.has(item))return cache.get(item);
    const promise=(async()=>{
      const bytes=Uint8Array.from(atob(item.data),c=>c.charCodeAt(0));
      const text=await new Response(new Blob([bytes]).stream().pipeThrough(new DecompressionStream("deflate"))).text();
      return JSON.parse(text);
    })();
    cache.set(item,promise);
    if(cache.size>7)cache.delete(cache.keys().next().value);
    return promise;
  }
  const dayCache=new Map();
  async function loadDay(day){
    if(dayCache.has(day))return dayCache.get(day);
    const raw=await unpack(day),byHour=day.hours.map(()=>new Map());
    for(const a of raw){
      const r=Object.fromEntries(data.columns.map((k,i)=>[k,a[i+1]]));
      byHour[a[0]].set(keyOf(r),r);
    }
    dayCache.set(day,byHour);
    if(dayCache.size>3)dayCache.delete(dayCache.keys().next().value);
    return byHour;
  }
  function frameAt(frames,t){
    let lo=0,hi=frames.length;
    while(lo<hi){const m=(lo+hi)>>1;if(frames[m].time<=t)lo=m+1;else hi=m;}
    return frames[lo-1]??null;
  }

  let run,slots=[],idx=0,layer="temperature",selected="",dayRows=[],frame=null,slot=null,
    geometryTime="",keys=[],generation=0,timer=null,yaw=-.55,pitch=.19,zoom=1,paths=[],drawPending=false;
  const scene=el("scene"),chart=el("chart");
  function getRecord(key){
    const r=dayRows[slot.h].get(key);
    if(r)return r;
    if(run.deaths[key] && run.deaths[key]<=slot.t)return {vitality:"dead",assessment:"carried_death"};
    return null;
  }
  function stop(){clearInterval(timer);timer=null;el("play").textContent="▶ Play";el("play").setAttribute("aria-pressed","false");}
  function selectCase(i){
    stop();run=data.runs[i];selected="";keys=[];frame=null;slot=null;layer=run.layer;
    slots=run.days.flatMap(day=>day.hours.map((t,h)=>({day,t,h})));
    el("context").textContent=run.description || (dateText(slots[0].t)+" · "+slots.length+" hourly intervals");
    [...el("runs").children].forEach((b,j)=>b.setAttribute("aria-pressed",String(i===j)));
    el("time").max=String(slots.length-1);el("begin").textContent=shortTime(slots[0].t);
    el("end").textContent=shortTime(endTime(slots.at(-1).t));el("events").replaceChildren();
    for(const [key,t] of Object.entries(run.deaths).sort((a,b)=>a[1].localeCompare(b[1])).slice(0,12)){
      const index=slots.findIndex(s=>s.t===t);if(index<0)continue;
      const b=document.createElement("button");b.textContent=nameOf(key)+" died · "+shortTime(endTime(t));
      b.addEventListener("click",()=>{stop();selected=key;layer="damage";show(index);});el("events").append(b);
    }
    resetCamera();show(Math.max(0,slots.findIndex(s=>s.t===run.initial)));
  }
  async function show(i){
    idx=Math.max(0,Math.min(slots.length-1,i));const current=slots[idx],revision=++generation;
    el("time").value=idx;el("prev").disabled=idx===0;el("next").disabled=idx===slots.length-1;
    try{
      const f=frameAt(run.frames,current.t);
      const [rows,shape]=await Promise.all([loadDay(current.day),f?unpack(f):null]);
      if(revision!==generation)return;
      dayRows=rows;frame=shape;geometryTime=f?.time||"";slot=current;
      const activeKeys=new Set(rows[slot.h].keys());
      frame?.leaf.forEach(q=>activeKeys.add("leaf/"+q.id));
      frame?.wood.forEach(q=>{if(q.stem!=null)activeKeys.add("shoot/"+q.stem);});
      for(const [key,t] of Object.entries(run.deaths))if(key.startsWith("bud/") && t<=slot.t)activeKeys.add(key);
      const order=Object.keys(names);
      const nextKeys=[...activeKeys].sort((a,b)=>{
        const [ka,ia]=a.split("/"),[kb,ib]=b.split("/");
        return order.indexOf(ka)-order.indexOf(kb) || Number(ia)-Number(ib);
      });
      if(!nextKeys.includes(selected))selected=nextKeys[0]||"";
      if(nextKeys.join("|")!==keys.join("|")){
        el("organ").replaceChildren();
        for(const kind of order){
          const group=document.createElement("optgroup");group.label=names[kind];
          for(const k of nextKeys.filter(k=>k.startsWith(kind+"/")))group.append(new Option(nameOf(k),k));
          if(group.children.length)el("organ").append(group);
        }
      }
      keys=nextKeys;el("clock").textContent=shortTime(slot.t)+"–"+endTime(slot.t).slice(11,16);
      el("sceneDate").textContent=geometryTime?"Canopy at "+shortTime(geometryTime):"No canopy record at this time";
      refresh();el("error").hidden=true;
    }catch(e){
      if(revision!==generation)return;
      stop();slot=null;frame=null;keys=[];el("organ").replaceChildren();el("rows").replaceChildren();
      el("error").hidden=false;el("error").textContent="Unable to read the recorded results. "+e.message;
      drawTree();
    }
  }
  const colorStops=[[49,85,133],[82,181,167],[229,201,117]];
  let range=null;
  function thermalColor(v){
    if(v==null || !range)return "#d3d9d5";
    const [lo,hi]=range;
    const f=hi-lo<.005?.5:Math.max(0,Math.min(1,(v-lo)/(hi-lo)));
    const j=f>=.5?1:0,w=2*f-j;
    return "rgb("+colorStops[j].map((c,k)=>Math.round(c*(1-w)+colorStops[j+1][k]*w)).join(",")+")";
  }
  function organColor(key){
    if(!key)return "#806f5c";
    const r=getRecord(key);return layer==="damage"?states[status(r)][1]:thermalColor(r?.temperature_C);
  }
  function legendChip(label,color){
    const span=document.createElement("span"),mark=document.createElement("i");
    mark.className="dot";mark.style.background=color;span.append(mark,label);return span;
  }
  function refresh(){
    if(!slot)return;
    const rows=dayRows[slot.h],values=[...rows.values()].filter(recorded).map(r=>r.temperature_C);
    range=values.length?[values.reduce((a,b)=>Math.min(a,b)),values.reduce((a,b)=>Math.max(a,b))]:null;
    el("organ").value=selected;
    for(const opt of ["temperature","damage"])el(opt).setAttribute("aria-pressed",String(layer===opt));
    const legend=el("legend");legend.replaceChildren();
    if(layer==="temperature"){
      if(range && range[1]-range[0]>=.005){
        const scale=document.createElement("i");scale.className="gradient";
        legend.append("This interval · ",temp(range[0])+" °C",scale,temp(range[1])+" °C");
      }else if(range){legend.append(legendChip(temp(range[0])+" °C",thermalColor(range[0])));}
      legend.append(legendChip("No temperature record","#d3d9d5"));
    }else{
      for(const code of ["dead","injured","support_lost","alive","warm","pending","absent"]){
        if(!keys.some(k=>status(getRecord(k))===code))continue;
        legend.append(legendChip(...states[code]));
      }
    }
    const leaf=[...rows.values()].filter(r=>r.kind==="leaf"&&recorded(r)),count=k=>[...rows.values()].filter(r=>r.kind===k&&recorded(r)).length;
    const bounds=leaf.reduce(([lo,hi],r)=>[Math.min(lo,r.temperature_C),Math.max(hi,r.temperature_C)],[Infinity,-Infinity]);
    el("coverage").textContent="Temperature records · leaves "+leaf.length+", shoots "+count("shoot")+", sprouting buds "+count("bud")+", root systems "+count("root")+""
      +(leaf.length?" · leaves "+temp(bounds[0])+" ~ "+temp(bounds[1])+" °C":"");
    const r=getRecord(selected),kind=selected.split("/")[0],code=status(r);
    el("tempValue").replaceChildren(temp(r?.temperature_C)+" ",Object.assign(document.createElement("small"),{textContent:"°C"}));
    el("state").textContent=states[code][0];el("state").style.borderLeft="4px solid "+states[code][1];
    el("source").textContent=source(r);el("air").textContent=temp(slot.day.air[slot.h])+" °C";
    el("cold").textContent=r?.cold_hours==null || (!recorded(r) && r.cold_hours===0)?"—":r.cold_hours+" h";
    el("prob").textContent=pct(r?.death_probability);el("fractionLabel").textContent=kind==="leaf"?"Surviving leaf area fraction":kind==="shoot"?"Surviving shoot length fraction":"Surviving fraction";
    el("fraction").textContent=pct(r?.living_fraction);
    const cohorts={old:"Older leaf",new:"New leaf",aggregate:"Whole root system",flower_bud_proxy:"Floral bud or registered flowering site"},stages={short:"3–5 mm",long:"8–10 mm",late:"10–15 mm"};
    el("age").textContent=[cohorts[r?.cohort]||r?.cohort,stages[r?.bud_stage],r?.age_days!=null?"Model age "+Number(r.age_days.toFixed(1))+" days":null].filter(Boolean).join(" · ")||"Unknown";
    el("assessment").textContent=r?(reasons[r.assessment]||r.assessment||"Assessment basis unavailable"):"No record in this interval.";
    const notes=[];
    if(r?.fraction_source)notes.push(r.fraction_source.startsWith("synthetic")?"The surviving fraction was supplied for a numerical test.":"Surviving fraction source · "+r.fraction_source);
    if(kind==="bud"){
      const site=run.budSites[selected.split("/")[1]];
      notes.push(site?"Bud symbol at node "+site[1]+" on shoot "+site[0]+".":"The attachment coordinates are unavailable. This site appears in the list.");
    }
    if(kind==="root")notes.push((r?.soil_depth_m==null?"Soil temperature depth unknown":"Soil temperature depth "+r.soil_depth_m+" m")+" · no root system coordinates");
    if(kind==="leaf" && run.mode==="history" && r?.prior_cool_hours_500!=null)notes.push("Hours at or below 10 °C in the preceding 500 h · "+r.prior_cool_hours_500+" h");
    if(kind==="shoot")notes.push("All nodes on a shoot share that shoot's recorded value.");
    el("organNote").textContent=notes.join(" ");el("chartDate").textContent=dateText(slot.t);
    renderRows();drawTree();drawChart();
  }
  function choose(key){if(!keys.includes(key))return;selected=key;refresh();}
  function renderRows(){
    const body=el("rows");body.replaceChildren();
    if(!body.closest("details").open)return;
    for(const k of keys){
      const r=getRecord(k),tr=document.createElement("tr"),first=document.createElement("td"),btn=document.createElement("button");
      btn.className="selectRow";btn.textContent=nameOf(k);btn.addEventListener("click",()=>choose(k));first.append(btn);tr.append(first);
      for(const value of [temp(r?.temperature_C),source(r),states[status(r)][0],pct(r?.death_probability)]){
        const td=document.createElement("td");td.textContent=value;tr.append(td);
      }
      body.append(tr);
    }
  }
  function surface(canvas){
    const w=canvas.clientWidth,h=canvas.clientHeight,dpr=Math.min(devicePixelRatio||1,2);
    if(canvas.width!==Math.round(w*dpr) || canvas.height!==Math.round(h*dpr)){
      canvas.width=Math.round(w*dpr);canvas.height=Math.round(h*dpr);
    }
    const ctx=canvas.getContext("2d");ctx.setTransform(dpr,0,0,dpr,0,0);ctx.clearRect(0,0,w,h);
    return {ctx,w,h};
  }
  const plus=(p,v,k=1)=>p.map((a,i)=>a+k*v[i]);
  function projection(shape,w,h){
    let lo=[Infinity,Infinity,Infinity],hi=[-Infinity,-Infinity,-Infinity];
    const include=p=>{for(let i=0;i<3;i++){lo[i]=Math.min(lo[i],p[i]);hi[i]=Math.max(hi[i],p[i]);}};
    for(const q of shape.wood){include(q.base);include(q.tip);}
    for(const l of shape.leaf){
      include(l.start);
      for(let i=0;i<3;i++){
        const ext=Math.hypot(l.major[i],l.minor[i]);
        lo[i]=Math.min(lo[i],l.centre[i]-ext);hi[i]=Math.max(hi[i],l.centre[i]+ext);
      }
    }
    const center=hi.map((a,i)=>(a+lo[i])/2),width=Math.hypot(hi[0]-lo[0],hi[1]-lo[1]);
    const height=hi[2]-lo[2],scale=zoom*Math.min((w-35)/Math.max(width,.01),(h-40)/Math.max(height,width*.6,.01));
    const c=Math.cos(yaw),s=Math.sin(yaw),cp=Math.cos(pitch),sp=Math.sin(pitch);
    function project(p){
      const x=p[0]-center[0],y=p[1]-center[1],z=p[2]-center[2],depth=x*s+y*c;
      return [w*.49+scale*(x*c-y*s),h*.51+scale*(depth*sp-z*cp),depth*cp+z*sp];
    }
    return {project,scale};
  }
  function resetCamera(){yaw=-.55;pitch=.19;zoom=1;queueDraw();}
  function queueDraw(){
    if(drawPending)return;drawPending=true;
    requestAnimationFrame(()=>{drawPending=false;drawTree();drawChart();});
  }
  function drawTree(){
    const {ctx,w,h}=surface(scene);paths=[];
    if(!frame || !slot || !w || !h || !(frame.leaf.length || frame.wood.length))return;
    const {project,scale}=projection(frame,w,h),items=[];
    function line(a,b,width,color,key=null,rank=0){
      const x=project(a),y=project(b),p=new Path2D();p.moveTo(x[0],x[1]);p.lineTo(y[0],y[1]);
      items.push({kind:"line",path:p,width,color,key,depth:(x[2]+y[2])/2,anchor:y,rank});
    }
    for(const q of frame.wood){
      const key=q.stem==null?null:"shoot/"+q.stem;
      line(q.base,q.tip,Math.max(1,2*q.radius*scale),organColor(key),key,q.node);
    }
    for(const q of frame.leaf){
      const key="leaf/"+q.id;
      line(q.start,q.tip,Math.max(.8,scale*.0014),"#788674");
      const path=new Path2D();
      for(let i=0;i<40;i++){
        const a=Math.PI*i/20,b=project(plus(plus(q.centre,q.major,Math.cos(a)),q.minor,Math.sin(a)));
        if(i===0)path.moveTo(b[0],b[1]);else path.lineTo(b[0],b[1]);
      }
      path.closePath();const anchor=project(q.centre);
      const veins=new Path2D();
      const base=project(plus(q.centre,q.major,-.94)),tip=project(plus(q.centre,q.major,.94));
      veins.moveTo(...base.slice(0,2));veins.lineTo(...tip.slice(0,2));
      for(const along of [-.54,-.14,.26,.56]){
        const p=project(plus(q.centre,q.major,along));const end=along+.24;
        for(const side of [-1,1]){
          const b=project(plus(plus(q.centre,q.major,end),q.minor,side*.77*Math.sqrt(1-end*end)));
          veins.moveTo(p[0],p[1]);veins.lineTo(b[0],b[1]);
        }
      }
      items.push({kind:"leaf",path,veins,anchor,key,depth:anchor[2],color:organColor(key)});
    }
    for(const key of keys.filter(k=>k.startsWith("bud/"))){
      const site=run.budSites[key.split("/")[1]];
      if(!site)continue;
      const wood=frame.wood.find(q=>q.stem===site[0] && q.node===site[1]);
      if(!wood)continue;
      const a=project(wood.tip),p=new Path2D();
      p.moveTo(a[0],a[1]-6);p.lineTo(a[0]+5,a[1]);p.lineTo(a[0],a[1]+6);p.lineTo(a[0]-5,a[1]);p.closePath();
      items.push({kind:"bud",path:p,anchor:a,key,depth:a[2]+.004,color:organColor(key)});
    }
    items.sort((a,b)=>a.depth-b.depth);
    let marked=null;
    for(const q of items){
      const active=q.key===selected && !!q.key;
      ctx.lineJoin="round";ctx.lineCap="round";
      if(q.kind==="line"){
        if(active){ctx.lineWidth=q.width+2.6;ctx.strokeStyle="#263d33";ctx.stroke(q.path);}
        ctx.lineWidth=q.width;ctx.strokeStyle=q.color;ctx.stroke(q.path);
      }else{
        ctx.fillStyle=q.color;ctx.fill(q.path);ctx.lineWidth=active?2.5:q.kind==="bud"?1.4:.75;
        ctx.strokeStyle=active?"#163e32":"rgba(44,64,54,.6)";ctx.stroke(q.path);
        if(q.veins){ctx.strokeStyle="rgba(34,65,56,.45)";ctx.lineWidth=.68;ctx.stroke(q.veins);}
      }
      if(q.key)paths.push(q);
      if(active && (!marked || q.kind!=="line" || Math.abs(q.rank-frame.wood.length/2)<Math.abs(marked.rank-frame.wood.length/2)))marked=q;
    }
    if(marked){
      const r=getRecord(selected),line2=layer==="damage"?states[status(r)][0]:(recorded(r)?temp(r.temperature_C)+" °C":"No temperature record");
      ctx.font="600 13px system-ui,sans-serif";const tag=nameOf(selected),tw=Math.max(ctx.measureText(tag).width,ctx.measureText(line2).width)+18;
      const [x,y]=marked.anchor,side=x>w*.57?-1:1;
      const tx=Math.max(5,Math.min(w-tw-5,side>0?x+35:x-35-tw)),ty=Math.max(30,Math.min(h-52,y-26));
      ctx.strokeStyle="#324d41";ctx.lineWidth=1.1;ctx.beginPath();ctx.moveTo(x,y);ctx.lineTo(side>0?tx:tx+tw,ty+17);ctx.stroke();
      ctx.fillStyle="#fff";ctx.fillRect(tx,ty,tw,38);ctx.strokeStyle="#9ead9f";ctx.strokeRect(tx,ty,tw,38);
      ctx.fillStyle="#193d30";ctx.fillText(tag,tx+8,ty+15);ctx.font="11px system-ui,sans-serif";ctx.fillText(line2,tx+8,ty+30);
    }
    const meters=[.01,.02,.05,.1,.2,.5,1,2,5].filter(m=>m*scale<=w*.17).at(-1);
    if(meters){const x=13,y=h-16;ctx.beginPath();ctx.moveTo(x,y-3);ctx.lineTo(x,y);ctx.lineTo(x+meters*scale,y);ctx.lineTo(x+meters*scale,y-3);
      ctx.lineWidth=1.5;ctx.strokeStyle="#526759";ctx.stroke();ctx.fillStyle="#526759";ctx.font="10px system-ui,sans-serif";ctx.fillText(meters<1?Math.round(meters*100)+" cm":meters+" m",x,y-6);}
  }
  function hitScene(x,y){
    const ctx=scene.getContext("2d");ctx.save();ctx.setTransform(1,0,0,1,0,0);
    let hit=null;
    for(let i=paths.length-1;i>=0;i--){const q=paths[i];
      if(q.kind==="line"){ctx.lineWidth=Math.max(8,q.width);if(!ctx.isPointInStroke(q.path,x,y))continue;}
      else if(!ctx.isPointInPath(q.path,x,y))continue;
      hit=q.key;break;
    }
    ctx.restore();if(hit)choose(hit);
  }
  let drag=null;
  scene.addEventListener("pointerdown",e=>{if(e.button!==0 || drag)return;drag={id:e.pointerId,x:e.clientX,y:e.clientY,yaw,pitch,moved:false};scene.setPointerCapture(e.pointerId);});
  scene.addEventListener("pointermove",e=>{
    if(!drag || e.pointerId!==drag.id)return;
    const dx=e.clientX-drag.x,dy=e.clientY-drag.y;
    if(Math.hypot(dx,dy)>3)drag.moved=true;
    if(drag.moved){yaw=drag.yaw+dx*.009;pitch=Math.max(-1.35,Math.min(1.35,drag.pitch+dy*.006));queueDraw();}
  });
  scene.addEventListener("pointerup",e=>{
    if(!drag || e.pointerId!==drag.id)return;
    const wasClick=!drag.moved;drag=null;
    if(wasClick){const b=scene.getBoundingClientRect();hitScene(e.clientX-b.left,e.clientY-b.top);}
  });
  scene.addEventListener("pointercancel",()=>{drag=null;});
  function magnify(factor){zoom=Math.max(.55,Math.min(3,zoom*factor));queueDraw();}
  el("zoomOut").onclick=()=>magnify(1/1.25);el("zoomIn").onclick=()=>magnify(1.25);el("reset").onclick=resetCamera;
  scene.addEventListener("wheel",e=>{e.preventDefault();magnify(Math.exp(-Math.sign(e.deltaY)*.1));},{passive:false});
  scene.addEventListener("keydown",e=>{
    if(!["ArrowLeft","ArrowRight","ArrowUp","ArrowDown","Home","+","-"].includes(e.key))return;
    e.preventDefault();
    if(e.key==="Home")resetCamera();
    if(e.key==="+")magnify(1.25);if(e.key==="-")magnify(.8);
    if(e.key==="ArrowLeft")yaw-=.15;if(e.key==="ArrowRight")yaw+=.15;
    if(e.key==="ArrowUp")pitch=Math.min(1.35,pitch+.1);if(e.key==="ArrowDown")pitch=Math.max(-1.35,pitch-.1);
    queueDraw();
  });
  function drawChart(){
    const {ctx,w,h}=surface(chart);if(!slot || !w || !h)return;
    const day=slot.day,temps=dayRows.map(m=>m.get(selected)?.temperature_C??null),air=day.air;
    const all=[...air,...temps].filter(v=>v!=null);
    if(!all.length){ctx.fillStyle="#546a5e";ctx.fillText("No temperature data for this date.",12,36);return;}
    const left=36,right=w-12,top=12,bottom=h-20;
    const lo=Math.floor(Math.min(...all)),hi=Math.max(lo+1,Math.ceil(Math.max(...all)));
    const clockHours=day.hours.map(t=>Number(t.slice(11,13))),minHour=clockHours[0],maxHour=clockHours.at(-1);
    const x=i=>minHour===maxHour?(left+right)/2:left+(clockHours[i]-minHour)/(maxHour-minHour)*(right-left);
    const y=v=>bottom-(v-lo)/(hi-lo)*(bottom-top);
    ctx.font="10px system-ui,sans-serif";ctx.textAlign="right";
    for(const v of [...new Set([lo,Math.round((lo+hi)/2),hi])]){
      ctx.beginPath();ctx.moveTo(left,y(v));ctx.lineTo(right,y(v));ctx.strokeStyle="#dae2d8";ctx.lineWidth=1;ctx.stroke();
      ctx.fillStyle="#53695d";ctx.fillText(v+"°",left-5,y(v)+3);
    }
    function series(values,color,dashed){
      ctx.beginPath();let previous=-2;ctx.setLineDash(dashed?[4,3]:[]);
      for(let i=0;i<values.length;i++){
        if(values[i]==null)continue;
        if(i===previous+1 && clockHours[i]===clockHours[previous]+1)ctx.lineTo(x(i),y(values[i]));else ctx.moveTo(x(i),y(values[i]));
        previous=i;
      }
      ctx.strokeStyle=color;ctx.lineWidth=dashed?1.2:2;ctx.stroke();ctx.setLineDash([]);
      for(let i=0;i<values.length;i++)if(values[i]!=null){ctx.beginPath();ctx.arc(x(i),y(values[i]),dashed?.85:1.7,0,Math.PI*2);ctx.fillStyle=color;ctx.fill();}
    }
    series(air,"#93604d",true);series(temps,"#176953",false);
    ctx.beginPath();ctx.moveTo(x(slot.h),top);ctx.lineTo(x(slot.h),bottom);ctx.strokeStyle="#586a61";ctx.lineWidth=1;ctx.stroke();
    if(temps[slot.h]!=null){ctx.fillStyle="#10553e";ctx.beginPath();ctx.arc(x(slot.h),y(temps[slot.h]),3.8,0,Math.PI*2);ctx.fill();}
    ctx.fillStyle="#53695d";ctx.textAlign="center";
    for(let i=0;i<clockHours.length;i++)if(!i || i===clockHours.length-1 || (clockHours[i]%6===0 && clockHours[i]-minHour>=2 && maxHour-clockHours[i]>=2))ctx.fillText(String(clockHours[i]).padStart(2,"0")+":00",x(i),h-5);
  }
  chart.onclick=e=>{
    if(!slot)return;const r=chart.getBoundingClientRect(),n=slot.day.hours.length;
    const first=Number(slot.day.hours[0].slice(11,13)),last=Number(slot.day.hours[n-1].slice(11,13));
    const hour=first+(e.clientX-r.left-36)/Math.max(1,r.width-48)*(last-first);
    let nearest=0;for(let i=1;i<n;i++)if(Math.abs(Number(slot.day.hours[i].slice(11,13))-hour)<Math.abs(Number(slot.day.hours[nearest].slice(11,13))-hour))nearest=i;
    stop();show(idx-slot.h+nearest);
  };
  for(const [i,c] of data.runs.entries()){
    const b=document.createElement("button");b.textContent=c.label;b.onclick=()=>selectCase(i);el("runs").append(b);
  }
  for(const mode of ["temperature","damage"])el(mode).onclick=()=>{layer=mode;refresh();};
  el("organ").onchange=()=>choose(el("organ").value);el("rows").closest("details").ontoggle=()=>{if(slot)renderRows();};
  el("prev").onclick=()=>{stop();show(idx-1);};el("next").onclick=()=>{stop();show(idx+1);};
  el("time").oninput=()=>{stop();show(Number(el("time").value));};
  el("play").onclick=()=>{
    if(timer){stop();return;}if(idx===slots.length-1)show(0);
    el("play").textContent="Ⅱ Pause";el("play").setAttribute("aria-pressed","true");
    timer=setInterval(()=>{if(idx>=slots.length-1){stop();return;}show(idx+1);},850);
  };
  document.addEventListener("visibilitychange",()=>{if(document.hidden)stop();});
  new ResizeObserver(queueDraw).observe(scene);new ResizeObserver(queueDraw).observe(chart);
  selectCase(0);
})();
