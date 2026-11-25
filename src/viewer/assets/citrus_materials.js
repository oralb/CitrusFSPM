/* CitrusFSPM botanical appearance. All maps below are original procedural art.
 *
 * API
 *   const look = CitrusMaterials.create(THREE, { textureSize: 1024, seed: 599,
 *     anisotropy: renderer.capabilities.getMaxAnisotropy() });
 *   new THREE.InstancedMesh(leafGeometry, look.leafMaterial, count);
 *   look.applyLeafInstanceVariation(leafMesh, leafRows);
 *   look.applyFruitAppearance(fruitMesh, fruitRows);
 *   look.setLeafDisplayMode("natural"); // "age" / "light" remove natural maps
 *
 * Leaf UVs use u along the major axis, with the midrib at v=0.5. The existing
 * source ellipse is retained. Fruit maps use standard spherical UVs. Attribute
 * attachment changes no positions, normals, matrices, IDs, or source records.
 * Independent meshes with different per-instance data need separate geometries.
 *
 * The default fruit age ramp is only an artistic green-to-orange transition.
 * It is not a phenology function, a calibration, or a maturity measurement.
 * Override fruitRipenessForRow(row) to supply another explicit display scalar.
 * Source PPFD and age overlays keep their existing instanceColor and receive
 * no botanical tint, texture, translucency, or surface-normal perturbation.
 */
(function () {
  "use strict";
  const VERSION = "1.0.0";
  const clamp = (value, low = 0, high = 1) => Math.max(low, Math.min(high, value));
  const lerp = (a, b, t) => a + (b - a) * t;
  const smooth = (value) => { const t = clamp(value); return t * t * (3 - 2 * t); };

  function randomGenerator(seed) {
    let value = seed >>> 0;
    return () => {
      value = (Math.imul(1664525, value) + 1013904223) >>> 0;
      return value / 4294967296;
    };
  }
  function idSeed(value, seed) {
    let hash = seed >>> 0;
    for (const letter of String(value ?? "unknown")) hash = Math.imul(hash ^ letter.charCodeAt(0), 16777619) >>> 0;
    return hash;
  }
  function canvas(width, height) {
    const result = document.createElement("canvas");
    result.width = width; result.height = height;
    return result;
  }
  // A periodic field keeps the fruit longitude seam continuous. Several scales
  // make broad chlorophyll patches independent of the much finer peel glands.
  function noiseField(width, height, cellsX, cellsY, seed) {
    const random = randomGenerator(seed), grid = new Float32Array(cellsX * cellsY);
    for (let i = 0; i < grid.length; i++) grid[i] = random();
    const sample = (x, y) => grid[((y % cellsY + cellsY) % cellsY) * cellsX + ((x % cellsX + cellsX) % cellsX)];
    const result = new Float32Array(width * height);
    for (let y = 0; y < height; y++) {
      const gy = y / height * cellsY, iy = Math.floor(gy), fy = smooth(gy - iy);
      for (let x = 0; x < width; x++) {
        const gx = x / width * cellsX, ix = Math.floor(gx), fx = smooth(gx - ix);
        result[y * width + x] = lerp(lerp(sample(ix, iy), sample(ix + 1, iy), fx),
          lerp(sample(ix, iy + 1), sample(ix + 1, iy + 1), fx), fy);
      }
    }
    return result;
  }
  function imageFromPixels(width, height, callback) {
    const result = canvas(width, height), context = result.getContext("2d"), image = context.createImageData(width, height);
    for (let y = 0; y < height; y++) for (let x = 0; x < width; x++) {
      const rgb = callback(x, y, y * width + x), offset = (y * width + x) * 4;
      image.data[offset] = rgb[0]; image.data[offset + 1] = rgb[1]; image.data[offset + 2] = rgb[2]; image.data[offset + 3] = 255;
    }
    context.putImageData(image, 0, 0);
    return result;
  }
  function normalFromHeight(source, strength, wrapX) {
    const width = source.width, height = source.height,
      pixels = source.getContext("2d").getImageData(0, 0, width, height).data;
    const value = (x, y) => pixels[(clamp(y, 0, height - 1) * width + (wrapX ? (x + width) % width : clamp(x, 0, width - 1))) * 4] / 255;
    return imageFromPixels(width, height, (x, y) => {
      const nx = (value(x - 1, y) - value(x + 1, y)) * strength,
        ny = (value(x, y + 1) - value(x, y - 1)) * strength,
        inverseLength = 1 / Math.hypot(nx, ny, 1);
      return [128 + 127 * nx * inverseLength, 128 + 127 * ny * inverseLength, 128 + 127 * inverseLength];
    });
  }
  function quadraticPoint(points, t) {
    const a = (1 - t) * (1 - t), b = 2 * (1 - t) * t, c = t * t;
    return [a * points[0][0] + b * points[1][0] + c * points[2][0],
      a * points[0][1] + b * points[1][1] + c * points[2][1]];
  }

  function makeLeafCanvases(size, seed) {
    const width = size, height = size / 2, scale = size / 1024,
      broad = noiseField(width, height, 8, 5, seed), fine = noiseField(width, height, 72, 42, seed + 1),
      random = randomGenerator(seed + 2), veins = canvas(width, height), context = veins.getContext("2d");
    context.fillStyle = "black"; context.fillRect(0, 0, width, height);
    context.lineCap = "round"; context.lineJoin = "round";
    const stroke = (points, thickness, intensity) => {
      context.strokeStyle = `rgb(${intensity},${intensity},${intensity})`;
      context.lineWidth = thickness * scale;
      context.beginPath(); context.moveTo(points[0][0] * width, points[0][1] * height);
      context.quadraticCurveTo(points[1][0] * width, points[1][1] * height, points[2][0] * width, points[2][1] * height);
      context.stroke();
    };
    // Secondary veins alternate along the midrib. Their fine branches reconnect
    // toward the margin rather than forming a repeated straight-line ladder.
    for (const side of [-1, 1]) for (let branch = 0; branch < 11; branch++) {
      const start = 0.055 + branch * 0.077 + (side > 0 ? 0.027 : 0) + (random() - 0.5) * 0.014;
      const reach = Math.min(0.145 + random() * 0.037, (1 - start) * 0.67);
      const points = [[start, 0.5], [start + reach * 0.62, 0.5 + side * 0.29], [start + reach, 0.5 + side * (0.43 + random() * 0.035)]];
      for (let twig = 1; twig <= 5; twig++) {
        const t = twig / 6, p = quadraticPoint(points, t), length = 0.025 + random() * 0.026;
        stroke([p, [p[0] + length * 0.52, p[1] - side * 0.008], [Math.min(0.98, p[0] + length), p[1] + side * (0.055 + random() * 0.035)]], 0.45 + random() * 0.35, 54);
        stroke([p, [p[0] + length * 0.55, p[1] - side * 0.014], [Math.min(0.98, p[0] + length * 0.95), p[1] - side * 0.055]], 0.5, 36);
      }
      stroke(points, 1.45 - start * 0.45, 133);
    }
    // A tapering midrib is broadest at the petiole end. It remains subtle in
    // color while its relief catches the changing scene illumination.
    for (let segment = 0; segment < 32; segment++) {
      const x = segment / 32;
      stroke([[x, 0.5], [x + 1 / 64, 0.5], [(segment + 1) / 32, 0.5]], 3.5 * (1 - x) + 0.4, 216);
    }
    const veinPixels = context.getImageData(0, 0, width, height).data;
    const color = imageFromPixels(width, height, (x, y, i) => {
      const v = veinPixels[i * 4] / 255, edge = Math.pow(Math.abs(y / height * 2 - 1), 8),
        patch = (broad[i] - 0.5) * 14 + (fine[i] - 0.5) * 6, vein = Math.pow(v, 0.7);
      return [32 + patch * 0.7 + vein * 25 - edge * 3,
        72 + patch + vein * 29 - edge * 5,
        15 + patch * 0.35 + vein * 8];
    });
    const relief = imageFromPixels(width, height, (x, y, i) => {
      const vein = veinPixels[i * 4] / 255;
      const value = 112 + vein * 61 + (fine[i] - 0.5) * 16 + (broad[i] - 0.5) * 5;
      return [value, value, value];
    });
    const roughness = imageFromPixels(width, height, (x, y, i) => {
      const value = 170 + broad[i] * 31 + fine[i] * 10 - veinPixels[i * 4] * 0.10;
      return [value, value, value];
    });
    return { color, normal: normalFromHeight(relief, 1.45, false), roughness, height: relief };
  }

  function makeFruitCanvases(size, seed) {
    const width = size, height = size / 2, broad = noiseField(width, height, 9, 6, seed),
      middle = noiseField(width, height, 29, 17, seed + 1), fine = noiseField(width, height, 150, 80, seed + 2),
      random = randomGenerator(seed + 3), relief = imageFromPixels(width, height, (x, y, i) => {
        const value = 145 + (middle[i] - 0.5) * 10 + (fine[i] - 0.5) * 7;
        return [value, value, value];
      }), context = relief.getContext("2d"), scale = size / 1024;
    // Shallow depressions with a soft raised lip represent oil-gland surface
    // detail. They are normal/roughness information, never additional geometry.
    const glands = Math.round(5600 * scale * scale);
    for (let i = 0; i < glands; i++) {
      const x = random() * width, y = random() * height, radius = (1.5 + random() * 1.7) * scale;
      for (const offset of [-width, 0, width]) {
        if (x + offset + radius < 0 || x + offset - radius > width) continue;
        const gradient = context.createRadialGradient(x + offset, y, 0, x + offset, y, radius);
        gradient.addColorStop(0, "rgba(75,75,75,0.8)");
        gradient.addColorStop(0.34, "rgba(111,111,111,0.72)");
        gradient.addColorStop(0.66, "rgba(171,171,171,0.40)");
        gradient.addColorStop(1, "rgba(145,145,145,0)");
        context.fillStyle = gradient;
        context.fillRect(x + offset - radius, y - radius, radius * 2, radius * 2);
      }
    }
    const reliefPixels = context.getImageData(0, 0, width, height).data;
    // RGB is a data texture: red controls pigment patching, green controls
    // broad hue modulation, and blue preserves fine gland coloration.
    const pigment = imageFromPixels(width, height, (x, y, i) => [
      255 * (0.70 * broad[i] + 0.30 * middle[i]),
      255 * (0.75 * middle[i] + 0.25 * fine[i]),
      128 + (reliefPixels[i * 4] - 145) * 0.48,
    ]);
    const roughness = imageFromPixels(width, height, (x, y, i) => {
      const value = 177 + middle[i] * 33 + (145 - reliefPixels[i * 4]) * 0.30;
      return [value, value, value];
    });
    return { pigment, normal: normalFromHeight(relief, 2.4, true), roughness, height: relief };
  }

  function installLeafShader(material, uniform) {
    material.onBeforeCompile = (shader) => {
      shader.uniforms.citrusNatural = uniform;
      shader.vertexShader = shader.vertexShader.replace("#include <common>", `#include <common>
        attribute vec3 citrusLeafTint;
        varying vec3 vCitrusLeafTint;`)
        .replace("#include <begin_vertex>", `#include <begin_vertex>
        vCitrusLeafTint = citrusLeafTint;`);
      shader.fragmentShader = shader.fragmentShader.replace("#include <common>", `#include <common>
        uniform float citrusNatural;
        varying vec3 vCitrusLeafTint;`)
        .replace("#include <color_fragment>", `#include <color_fragment>
        if (citrusNatural > 0.5) {
          diffuseColor.rgb *= vCitrusLeafTint;
          if (!gl_FrontFacing) diffuseColor.rgb = diffuseColor.rgb * vec3(1.20, 1.14, 1.20) + vec3(0.010, 0.017, 0.004);
        }`);
    };
    material.customProgramCacheKey = () => "citrus-leaf-" + VERSION;
  }
  function installFruitShader(material, pigment) {
    material.onBeforeCompile = (shader) => {
      shader.uniforms.citrusPigmentMap = { value: pigment };
      shader.vertexShader = shader.vertexShader.replace("#include <common>", `#include <common>
        attribute vec4 citrusFruitAppearance;
        attribute vec3 citrusPeelColour;
        varying vec3 vPeelColour;
        varying vec4 vCitrusFruitAppearance;
        varying vec2 vCitrusFruitUv;`)
        .replace("#include <begin_vertex>", `#include <begin_vertex>
        vCitrusFruitAppearance = citrusFruitAppearance;
        vPeelColour = citrusPeelColour;
        vCitrusFruitUv = uv;`);
      shader.fragmentShader = shader.fragmentShader.replace("#include <common>", `#include <common>
        uniform sampler2D citrusPigmentMap;
        varying vec3 vPeelColour;
        varying vec4 vCitrusFruitAppearance;
        varying vec2 vCitrusFruitUv;`)
        .replace("#include <color_fragment>", `#include <color_fragment>
        vec3 pigment = texture2D(citrusPigmentMap, vec2(fract(vCitrusFruitUv.x + vCitrusFruitAppearance.y), vCitrusFruitUv.y)).rgb;
        float ripeness = vCitrusFruitAppearance.x;
        float poleGreen = smoothstep(0.78, 1.0, vCitrusFruitUv.y) * (1.0 - ripeness) * 0.25;
        float localRipeness = clamp(ripeness + (pigment.r - 0.5) * 0.43 - poleGreen, 0.0, 1.0);
        vec3 green = vec3(0.070, 0.145, 0.005);
        vec3 yellow = vec3(0.85, 0.46, 0.005);
        vec3 orange = vec3(0.90, 0.120, 0.002);
        vec3 peel = mix(green, yellow, smoothstep(0.13, 0.61, localRipeness));
        peel = mix(peel, orange, smoothstep(0.58, 0.96, localRipeness));
        if (vCitrusFruitAppearance.w > 0.5) peel = vPeelColour;
        peel *= 0.91 + 0.13 * pigment.g + 0.04 * (pigment.b - 0.5);
        float calyxReach = 0.035 + 0.012 * cos(vCitrusFruitUv.x * 31.4159265);
        float calyx = smoothstep(1.0 - calyxReach - 0.004, 1.0 - calyxReach, vCitrusFruitUv.y);
        peel = mix(peel, vec3(0.022, 0.060, 0.006), calyx);
        diffuseColor.rgb *= peel * vCitrusFruitAppearance.z;
        `);
    };
    material.customProgramCacheKey = () => "citrus-fruit-" + VERSION;
  }

  function create(THREE, options = {}) {
    if (!THREE?.CanvasTexture || !THREE?.MeshPhysicalMaterial) throw new Error("CitrusMaterials requires the viewer's local Three.js runtime");
    const requestedSize = options.textureSize ?? 1024;
    if (![256, 512, 1024, 2048].includes(requestedSize)) throw new Error("textureSize must be 256, 512, 1024, or 2048");
    const seed = Number.isFinite(options.seed) ? options.seed >>> 0 : 599,
      textures = [], leafCanvases = makeLeafCanvases(requestedSize, seed), fruitCanvases = makeFruitCanvases(requestedSize, seed + 100),
      ripeningDays = options.fruitDisplayRipeningDays ?? [100, 240];
    if (!Array.isArray(ripeningDays) || ripeningDays.length !== 2 || !ripeningDays.every(Number.isFinite) || ripeningDays[1] <= ripeningDays[0])
      throw new Error("fruitDisplayRipeningDays must be an increasing pair of display ages");
    function texture(source, isColor = false, repeat = false) {
      const result = new THREE.CanvasTexture(source);
      result.colorSpace = isColor ? THREE.SRGBColorSpace : THREE.NoColorSpace;
      result.wrapS = repeat ? THREE.RepeatWrapping : THREE.ClampToEdgeWrapping;
      result.wrapT = THREE.ClampToEdgeWrapping;
      result.anisotropy = clamp(options.anisotropy ?? 4, 1, 8);
      textures.push(result); return result;
    }
    const leafMaps = {
      color: texture(leafCanvases.color, true), normal: texture(leafCanvases.normal),
      roughness: texture(leafCanvases.roughness), height: texture(leafCanvases.height),
    };
    const fruitMaps = {
      pigment: texture(fruitCanvases.pigment, false, true), normal: texture(fruitCanvases.normal, false, true),
      roughness: texture(fruitCanvases.roughness, false, true), height: texture(fruitCanvases.height, false, true),
    };
    const leafMaterial = new THREE.MeshPhysicalMaterial({
      color: "#ffffff", map: leafMaps.color, normalMap: leafMaps.normal, normalScale: new THREE.Vector2(0.48, 0.48),
      roughness: 0.49, roughnessMap: leafMaps.roughness, metalness: 0,
      clearcoat: 0.24, clearcoatRoughness: 0.32, side: THREE.DoubleSide,
      transmission: 0.025, thickness: 0.00030, ior: 1.43,
      sheen: 0.06, sheenColor: new THREE.Color("#416b1d"),
    });
    const fruitMaterial = new THREE.MeshPhysicalMaterial({
      color: "#ffffff", normalMap: fruitMaps.normal, normalScale: new THREE.Vector2(0.62, 0.62),
      roughness: 0.52, roughnessMap: fruitMaps.roughness, metalness: 0,
      clearcoat: 0.22, clearcoatRoughness: 0.31, ior: 1.45,
    });
    const naturalUniform = { value: 1 };
    installLeafShader(leafMaterial, naturalUniform);
    installFruitShader(fruitMaterial, fruitMaps.pigment);
    leafMaterial.defaultAttributeValues = { ...leafMaterial.defaultAttributeValues, citrusLeafTint: [1, 1, 1] };
    fruitMaterial.defaultAttributeValues = { ...fruitMaterial.defaultAttributeValues, citrusFruitAppearance: [0, 0, 1, 0] };

    function applyLeafInstanceVariation(mesh, rows = mesh?.userData?.rows || []) {
      if (!mesh) return;
      if (rows.length !== mesh.count) throw new Error("Leaf appearance rows must match the source instance count");
      const values = new Float32Array(rows.length * 3);
      rows.forEach((row, index) => {
        const random = randomGenerator(idSeed(row.id, seed)), age = Number.isFinite(row.age_days) ? row.age_days : null,
          young = age === null ? 0 : 1 - smooth(age / 45), variation = 0.94 + random() * 0.13;
        values.set([variation * (1 + young * 0.19), variation * (1 + young * 0.12), variation * (1 + young * 0.04)], index * 3);
      });
      mesh.geometry.setAttribute("citrusLeafTint", new THREE.InstancedBufferAttribute(values, 3));
    }
    function fruitAppearanceForRow(row) {
      const ageDays = Number.isFinite(row.age_days) ? row.age_days : null;
      const supplied = typeof options.fruitRipenessForRow === "function" ? options.fruitRipenessForRow(row) : null;
      const ripeness = Number.isFinite(supplied) ? clamp(supplied)
        : ageDays === null ? 0 : smooth((ageDays - ripeningDays[0]) / (ripeningDays[1] - ripeningDays[0]));
      return { ageDays, visualRipeness: ripeness, role: "illustrative appearance only",
        basis: Number.isFinite(supplied) ? "caller-supplied display scalar" : ageDays === null ? "age unavailable; neutral green display" : "source age with an uncalibrated display ramp" };
    }
    function applyFruitAppearance(mesh, rows = mesh?.userData?.rows || []) {
      if (!mesh) return;
      if (rows.length !== mesh.count) throw new Error("Fruit appearance rows must match the source instance count");
      const values = new Float32Array(rows.length * 4), colours = new Float32Array(rows.length * 3), appearances = [];
      rows.forEach((row, index) => {
        const random = randomGenerator(idSeed(row.id, seed + 9)), appearance = fruitAppearanceForRow(row);
        const hasColour = typeof row.peelHex === "string" && /^#[0-9a-f]{6}$/i.test(row.peelHex);
        if (hasColour) new THREE.Color(row.peelHex).toArray(colours, index * 3);
        values.set([appearance.visualRipeness, random(), 0.96 + random() * 0.08, Number(hasColour)], index * 4);
        appearances.push({ id: row.id, ...appearance });
      });
      mesh.geometry.setAttribute("citrusPeelColour", new THREE.InstancedBufferAttribute(colours, 3));
      mesh.geometry.setAttribute("citrusFruitAppearance", new THREE.InstancedBufferAttribute(values, 4));
      mesh.userData.citrusAppearance = appearances;
    }
    function setLeafDisplayMode(mode) {
      const natural = mode === "natural";
      naturalUniform.value = natural ? 1 : 0;
      leafMaterial.map = natural ? leafMaps.color : null;
      leafMaterial.normalMap = natural ? leafMaps.normal : null;
      leafMaterial.roughnessMap = natural ? leafMaps.roughness : null;
      leafMaterial.color.set("#ffffff");
      leafMaterial.transmission = natural ? 0.025 : 0;
      leafMaterial.clearcoat = natural ? 0.24 : 0;
      leafMaterial.sheen = natural ? 0.06 : 0;
      leafMaterial.roughness = natural ? 0.49 : 0.8;
      leafMaterial.needsUpdate = true;
    }
    const metadata = Object.freeze({
      version: VERSION, source: "Original deterministic code-generated botanical maps; no reference-image pixels",
      geometry: "Unmodified source mesh positions and instance transforms; surface-normal maps are display-only",
      optical_role: "Illustrative PBR appearance, not measured reflectance, transmittance, or physiological PPFD",
      fruit_color_role: "DAFB-indexed Aoshima peel CCI and illustrative sRGB when dated; green calyx is a display convention",
      fruit_display_ripening_days: [...ripeningDays], missing_fruit_age: "Neutral green display; no age inferred",
      leaf_age_role: "Subtle illustrative young-leaf tint, not a measured pigment model",
      texture_size: [requestedSize, requestedSize / 2], seed,
    });
    return { leafMaterial, fruitMaterial, leafMaps, fruitMaps, metadata,
      applyLeafInstanceVariation, applyFruitAppearance, fruitAppearanceForRow, setLeafDisplayMode,
      dispose() { leafMaterial.dispose(); fruitMaterial.dispose(); textures.forEach((item) => item.dispose()); } };
  }
  globalThis.CitrusMaterials = Object.freeze({ VERSION, create });
})();

// Shared organ silhouettes for seasonal scenes and the hourly canopy.
globalThis.createCitrusOrganShapes = function (THREE, flowerGeometry) {
  const quaternion = new THREE.Quaternion(), yAxis = new THREE.Vector3(0, 1, 0);
  function mandarinSurfacePoint(x, y, z) {
    const pole = Math.abs(y), angle = Math.atan2(z, x);
    const rib = 1 + 0.035 * pole * pole * (1 - pole) * Math.sin(9 * angle + 0.3);
    const dimple = Math.sign(y) * 0.065 * pole ** 12;
    return [x * rib, 0.865 * y - dimple, z * rib];
  }
  // Display-only silhouette. The model supplies the centre and equatorial radius.
  function mandarinGeometry() {
    const skin = new THREE.SphereGeometry(1, 48, 32);
    const points = skin.getAttribute("position");
    for (let i = 0; i < points.count; i++) {
      points.setXYZ(i, ...mandarinSurfacePoint(points.getX(i), points.getY(i), points.getZ(i)));
    }
    skin.computeVertexNormals();
    return skin;
  }
  function leafGeometry() {
    const vertices = [],
      uv = [],
      indices = [],
      nx = 32,
      ny = 12;
    for (let i = 0; i <= nx; i++) {
      // Angle-spaced stations preserve the source ellipse while resolving tips
      // smoothly; the small interior curl vanishes at the entire source rim.
      const x = Math.sin(-Math.PI / 2 + (Math.PI * i) / nx),
        w = Math.sqrt(Math.max(0, 1 - x * x));
      for (let j = 0; j <= ny; j++) {
        const y = -1 + (2 * j) / ny;
        vertices.push(x, y * w, 0.07 * (1 - x * x) * (1 - y * y));
        uv.push((x + 1) / 2, j / ny);
      }
    }
    for (let i = 0; i < nx; i++)
      for (let j = 0; j < ny; j++) {
        const a = i * (ny + 1) + j,
          b = a + ny + 1;
        indices.push(a, b, a + 1, b, b + 1, a + 1);
      }
    const geometry = new THREE.BufferGeometry();
    geometry.setAttribute(
      "position",
      new THREE.Float32BufferAttribute(vertices, 3),
    );
    geometry.setAttribute("uv", new THREE.Float32BufferAttribute(uv, 2));
    geometry.setIndex(indices);
    geometry.computeVertexNormals();
    return geometry;
  }
  function cylinderMatrix(base, tip, radius) {
    const direction = tip.clone().sub(base),
      length = direction.length();
    quaternion.setFromUnitVectors(yAxis, direction.normalize());
    return new THREE.Matrix4().compose(
      base.clone().add(tip).multiplyScalar(0.5),
      quaternion,
      new THREE.Vector3(radius, length, radius),
    );
  }
  function flowerParts(row, raw) {
    const origin = new THREE.Vector3(...(raw.centre ?? [row.centre_x,row.centre_y,row.centre_z])),
      R = row.radius_m,
      rule = flowerGeometry.orientation;
    let normal = raw.flower_normal
      ? new THREE.Vector3(...raw.flower_normal).normalize()
      : null;
    if (!normal) {
      const az =
          ((Number(row.id) - rule.fallback_id_origin) *
            rule.fallback_azimuth_per_id_deg *
            Math.PI) /
          180,
        el = (rule.fallback_elevation_deg * Math.PI) / 180;
      normal = new THREE.Vector3(
        Math.cos(el) * Math.cos(az),
        Math.cos(el) * Math.sin(az),
        Math.sin(el),
      );
    }
    let u = new THREE.Vector3(0, 0, 1).cross(normal);
    if (u.length() < 1e-10) u.set(1, 0, 0);
    u.normalize();
    const v = normal.clone().cross(u);
    const position = (p) =>
      origin
        .clone()
        .addScaledVector(u, p[0] * R)
        .addScaledVector(v, p[1] * R)
        .addScaledVector(normal, p[2] * R);
    const direction = (p) =>
      u
        .clone()
        .multiplyScalar(p[0])
        .addScaledVector(v, p[1])
        .addScaledVector(normal, p[2]);
    const parts = [];
    let components = flowerGeometry.components;
    if (row.kind === "ovary") {
      components = components.filter(p => p.name === "ovary" || p.material === "calyx");
    }
    if (row.kind === "bud") {
      const form = {51:[0.60,0.22,0.90],55:[0.90,0.34,0.78],56:[1.20,0.42,0.50],59:[1.90,0.375,0.26]}[raw.bbch];
      if (!form) return [];
      const [h,w,cover] = form;
      const budPart = (height, radius, material) => ({shape:"ellipsoid",material,centre:[0,0,height/2],
        axes:[[1,0,0],[0,1,0],[0,0,1]],radii:[radius,radius,height/2]});
      components = [budPart(h,w,raw.bbch<56?"calyx":"petal"),budPart(h*cover,w*1.08,"calyx")];
    }
    for (const p of components) {
      let matrix;
      if (p.shape === "cylinder")
        matrix = cylinderMatrix(position(p.base), position(p.tip), p.radius * R);
      else {
        const axes = p.axes.map((a, i) =>
          direction(a).multiplyScalar(p.radii[i] * R),
        );
        matrix = new THREE.Matrix4().makeBasis(...axes);
        matrix.setPosition(position(p.centre));
      }
      parts.push({ shape: p.shape, material: p.material, matrix, row });
    }
    if (raw.pedicel_base) {
      const p = flowerGeometry.pedicel;
      parts.push({
        shape: "cylinder",
        material: p.material,
        matrix: cylinderMatrix(
          new THREE.Vector3(...raw.pedicel_base),
          origin,
          p.radius_ratio_to_flower_radius * R,
        ),
        row,
      });
    }
    return parts;
  }
  return {mandarinSurfacePoint, mandarinGeometry, leafGeometry, cylinderMatrix, flowerParts};
};
