"use strict";

// Dimensions and coordinates are in metres. Lighting, shadows and pick markers
// are display aids only. Never infer a missing organ's position or radius.
function makeCanopy(selectOrgan) {
  const {THREE: T, OrbitControls} = window.CitrusThree;
  const shapes = createCitrusOrganShapes(T);
  const node = id => document.getElementById(id);
  const box = node("scene"), pointer = node("pointer"), hover = node("hover");
  const canvas = document.createElement("canvas"), overlay = document.createElement("canvas");
  overlay.style.pointerEvents = "none";
  overlay.setAttribute("aria-hidden", "true");
  canvas.setAttribute("aria-label", "Saved canopy. Use the organ selectors for keyboard access.");
  box.append(canvas, overlay);
  const ctx = overlay.getContext("2d");
  const scene = new T.Scene(), cam = new T.OrthographicCamera(-1, 1, 1, -1, .001, 50);
  const vec = p => new T.Vector3(...p), direction = vec([1.1, -1.8, .57]).normalize();
  const point = p => Array.isArray(p) && p.length === 3 && p.every(Number.isFinite);
  cam.up.set(0, 0, 1);
  cam.position.copy(direction).multiplyScalar(4);
  const controls = new OrbitControls(cam, canvas), ray = new T.Raycaster();
  controls.minZoom = .4;
  controls.maxZoom = 16;
  controls.zoomSpeed = .8;
  const woodShape = new T.CylinderGeometry(1, 1, 1, 10);
  const fruitShape = shapes.mandarinGeometry();
  const neutral = new T.MeshBasicMaterial({side: T.DoubleSide});
  const wood = new T.MeshLambertMaterial({color: "#785432"});
  const stalk = new T.MeshLambertMaterial({color: "#456d36"});
  const skin = new T.MeshPhongMaterial({shininess: 22});
  const plant = new T.Group(), sun = new T.DirectionalLight(0xfffaed, 2.25);
  const fill = new T.DirectionalLight(0xf1f9ff, .8);
  sun.position.set(2, -3, 5);
  fill.position.set(-3, 1, 1);
  scene.add(plant, sun, fill, new T.HemisphereLight(0xfffdf1, 0xe4ecdb, 1.5));
  let gl, botany, ground, current, selected, width = 0, height = 0, span = 1;
  let picks = [], drag, queuedHover;
  const missing = "#adb5b1";
  const palette = ["#324c91", "#5598b0", "#e1ce73", "#c75327"].map(hex => new T.Color(hex));
  const tint = new T.Color();
  const mode = () => node("renderMode").textContent = gl ? "3D canopy" : "Canopy projection";

  function setup() {
    try {
      const context = canvas.getContext("webgl2", {alpha: true, antialias: true});
      if (!context) return;
      gl = new T.WebGLRenderer({canvas, context, alpha: true, antialias: true});
      botany = CitrusMaterials.create(T, {textureSize: 512, seed: 599});
      botany.leafMaterial.transmission = 0;
      botany.leafMaterial.color.setRGB(1.45, 1.65, 1.65);
      gl.shadowMap.enabled = true;
      gl.shadowMap.type = T.PCFSoftShadowMap;
      sun.castShadow = true;
      sun.shadow.mapSize.set(1024, 1024);
      sun.shadow.bias = -.0002;
      ground = new T.Mesh(new T.PlaneGeometry(1, 1), new T.ShadowMaterial({opacity: .115}));
      ground.receiveShadow = true;
      scene.add(ground);
    } catch {
      // A disabled or unusable WebGL context must not block database inspection.
      gl?.dispose();
      gl = null;
    }
  }
  setup();
  mode();
  canvas.addEventListener("webglcontextlost", () => {
    gl = null;
    canvas.style.opacity = "0";
    mode();
    draw();
  });

  function paint(value, [lo, hi]) {
    if (![value, lo, hi].every(Number.isFinite)) return missing;
    const f = hi === lo ? 1.5 : Math.max(0, Math.min(3, 3 * (value - lo) / (hi - lo)));
    const j = Math.min(2, Math.floor(f));
    return "#" + tint.copy(palette[j]).lerp(palette[j + 1], f - j).getHexString();
  }
  function frost(vitality, assessment) {
    if (vitality === "dead") return "#cf4823";
    if (vitality === "support_lost") return "#78548a";
    if (vitality === "injured") return "#d69534";
    const supported = ["above_freezing", "mortality_assessed", "observed_ordinal_grade", "ordinal_lower_bound"];
    return vitality === "no_confirmed_injury" && supported.includes(assessment) ? "#38836d" : missing;
  }
  function instance(geometry, material, rows) {
    if (!gl || !rows.length) return;
    const mesh = new T.InstancedMesh(geometry, material, rows.length);
    mesh.userData.rows = rows;
    mesh.castShadow = true;
    rows.forEach((r, i) => mesh.setMatrixAt(i, r.matrix));
    plant.add(mesh);
    return mesh;
  }
  function remove(mesh) {
    if (!mesh) return;
    plant.remove(mesh);
    mesh.dispose();
  }
  function clear() {
    for (const m of [...plant.children]) remove(m);
    // Each frame's geometry owns its botanical tint attribute.
    current?.leafMesh?.geometry.dispose();
    current = selected = null;
    picks = [];
  }
  function colour(mesh, material, byValue) {
    if (!gl || !mesh) return;
    mesh.material = material;
    if (!byValue && !mesh.instanceColor) return;
    mesh.userData.rows.forEach((r, i) => mesh.setColorAt(i, tint.set(byValue ? r.color : "#ffffff")));
    mesh.instanceColor.needsUpdate = true;
  }
  const tube = (a, b, radius) => ({a, b, radius, matrix: shapes.cylinderMatrix(vec(a), vec(b), radius)});

  // The caller caches frame objects by their actual geometry timestamp.
  // A new hour in the same frame only changes colours and fruit poses.
  function structure(frame) {
    const sticks = [], blades = [], stalks = [], joints = new Map();
    for (const b of frame.wood || []) {
      if (!point(b.base) || !point(b.tip) || !Number.isFinite(b.radius_m) || b.radius_m <= 0) continue;
      const stick = tube(b.base, b.tip, b.radius_m);
      stick.p = vec(b.base).lerp(vec(b.tip), .5).toArray();
      stick.kind = "stem";
      stick.shoot = b.shoot_id;
      stick.rootstock = b.id === "rootstock" && b.shoot_id === 0;
      sticks.push(stick);
      if (b.shoot_id > 0) joints.set(b.shoot_id + "/" + b.node_rank, b.tip);
    }
    for (const l of frame.leaves || []) {
      if (![l.centre, l.major, l.minor].every(point)) continue;
      const a = vec(l.major), b = vec(l.minor), normal = a.clone().cross(b).normalize().multiplyScalar(b.length());
      const matrix = new T.Matrix4().makeBasis(a, b, normal).setPosition(vec(l.centre));
      blades.push({id: l.id, p: l.centre, major: l.major, minor: l.minor, age_days: l.age_days, kind: "leaf", matrix});
      if (point(l.petiole_start) && point(l.petiole_end)) stalks.push(tube(l.petiole_start, l.petiole_end, .00035));
    }
    const woodMesh = instance(woodShape, wood, sticks);
    instance(woodShape, stalk, stalks);
    const leafMesh = gl && blades.length ? instance(shapes.leafGeometry(), neutral, blades) : null;
    if (leafMesh) botany.applyLeafInstanceVariation(leafMesh, blades);
    return {frame, sticks, blades, stalks, joints, woodMesh, leafMesh};
  }

  function fruitRows(rows, layer, range) {
    const fruits = [], pedicels = [];
    for (const r of rows) {
      const p = r.slice(2, 5);
      if (!point(p)) continue;
      const radius = Number.isFinite(r[5]) && r[5] > 0 ? r[5] / 1000 : null;
      const color = layer === "cross" ?
        (r[9] === 1 ? "#df491c" : r[9] !== 0 ? missing : r[10] === 1 ? "#933759" : r[10] === 0 ? "#e5ab28" : missing) :
        layer === "temp" ? paint(r[7], range) : layer === "natural" ? "#82a533" : missing;
      const fruit = {id: r[1], kind: "fruit", p, radius, color};
      fruits.push(fruit);
      if (radius === null) continue;
      const attach = current.joints.get(r[17] + "/" + r[14]);
      const axis = attach ? vec(attach).sub(vec(p)).normalize() : vec([0, 0, 1]);
      const rot = new T.Quaternion().setFromUnitVectors(vec([0, 1, 0]), axis);
      fruit.matrix = new T.Matrix4().compose(vec(p), rot, vec([radius, radius, radius]));
      // The shared display mesh has a polar radius of 0.8 equatorial radii.
      if (attach) pedicels.push(tube(attach, vec(p).addScaledVector(axis, radius * .8 * .98).toArray(), .00045));
    }
    current.fruits = fruits;
    current.pedicels = pedicels;
    remove(current.fruitMesh);
    remove(current.pedicelMesh);
    current.fruitMesh = instance(fruitShape, skin, fruits.filter(f => f.matrix));
    current.pedicelMesh = instance(woodShape, stalk, pedicels);
    colour(current.fruitMesh, layer === "natural" ? skin : neutral, true);
  }

  function update({frame, leaves = [], fruits = [], shoots = [], id, kind, layer, range, reset}) {
    hover.hidden = pointer.hidden = true;
    const autoFit = reset || !current;
    if (!frame || frame !== current?.frame || reset) {
      clear();
      if (frame) current = structure(frame);
    }
    if (!current || (!current.blades.length && !current.sticks.length)) {
      clear();
      controls.enabled = false;
      node("locate").disabled = true;
      if (node("fit")) node("fit").disabled = true;
      gl?.clear();
      resize();
      return;
    }
    controls.enabled = true;
    if (node("fit")) node("fit").disabled = false;
    layer = layer === "temperature" ? "temp" : layer === "cracking" ? "cross" : layer;
    range = range || [];
    current.layer = layer;
    const natural = layer === "natural" || layer === "cross";
    const leafRows = new Map(leaves.map(r => [r[1], r]));
    for (const l of current.blades) {
      const r = leafRows.get(l.id);
      l.color = natural ? "#548041" : layer === "carbon" ? "#d1dbd0" :
        layer === "frost" ? frost(r?.[7], r?.[8]) : paint(r?.[layer === "light" ? 4 : 2], range);
    }
    colour(current.leafMesh, natural ? botany?.leafMaterial : neutral, !natural);
    const axes = new Map(shoots.filter(r => r[1] > 0).map(r => [r[1], r]));
    // Match the trunk account in viewer.jl wood_stem_id. The root crown also
    // has shoot_id zero but has no independently drawn segment.
    const trunk = shoots.find(r => r[0] === 3 && r[1] === 0);
    const woodLayer = layer === "carbon" || layer === "frost";
    for (const b of current.sticks) {
      const r = b.rootstock ? trunk : axes.get(b.shoot);
      b.id = r?.[0];
      const stored = Number.isFinite(r?.[3]) && Number.isFinite(r?.[4]) ? r[3] + r[4] : null;
      b.color = layer === "carbon" ? paint(stored, range) : layer === "frost" ? frost(r?.[5], r?.[6]) : "#785432";
    }
    colour(current.woodMesh, woodLayer ? neutral : wood, woodLayer);
    fruitRows(fruits, layer, range);
    const candidates = kind === "fruit" ? current.fruits : kind === "leaf" ? current.blades :
      kind === "stem" || kind === "shoot" ? current.sticks : [];
    selected = id == null ? null : candidates.find(o => o.id === id);
    node("locate").disabled = !selected;
    if (autoFit) fit();
    else draw();
  }

  function resize() {
    width = box.clientWidth;
    height = box.clientHeight;
    if (!width || !height) return;
    const ratio = Math.min(2, window.devicePixelRatio || 1);
    gl?.setPixelRatio(ratio);
    gl?.setSize(width, height, false);
    overlay.width = width * ratio;
    overlay.height = height * ratio;
    ctx.setTransform(ratio, 0, 0, ratio, 0, 0);
    const sy = span * Math.max(1, height / width), sx = sy * width / height;
    cam.left = -sx / 2;
    cam.right = sx / 2;
    cam.top = sy / 2;
    cam.bottom = -sy / 2;
    cam.updateProjectionMatrix();
    draw();
  }
  function aim(at, zoom, dir) {
    cam.position.copy(at).addScaledVector(dir, Math.max(4, span));
    controls.target.copy(at);
    cam.far = Math.max(50, 3 * span);
    cam.zoom = zoom;
    cam.lookAt(at);
    cam.updateProjectionMatrix();
    controls.update();
    resize();
  }
  function fit() {
    if (!current) return;
    const bounds = new T.Box3();
    for (const b of current.sticks) {
      bounds.expandByPoint(vec(b.a));
      bounds.expandByPoint(vec(b.b));
    }
    for (const l of current.blades) {
      const d = vec(l.major.map((x, i) => Math.hypot(x, l.minor[i])));
      bounds.expandByPoint(vec(l.p).add(d));
      bounds.expandByPoint(vec(l.p).sub(d));
    }
    for (const f of current.fruits) {
      bounds.expandByPoint(vec(f.p).addScalar(f.radius || 0));
      bounds.expandByPoint(vec(f.p).subScalar(f.radius || 0));
    }
    const centre = bounds.getCenter(new T.Vector3());
    let radius = .025;
    for (const b of current.sticks) {
      radius = Math.max(radius, vec(b.a).distanceTo(centre), vec(b.b).distanceTo(centre));
    }
    for (const l of current.blades) {
      radius = Math.max(radius, vec(l.p).distanceTo(centre) + Math.max(vec(l.major).length(), vec(l.minor).length()));
    }
    for (const f of current.fruits) radius = Math.max(radius, vec(f.p).distanceTo(centre) + (f.radius || 0));
    span = 2.15 * radius;
    if (ground) {
      ground.position.set(centre.x, centre.y, bounds.min.z - .0003);
      ground.scale.setScalar(span * 8);
      Object.assign(sun.shadow.camera, {left: -span, right: span, top: span, bottom: -span, far: 20 * span + 10});
      sun.shadow.camera.updateProjectionMatrix();
    }
    aim(centre, 1, direction);
  }
  function locate() {
    if (selected) aim(vec(selected.p), selected.kind === "fruit" ? 5 : 3.2,
      cam.position.clone().sub(controls.target).normalize());
  }
  function screen(p) {
    const v = vec(p).project(cam);
    return [(v.x + 1) * width / 2, (1 - v.y) * height / 2, v.z];
  }
  function stroke(a, b, color, size) {
    ctx.beginPath();
    ctx.moveTo(a[0], a[1]);
    ctx.lineTo(b[0], b[1]);
    ctx.strokeStyle = color;
    ctx.lineWidth = size;
    ctx.stroke();
  }
  function dot(x, y, size, color, hollow) {
    ctx.beginPath();
    ctx.arc(x, y, size, 0, 2 * Math.PI);
    ctx.fillStyle = hollow ? "#ffffffad" : color;
    ctx.fill();
    ctx.lineWidth = hollow ? 2 : 1.3;
    ctx.strokeStyle = hollow ? color : "#fff";
    ctx.stroke();
  }

  // Fallback uses the same camera and saved organ axes. The 2D hit test
  // follows the projected leaf ellipse, including narrow edge-on leaves.
  function projectTree(scale) {
    for (const b of [...current.sticks, ...current.stalks, ...current.pedicels]) {
      const a = screen(b.a), end = screen(b.b);
      stroke(a, end, b.color || "#456d36", Math.max(.7, 2 * b.radius * scale));
      if (b.id != null) picks.push({o: b, a, end, d: Math.max(4, b.radius * scale)});
    }
    const items = [...current.blades, ...current.fruits].map(o => ({o, xy: screen(o.p)}));
    items.sort((a, b) => b.xy[2] - a.xy[2]);
    for (const {o, xy: [x, y]} of items) {
      if (o.kind === "fruit") {
        if (o.radius === null || current.layer === "cross") continue;
        dot(x, y, scale * o.radius, o.color);
        picks.push({o, x, y, d: Math.max(5, scale * o.radius)});
      } else {
        const axis = u => screen(vec(o.p).add(vec(u)).toArray());
        const a = axis(o.major), b = axis(o.minor);
        const ux = a[0] - x, uy = a[1] - y, vx = b[0] - x, vy = b[1] - y;
        ctx.save();
        ctx.transform(ux, uy, vx, vy, x, y);
        ctx.fillStyle = o.color;
        ctx.beginPath();
        ctx.arc(0, 0, 1, 0, 2 * Math.PI);
        ctx.fill();
        ctx.restore();
        stroke([x - ux, y - uy], a, "#efffc471", .8);
        picks.push({o, x, y, ux, uy, vx, vy});
      }
    }
  }

  function draw() {
    if (!width || !height) return;
    ctx.clearRect(0, 0, width, height);
    picks = [];
    if (!current) {
      ctx.fillStyle = "#526358";
      ctx.font = "14px system-ui";
      ctx.textAlign = "center";
      ctx.fillText("No canopy geometry for this interval.", width / 2, height / 2, width - 10);
      ctx.textAlign = "left";
      return;
    }
    cam.updateMatrixWorld();
    gl?.render(scene, cam);
    const scale = height * cam.zoom / (cam.top - cam.bottom);
    if (!gl) projectTree(scale);
    for (const o of current.fruits) {
      if (current.layer !== "cross" && o.radius !== null) continue;
      const [x, y] = screen(o.p), d = Math.max(5, scale * (o.radius || 0));
      dot(x, y, d, o.color, o.radius === null);
      picks.push({o, x, y, d: d + 3});
    }
    const bar = [.001, .002, .005, .01, .02, .05, .1, .2, .5, 1, 2, 5]
      .filter(m => m * scale < Math.min(width * .22, 100)).pop();
    if (bar) {
      ctx.fillStyle = "rgba(245,249,243,.83)";
      ctx.fillRect(12, height - 40, Math.max(50, bar * scale + 14), 31);
      ctx.lineWidth = 1;
      ctx.strokeStyle = "#486459";
      ctx.fillStyle = "#365349";
      ctx.font = "11px system-ui";
      ctx.beginPath();
      ctx.moveTo(19, height - 20);
      ctx.lineTo(19, height - 15);
      ctx.lineTo(19 + bar * scale, height - 15);
      ctx.lineTo(19 + bar * scale, height - 20);
      ctx.stroke();
      ctx.fillText((bar * 100) + " cm", 18, height - 25);
    }
    pointer.hidden = true;
    if (selected) {
      const [x, y] = screen(selected.p);
      if (x > 0 && y > 0 && x < width && y < height) {
        pointer.style.left = x + "px";
        pointer.style.top = y + "px";
        pointer.className = (x > width * .60 ? "left " : "") + (y < 54 ? "below" : "");
        pointer.firstElementChild.textContent = "#" + selected.id;
        pointer.hidden = false;
      }
    }
  }

  function contains(p, x, y) {
    if (p.a) {
      const dx = p.end[0] - p.a[0], dy = p.end[1] - p.a[1];
      const t = ((x - p.a[0]) * dx + (y - p.a[1]) * dy) / (dx * dx + dy * dy || 1);
      const k = Math.min(1, Math.max(0, t));
      return Math.hypot(x - p.a[0] - k * dx, y - p.a[1] - k * dy) < p.d;
    }
    const dx = x - p.x, dy = y - p.y;
    if (p.d) return Math.hypot(dx, dy) < p.d;
    return Math.hypot(dx, dy) < 3 ||
      Math.hypot(dx * p.vy - dy * p.vx, dy * p.ux - dx * p.uy) <= Math.abs(p.ux * p.vy - p.uy * p.vx);
  }
  function pick(e) {
    if (!current) return;
    const rect = canvas.getBoundingClientRect(), x = e.clientX - rect.left, y = e.clientY - rect.top;
    for (let i = picks.length - 1; i >= 0; i--) if (contains(picks[i], x, y)) return picks[i].o;
    if (!gl) return;
    ray.setFromCamera({x: 2 * x / width - 1, y: 1 - 2 * y / height}, cam);
    const targets = [current.leafMesh, current.fruitMesh, current.woodMesh].filter(Boolean);
    for (const hit of ray.intersectObjects(targets, false)) {
      const obj = hit.object.userData.rows[hit.instanceId];
      if (obj?.id != null) return obj;
    }
  }
  function cancelHover() {
    cancelAnimationFrame(queuedHover);
    hover.hidden = true;
  }
  canvas.addEventListener("pointerdown", e => {
    cancelHover();
    drag = drag ? null : [e.clientX, e.clientY];
  });
  canvas.addEventListener("pointerup", e => {
    if (drag && Math.hypot(e.clientX - drag[0], e.clientY - drag[1]) < 4) {
      const o = pick(e);
      if (o) selectOrgan(o.kind, o.id);
    }
    drag = null;
  });
  canvas.addEventListener("pointercancel", () => { drag = null; });
  canvas.addEventListener("pointerleave", cancelHover);
  canvas.addEventListener("pointermove", e => {
    if (drag || e.pointerType === "touch" || e.buttons) return;
    cancelAnimationFrame(queuedHover);
    queuedHover = requestAnimationFrame(() => {
      const o = pick(e);
      hover.hidden = !o;
      canvas.style.cursor = o ? "pointer" : "grab";
      if (o) {
        hover.textContent = o.kind + " #" + o.id + (o.radius === null ? " · radius unavailable" : "");
        hover.style.left = Math.max(2, Math.min(width - hover.offsetWidth - 2, e.offsetX + 11)) + "px";
        hover.style.top = Math.max(2, e.offsetY - 34) + "px";
      }
    });
  });
  controls.addEventListener("change", draw);
  new ResizeObserver(resize).observe(box);
  return {update, fit, locate};
}
