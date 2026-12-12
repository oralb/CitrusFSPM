"use strict";

// A render ticket owns one coherent run / time / organ / field selection.
// Keep only the last pending scrub request while a worker reads the previous one.
(() => {
  const $ = id => document.getElementById(id), db = ViewerRecords;
  const colors = ["#b74517","#226a9b"];
  const format = value => Number.isFinite(value) ? String(Number(value.toPrecision(6))) : "—";
  const label = kind => kind[0].toUpperCase()+kind.slice(1);
  function make(tag,text,className) {
    const node=document.createElement(tag);
    if(text!=null)node.textContent=text;
    if(className)node.className=className;
    return node;
  }
  function options(key,items,value){
    $(key).replaceChildren(...items.map(([v,name])=>new Option(name,String(v))));
    if(value!=null)$(key).value=String(value);
  }
  const message=(text,error=false)=>{
    $("status").className=error?"error":"";
    $("status").textContent=text;
  };
  const report=e=>{if(e.name!=="AbortError"){stop();message(e.message||String(e),true)}};
  const guard=fn=>(...args)=>Promise.resolve().then(()=>fn(...args)).catch(report);
  let sources=[],active=0,state={},snapshot,canopy,exportData;
  let epoch=0,revision=0,pending=false,drawing=false,reset=true,timer,previousKind,plotKey;
  const selected=()=>sources[active];
  const mainPlot=makePlot($("chart"),hour=>change({hour}));
  const subPlot=makePlot($("secondary"),hour=>change({hour}));
  const tables=makeTables(change,report);
  const matrix=makeMatrix(next=>{
    change({...next,layer:"cross"});
    $("hour").focus({preventScroll:true});
    document.querySelector(".timecard").scrollIntoView({block:"start"});
  },report);

  function stop(){
    clearInterval(timer);timer=null;
    $("play").textContent="▶";
    $("play").setAttribute("aria-label","Play hours");
    $("play").title="Play hours";
  }

  function change(next,playing=false){
    if(!selected()?.total)return;
    if(!playing)stop();
    if(next.kind && !selected().choices.has(next.kind))next={hour:next.hour};
    if(next.kind && next.kind!==state.kind){
      state.id=undefined;state.index=0;
    }
    Object.assign(state,next);
    state.hour=Math.min(selected().total,Math.max(1,Math.round(state.hour)||1));
    if(state.hour===selected().total)stop();
    $("hour").value=$("hourNumber").value=state.hour;
    $("export").disabled=true;
    $("explorer").setAttribute("aria-busy","true");
    revision++;pending=true;
    if(!drawing)void drain();
  }

  async function drain(){
    drawing=true;
    while(pending){
      pending=false;
      const ticket=revision;
      try{await render(ticket)}catch(e){if(ticket===revision)report(e)}
    }
    $("explorer").setAttribute("aria-busy","false");
    drawing=false;
  }

  function activate(index,initial=false,previous=selected()){
    // Optional thermal and frost fields can change the order of the variable list.
    const prior=previous?.choices.get(state.kind)?.[state.index];
    stop();active=index;
    const s=selected(),paired=sources.length===2;
    previousKind=plotKey=snapshot=exportData=null;
    if(initial){state={...s.initial,index:0};reset=true}
    if(!s.choices.has(state.kind))Object.assign(state,s.initial,{index:0});
    else if(!initial && prior && previous!==s){
      state.index=Math.max(0,s.choices.get(state.kind).findIndex(
        m=>m.table===prior.table && m.field===prior.field));
    }
    if(!s.layers.some(l=>l[0]===state.layer))state.layer=s.initial.layer;
    for(const [i,d] of sources.entries()){
      const amount=Number.isFinite(d.irrigation)&&d.irrigation>0?" · "+format(d.irrigation)+" mm":"";
      d.label=paired?(i?"B":"A")+amount:"Selected run";
    }
    $("welcome").hidden=true;
    $("workspace").hidden=false;
    $("compare").hidden=paired || !s.meta.branch_tree_sha256 || !s.choices.has("fruit");
    $("branch").hidden=$("unpair").hidden=!paired;
    options("branch",sources.map((d,i)=>[i,d.label+" · "+d.file.name]),active);
    $("profile").textContent=[s.file.name,s.total+" hours",s.meta.light_backend_selected,s.meta.status].filter(Boolean).join(" · ");
    $("title").textContent=paired?"Fruit run comparison":s.choices.has("fruit")?"Fruit development":
      s.exposure?"Frost exposure":s.choices.has("leaf")?"Leaf exchange":"Simulation results";
    $("metadata").textContent=sources.map(d=>[d.label+" · "+d.file.name,
      d.meta.first_kst+" to "+d.meta.end_exclusive_kst+" KST (end exclusive)",
      d.meta.run_kind+" · schema "+d.meta.schema_version+" · "+d.meta.status,
      d.meta.branch_tree_sha256?"Parent tree SHA-256 "+d.meta.branch_tree_sha256:""].join("\n")).join("\n\n");
    $("explorer").hidden=!(s.total&&s.choices.size);
    const hasGeometry=db.populated(s,"geometry_intervals");
    $("panels").classList.toggle("noGeometry",!hasGeometry);
    if(!hasGeometry)$("profile").textContent+=" · No canopy geometry";
    matrix.open(s);
    tables.open(s,s.choices.get(state.kind)?.[state.index]?.table||"run_info");
    message("");
    if($("explorer").hidden){
      revision++;pending=false;
      message(s.total?"No organ or clock series. Inspect the saved tables.":"No accepted intervals. Inspect the run metadata.");
      tables.update({hour:null,kind:null,id:null});
      return;
    }
    options("kind",[...s.choices.keys()].map(k=>[k,label(k)]),state.kind);
    options("layer",s.layers,state.layer);
    $("counter").textContent=s.total;
    $("hour").max=$("hourNumber").max=s.total;
    $("daymarks").replaceChildren(...[s.meta.first_kst,s.meta.end_exclusive_kst].map(t=>make("span",t?.slice(0,10))));
    mainPlot.clear();subPlot.clear();
    change({});
  }

  async function open(file,compare=false){
    if(!file)return;
    stop();
    const attempt=++epoch;
    message(compare?"Checking the parent tree, intervals and organ identities…":"Reading the simulation…");
    let candidate;
    try{
      candidate=await ViewerSource.open(file);
      if(compare)await ViewerSource.validatePair(sources[0],candidate);
      await db.prepare(candidate);
      if(attempt!==epoch){candidate.close();return}
      if(compare){
        sources.push(candidate);
      }else{
        for(const old of sources)old.close();
        sources=[candidate];
      }
      activate(compare?active:0,!compare);
    }catch(e){
      if(candidate && !sources.includes(candidate))candidate.close();
      if(attempt===epoch)report(e);
    }
  }

  async function render(ticket){
    const s=selected(), runs=sources.slice(), sel={...state}, {kind,hour,layer}=sel;
    const choices=s.choices.get(kind);
    const ids=await db.ids(s,kind);
    if(ticket!==revision)return;
    if(!ids.includes(sel.id))state.id=sel.id=ids[0]??null;
    if(!choices[sel.index])state.index=sel.index=0;
    const id=sel.id,metric=choices[sel.index],context=db.context(s,metric);
    const key=[kind,id,metric.table,metric.field].join("/");
    const stride=Math.max(1,Math.ceil(s.total/550));
    const [snap,domains,rows,series]=await Promise.all([
      snapshot?.clock.hour_id===hour?snapshot:db.snapshot(s,hour),
      Promise.all(runs.map(source=>db.domain(source,layer))),
      Promise.all(runs.map(async source=>({
        main:await db.around(source,metric,id,hour),
        secondary:await db.around(source,context,id,hour)
      }))),
      key===plotKey?null:Promise.all([metric,context].map(m=>Promise.all(runs.map(async(source,i)=>({
        color:colors[i],points:await db.series(source,m,id,stride)
      })))))
    ]);
    if(ticket!==revision)return;
    snapshot=snap;
    const {clock,time,geo}=snap;
    if(previousKind!==kind){
      options("entity",ids.map(n=>[n,"#"+n]),id);
      $("entity").hidden=!ids.length;
      options("metric",choices.map((m,i)=>[i,m.name]),sel.index);
      previousKind=kind;
    }
    $("kind").value=kind;$("entity").value=String(id);
    $("metric").value=sel.index;$("layer").value=layer;
    $("previous").disabled=hour===1;$("next").disabled=hour===s.total;
    $("play").disabled=s.total<2;
    const first=clock.interval_start_kst,last=clock.interval_end_kst;
    $("date").textContent=first.slice(0,10);
    $("interval").textContent=first.slice(11,16)+"–"+last.slice(11,16)+(first.slice(0,10)===last.slice(0,10)?"":" +1d")+" KST";
    if(db.populated(s,"geometry_intervals")){
      if(!canopy)canopy=makeCanopy((type,n)=>change({kind:type,id:n}));
      const values=domains.flat();
      const range=values.length?[Math.min(...values),Math.max(...values)]:[];
      canopy.update({...snap,frame:geo?.frame,kind,id,layer,range,reset});
      reset=false;
      legend(snap,layer,range,runs.length===2);
    }
    const main=rows.map(r=>r.main.find(v=>v.hour_id===hour));
    const sub=rows.map(r=>r.secondary.find(v=>v.hour_id===hour));
    if(series){
      mainPlot.set({curves:series[0],total:s.total,unit:metric.name+" ("+metric.unit+")",firstKst:s.meta.first_kst,stride});
      subPlot.set({curves:series[1],total:s.total,unit:context.name+" ("+context.unit+")",firstKst:s.meta.first_kst,stride});
      plotKey=key;
    }
    mainPlot.cursor(hour,main.map(r=>r?.[metric.field]));
    subPlot.cursor(hour,sub.map(r=>r?.[context.field]));
    $("unit").textContent=metric.unit;
    $("chartNote").textContent=(stride>1?"Means and ranges in "+stride+"-hour bins. Dots show exact values. ":"Hourly values. ")+"Select a time on either plot.";
    drawValues(runs,main,sub,metric,context);
    summary(snap,sel,main[active],metric,ticket);
    selectedRecords(runs,rows,time,sel,metric,context,snap);
    tables.update(sel);matrix.update(sel);
    exportData={runs,rows,time,selection:sel,metric,context,active};
    $("export").disabled=false;
    details(ticket).catch(e=>{if(ticket===revision)report(e)});
  }

  function legend({geo,leaves,fruits},layer,range,paired){
    $("tally").textContent=geo?leaves.length+" leaves"+(fruits.length?"\n"+fruits.length+" fruit":""):"";
    const key=$("key");key.replaceChildren();
    if(!geo){key.textContent="No geometry available at this interval start.";return}
    const swatch=(c,t)=>{
      const entry=make("span",t),icon=make("i");
      icon.style.setProperty("--c",c);entry.prepend(icon);key.append(entry);
    };
    if(layer==="cross"){
      swatch("#df491c","New crossing");swatch("#933759","Earlier crossing");swatch("#e5ab28","No crossing");
    }else if(layer==="frost"){
      swatch("#cf4823","Dead");swatch("#d69534","Injured");swatch("#78548a","Support lost");swatch("#38836d","No confirmed injury");
    }else if(layer==="natural"){
      key.textContent="Illustrative materials · saved organ dimensions";return;
    }else if(range.length){
      const unit={temp:"°C",light:"µmol m⁻² s⁻¹",carbon:"g C · sugar + starch"}[layer];
      key.append(format(range[0]),make("span",null,"ramp"),format(range[1])+" "+unit+(paired?" · both runs":""));
    }
    swatch("#adb5b1","Unavailable");
  }

  function drawValues(runs,main,sub,m,c){
    $("values").replaceChildren();$("contextValue").replaceChildren();
    $("contextName").textContent=c.name+" · "+c.unit;
    function append(title,value,color){
      const item=make("div",null,"vv");item.style.setProperty("--c",color);
      item.append(make("span",title),make("b",value));$("values").append(item);
    }
    const values=main.map(r=>r?.[m.field]);
    runs.forEach((s,i)=>{
      append(s.label+(i?" · dashed":runs.length>1?" · solid":""),format(values[i]),colors[i]);
      const value=make("span",format(sub[i]?.[c.field]));value.style.color=colors[i];
      if(i)$("contextValue").append(" / ");
      $("contextValue").append(value);
    });
    if(runs.length===2){
      const delta=values.every(Number.isFinite)?values[0]-values[1]:null;
      append("A − B"+(m.unit==="%"?" · percentage points":""),(delta>0?"+":"")+format(delta),"#26483c");
    }
  }

  function summary(snap,sel,r,m,ticket){
    const s=selected(),{clock,frost,fruits}=snap,box=$("insight");
    const info=[["Air temperature",format(clock.temperature_C)+" °C"],["Horizontal PPFD · µmol m⁻² s⁻¹",format(clock.horizontal_ppfd)],
      ["Gross C gain",format(clock.gross_assimilation_c_g)+" g C"],["Soil potential",format(clock.soil_psi_mpa)+" MPa"]];
    if(s.meta.run_kind==="frost exposure replay")info.length=0;
    if(s.choices.has("fruit")){
      const count=i=>fruits.length&&fruits.every(f=>f[i]!=null)?fruits.filter(f=>f[i]===1).length+" / "+fruits.length:"—";
      info.push(["Irrigation this hour",format(clock.irrigation_mm)+" mm"],["First crossings · 48 h",count(9)],["Persistent · 48 h",count(10)]);
    }
    if(s.exposure)info.push(["Frost records",frost.n],["Dead / temperature absent",frost.n?frost.dead+" / "+frost.unavailable:"—"]);
    else if(clock.frost_enabled===0)info.push(["Frost module","Off"]);
    else info.push(["Frost assessment","Unavailable"]);
    $("strip").replaceChildren(...info.map(([key,value])=>{
      const item=make("div");item.append(make("span",key),make("b",value));return item;
    }));
    const who=label(sel.kind)+(sel.id==null?"":" #"+sel.id);
    box.className="";box.replaceChildren();
    if(!r){
      box.textContent=who+" has no record at h"+sel.hour+".";
      if(m.key){
        s.query("SELECT min(hour_id) h FROM "+m.table+" WHERE "+m.key+"=?"+(m.where?" AND "+m.where:""),[sel.id])
          .then(([first])=>{
            if(ticket!==revision || first?.h==null)return;
            const jump=make("button","First record · h"+first.h);
            jump.onclick=()=>change({hour:first.h});box.append(jump);
          }).catch(report);
      }
    }else if(m.kind==="fruit"){
      const flag=r.albedo_first_crack_48h===1?"First crossing this hour":r.albedo_first_crack_48h!==0?"Flag unavailable":
        r.albedo_cracked_48h===1?"Crossed earlier":r.albedo_cracked_48h===0?"No crossing recorded":"Flag unavailable";
      if(r.albedo_first_crack_48h===1)box.className="hot";
      box.textContent=who+" · Albedo, 48 h · "+flag+".";
    }else if(m.table==="organ_frost_hourly"){
      box.textContent=who+" · "+[r.vitality,r.assessment].filter(Boolean).join(" · ").replaceAll("_"," ")+
        (r.death_probability==null?". No probability recorded for this hour.":"");
    }else if(sel.kind==="leaf"){
      box.textContent=who+" · "+format(r.leaf_temperature_C)+" °C · absorbed PPFD "+format(r.absorbed_ppfd_umol_m2_s)+" µmol m⁻² s⁻¹";
    }else box.textContent=who+" · "+m.name+" · "+format(r[m.field])+" "+m.unit;
  }

  function selectedRecords(runs,rows,time,sel,m,c,snap){
    const table=$("rows");
    const current=rows[active].main.find(r=>r.hour_id===sel.hour);
    const special=m.kind==="fruit"?[["albedo_first_crack_48h","New"],["albedo_cracked_48h","Persistent"]]:
      m.table==="organ_frost_hourly"?[["vitality","Vitality"],["assessment","Assessment"]]:[];
    const details=[label(sel.kind)+(sel.id==null?"":" #"+sel.id),m.table+"."+m.field];
    if(current)for(const field of ["flower_id","parent_id","shoot_id","node_rank"]){
      if(current[field]!=null)details.push(field+" "+current[field]);
    }
    if(snap.geo)details.push("Geometry from "+snap.geo.stamp.replace("T"," ")+" KST");
    $("lineage").textContent=details.join(" · ");
    table.replaceChildren();
    const head=table.createTHead().insertRow(),body=table.createTBody();
    for(const col of ["Run","Interval start · KST","Hour",m.name+" ("+m.unit+")",...special.map(a=>a[1]),c.name+" ("+c.unit+")"]){
      head.append(make("th",col));
    }
    for(const t of time)runs.forEach((run,i)=>{
      const h=t.hour_id,r=rows[i].main.find(x=>x.hour_id===h),side=rows[i].secondary.find(x=>x.hour_id===h);
      const tr=body.insertRow(),button=make("button",run.label);
      if(h===sel.hour)tr.className="now";
      button.onclick=()=>{if(active!==i)activate(i);change({hour:h})};
      tr.insertCell().append(button);
      for(const value of [t.interval_start_kst.replace("T"," ").slice(0,16),h,format(r?.[m.field]),...special.map(a=>r?.[a[0]]??"—"),format(side?.[c.field])]){
        tr.insertCell().textContent=value;
      }
    });
    $("rowNote").textContent=(m.kind==="fruit"?"New and persistent flags refer to albedo at 48 h. ":"")+
      "Dashes indicate unavailable records or values. The JSON export preserves the saved precision.";
  }

  async function details(ticket){
    const s=selected(),{hour,id,kind}=state, surface=$("surface"),events=$("eventsDetail");
    surface.hidden=kind!=="fruit"||!db.populated(s,"fruit_surface_hourly");
    events.hidden=!db.populated(s,"reproduction_events");
    if(!surface.hidden && surface.open){
      const [r]=await s.query("SELECT temperature_C_by_cell FROM fruit_surface_hourly WHERE hour_id=? AND fruit_id=?",[hour,id]);
      if(revision!==ticket)return;
      const cells=$("cells");cells.replaceChildren();
      if(!r?.temperature_C_by_cell)cells.textContent="No recorded surface cells at this hour.";
      else{
        const values=JSON.parse(r.temperature_C_by_cell);
        const grid=await s.query("SELECT cell_id,east,north,up FROM fruit_surface_grid ORDER BY cell_id");
        if(revision!==ticket)return;
        const bounds=(await Promise.all(sources.map(d=>db.domain(d,"temp")))).flat();
        if(revision!==ticket)return;
        const lo=Math.min(...bounds),hi=Math.max(...bounds);
        cells.append(make("p","Peel temperature by saved grid cell in °C. Hover for the cell direction."));
        for(const [i,v] of values.entries()){
          const el=make("span",(i+1)+" · "+(Number.isFinite(v)?v.toFixed(2):"—"));
          const g=grid.find(x=>x.cell_id===i+1);
          if(g)el.title="East "+format(g.east)+" · North "+format(g.north)+" · Up "+format(g.up);
          if(Number.isFinite(v)&&bounds.length){
            const f=Math.min(1,Math.max(0,(v-lo)/(hi-lo||1)));
            el.style.backgroundColor="hsl("+(212-185*f)+" 60% 87%)";
          }
          cells.append(el);
        }
      }
    }
    if(!events.hidden && events.open){
      const records=await s.query("SELECT timestamp_kst,event,flower_id,fruit_id FROM reproduction_events WHERE hour_id=? ORDER BY event_key",[hour]);
      if(revision!==ticket)return;
      const list=$("eventList");list.replaceChildren();
      if(!records.length)list.textContent="No events linked to this hour. See reproduction_events for all original timestamps.";
      for(const r of records){
        const item=make("p",r.timestamp_kst+" · "+r.event+" ");
        for(const type of ["flower","fruit"]){
          const n=r[type+"_id"];if(n==null)continue;
          const b=make("button",label(type)+" #"+n);
          b.disabled=!s.choices.has(type)||!(await db.ids(s,type)).includes(n);
          if(revision!==ticket)return;
          b.onclick=()=>change({kind:type,id:n});item.append(b);
        }
        list.append(item);
      }
    }
  }

  async function save(){
    stop();
    const saved=exportData;
    if(!saved)return;
    $("export").disabled=true;
    message("Computing file SHA-256 for the selected records…");
    try{
      const files=await Promise.all(saved.runs.map(async(s,i)=>({
        file:s.file.name,sha256:await s.hash(),branch_tree_sha256:s.meta.branch_tree_sha256,
        geometry_kst:(await dbGeometryStamp(s,saved.selection.hour)),records:saved.rows[i]
      })));
      if(!files.length||saved.runs[0]!==sources[0])return;
      const selection=saved.selection;
      const data={format:"CitrusFSPM selection 1",category:"simulated",timezone:"Asia/Seoul",
        interval:"[start,end)",selection,displayed_file_index:saved.active,field:saved.metric,secondary:saved.context,
        clock:saved.time.map(({hour_id,interval_start_kst,interval_end_kst})=>({hour_id,interval_start_kst,interval_end_kst})),files};
      const a=make("a");
      a.download="CitrusFSPM-"+selection.kind+"-"+(selection.id??"tree")+"-h"+selection.hour+".json";
      a.href=URL.createObjectURL(new Blob([JSON.stringify(data,null,2)],{type:"application/json"}));
      a.click();setTimeout(()=>URL.revokeObjectURL(a.href),10000);
      message("");
    }finally{if(exportData===saved)$("export").disabled=false}
  }

  async function dbGeometryStamp(s,h){
    const [r]=await s.query("SELECT max(timestamp_kst) stamp FROM geometry_intervals WHERE timestamp_kst<=(SELECT interval_start_kst FROM hours WHERE hour_id=?)",[h]);
    return r?.stamp??null;
  }

  $("open").onclick=$("choose").onclick=()=>$("file").click();
  $("compare").onclick=()=>$("secondFile").click();
  for(const key of ["file","secondFile"]){
    $(key).onchange=e=>{const file=e.target.files[0];e.target.value="";open(file,key==="secondFile")};
  }
  document.addEventListener("dragover",e=>e.preventDefault());
  document.addEventListener("drop",e=>{e.preventDefault();if(e.dataTransfer.files.length===1)open(e.dataTransfer.files[0])});
  $("unpair").onclick=()=>{
    const previous=selected();
    epoch++;sources.pop().close();activate(0,false,previous);
  };
  $("branch").onchange=e=>activate(Number(e.target.value));
  $("sourceBtn").onclick=()=>{stop();$("source").open=true;$("source").scrollIntoView()};
  $("hour").oninput=$("hourNumber").onchange=e=>change({hour:Number(e.target.value)});
  $("previous").onclick=()=>change({hour:state.hour-1});
  $("next").onclick=()=>change({hour:state.hour+1});
  $("play").onclick=()=>{
    if(timer){stop();return}
    if(state.hour===selected().total)change({hour:1});
    $("play").textContent="Ⅱ";$("play").title="Pause";$("play").setAttribute("aria-label","Pause");
    timer=setInterval(()=>{if(!drawing)change({hour:state.hour+1},true)},650);
  };
  document.addEventListener("visibilitychange",()=>{if(document.hidden)stop()});
  $("layer").onchange=e=>change({layer:e.target.value});
  $("kind").onchange=e=>change({kind:e.target.value});
  $("entity").onchange=e=>change({id:Number(e.target.value)});
  $("metric").onchange=e=>change({index:Number(e.target.value)});
  $("locate").onclick=()=>canopy?.locate();
  $("fit").onclick=()=>canopy?.fit();
  $("export").onclick=guard(save);
  $("surface").ontoggle=$("eventsDetail").ontoggle=guard(()=>{if(!drawing&&selected())return details(revision)});
})();
