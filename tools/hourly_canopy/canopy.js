"use strict";
(() => {
  const {manifest, flower, peel} = JSON.parse(document.getElementById("dataset").textContent);
  const el = id => document.getElementById(id);
  // The numeric axis is elapsed time in KST. UTC arithmetic here preserves
  // the printed Korean date for visitors in every browser time zone.
  const begin = Date.parse(manifest.start+"T00:00:00Z"), span = 3600000;
  const stamp = h => new Date(begin+h*span).toISOString().slice(0,16);
  const entries = new Map(manifest.months.map(entry => [entry.month, entry]));
  const cache = new Map(), loads = new Map();
  const manifestDownload = el("download-manifest");
  if (manifestDownload) manifestDownload.href = URL.createObjectURL(new Blob([JSON.stringify(manifest,null,2)],{type:"application/json"}));
  const bytesFrom64 = text => Uint8Array.from(atob(text), ch => ch.charCodeAt(0));
  function readGroup(buffer, offset, ids, width, times) {
    const length = ids.length*width*8*times;
    const input = new Uint8Array(buffer, offset, length);
    const restored = new Uint8Array(length);
    const stride = ids.length*width*8;
    for (let slot=0; slot<stride; slot++) {
      let previous=0;
      for (let t=0; t<times; t++) {
        previous ^= input[slot*times+t];
        restored[t*stride+slot] = previous;
      }
    }
    // The pack and supported browsers use IEEE-754 little-endian doubles.
    return {ids, width, values:new Float64Array(restored.buffer), stride:ids.length*width, end:offset+length};
  }
  async function unpack(key, encoded) {
    const entry = entries.get(key);
    const compressed = bytesFrom64(encoded);
    const sum = await crypto.subtle.digest("SHA-256", compressed);
    const hex = Array.from(new Uint8Array(sum), x=>x.toString(16).padStart(2,"0")).join("");
    if (hex!==entry.compressed_sha256) throw Error("Incorrect monthly data checksum");
    const raw = await new Response(new Blob([compressed]).stream().pipeThrough(new DecompressionStream("deflate"))).arrayBuffer();
    const n = new DataView(raw).getUint32(0,true);
    const data = JSON.parse(new TextDecoder().decode(new Uint8Array(raw,4,n)));
    if (data.start!==entry.start || data.hours.length!==entry.states) throw Error("Incorrect monthly date coverage");
    data.wood = readGroup(raw, 4+n, data.wood, 7, data.meshCount);
    data.leaves = readGroup(raw, data.wood.end, data.leaves, 16, data.meshCount);
    if (data.leaves.end!==raw.byteLength) throw Error("Incomplete monthly geometry");
    return data;
  }
  globalThis.CitrusCanopyMonth = (key, encoded) => {
    const pending = loads.get(key);
    if (!pending) return;
    pending.received = true;
    unpack(key, encoded).then(data => {
      cache.set(key,data);
      while (cache.size>2) cache.delete(cache.keys().next().value);
      pending.resolve(data);
    }, pending.reject).finally(()=>loads.delete(key));
  };
  function loadMonth(key) {
    if (cache.has(key)) {
      const value=cache.get(key); cache.delete(key); cache.set(key,value);
      return Promise.resolve(value);
    }
    if (loads.has(key)) return loads.get(key).promise;
    const pending = {};
    pending.promise = new Promise((resolve,reject)=>Object.assign(pending,{resolve,reject}));
    loads.set(key,pending);
    const embedded=el("month-"+key);
    if (embedded) {
      globalThis.CitrusCanopyMonth(key,embedded.textContent);
      return pending.promise;
    }
    // A local classic script works via file:// without a server or network access.
    const tag = document.createElement("script");
    tag.src = "months/"+key+".js";
    const fail = () => {loads.delete(key);pending.reject(Error("Unable to open months/"+key+".js"));};
    tag.onerror = () => {tag.remove();fail();};
    tag.onload = () => {tag.remove();if(!pending.received) fail();};
    document.head.append(tag);
    return pending.promise;
  }

  const {THREE, OrbitControls, RoomEnvironment} = window.CitrusThree;
  const canvas = el("canopy"), renderer = new THREE.WebGLRenderer({canvas,antialias:true});
  renderer.setPixelRatio(Math.min(window.devicePixelRatio||1,2));
  renderer.outputColorSpace=THREE.SRGBColorSpace;
  renderer.toneMapping=THREE.ACESFilmicToneMapping;
  renderer.toneMappingExposure=1.13;
  renderer.shadowMap.enabled=true;
  renderer.shadowMap.type=THREE.PCFSoftShadowMap;
  renderer.shadowMap.autoUpdate=false;
  const scene = new THREE.Scene();scene.background=new THREE.Color("#f5f7f2");
  const camera=new THREE.PerspectiveCamera(36,1,.001,150);camera.up.set(0,0,1);
  const orbit=new OrbitControls(camera,canvas);orbit.enableDamping=false;
  orbit.minDistance=.025;orbit.maxDistance=35;orbit.maxPolarAngle=Math.PI*.84;
  const lamp=new THREE.DirectionalLight("#fff6de",2.2);
  lamp.shadow.mapSize.set(1024,1024);
  lamp.shadow.bias=-.00002;
  lamp.shadow.normalBias=.00025;
  const fill=new THREE.HemisphereLight("#f0f5ed","#b0a78d",1.24);fill.position.z=1;
  scene.add(lamp,lamp.target,fill);
  const ground=new THREE.Mesh(new THREE.PlaneGeometry(1,1),
    new THREE.ShadowMaterial({color:"#51624d",opacity:.27,depthWrite:false}));
  ground.position.z=-.0002;ground.receiveShadow=true;scene.add(ground);
  const envGenerator=new THREE.PMREMGenerator(renderer), room=new RoomEnvironment();
  const envTarget=envGenerator.fromScene(room,.04);scene.environment=envTarget.texture;
  room.dispose();envGenerator.dispose();
  const botany=CitrusMaterials.create(THREE,{textureSize:512,seed:599});
  const shapes=createCitrusOrganShapes(THREE,flower);
  const cylinder=new THREE.CylinderGeometry(1,1,1,10), leaf=shapes.leafGeometry(), fruit=shapes.mandarinGeometry();
  const sphere=new THREE.SphereGeometry(1,12,10);
  const woodMaterial=new THREE.MeshStandardMaterial({color:"#815d41",roughness:.91});
  const stalkMaterial=new THREE.MeshStandardMaterial({color:"#768652",roughness:.85});
  const floral=Object.fromEntries(Object.entries(flower.materials).map(([name,rgb])=>[name,
    new THREE.MeshStandardMaterial({color:new THREE.Color(...rgb.map(x=>x/255)),roughness:.56,side:THREE.DoubleSide})]));
  const woody=new THREE.Group(), blossoms=new THREE.Group(), fruits=new THREE.Group();
  scene.add(woody,blossoms,fruits);
  const bounds=new THREE.Box3();
  let fitPoints=[];
  let fittedSize=0;
  function fit(force) {
    if (bounds.isEmpty()) return;
    const size=bounds.getSize(new THREE.Vector3());
    const centre=bounds.getCenter(new THREE.Vector3());
    const magnitude=size.length();
    if (!force && fittedSize && magnitude/fittedSize>.69 && magnitude/fittedSize<1.4) return;
    const axis=camera.position.clone().sub(orbit.target);
    if (!fittedSize || axis.lengthSq()===0) axis.set(1.2,-1.6,.55);
    axis.normalize();
    const right=new THREE.Vector3().crossVectors(camera.up,axis).normalize();
    const up=new THREE.Vector3().crossVectors(axis,right).normalize();
    // Fit the actual plant in the camera plane. A diagonal of a three-dimensional
    // bounding box leaves a narrow, branching tree unnecessarily small on screen.
    const projected=fitPoints.map(p=>{
      const offset=p.clone().sub(centre);
      return [offset.dot(right),offset.dot(up),offset.dot(axis)];
    });
    const limits=[Infinity,-Infinity,Infinity,-Infinity];
    for(const [x,y] of projected) {
      limits[0]=Math.min(limits[0],x);limits[1]=Math.max(limits[1],x);
      limits[2]=Math.min(limits[2],y);limits[3]=Math.max(limits[3],y);
    }
    const midX=(limits[0]+limits[1])/2,midY=(limits[2]+limits[3])/2;
    centre.addScaledVector(right,midX).addScaledVector(up,midY);
    const tanY=Math.tan(camera.fov*Math.PI/360),tanX=tanY*camera.aspect;
    let distance=.04;
    for(const [x,y,z] of projected) {
      distance=Math.max(distance,z+1.17*Math.abs(x-midX)/tanX,z+1.17*Math.abs(y-midY)/tanY);
    }
    orbit.target.copy(centre);camera.position.copy(centre).addScaledVector(axis,distance);
    orbit.update();fittedSize=magnitude;
  }
  const draw=()=>renderer.render(scene,camera);
  orbit.addEventListener("change",draw);
  function resize() {
    const {width,height}=canvas.getBoundingClientRect();
    if (!width || !height) return;
    renderer.setSize(width,height,false);camera.aspect=width/height;camera.updateProjectionMatrix();
    fit(true);draw();
  }
  new ResizeObserver(resize).observe(canvas);
  let followingFruit=null;
  el("fit").onclick=()=>{followingFruit=null;fit(true);draw();};
  const vector=(values,i=0)=>new THREE.Vector3(values[i],values[i+1],values[i+2]);
  function clear(group) {
    for (const mesh of [...group.children]) {group.remove(mesh);mesh.dispose();}
  }
  function instances(group,geometry,material,items) {
    if (!items.length) return null;
    const mesh=new THREE.InstancedMesh(geometry,material,items.length);
    mesh.castShadow=true;mesh.receiveShadow=true;
    items.forEach((matrix,i)=>mesh.setMatrixAt(i,matrix));
    mesh.instanceMatrix.needsUpdate=true;mesh.computeBoundingSphere();group.add(mesh);
    return mesh;
  }
  function visit(group,mesh,callback) {
    const offset=mesh*group.stride;
    group.ids.forEach((id,i)=>{
      const start=offset+i*group.width;
      if (Number.isFinite(group.values[start])) callback(id,group.values.subarray(start,start+group.width),i);
    });
  }
  let displayedData=null, displayedMesh=-1, displayedPose=-1, current=null, leafCount=0;
  function drawStructure(data,mesh,day) {
    clear(woody);bounds.makeEmpty();fitPoints=[];
    const wood=[], petioles=[], leaves=[], leafRows=[];
    visit(data.wood,mesh,(_,v)=>{
      const base=vector(v),tip=vector(v,3);
      wood.push(shapes.cylinderMatrix(base,tip,v[6]));bounds.expandByPoint(base).expandByPoint(tip);
      fitPoints.push(base,tip);
    });
    visit(data.leaves,mesh,(id,v,position)=>{
      const centre=vector(v),major=vector(v,3),minor=vector(v,6);
      const normal=major.clone().cross(minor).normalize().multiplyScalar(minor.length());
      leaves.push(new THREE.Matrix4().makeBasis(major,minor,normal).setPosition(centre));
      petioles.push(shapes.cylinderMatrix(vector(v,9),vector(v,12),.00035));
      const extent=new THREE.Vector3(...["x","y","z"].map(k=>Math.hypot(major[k],minor[k])+.07*Math.abs(normal[k])));
      bounds.expandByPoint(centre.clone().sub(extent)).expandByPoint(centre.clone().add(extent));
      fitPoints.push(centre.clone().add(major),centre.clone().sub(major),centre.clone().add(minor),centre.clone().sub(minor));
      leafRows.push({id,age_days:day-data.leafBirthDays[position]});
    });
    instances(woody,cylinder,woodMaterial,wood);instances(woody,cylinder,stalkMaterial,petioles);
    botany.applyLeafInstanceVariation(instances(woody,leaf,botany.leafMaterial,leaves),leafRows);
    leafCount=leaves.length;
  }
  function drawFlowers(source) {
    clear(blossoms);
    const groups=new Map();
    for (const [id,radius,centre,normal,base] of source) {
      const row={id,radius_m:radius,kind:"flower"};
      for (const part of shapes.flowerParts(row,{centre,flower_normal:normal,pedicel_base:base})) {
        const key=part.shape+"/"+part.material;
        if (!groups.has(key)) groups.set(key,[]);
        groups.get(key).push(part.matrix);
      }
    }
    for (const [key,matrices] of groups) {
      const [shape,material]=key.split("/");
      instances(blossoms,shape==="cylinder"?cylinder:sphere,floral[material],matrices);
    }
  }
  const vertical=new THREE.Quaternion().setFromUnitVectors(new THREE.Vector3(0,1,0),new THREE.Vector3(0,0,1));
  let previousSites=null, previousFruitOrder="", skinMesh=null, pedicelMesh=null;
  function drawFruit(sites,states) {
    const order=states.map(r=>r[0]).join(",");
    const newSites=sites!==previousSites || order!==previousFruitOrder;
    if (newSites) {
      clear(fruits);skinMesh=null;pedicelMesh=null;
      previousSites=sites;previousFruitOrder=order;
    }
    if (!states.length) return;
    const matrices=[], stems=[], rows=[];
    const points=new Map(sites.map(([id,point,age])=>[id,[point,age]]));
    for (const [id,radius] of states) {
      const [point,age]=points.get(id);
      const base=vector(point),centre=base.clone();centre.z-=radius;
      matrices.push(new THREE.Matrix4().compose(centre,vertical,new THREE.Vector3(radius,radius,radius)));
      const top=centre.clone();top.z+=.8*radius*.98;
      stems.push(shapes.cylinderMatrix(base,top,Math.max(.00045,radius*.04)));
      if (newSites) {
        const colour=CitrusAppearance.atDAFB(peel,age);
        const peelHex=colour.rgb?"#"+colour.rgb.map(v=>v.toString(16).padStart(2,"0")).join(""):null;
        rows.push({id,age_days:age,peelHex});
      }
    }
    if (newSites) {
      pedicelMesh=instances(fruits,cylinder,stalkMaterial,stems);
      skinMesh=instances(fruits,fruit,botany.fruitMaterial,matrices);
      botany.applyFruitAppearance(skinMesh,rows);
    } else {
      for (const [mesh,transforms] of [[skinMesh,matrices],[pedicelMesh,stems]]) {
        transforms.forEach((m,i)=>mesh.setMatrixAt(i,m));
        mesh.instanceMatrix.needsUpdate=true;
        mesh.computeBoundingSphere();
      }
    }
  }
  function illumination(weather) {
    const centre=bounds.getCenter(new THREE.Vector3());
    const extent=Math.max(.35,bounds.getSize(new THREE.Vector3()).length());
    lamp.target.position.copy(centre);
    ground.position.set(centre.x,centre.y,-.0002);ground.scale.setScalar(extent*7);
    lamp.castShadow=Boolean(weather && weather[4]>0);
    if (!weather) {lamp.intensity=.6;lamp.position.copy(centre).add(new THREE.Vector3(2,-1,3));return;}
    const az=weather[3]*Math.PI/180, elev=weather[4]*Math.PI/180;
    lamp.position.set(Math.sin(az)*Math.cos(elev),Math.cos(az)*Math.cos(elev),Math.sin(elev)).multiplyScalar(extent*3).add(centre);
    Object.assign(lamp.shadow.camera,{left:-extent,right:extent,top:extent,bottom:-extent,near:extent*.1,far:extent*6});
    lamp.shadow.camera.updateProjectionMatrix();
    lamp.intensity=elev>0?1.1+1.7*Math.sin(elev):0;
  }
  const format=(v,dec=2)=>v.toLocaleString("en-US",{maximumFractionDigits:dec,minimumFractionDigits:dec});
  let selectedFruit="";
  function locateFruit(recentre) {
    const row=current?.stock.find(r=>r[0]===followingFruit);
    if(!row) {if(followingFruit!==null) fit(true);followingFruit=null;return;}
    const site=displayedData.poses[displayedPose][3].find(r=>r[0]===followingFruit);
    const centre=vector(site[1]);centre.z-=row[1];
    const offset=camera.position.clone().sub(orbit.target);
    if(recentre) offset.normalize().multiplyScalar(row[1]*9);
    orbit.target.copy(centre);camera.position.copy(centre).add(offset);orbit.update();draw();
  }
  el("locate").onclick=()=>{followingFruit=Number(el("fruit-id").value);locateFruit(true);};
  function fruitReadout() {
    const row=current?.stock.find(x=>String(x[0])===el("fruit-id").value);
    if(row) selectedFruit=String(row[0]);
    el("radius").textContent=row?format(row[1]*1000,4)+" mm":"–";
    el("water").textContent=row?format(row[2],5)+" g":"–";
    el("dry").textContent=row?format(row[3],5)+" g":"–";
  }
  el("fruit-id").onchange=()=>{fruitReadout();if(followingFruit!==null) el("locate").click();};
  function updateSelect(stock) {
    const src=stock.map(r=>String(r[0])), menu=el("fruit-id");
    if (menu.dataset.ids!==src.join(",")) {
      menu.replaceChildren(...(stock.length?src.map(id=>new Option(id,id)):[new Option("No attached fruit","")]));
      if (src.includes(selectedFruit)) menu.value=selectedFruit;
      menu.dataset.ids=src.join(",");
    }
    menu.disabled=!src.length;el("locate").disabled=!src.length;fruitReadout();
  }
  let ticket=0,pendingHour=0,playing=false,timer=null;
  const options=Array.from({length:24},(_,h)=>new Option(String(h).padStart(2,"0")+":00",String(h)));
  el("hour").replaceChildren(...options);el("timeline").max=manifest.hours;
  async function show(hour,refit=false) {
    if (!Number.isInteger(hour) || hour<0 || hour>manifest.hours) throw Error("Time is outside the simulation");
    pendingHour=hour;
    const time=stamp(hour), key=hour===manifest.hours?manifest.months.at(-1).month:time.slice(0,7), serial=++ticket;
    const status=el("status");
    if(!cache.has(key)) status.textContent="Opening "+key+"…";
    try {
      const data=await loadMonth(key);if(serial!==ticket) return;
      const [poseIndex,stock,weather]=data.hours[hour-data.start], pose=data.poses[poseIndex];
      const day=Math.floor(hour/24);
      const changed=displayedData!==data || displayedMesh!==pose[0] || Math.floor(current?.hour/24)!==day;
      if (changed) drawStructure(data,pose[0],day);
      if (displayedData!==data || displayedPose!==poseIndex) drawFlowers(pose[2]);
      drawFruit(pose[3],stock);illumination(weather);
      renderer.shadowMap.needsUpdate=true;
      if(changed||refit) fit(refit);
      draw();
      displayedData=data;displayedMesh=pose[0];displayedPose=poseIndex;
      current={hour,time,stock,weather,leafCount,flowerCount:pose[2].length,leafArea:pose[1],mesh:pose[0],month:key};
      if (followingFruit!==null) locateFruit(false);
      el("day").value=time.slice(0,10);el("hour").value=String(hour%24);
      options.forEach((option,h)=>option.disabled=hour===manifest.hours && h!==0);
      el("stamp").textContent=time.replace("T","  ")+" KST";
      el("organ-count").textContent=leafCount.toLocaleString("en-US")+" leaves · "+pose[2].length+" flowers · "+stock.length+" fruit";
      el("leaf-count").textContent=leafCount.toLocaleString("en-US");el("leaf-area").textContent=format(pose[1],4)+" m²";
      el("flower-count").textContent=pose[2].length;el("fruit-count").textContent=stock.length;
      updateSelect(stock);
      el("temp").textContent=weather?format(weather[0],1)+" °C":"–";
      el("rh").textContent=weather?format(weather[1],1)+"%":"–";
      el("ppfd").textContent=weather?format(weather[2],0)+" µmol m⁻² s⁻¹":"–";
      el("timeline").value=hour;el("timeline").setAttribute("aria-valuetext",el("stamp").textContent);
      el("previous").disabled=hour===0;el("next").disabled=hour===manifest.hours;
      status.classList.remove("error");
      status.textContent=hour===manifest.hours?"Closing state · completed 43,824 hours.":
        "KST · branch and leaf geometry updates daily. Fruit size and weather are resolved hourly.";
    } catch(error) {
      if(serial!==ticket) return;
      stop();status.classList.add("error");status.textContent=error.message+
        (manifestDownload?".":". Open the viewer together with its months folder.");
      throw error;
    }
  }
  function stop() {playing=false;clearTimeout(timer);el("play").textContent="Play";el("play").setAttribute("aria-pressed","false");}
  const guardedShow=(h,fit=false)=>show(h,fit).catch(console.error);
  let scrubTimer=null;
  function select(h) {clearTimeout(scrubTimer);stop();return guardedShow(h);}
  async function advance() {
    if(!playing) return;
    await guardedShow(Math.min(manifest.hours,pendingHour+Number(el("step").value)));
    if(!playing||pendingHour===manifest.hours) {stop();return;}
    timer=setTimeout(advance,380);
  }
  el("play").onclick=async ()=>{
    if(playing){stop();return;}
    if(pendingHour===manifest.hours) await guardedShow(0,true);
    playing=true;el("play").textContent="Pause";el("play").setAttribute("aria-pressed","true");advance();
  };
  el("previous").onclick=()=>select(Math.max(0,pendingHour-1));
  el("next").onclick=()=>select(Math.min(manifest.hours,pendingHour+1));
  el("timeline").oninput=()=>{
    stop();clearTimeout(scrubTimer);
    scrubTimer=setTimeout(()=>select(Number(el("timeline").value)),90);
  };
  el("timeline").onchange=()=>select(Number(el("timeline").value));
  function pickDate() {
    const day=el("day").value;
    if(!day || day<manifest.start || day>manifest.end) return;
    const chosen=Math.round((Date.parse(day+"T00:00:00Z")-begin)/span)+Number(el("hour").value);
    select(Math.min(manifest.hours,chosen));
  }
  el("day").onchange=pickDate;el("hour").onchange=pickDate;
  const result=manifest.comparison_with_figure_3;
  el("comparison").textContent="Across "+result.daily_states_compared.toLocaleString("en-US")+
    " daily comparisons, the largest difference in tree dry mass between this replay and the archived Figure 3 run is "+
    format(result.max_abs_daily_difference.total_dry_mass_g,3)+" g.";
  const requested=new URLSearchParams(location.search).get("time");
  let opening=Date.parse("2019-11-15T12:00:00Z");
  if(requested && /^\d{4}-\d\d-\d\dT\d\d:00$/.test(requested)) {
    const t=Date.parse(requested+"Z");if(t>=begin&&t<=begin+manifest.hours*span) opening=t;
  }
  function coordinates(kind,id) {
    const group=displayedData?.[kind];
    if (!group || !["wood","leaves"].includes(kind)) return null;
    const i=group.ids.indexOf(id);
    if(i<0) return null;
    const offset=displayedMesh*group.stride+i*group.width;
    if(!Number.isFinite(group.values[offset])) return null;
    return Array.from(group.values.subarray(offset,offset+group.width));
  }
  globalThis.CitrusHourlyViewer={show, coordinates, get state(){return current;}, get cachedMonths(){return cache.size;}};
  resize();guardedShow(Math.round((opening-begin)/span),true);
})();
