"use strict";
// The payload contains CSV bytes, not a second hidden geometry representation.
const DATA = JSON.parse(document.getElementById("csv-payload").textContent),
  $ = (id) => document.getElementById(id);
// Historical source prose is evidence, not UI copy. Preserve it in the payload
// and downloads; do not guess a scientific translation or show mixed UI languages.
const containsKorean = (value) => /[\u1100-\u11ff\u3130-\u318f\uac00-\ud7af]/u.test(String(value));
const displayText = (value) => containsKorean(value)
  ? "[Original-language text preserved in JSON download]"
  : String(value);
function englishRecordPreview(value) {
  if (typeof value === "string") return displayText(value);
  if (Array.isArray(value)) return value.map(englishRecordPreview);
  if (value && typeof value === "object")
    return Object.fromEntries(Object.entries(value).map(([key, item]) =>
      [displayText(key), englishRecordPreview(item)],
    ));
  return value;
}
function downloadJSON(value, filename) {
  const url = URL.createObjectURL(new Blob([JSON.stringify(value, null, 2) + "\n"], {type: "application/json"}));
  const link = document.createElement("a");
  link.href = url;
  link.download = filename;
  link.click();
  setTimeout(() => URL.revokeObjectURL(url), 1000);
}
const { THREE, OrbitControls, RoomEnvironment } = window.CitrusThree;
const Clock = globalThis.CitrusPlayback;
if (!Clock) throw new Error("The offline playback clock is missing");
const numericColumns = new Set([
  "frame",
  "source_index",
  "time_h",
  "leaf_count",
  "flower_count",
  "bud_count",
  "ovary_count",
  "fruit_count",
  "total_c_g",
  "total_dry_mass_g",
  "leaf_area_m2",
  "harvest_count",
  "nsc_c_g",
  "stem_structural_c_g",
  "stem_sugar_c_g",
  "stem_starch_c_g",
  "stem_nsc_c_g",
  "stem_age_days",
  "stem_organ_count",
  "radius_m",
  "area_m2",
  "dry_mass_g",
  "carbon_g",
  "water_g",
  "age_days",
  "capacity",
  "hour",
  "absorbed_ppfd",
  "leaf_temperature_C",
  "solar_elevation_deg",
  "solar_azimuth_deg",
  "solar_sample_hour",
  "diffuse_fraction",
  "latitude_deg",
  "longitude_deg",
  "albedo_strain_pct",
  "flavedo_strain_pct",
  "precipitation_mm",
  "strain_threshold_pct",
  "control_albedo_strain_pct",
  "control_flavedo_strain_pct",
  "radius_mm",
  "vascular_water_g", "surface_loss_g", "rind_C", "core_C", "local_vascular_psi_mpa",
  ...[24, 48, 72].flatMap(h => ["albedo", "flavedo"].map(layer => layer + "_strain_pct_" + h + "h")),
  "supply_psi_mpa",
  "pulp_water_g",
  "control_pulp_water_g",
]);
// RFC4180 scanner supports quoted JSON and embedded newlines; empty stays unknown.
function parseCSV(text) {
  const records = [];
  let row = [],
    cell = "",
    quoted = false;
  for (let i = 0; i < text.length; i++) {
    const c = text[i];
    if (quoted) {
      if (c === '"' && text[i + 1] === '"') {
        cell += '"';
        i++;
      } else if (c === '"') quoted = false;
      else cell += c;
    } else if (c === '"') quoted = true;
    else if (c === ",") {
      row.push(cell);
      cell = "";
    } else if (c === "\n") {
      row.push(cell);
      records.push(row);
      row = [];
      cell = "";
    } else if (c !== "\r") cell += c;
  }
  if (cell || row.length) {
    row.push(cell);
    records.push(row);
  }
  const header = records.shift() || [];
  return records
    .filter((r) => r.length === header.length)
    .map((r) =>
      Object.fromEntries(
        header.map((k, i) => [
          k,
          r[i] === ""
            ? null
            : numericColumns.has(k) || /_(x|y|z)$/.test(k)
              ? Number(r[i])
              : r[i],
        ]),
      ),
    );
}
async function inflate(entry) {
  const bytes = Uint8Array.from(atob(entry.deflate_base64), (c) =>
    c.charCodeAt(0),
  );
  return new Response(
    new Blob([bytes]).stream().pipeThrough(new DecompressionStream("deflate")),
  ).text();
}
const vector = (row, key) =>
  new THREE.Vector3(...["x", "y", "z"].map((a) => row[key + "_" + a] ?? 0));
const number = (v, d = 2) =>
  Number.isFinite(v)
    ? v.toLocaleString("en-US", { maximumFractionDigits: d })
    : "Not recorded";
const csvCache = new Map(),
  frameChunk = new Map();
DATA.chunks.forEach((chunk, i) =>
  chunk.frames.forEach((frame) => frameChunk.set(frame, i)),
);
let frames = [],
  rows = [],
  currentIndex = 0,
  selected = null,
  selectedWoodId = null,
  requestNumber = 0,
  playing = null,
  leafLight = [],
  hour = 12,
  renderedCounts = {},
  activeChunk = null;
const lightCache = new Map();
const temperatureChunks = new Map(
  (DATA.optional_csv["leaf_temperature_hourly.csv"]?.chunks ?? []).map((chunk) => [chunk.date, chunk]),
);
const temperatureCache = new Map();
const forcingByHour = new Map();
const woodHistoryByStem = new Map();
const renderSolarPanel = CitrusSolarView.createPanel(document);
let solarSite;
let woodDisplayState = null;
let lightingState = null,
  lightOverlayState = null;
let currentLeafPpfd = new Map();
let temperatureOverlayState = null;
let currentLeafTemperature = new Map();
let playbackTimeline = [], cursorMs = null, anchorMs = null,
  playbackStepCount = 0, previewPhase = 0, lightPreviewMs = null,
  playbackBusy = false, playbackRevision = 0, playbackStarting = false, playbackStartToken = 0;
const GROWTH_STEP_REAL_MS = 1000, DISPLAY_DAY_MS = 86400000;
let nextGrowthDeadlineMs = null, lightAnimationMode = null,
  lightAnimationStartMs = 0, lightAnimationFromMs = 0, lightAnimationToMs = 0,
  lightAnimationDailyCycle = false,
  lastLightRenderMs = -Infinity, fixedDisplayMinute = 12 * 60, manualTimeSelected = false;
let sparseTimeline = false, defaultPlaybackUnit = "day";
let crackingDemo = null, crackingSample = null, peelCrackMesh = null;
const crackingCases = new Map();
let selectedRindRequest = 0;
function canopyRindCase(id, source, hours) {
  const samples = source.map((row, index) => {
    const epochMs = Date.parse(row.interval_end_kst + "+09:00");
    const sample = { ...row, epochMs, index, strain_threshold_pct: 10 };
    for (const layer of ["albedo", "flavedo"]) {
      sample[layer + "_strain_pct"] = row[layer + "_strain_pct_" + hours + "h"];
      const crossed = row[layer + "_crossed_" + hours + "h"];
      if (!Number.isFinite(sample[layer + "_strain_pct"]) || !["true", "false"].includes(crossed))
        throw new Error("Invalid stored canopy strain or threshold flag");
      sample[layer + "_torn"] = crossed === "true";
    }
    return sample;
  });
  if (!samples.length || samples.some((s,i) => !Number.isFinite(s.epochMs) || (i && s.epochMs - samples[i-1].epochMs !== 3600000)))
    throw new Error("Invalid hourly coverage for attached fruit " + id);
  const events = { albedo: samples.find(s => s.albedo_torn), flavedo: samples.find(s => s.flavedo_torn) };
  return { coupled: true, hours, samples, events, fruitId: id,
    maximumRadius: samples.reduce((m,s) => Math.max(m,s.radius_mm),0) };
}
let fruitExplorer = null, fruitIndex = new Map();
const dayNightEnabled = () => $("animate-day-night").checked;
const clockTimestamp = (epochMs) => new Date(epochMs + 9 * 3600000).toISOString().slice(0, 19);
const geometryTimestampCache = new Map();
// Exact-window snapshots may retain an earlier geometry mesh. Keep that source
// fact distinct from the saved endpoint state and the virtual playback clock.
function geometryTimestamp() {
  if (!geometryTimestampCache.has(currentIndex)) {
    let retained = null;
    try { retained = JSON.parse(frames[currentIndex]?.record_json || "{}").geometry_timestamp_kst; }
    catch { /* Historical records may omit optional sampling metadata. */ }
    geometryTimestampCache.set(currentIndex, typeof retained === "string" && retained
      ? retained : playbackTimeline[currentIndex]?.timestampKst || null);
  }
  return geometryTimestampCache.get(currentIndex);
}
function lightClockMs() {
  if (!playbackTimeline.length) return null;
  if (dayNightEnabled() && !manualTimeSelected) return lightPreviewMs ?? cursorMs;
  const midnight = Date.parse(frames[currentIndex].date + "T00:00:00+09:00");
  return midnight + fixedDisplayMinute * 60000;
}
function measurementSuppression() {
  if (isTimestampedEndpoint()) return "endpoint";
  const time = lightClockMs();
  if (time !== null && Clock.dateKst(time) !== frames[currentIndex]?.date)
    return "geometry_date_mismatch";
  return null;
}
function temperatureMatchesGeometry(date) {
  // A partial-day endpoint can retain the very mesh that was traced earlier
  // on that date. Its selected hour may still have a valid temperature row.
  const geometryDate = geometryTimestamp()?.slice(0, 10) ?? frames[currentIndex]?.date;
  return date === geometryDate;
}
function playbackInterval() {
  const count = Number($("playback-step").value), unit = $("playback-unit").value;
  const valid = Number.isSafeInteger(count) && count > 0 && ["hour", "day", "month", "year"].includes(unit);
  $("playback-step").setCustomValidity(valid ? "" : "Enter a positive whole-number interval.");
  $("playback-step").setAttribute("aria-invalid", String(!valid));
  return valid ? { count, unit } : null;
}
function playbackAtEnd(interval = playbackInterval()) {
  if (!playbackTimeline.length) return false;
  return cursorMs >= playbackTimeline.at(-1).epochMs;
}
function syncAnimatedHour() {
  const control = $("hour"), time = lightClockMs();
  control.disabled = Boolean(playing) || playbackStarting;
  if (time === null) return;
  hour = Clock.hourKst(time);
  // Preserve partially edited native time segments until the user commits or
  // leaves the input. The minutes are always stored in 24-hour KST.
  if (control.disabled || document.activeElement !== control)
    control.value = clockTimestamp(time).slice(11, 16);
}
function playbackState() {
  const interval = playbackInterval(), lightTime = lightClockMs();
  return {
    cursor_ms: cursorMs,
    cursor_timestamp_kst: cursorMs === null ? null : clockTimestamp(cursorMs),
    geometry_index: currentIndex,
    state_timestamp_kst: playbackTimeline[currentIndex]?.timestampKst || null,
    geometry_timestamp_kst: geometryTimestamp(),
    light_clock_ms: lightTime,
    light_clock_timestamp_kst: lightTime === null ? null : clockTimestamp(lightTime),
    display_hour: hour,
    interval_count: interval?.count ?? null,
    interval_unit: interval?.unit ?? null,
    default_interval_unit: defaultPlaybackUnit,
    sparse_timeline: sparseTimeline,
    growth_step_real_ms: GROWTH_STEP_REAL_MS,
    next_growth_deadline_ms: nextGrowthDeadlineMs,
    light_animation_mode: lightAnimationMode,
    light_cycle_compressed: lightAnimationDailyCycle && lightPreviewMs !== null,
    fixed_display_minute: fixedDisplayMinute,
    fractional_light_hour: lightTime === null ? null : ((lightTime + 9 * 3600000) % DISPLAY_DAY_MS + DISPLAY_DAY_MS) % DISPLAY_DAY_MS / 3600000,
    animate_day_night: dayNightEnabled(),
    light_preview: lightPreviewMs !== null,
    preview_phase: previewPhase,
    step_count: playbackStepCount,
    anchor_ms: anchorMs,
    playing: Boolean(playing) || playbackStarting,
    at_end: playbackAtEnd(interval),
  };
}
function updatePlaybackReadouts() {
  if (!playbackTimeline.length || cursorMs === null) return;
  updateCrackingDemo();
  fruitExplorer?.update(cursorMs, rows);
  $("playback-time").textContent = Clock.formatKst(cursorMs);
  $("geometry-time").dataset.timestampKst = geometryTimestamp();
  $("geometry-legacy-hour").textContent = frameTimestamp(frames[currentIndex]) ? "" : " 00:00 KST";
  const retained = geometryTimestamp(), state = playbackTimeline[currentIndex].timestampKst;
  $("retained-geometry-time").textContent = retained !== state
    ? " · Geometry retained from " + retained.replace("T", " ").replace(/(\d{2}:\d{2}):00$/, "$1") + " KST"
    : "";
  const phase = lightingState ? (lightingState.elevation_deg > 0 ? "Daylight" : "Night") : "";
  const interval = playbackInterval(), active = Boolean(playing) || playbackStarting,
    next = playbackTimeline[currentIndex + 1];
  const progress = active ? `Playing · saved state ${currentIndex + 1} of ${frames.length}`
    : playbackAtEnd(interval) ? "End of saved states · Play restarts from the beginning" : "Paused";
  $("playback-light-time").textContent = "Light · " + Clock.formatKst(lightClockMs());
  const illumination = lightAnimationMode !== null
    ? `${phase} · sunlight moving${lightAnimationMode === "idle" ? "; growth paused" : " between growth steps"}`
    : dayNightEnabled() && lightPreviewMs !== null
      ? `${phase} · sunlight paused`
      : dayNightEnabled() && !manualTimeSelected ? `${phase} · light at playback time`
      : `Display lighting fixed at ${clockTimestamp(lightClockMs()).slice(11, 16)} KST`;
  $("playback-status").textContent = progress + " · " + illumination;
  const unitName = interval ? interval.unit + (interval.count === 1 ? "" : "s") : "interval";
  $("playback-help").textContent = next && cursorMs < next.epochMs
    ? `Every real second advances ${interval?.count ?? "the selected"} ${unitName}. The saved tree is held until ${Clock.formatKst(next.epochMs)}; unsaved growth is not interpolated.`
    : "One selected calendar interval advances per real second. Unsaved growth is not interpolated.";
}

function drawFruitSection(sample) {
  const section = $("cracking-section"), context = section.getContext("2d");
  const radiusRatio = sample.radius_mm > 0 ? sample.radius_mm / crackingDemo.maximumRadius : 1;
  const centreX = 180, centreY = 149, width = 139 * radiusRatio, height = 112 * radiusRatio;
  context.clearRect(0, 0, section.width, section.height);
  const peel = context.createLinearGradient(65, 35, 298, 253);
  peel.addColorStop(0, "#f3a449");
  peel.addColorStop(1, "#a95023");
  const flesh = context.createRadialGradient(145, 109, 8, 180, 149, 147);
  flesh.addColorStop(0, "#ffcb69");
  flesh.addColorStop(1, "#e67627");
  for (const [ratio, color, outline] of [
    [1, peel, "#86431f"], [0.943, "#fff0c8", "#b67945"], [0.80, flesh, "#b56c36"],
  ]) {
    context.beginPath();
    context.ellipse(centreX, centreY, width * ratio, height * ratio, 0, 0, 2 * Math.PI);
    context.fillStyle = color;
    context.fill();
    context.lineWidth = 1.7;
    context.strokeStyle = outline;
    context.stroke();
  }
  // The schematic exaggerates rind thickness and crack width for legibility.
  // Segment divisions and crack shape are drawing conventions.
  for (let index = 0; index < 10; index++) {
    const angle = (index + 0.23) * 2 * Math.PI / 10;
    context.beginPath();
    context.moveTo(centreX, centreY);
    context.quadraticCurveTo(centreX + 38 * radiusRatio * Math.cos(angle + 0.22),
      centreY + 38 * radiusRatio * Math.sin(angle + 0.22),
      centreX + 0.79 * width * Math.cos(angle), centreY + 0.79 * height * Math.sin(angle));
    context.strokeStyle = "#ffdc95";
    context.lineWidth = 3;
    context.stroke();
  }
  context.beginPath();
  context.arc(centreX, centreY, 7 * radiusRatio, 0, 2 * Math.PI);
  context.fillStyle = "#ffe8ac";
  context.fill();
  if (sample.albedo_torn) {
    const trace = [[0.81, -0.7], [0.86, -0.76], [0.89, -0.69], [0.93, -0.73]];
    if (sample.flavedo_torn) trace.push([0.972, -0.68], [1.045, -0.70]);
    context.beginPath();
    for (const [index, [radius, angle]] of trace.entries()) {
      const x = centreX + radius * width * Math.cos(angle), y = centreY + radius * height * Math.sin(angle);
      if (index === 0) context.moveTo(x, y);
      else context.lineTo(x, y);
    }
    context.lineWidth = 16;
    context.strokeStyle = "#fffaf0";
    context.stroke();
    context.lineWidth = 7.5;
    context.strokeStyle = "#793419";
    context.stroke();
  }
  section.dataset.stage = sample.flavedo_torn ? "flavedo" : sample.albedo_torn ? "albedo" : "intact";
  section.setAttribute("aria-label", sample.flavedo_torn
    ? "Illustrative cross section with the crack through the orange outer rind"
    : sample.albedo_torn ? "Illustrative cross section with a crack inside the pale albedo and a continuous outer rind"
    : "Illustrative cross section with intact pulp, albedo and outer rind");
}

function updateCrackingDemo() {
  if (!crackingDemo) {
    if (peelCrackMesh) peelCrackMesh.visible = false;
    return;
  }
  const { samples, events, fruitId } = crackingDemo;
  const sampleIndex = Clock.indexAtOrBefore(samples, cursorMs);
  const sample = cursorMs <= samples.at(-1).epochMs ? samples[sampleIndex] : null;
  const visible = sample || null;
  // Keep the figure and controls available outside the demonstration window,
  // but remove the 3D tear and mark that the nearest record is only a preview.
  if (peelCrackMesh) peelCrackMesh.visible = Boolean(visible?.flavedo_torn);
  $("focus-cracking-fruit").disabled = !rows.some((row) => row.kind === "fruit" && row.id === fruitId);
  const displayed = visible || (sampleIndex < 0 ? samples[0] : samples.at(-1));
  if (crackingSample === displayed && $("cracking-time").dataset.preview === String(!visible)) return;
  crackingSample = displayed;
  $("cracking-hour").value = displayed.index;
  $("cracking-hour").setAttribute("aria-valuetext", Clock.formatKst(displayed.epochMs));
  $("cracking-time").dataset.preview = String(!visible);
  $("cracking-time").textContent = Clock.formatKst(displayed.epochMs) + (visible ? "" : " · nearest stored record");
  for (const button of $("cracking-events").querySelectorAll("[data-demo-hour]"))
    button.setAttribute("aria-current", String(Boolean(visible) && Number(button.dataset.demoHour) === displayed.index));
  for (const tissue of ["albedo", "flavedo"]) {
    const strain = displayed[tissue + "_strain_pct"];
    const control = displayed["control_" + tissue + "_strain_pct"];
    const event = events[tissue]?.epochMs;
    const status = crackingDemo.coupled ? (displayed[tissue + "_torn"] ? "threshold crossed" : "below threshold")
      : (displayed[tissue + "_torn"] ? "torn" : "intact");
    $("cracking-" + tissue).textContent = `${number(strain, 2)}% · ${status}`
      + (Number.isFinite(control) ? ` · control ${number(control, 2)}%` : "")
      + (Number.isFinite(event) ? ` · ${crackingDemo.coupled ? "first flag in view" : "first tear"} ${Clock.formatKst(event)}` : "");
  }
  $("cracking-rain").textContent = `Synthetic rainfall ${number(displayed.precipitation_mm, 2)} mm in preceding hour`
    + (Number.isFinite(displayed.radius_mm) ? ` · modeled fruit radius ${number(displayed.radius_mm, 2)} mm` : "");
  if (crackingDemo.coupled) {
    $("cracking-rain").textContent = `Vascular inflow ${number(displayed.vascular_water_g, 4)} g · peel loss ${number(displayed.surface_loss_g, 4)} g in the preceding hour`;
  }
  const water = [
    crackingDemo.coupled ? `Fruit water ${number(displayed.water_g, 2)} g · radius ${number(displayed.radius_mm, 2)} mm` : "",
    Number.isFinite(displayed.rind_C) ? `Rind ${number(displayed.rind_C, 2)} °C · pulp ${number(displayed.core_C, 2)} °C` : "",
    Number.isFinite(displayed.supply_psi_mpa) ? `Supply Ψ ${number(displayed.supply_psi_mpa, 3)} MPa` : "",
    Number.isFinite(displayed.pulp_water_g) ? `Pulp water ${number(displayed.pulp_water_g, 2)} g` : "",
    Number.isFinite(displayed.control_pulp_water_g) ? `Control ${number(displayed.control_pulp_water_g, 2)} g` : "",
  ].filter(Boolean);
  $("cracking-water").hidden = !water.length;
  $("cracking-water").textContent = water.join(" · ");
  drawFruitSection(displayed);
}

async function activateCrackingFruit(id) {
  const request = ++selectedRindRequest;
  const account = crackingCases.get(String(id));
  let next = account || null;
  if (account?.packed) {
    const hours = Number($("rind-relaxation").value);
    try {
      if (!account.loading) account.loading = inflate(account.packed).then(parseCSV);
      const records = await account.loading;
      if (request !== selectedRindRequest) return;
      if (account.current?.hours !== hours) account.current = canopyRindCase(String(id), records, hours);
      next = account.current;
    } catch (error) {
      if (request !== selectedRindRequest) return;
      $("fruit-cracking-empty").textContent = "Cannot read canopy rind records. " + error.message;
      $("fruit-cracking-empty").hidden = false;
      next = null;
    }
  }
  $("rind-relaxation-control").hidden = !next?.coupled;
  if (next === crackingDemo) return;
  crackingDemo = next;
  crackingSample = null;
  document.querySelectorAll("#cracking-events [data-demo-hour]").forEach((button) => button.remove());
  if (!next) {
    placePeelCrack(null);
    return;
  }
  const { samples, events, fruitId } = next;
  $("cracking-description").textContent = "Saved water-supply scenario · fruit " + displayText(fruitId);
  $("cracking-title").textContent = next.coupled ? "Rind strain in the attached fruit" : "Fruit cracking demonstration";
  if (next.coupled) {
    $("cracking-description").textContent = "Hourly canopy simulation · fruit " + displayText(fruitId);
    $("rind-relaxation").onchange = () => activateCrackingFruit(fruitId);
  }
  const threshold = samples[0].strain_threshold_pct;
  $("cracking-note").textContent =
    (Number.isFinite(threshold) ? "Scenario strain threshold " + number(threshold, 2) + "%. " : "")
    + (next.coupled
        ? "The flags persist after the first crossing. The cross section illustrates the screening result. Both layers share the chosen adaptation time."
        : "Saved replay of outer tissue and pulp. The cross section and 3D tear are illustrative; tree geometry and growth retain their original saved states.");
  const slider = $("cracking-hour");
  slider.max = samples.length - 1;
  slider.oninput = () => setPlaybackTime(samples[Number(slider.value)].epochMs);
  const focus = $("focus-cracking-fruit");
  focus.onclick = () => {
    focusCrackingFruit();
    $("canvas").scrollIntoView({ block: "nearest" });
  };
  const jumps = [[events.rain && events.rain.index > 0 ? samples[events.rain.index - 1] : samples[0], next.coupled ? "First record" : "Before supply"],
    [events.rain, "Water supply"], [events.albedo, "Albedo threshold"], [events.flavedo, "Flavedo threshold"]];
  for (const [sample, label] of jumps) {
    if (!sample) continue;
    const button = document.createElement("button");
    button.type = "button";
    button.dataset.demoHour = sample.index;
    button.textContent = label;
    button.title = Clock.formatKst(sample.epochMs);
    button.onclick = () => setPlaybackTime(sample.epochMs);
    focus.before(button);
  }
  if (rows.length) rebuild();
  updateCrackingDemo();
}

async function initCrackingDemo() {
  $("fruit-cracking").append($("cracking-demo"));
  const coupled = DATA.optional_csv["canopy_rind_hourly.csv"];
  if (coupled) {
    for (const [id,packed] of Object.entries(coupled.by_fruit))
      crackingCases.set(id, { packed });
    return;
  }
  const entry = DATA.optional_csv["fruit_cracking_demo.csv"];
  if (!entry) return;
  try {
    const asTear = (value) => {
      if (value === "true" || value === "1") return true;
      if (value === "false" || value === "0") return false;
      throw new Error("Layer tear status must be true or false");
    };
    const groups = new Map();
    for (const row of parseCSV(await inflate(entry))) {
      const stamp = String(row.timestamp_kst).replace(" ", "T"), epochMs = Date.parse(stamp + "+09:00");
      if (!/^\d{4}-\d{2}-\d{2}T\d{2}:00:00$/.test(stamp) || !Number.isFinite(epochMs) || clockTimestamp(epochMs) !== stamp)
        throw new Error("Cracking records require whole-hour KST timestamps");
      if (!row.fruit_id || ![row.albedo_strain_pct, row.flavedo_strain_pct, row.precipitation_mm].every(Number.isFinite)
          || row.precipitation_mm < 0) throw new Error("Invalid fruit ID, layer strains or rainfall");
      const id = String(row.fruit_id);
      if (!groups.has(id)) groups.set(id, []);
      groups.get(id).push({ ...row, fruit_id: id, epochMs,
        albedo_torn: asTear(row.albedo_torn), flavedo_torn: asTear(row.flavedo_torn) });
    }
    const validated = new Map();
    for (const [id, samples] of groups) {
      samples.sort((a, b) => a.epochMs - b.epochMs);
      samples.forEach((sample, index) => { sample.index = index; });
      if (samples.some((sample, i) => i > 0 && sample.epochMs - samples[i - 1].epochMs !== 3600000))
        throw new Error("Cracking records require consecutive hours per fruit");
      if (samples[0].epochMs < playbackTimeline[0].epochMs || samples.at(-1).epochMs > playbackTimeline.at(-1).epochMs)
        throw new Error("Saved scenes must cover the cracking window");
      const events = { rain: samples.find((sample) => sample.precipitation_mm > 0),
        albedo: samples.find((sample) => sample.albedo_torn),
        flavedo: samples.find((sample) => sample.flavedo_torn) };
      validated.set(id, { samples, events, fruitId: id,
        maximumRadius: samples.reduce((max, sample) => Math.max(max, sample.radius_mm || 0), 0) });
    }
    for (const [id, value] of validated) crackingCases.set(id, value);
  } catch (error) {
    $("fruit-cracking-empty").textContent = "Cracking records unavailable. " + error.message;
  }
}

async function initFruitExplorer() {
  const read = async (name) => DATA.optional_csv[name] ? parseCSV(await inflate(DATA.optional_csv[name])) : [];
  const [history, daily] = await Promise.all([read("fruit_history.csv"), read("fruit_daily.csv")]);
  fruitIndex = CitrusFruitExplorer.buildIndex(history, daily, DATA.reproduction_events || [], frames);
  fruitExplorer = CitrusFruitExplorer.create({
    document, index: fruitIndex, crackingIds: new Set(crackingCases.keys()),
    onSelect: activateCrackingFruit,
    onFocus: async (fruit) => {
      if (!fruit?.geometry.length) return;
      let row = rows.find((row) => row.kind === "fruit" && String(row.id) === fruit.id);
      if (!row) {
        const sample = fruit.geometry.findLast((sample) => sample.epochMs <= cursorMs) || fruit.geometry[0];
        await choose(sample.frame);
        row = rows.find((item) => item.kind === "fruit" && String(item.id) === fruit.id);
      }
      if (!row) return;
      $("leaf-mode").value = "transparent";
      updateLeaves();
      focusRows([row]);
      focusMode = "fruit-explorer";
      inspect(row);
      $("canvas").scrollIntoView({ block: "nearest" });
    },
    onShowAll: async () => {
      if (!rows.some((row) => row.kind === "fruit")) {
        const first = frames.findIndex((frame) => frame.fruit_count > 0);
        if (first < 0) return;
        await choose(first, true);
      }
      $("leaf-mode").value = "transparent";
      updateLeaves();
      focusRows(rows.filter((row) => row.kind === "fruit"));
      $("canvas").scrollIntoView({ block: "nearest" });
    },
    onJump: setPlaybackTime,
    onMode: async (mode, id) => {
      if (mode !== "cracking") return;
      await activateCrackingFruit(id);
      if (crackingDemo && (cursorMs < crackingDemo.samples[0].epochMs || cursorMs > crackingDemo.samples.at(-1).epochMs))
        setPlaybackTime(crackingDemo.samples[0].epochMs);
    },
  });
  const first = fruitIndex.keys().next().value;
  if (first) fruitExplorer.selectFruit(first);
  $("fruit-show-all").disabled = ![...fruitIndex.values()].some((fruit) => fruit.geometry.length);
}
function stopPlayback({ sampleLight = true } = {}) {
  // Pause freezes the currently visible solar preview as well as growth. It
  // never silently starts a separate idle preview while the checkbox stays on.
  if (sampleLight) advanceLightAnimation(performance.now(), true);
  if (playing) clearTimeout(playing);
  playing = null;
  lightAnimationMode = null;
  nextGrowthDeadlineMs = null;
  playbackStarting = false;
  playbackStartToken++;
  playbackRevision++;
  $("play").textContent = "▶ Play";
  $("play").setAttribute("aria-pressed", "false");
  syncAnimatedHour();
  updatePlaybackReadouts();
}
function resetPlaybackAnchor({ preserveLight = false } = {}) {
  anchorMs = cursorMs;
  playbackStepCount = 0;
  if (!preserveLight) {
    previewPhase = 0;
    lightPreviewMs = null;
  }
  playbackRevision++;
}
async function refreshClockLighting() {
  const request = requestNumber, lightTime = lightClockMs();
  syncAnimatedHour();
  await loadLeafOverlay();
  if (request !== requestNumber || lightTime !== lightClockMs()) return;
  updateLighting();
  updateLeaves();
  updatePlaybackReadouts();
}
function nextPlaybackCursor(interval = playbackInterval()) {
  if (!interval) return cursorMs;
  const amount = Math.min(Number.MAX_SAFE_INTEGER, (playbackStepCount + 1) * interval.count);
  return Math.min(playbackTimeline.at(-1).epochMs, Clock.stepKst(anchorMs, amount, interval.unit));
}
function beginPlaybackLight(startMs) {
  if (!dayNightEnabled()) { lightAnimationMode = null; lightAnimationDailyCycle = false; lightPreviewMs = null; return; }
  const interval = playbackInterval();
  const dailyCycle = interval && (interval.unit !== "hour" || interval.count >= 24);
  lightAnimationDailyCycle = Boolean(dailyCycle);
  lightAnimationMode = "playback";
  lightAnimationStartMs = startMs;
  lightAnimationFromMs = cursorMs;
  lightAnimationToMs = dailyCycle ? cursorMs + DISPLAY_DAY_MS : nextPlaybackCursor(interval);
  lightPreviewMs = cursorMs;
  previewPhase = 0;
  lastLightRenderMs = -Infinity;
}
function beginIdleLighting() {
  if (!dayNightEnabled() || playing || playbackStarting || !playbackTimeline.length) return;
  const midnight = Date.parse(Clock.dateKst(cursorMs) + "T00:00:00+09:00");
  lightAnimationMode = "idle";
  lightAnimationDailyCycle = true;
  lightAnimationStartMs = performance.now();
  lightAnimationFromMs = midnight + fixedDisplayMinute * 60000;
  lightAnimationToMs = lightAnimationFromMs + DISPLAY_DAY_MS;
  lightPreviewMs = lightAnimationFromMs;
  previewPhase = 0;
  lastLightRenderMs = -Infinity;
}
// Sun motion is a display clock sampled by the render loop. It does not add
// simulation steps or delay the independent 1000-ms growth deadline.
function advanceLightAnimation(nowMs, force = false) {
  if (!lightAnimationMode || !dayNightEnabled() || !playbackTimeline.length ||
      cursorMs === null || playbackBusy || !$("loading").hidden) return;
  if (!force && nowMs - lastLightRenderMs < 30) return;
  const previousTime = lightClockMs(), previousHour = hour;
  const elapsed = Math.max(0, nowMs - lightAnimationStartMs);
  previewPhase = lightAnimationMode === "idle"
    ? (elapsed % GROWTH_STEP_REAL_MS) / GROWTH_STEP_REAL_MS
    : Math.min(1, elapsed / GROWTH_STEP_REAL_MS);
  lightPreviewMs = lightAnimationFromMs + (lightAnimationToMs - lightAnimationFromMs) * previewPhase;
  // A compressed daily illustration repeats within the playback calendar date.
  // True subdaily interpolation can cross midnight and retains that next date.
  if (lightAnimationMode === "idle" || lightAnimationDailyCycle) {
    const midnight = Date.parse(Clock.dateKst(cursorMs) + "T00:00:00+09:00");
    lightPreviewMs = midnight + ((lightPreviewMs - midnight) % DISPLAY_DAY_MS + DISPLAY_DAY_MS) % DISPLAY_DAY_MS;
  }
  syncAnimatedHour();
  updateLighting();
  if (force || hour !== previousHour || Clock.dateKst(previousTime) !== Clock.dateKst(lightPreviewMs)) updateLeaves();
  lastLightRenderMs = nowMs;
}

async function setPlaybackTime(epochMs) {
  if (!Number.isFinite(epochMs)) throw new Error("Playback time must be finite");
  stopPlayback();
  cursorMs = Math.max(playbackTimeline[0].epochMs, Math.min(playbackTimeline.at(-1).epochMs, epochMs));
  resetPlaybackAnchor();
  await choose(Clock.indexAtOrBefore(playbackTimeline, cursorMs), false, { playbackDriven: true });
  return playbackState();
}
// One tick is exactly one chosen calendar interval. Display-only Sun motion
// runs independently and never inserts extra growth or preview-only ticks.
async function playbackTick() {
  if (playbackBusy || !$("loading").hidden || !playbackTimeline.length) return playbackState();
  const interval = playbackInterval();
  if (!interval) { stopPlayback(); $("playback-status").textContent = "Enter a positive whole-number interval."; return playbackState(); }
  if (playbackAtEnd(interval)) { stopPlayback(); return playbackState(); }
  playbackBusy = true;
  const revision = playbackRevision;
  try {
    cursorMs = nextPlaybackCursor(interval);
    playbackStepCount++;
    previewPhase = 0;
    lightPreviewMs = dayNightEnabled() ? cursorMs : null;
    const index = Clock.indexAtOrBefore(playbackTimeline, cursorMs);
    if (index !== currentIndex) await choose(index, false, { playbackDriven: true });
    else await refreshClockLighting();
    if (revision !== playbackRevision) return playbackState();
    if (playbackAtEnd(interval)) stopPlayback({ sampleLight: false });
    return playbackState();
  } finally { playbackBusy = false; }
}
const frameTimestamp = (frame) => typeof frame?.timestamp_kst === "string" && frame.timestamp_kst
  ? frame.timestamp_kst : null;
const frameLabel = (frame) => frameTimestamp(frame)
  ? frameTimestamp(frame).replace("T", " ").replace(/(\d{2}:\d{2}):00$/, "$1") + " KST"
  : frame.date;
// The final source frame is a state at the end of an integration window. A
// date match alone does not attach earlier same-day radiation to that state.
const isTimestampedEndpoint = () => Boolean(frameTimestamp(frames[currentIndex])) &&
  Number(frames[currentIndex].source_index) === Number(DATA.source_frames) - 1;
// Large radiation outputs are split by date in Julia. Never inflate an entire
// multi-year leaf-by-hour ledger just to color one canopy snapshot.
async function loadLightForDate(date) {
  const table = DATA.optional_csv["leaf_light_hourly.csv"];
  if (!table) {
    leafLight = [];
    return;
  }
  if (!lightCache.has(date)) {
    const entry = table.chunks
      ? table.chunks.find((chunk) => chunk.date === date)
      : table;
    lightCache.set(date, entry ? parseCSV(await inflate(entry)) : []);
    while (lightCache.size > 2)
      lightCache.delete(lightCache.keys().next().value);
  }
  // A slower, obsolete frame request must not replace the current date ledger.
  if (frames[currentIndex]?.date === date) leafLight = lightCache.get(date) || [];
}
async function loadTemperatureForDate(date) {
  const entry = temperatureChunks.get(date);
  if (!entry || temperatureCache.has(date)) return;
  const byHour = new Map();
  for (const row of parseCSV(await inflate(entry))) {
    if (!Number.isFinite(row.leaf_temperature_C) || row.leaf_id == null) continue;
    const recordHour = Number(row.timestamp_kst.slice(11, 13));
    if (!byHour.has(recordHour)) byHour.set(recordHour, new Map());
    byHour.get(recordHour).set(String(row.leaf_id), row.leaf_temperature_C);
  }
  temperatureCache.set(date, byHour);
  while (temperatureCache.size > 2) temperatureCache.delete(temperatureCache.keys().next().value);
}
async function loadLeafOverlay() {
  const mode = $("color-mode").value;
  if (mode === "light") {
    if (measurementSuppression()) leafLight = [];
    else await loadLightForDate(frames[currentIndex].date);
  }
  if (mode === "temperature") {
    const date = Clock.dateKst(lightClockMs());
    if (temperatureMatchesGeometry(date)) await loadTemperatureForDate(date);
  }
}
async function geometryRows(index) {
  const chunkIndex = frameChunk.get(index);
  if (!csvCache.has(chunkIndex)) {
    const parsed = parseCSV(await inflate(DATA.chunks[chunkIndex]));
    const grouped = new Map();
    for (const row of parsed) {
      if (!grouped.has(row.frame)) grouped.set(row.frame, []);
      grouped.get(row.frame).push(row);
    }
    csvCache.set(chunkIndex, grouped);
    while (csvCache.size > 2) csvCache.delete(csvCache.keys().next().value);
  }
  activeChunk = chunkIndex;
  return csvCache.get(chunkIndex).get(index) || [];
}
const canvas = $("canvas"),
  renderer = new THREE.WebGLRenderer({
    canvas,
    antialias: true,
    alpha: false,
    powerPreference: "high-performance",
  });
renderer.setPixelRatio(Math.min(devicePixelRatio, 2));
renderer.shadowMap.enabled = true;
renderer.shadowMap.type = THREE.PCFSoftShadowMap;
renderer.outputColorSpace = THREE.SRGBColorSpace;
renderer.toneMapping = THREE.ACESFilmicToneMapping;
renderer.toneMappingExposure = 1.18;
const scene = new THREE.Scene();
// The canvas stays white at every display hour. A transparent receiver adds
// only the plant's directional shadow; no ground albedo or scenery is drawn.
scene.background = new THREE.Color("#ffffff");
const camera = new THREE.PerspectiveCamera(36, 1, 0.001, 200);
camera.up.set(0, 0, 1);
const controls = new OrbitControls(camera, canvas);
controls.enableDamping = true;
controls.dampingFactor = 0.09;
controls.minDistance = 0.025;
controls.maxDistance = 30;
controls.maxPolarAngle = Math.PI / 2 - 0.012;
const botanical = CitrusMaterials.create(THREE, { textureSize: 512, seed: 599 });
// Neutral offscreen lighting preserves the procedural leaf/peel highlights.
// This environment is sampled by PBR materials but is never the background.
const environmentGenerator = new THREE.PMREMGenerator(renderer);
const lightingRoom = new RoomEnvironment();
scene.environment = environmentGenerator.fromScene(lightingRoom, 0.04).texture;
lightingRoom.dispose();
environmentGenerator.dispose();
// Readable neutral fill on the white inspection background, including at night.
// These display settings are independent of the physiological light calculation.
const hemi = new THREE.HemisphereLight("#e8edf1", "#aaa39a", 1.32);
hemi.position.set(0, 0, 1);
scene.add(hemi);
const sun = new THREE.DirectionalLight("#fff7e8", 2.6);
sun.castShadow = true;
const shadowSize = matchMedia("(max-width: 600px)").matches ? 1024 : 2048;
sun.shadow.mapSize.set(shadowSize, shadowSize);
sun.shadow.bias = -0.000002;
sun.shadow.normalBias = 0.0003;
sun.shadow.radius = 1.8;
scene.add(sun, sun.target);
const groundShadowMaterial = new THREE.ShadowMaterial({ color: "#383c40", opacity: 0.3 });
groundShadowMaterial.depthWrite = false;
const groundShadow = new THREE.Mesh(new THREE.PlaneGeometry(1, 1), groundShadowMaterial);
groundShadow.name = "display-only-ground-shadow";
groundShadow.position.z = -0.0002;
groundShadow.receiveShadow = true;
groundShadow.castShadow = false;
groundShadow.userData = { role: "Transparent display shadow receiver; not soil or physiological ray tracing" };
scene.add(groundShadow);
const plant = new THREE.Group();
scene.add(plant);
const raycaster = new THREE.Raycaster(),
  pointer = new THREE.Vector2();
let leafMesh = null,
  woodMesh = null,
  activeLeafColorMode = null,
  bounds = new THREE.Box3(),
  cameraFitPoints = [],
  plantHeight = 1,
  focusMode = "whole";
// Procedural textures are deterministic display details. They do not change CSV
// areas, masses, radius, absorption, or the physiological radiation calculation.
function noise(seed) {
  let s = seed >>> 0;
  return () => {
    s = (1664525 * s + 1013904223) >>> 0;
    return s / 4294967296;
  };
}
function barkTexture() {
  const c = document.createElement("canvas");
  c.width = c.height = 256;
  const g = c.getContext("2d"),
    random = noise(971),
    data = g.createImageData(256, 256);
  for (let y = 0; y < 256; y++)
    for (let x = 0; x < 256; x++) {
      const k = (y * 256 + x) * 4;
      const v = 125 + 38 * Math.sin(x * 0.33 + Math.sin(y * 0.06) * 0.7) + 25 * random();
      data.data[k] = data.data[k + 1] = data.data[k + 2] = v;
      data.data[k + 3] = 255;
    }
  g.putImageData(data, 0, 0);
  const t = new THREE.CanvasTexture(c);
  t.wrapS = t.wrapT = THREE.RepeatWrapping;
  t.anisotropy = Math.min(8, renderer.capabilities.getMaxAnisotropy());
  return t;
}
const { leafMaterial, fruitMaterial } = botanical;
// A fixed color is a value on the PPFD scale, independent of exposure and shade.
const ppfdMaterial = new THREE.MeshBasicMaterial({ color: "#ffffff", side: THREE.DoubleSide, toneMapped: false });
const ppfdPalette = ["#192c79", "#279b8c", "#f0d35a"].map((color) => new THREE.Color(color));
const temperaturePalette = ["#3054ac", "#efbd55", "#af302d"].map((color) => new THREE.Color(color));
const missingPpfd = new THREE.Color("#888888");
const woodMaterial = new THREE.MeshStandardMaterial({
  color: "#79664e",
  roughness: 0.94,
  bumpMap: barkTexture(),
  bumpScale: 0.0008,
});
// Scientific stem colors remain legible independently of sun and shadows.
const woodNscMaterial = new THREE.MeshBasicMaterial({ color: "#ffffff" });
const petioleMaterial = new THREE.MeshStandardMaterial({
  color: "#657a35",
  roughness: 0.7,
});
const flowerMaterials = Object.fromEntries(
  Object.entries(DATA.flower_geometry.materials).map(([key, rgb]) => [
    key,
    new THREE.MeshPhysicalMaterial({
      color: new THREE.Color(...rgb.map((x) => x / 255)),
      roughness: 0.54,
      side: THREE.DoubleSide,
      transmission: key === "petal" ? 0.06 : 0,
      thickness: 0.00035,
      clearcoat: 0.12,
    }),
  ]),
);
const { mandarinSurfacePoint, mandarinGeometry, leafGeometry, cylinderMatrix, flowerParts } = createCitrusOrganShapes(THREE, DATA.flower_geometry);
const sphereGeometry = new THREE.SphereGeometry(1, 24, 16),
  fruitGeometry = mandarinGeometry(),
  cylinderGeometry = new THREE.CylinderGeometry(1, 1, 1, 12, 1);
const fruitPoleHeight = 0.80;
const closeupDirection = new THREE.Vector3(1.15, -1.5, 0.32).normalize();
const peelCrackMaterial = new THREE.MeshBasicMaterial({
  vertexColors: true, side: THREE.DoubleSide, toneMapped: false,
});

function placePeelCrack(fruit) {
  if (peelCrackMesh) {
    scene.remove(peelCrackMesh);
    peelCrackMesh.geometry.dispose();
    peelCrackMesh = null;
  }
  if (!fruit) return;
  const direction = closeupDirection.clone().transformDirection(fruit.matrix.clone().invert());
  const baseAngle = Math.atan2(direction.z, direction.x);
  const edge = new THREE.Color("#f5deb3"), interior = new THREE.Color("#552817");
  const widths = [-1, -0.43, 0.43, 1];
  const points = [], colors = [], faces = [];
  // The illustrative fissure lies just above the existing fruit mesh. It does
  // not change geometry, harvest or source water/mass in the exported run.
  const steps = 24;
  for (let step = 0; step <= steps; step++) {
    const fraction = step / steps;
    const latitude = -0.74 + 1.17 * fraction;
    const angularWidth = 0.14 * Math.sin(Math.PI * fraction) ** 0.55;
    for (const [index, width] of widths.entries()) {
      const angle = baseAngle + 0.11 * Math.sin(13 * fraction) + 0.06 * Math.sin(36 * fraction)
        + width * angularWidth;
      const point = mandarinSurfacePoint(Math.cos(latitude) * Math.cos(angle), Math.sin(latitude),
        Math.cos(latitude) * Math.sin(angle));
      points.push(...point.map((value) => 1.008 * value));
      colors.push(...(index === 0 || index === widths.length - 1 ? edge : interior).toArray());
      if (step > 0 && index > 0) {
        const current = step * widths.length + index, previous = current - widths.length;
        faces.push(previous - 1, current - 1, current, previous - 1, current, previous);
      }
    }
  }
  const strip = new THREE.BufferGeometry();
  strip.setAttribute("position", new THREE.Float32BufferAttribute(points, 3));
  strip.setAttribute("color", new THREE.Float32BufferAttribute(colors, 3));
  strip.setIndex(faces);
  peelCrackMesh = new THREE.Mesh(strip, peelCrackMaterial);
  peelCrackMesh.name = "demonstration-flavedo-split";
  peelCrackMesh.applyMatrix4(fruit.matrix);
  peelCrackMesh.visible = false;
  scene.add(peelCrackMesh);
}

const leafSurface = leafGeometry(),
  matrix = new THREE.Matrix4();
function instances(geometry, material, entries) {
  if (!entries.length) return null;
  // Fit individual oriented organ bounds, not the empty corners of one large
  // tree-aligned box. This brings a sparse mature canopy closer while keeping
  // every original organ and all display-mesh edges inside the viewport.
  if (!geometry.boundingBox) geometry.computeBoundingBox();
  const localBounds = geometry.boundingBox;
  const mesh = new THREE.InstancedMesh(geometry, material, entries.length);
  mesh.userData.rows = entries.map((e) => e.row);
  entries.forEach((e, i) => {
    mesh.setMatrixAt(i, e.matrix);
    if (e.color) mesh.setColorAt(i, e.color);
    for (const x of [localBounds.min.x, localBounds.max.x])
      for (const y of [localBounds.min.y, localBounds.max.y])
        for (const z of [localBounds.min.z, localBounds.max.z]) {
          const point = new THREE.Vector3(x, y, z).applyMatrix4(e.matrix);
          cameraFitPoints.push(point);
          bounds.expandByPoint(point);
        }
  });
  mesh.castShadow = true;
  mesh.receiveShadow = true;
  mesh.instanceMatrix.needsUpdate = true;
  if (mesh.instanceColor) mesh.instanceColor.needsUpdate = true;
  mesh.computeBoundingSphere();
  plant.add(mesh);
  return mesh;
}
function rebuild() {
  while (plant.children.length) {
    const mesh = plant.children[0];
    plant.remove(mesh);
    mesh.dispose();
  }
  leafMesh = null;
  woodMesh = null;
  const wood = [],
    leaves = [],
    petioles = [],
    fruits = [],
    fruitStems = [],
    flowerGroups = new Map();
  renderedCounts = { wood: 0, leaf: 0, flower: 0, fruit: 0 };
  bounds.makeEmpty();
  cameraFitPoints = [];
  for (const row of rows) {
    renderedCounts[row.kind]++;
    if (row.kind === "wood") {
      const base = vector(row, "base"),
        tip = vector(row, "tip");
      wood.push({ row, matrix: cylinderMatrix(base, tip, row.radius_m), color: new THREE.Color("#ffffff") });
      bounds.expandByPoint(base).expandByPoint(tip);
    } else if (row.kind === "leaf") {
      const centre = vector(row, "centre"),
        major = vector(row, "major"),
        minor = vector(row, "minor"),
        normal = major
          .clone()
          .cross(minor)
          .normalize()
          .multiplyScalar(minor.length());
      matrix.makeBasis(major, minor, normal);
      matrix.setPosition(centre);
      leaves.push({
        row,
        matrix: matrix.clone(),
        color: new THREE.Color("#ffffff"),
      });
      const extent = new THREE.Vector3(
        ...["x", "y", "z"].map(
          (axis) =>
            Math.hypot(major[axis], minor[axis]) +
            0.07 * Math.abs(normal[axis]),
        ),
      );
      bounds
        .expandByPoint(centre.clone().add(extent))
        .expandByPoint(centre.clone().sub(extent));
      petioles.push({
        row,
        matrix: cylinderMatrix(
          vector(row, "petiole_start"),
          vector(row, "petiole_end"),
          0.00035,
        ),
      });
    } else if (row.kind === "fruit") {
      const centre = vector(row, "centre");
      const source = JSON.parse(row.record_json);
      const stemBase = source.pedicel_base ?? source.attachment_point;
      const attachment = Array.isArray(stemBase) ? new THREE.Vector3(...stemBase) : null;
      const axis = attachment ? attachment.clone().sub(centre).normalize() : new THREE.Vector3(0, 0, 1);
      const rotation = new THREE.Quaternion().setFromUnitVectors(new THREE.Vector3(0, 1, 0), axis);
      const radius = row.radius_m;
      matrix.compose(centre, rotation, new THREE.Vector3(radius, radius, radius));
      fruits.push({ row, matrix: matrix.clone() });
      if (attachment) {
        const stemEnd = centre.clone().addScaledVector(axis, fruitPoleHeight * radius * 0.98);
        if (stemEnd.distanceTo(attachment) > 0.0001)
          fruitStems.push({ row, matrix: cylinderMatrix(attachment, stemEnd, Math.max(0.00045, radius * 0.04)) });
      }
    } else if (["flower", "bud", "ovary"].includes(row.kind)) {
      for (const part of flowerParts(row, JSON.parse(row.record_json))) {
        const key = part.shape + "/" + part.material;
        if (!flowerGroups.has(key)) flowerGroups.set(key, []);
        flowerGroups.get(key).push(part);
      }
    }
  }
  woodMesh = instances(cylinderGeometry, woodMaterial, wood);
  instances(cylinderGeometry, petioleMaterial, petioles);
  leafMesh = instances(leafSurface, leafMaterial, leaves);
  botanical.applyLeafInstanceVariation(leafMesh);
  const fruitMesh = instances(fruitGeometry, fruitMaterial, fruits);
  botanical.applyFruitAppearance(fruitMesh, fruits.map(({ row }) => {
    const source = JSON.parse(row.record_json);
    const peel = CitrusAppearance.atDAFB(DATA.peel_profile, Number.isFinite(source.dafb) && source.dafb>=0 ? source.dafb : null);
    return { ...row, age_days: source.dafb ?? null, peelHex: source.peel_hex ?? (peel.rgb ? "#"+peel.rgb.map(x=>x.toString(16).padStart(2,"0")).join("") : null), cci: peel.cci };
  }));
  if (crackingDemo) placePeelCrack(fruits.find(({ row }) => row.id === crackingDemo.fruitId));
  instances(cylinderGeometry, petioleMaterial, fruitStems);
  for (const [key, entries] of flowerGroups)
    instances(
      key.startsWith("cylinder") ? cylinderGeometry : sphereGeometry,
      flowerMaterials[key.split("/")[1]],
      entries,
    );
  plantHeight = Math.max(0.15, bounds.max.z - bounds.min.z);
  updateLeaves();
  updateWood();
  updateLighting();
  $("render-status").textContent =
    "WebGL · PBR · CSV " + rows.length.toLocaleString("en-US") + " organs";
}
function fitCamera(box, label = "Whole tree · source dimensions", organPoints = null) {
  // Fit every corner in camera coordinates, including perspective depth and
  // viewport aspect ratio. A height-only heuristic clips tall seedlings or
  // wide canopies after switching between desktop and mobile layouts.
  const centre = box.getCenter(new THREE.Vector3());
  const direction = closeupDirection;
  const right = camera.up.clone().cross(direction).normalize();
  const up = direction.clone().cross(right).normalize();
  const tangentY = Math.tan((camera.fov * Math.PI) / 360),
    tangentX = tangentY * camera.aspect;
  let distance = 0.08;
  const points = organPoints || [box.min.x, box.max.x].flatMap((x) =>
    [box.min.y, box.max.y].flatMap((y) =>
      [box.min.z, box.max.z].map((z) => new THREE.Vector3(x, y, z)),
    ),
  );
  for (const point of points) {
        const offset = point.clone().sub(centre);
        distance = Math.max(
          distance,
          offset.dot(direction) +
            1.12 *
              Math.max(
                Math.abs(offset.dot(right)) / tangentX,
                Math.abs(offset.dot(up)) / tangentY,
              ),
        );
  }
  camera.position.copy(centre).addScaledVector(direction, distance);
  controls.target.copy(centre);
  camera.near = Math.max(0.0001, distance / 1000);
  camera.far = Math.max(180, distance * 60);
  camera.updateProjectionMatrix();
  controls.update();
  $("camera-label").textContent = label;
}
function wholeTree() {
  focusMode = "whole";
  fitCamera(bounds, "Whole tree · source dimensions", cameraFitPoints);
}
function focusCrackingFruit() {
  const fruit = rows.find((row) => row.kind === "fruit" && row.id === crackingDemo?.fruitId);
  if (!fruit) return null;
  $("leaf-mode").value = "transparent";
  updateLeaves();
  const centre = vector(fruit, "centre"), radius = fruit.radius_m * 1.14;
  const box = new THREE.Box3(centre.clone().addScalar(-radius), centre.clone().addScalar(radius));
  focusMode = "cracking-demo";
  fitCamera(box, "Demonstration fruit · saved placement");
  inspect(fruit);
  return fruit;
}
function focusRows(targets) {
  if (!targets.length) return;
  const box = new THREE.Box3();
  for (const r of targets) {
    if (r.kind === "wood") {
      const radius = Math.max(r.radius_m || 0, 0.005);
      for (const key of ["base", "tip"]) {
        const point = vector(r, key);
        box.expandByPoint(point.clone().addScalar(radius)).expandByPoint(point.clone().addScalar(-radius));
      }
      continue;
    }
    const c = vector(r, "centre"),
      radius = Math.max(r.radius_m || 0, 0.025);
    box
      .expandByPoint(c.clone().addScalar(radius))
      .expandByPoint(c.clone().addScalar(-radius));
    const parent = rows.find((x) => x.kind === "wood" && x.id === r.parent_id);
    if (parent)
      box
        .expandByPoint(vector(parent, "base"))
        .expandByPoint(vector(parent, "tip"));
  }
  focusMode = "organs";
  fitCamera(box, "Organ close-up · source dimensions");
  if (targets.length === 1 && targets[0].kind === "flower") {
    const original = JSON.parse(targets[0].record_json);
    if (Array.isArray(original.flower_normal)) {
      // Move the camera towards the supplied flower face, never rotate the
      // biological organ to face the camera or change its stored position.
      const distance = camera.position.distanceTo(controls.target);
      controls.target.copy(vector(targets[0], "centre"));
      camera.position
        .copy(controls.target)
        .addScaledVector(
          new THREE.Vector3(...original.flower_normal).normalize(),
          distance,
        );
      controls.update();
    }
  }
}
// Stem accounts and visible cylinders have different identities. Several
// cylinders can carry the same account, so whole-tree totals always come from
// the frame summary, never from summing geometry rows.
function stemPools(record) {
  const structural = record?.stem_structural_c_g, sugar = record?.stem_sugar_c_g,
    starch = record?.stem_starch_c_g, nsc = record?.stem_nsc_c_g;
  if (![structural, sugar, starch, nsc].every((value) => Number.isFinite(value) && value >= 0)) return null;
  if (Math.abs(nsc - sugar - starch) > 1e-7 * Math.max(1, nsc)) return null;
  const total = structural + sugar + starch;
  return { structural_c_g: structural, sugar_c_g: sugar, starch_c_g: starch,
    nsc_c_g: nsc, fraction: total > 0 ? (sugar + starch) / total : null };
}
function stemAccounts() {
  const accounts = new Map();
  for (const row of rows.filter((item) => item.kind === "wood")) {
    if (row.stem_organ_id === null || row.stem_organ_id === undefined || row.stem_organ_id === "") continue;
    const key = String(row.stem_organ_id), pools = stemPools(row);
    const ageDays = Number.isFinite(row.stem_age_days) ? row.stem_age_days : null;
    if (!accounts.has(key)) accounts.set(key, { id: key, pools, ageDays, segments: [], conflicting: false });
    const account = accounts.get(key);
    if (JSON.stringify(account.pools) !== JSON.stringify(pools)) account.conflicting = true;
    if (account.ageDays !== ageDays) account.ageDays = null;
    account.segments.push(row);
  }
  for (const account of accounts.values()) if (account.conflicting) account.pools = null;
  return accounts;
}
// Phase1 uses stem IDs 3 and 4 for the initially drawn base and main axis.
// Later-born shoot stems use IDs 100 + shoot_id, with shoot_id >= 2.
const isLaterBranch = (account) => Number(account.id) >= 102;
const isOlderBranch = (account) => isLaterBranch(account) && account.ageDays !== null && account.ageDays > 365;
const woodContextColor = new THREE.Color("#d3dade");
const woodColorStops = [[0, "#433b76"], [0.10, "#248e98"], [0.35, "#e6bc4b"], [1, "#f3edc6"]];
function stemColor(fraction) {
  if (!Number.isFinite(fraction)) return new THREE.Color("#888888");
  const value = Math.max(0, Math.min(1, fraction));
  for (let index = 1; index < woodColorStops.length; index++) {
    const [low, start] = woodColorStops[index - 1], [high, end] = woodColorStops[index];
    if (value <= high) return new THREE.Color(start).lerp(new THREE.Color(end), (value - low) / (high - low));
  }
  return new THREE.Color(woodColorStops.at(-1)[1]);
}
function renderWoodCarbonChart(accounts, totals, older, olderOnly) {
  const frame = frames[currentIndex], chart = $("wood-carbon-chart"), detail = $("wood-axis-chart");
  chart.replaceChildren(); detail.replaceChildren();
  $("wood-summary").textContent = totals
    ? `Stem NSC ${number(totals.nsc_c_g, 4)} g C across ${Number.isFinite(frame.stem_organ_count) ? number(frame.stem_organ_count, 0) + " modeled stem accounts" : "the recorded modeled stem accounts"}, including the root crown.`
    : "No complete stem carbon record is assigned to this saved state. Missing values are not zero.";
  $("wood-carbon-scope").textContent = "NSC is soluble sugar plus starch. The total includes modeled stem accounts that are not drawn. Branch colours repeat each mapped account without counting it again. These are modeled carbon pools, not measured tissue concentrations.";
  const later = [...accounts.values()].filter(isLaterBranch);
  const knownAges = later.some((account) => account.ageDays !== null);
  const olderWithPools = older.filter((account) => account.pools);
  const olderNsc = olderWithPools.reduce((total, account) => total + account.pools.nsc_c_g, 0);
  $("wood-age-summary").textContent = older.length
    ? `Older branches (>365 model days): ${olderWithPools.length}/${older.length} with recorded NSC · ${olderWithPools.length ? number(olderNsc, 5) + " g C across those branches" : "no recorded amount"}.`
    : !later.length ? "No later-born branches in this frame."
      : knownAges ? "No recorded branch age exceeds 365 model days in this frame."
        : "No ages are recorded for later-born branches in this frame.";
  if (totals) {
    const parts = [["Structural carbon", totals.structural_c_g, "#abb5bb"],
      ["Soluble sugar", totals.sugar_c_g, "#cf9d36"], ["Starch", totals.starch_c_g, "#4b7fbb"]];
    const total = parts.reduce((sum, item) => sum + item[1], 0), bar = document.createElement("div"), values = document.createElement("div");
    bar.className = "wood-total-bar";
    bar.setAttribute("role", "img");
    bar.setAttribute("aria-label", parts.map(([label, value]) => `${label} ${number(value, 6)} g C`).join(", "));
    values.className = "wood-carbon-values";
    for (const [label, value, color] of parts) {
      const segment = document.createElement("span"), caption = document.createElement("span");
      segment.style.width = (total > 0 ? value / total * 100 : 0) + "%";
      segment.style.background = color;
      segment.title = `${label} · ${number(value, 6)} g C`;
      caption.style.setProperty("--segment-color", color);
      caption.textContent = `${label} ${number(value, 4)} g C`;
      bar.append(segment); values.append(caption);
    }
    chart.append(bar, values);
  }
  $("wood-axis-details").hidden = accounts.size === 0;
  if (!accounts.size) return;
  const scroll = document.createElement("div"), table = document.createElement("table"), head = document.createElement("thead"), body = document.createElement("tbody");
  scroll.className = "wood-axis-scroll"; table.className = "wood-axis-table";
  const headings = document.createElement("tr");
  for (const label of ["Stem account", "Age (d)", "Sugar (g C)", "Starch (g C)", "NSC (g C)", "NSC fraction"]) {
    const th = document.createElement("th"); th.scope = "col"; th.textContent = label; headings.append(th);
  }
  head.append(headings);
  for (const account of olderOnly ? older : accounts.values()) {
    const tr = document.createElement("tr"), name = document.createElement("td"), button = document.createElement("button");
    button.textContent = account.id === "3" ? "Base stem 3"
      : account.id === "4" ? "Initial stem 4" : "Branch " + displayText(account.id);
    button.onclick = () => { inspect(account.segments[0]); focusRows(account.segments); $("tree").scrollIntoView({ block: "start", behavior: "instant" }); };
    name.append(button); tr.append(name);
    const age = document.createElement("td");
    age.textContent = isLaterBranch(account) && account.ageDays !== null ? number(account.ageDays, 0) : "—";
    tr.append(age);
    for (const key of ["sugar_c_g", "starch_c_g", "nsc_c_g"]) {
      const cell = document.createElement("td"); cell.textContent = account.pools ? number(account.pools[key], 4) : "Not recorded"; tr.append(cell);
    }
    const cell = document.createElement("td"), fraction = account.pools?.fraction;
    cell.textContent = Number.isFinite(fraction) ? number(fraction * 100, 1) + "%" : "Not recorded";
    if (Number.isFinite(fraction)) {
      const track = document.createElement("div"), fill = document.createElement("span");
      track.className = "wood-axis-bar"; fill.style.width = fraction * 100 + "%";
      fill.style.background = "#" + stemColor(fraction).getHexString(); track.append(fill); cell.append(track);
    }
    tr.append(cell); body.append(tr);
  }
  table.append(head, body); scroll.append(table); detail.append(scroll);
}
function updateWood() {
  const mode = $("wood-color").value, accounts = stemAccounts(),
    totals = stemPools(frames[currentIndex]), segments = rows.filter((row) => row.kind === "wood");
  const diagnostic = mode !== "natural", olderOnly = mode === "nsc_older";
  const older = [...accounts.values()].filter(isOlderBranch);
  let matched = 0;
  if (woodMesh) {
    woodMesh.material = diagnostic ? woodNscMaterial : woodMaterial;
    woodMesh.userData.rows.forEach((row, index) => {
      const account = accounts.get(String(row.stem_organ_id)), fraction = account?.pools?.fraction;
      if (Number.isFinite(fraction)) matched++;
      const isContext = olderOnly && account &&
        (!isLaterBranch(account) || (account.ageDays !== null && !isOlderBranch(account)));
      const unknownAge = olderOnly && (!account || account.ageDays === null);
      let color;
      if (!diagnostic) color = new THREE.Color("#ffffff");
      else if (isContext) color = woodContextColor;
      else color = stemColor(unknownAge ? null : fraction);
      woodMesh.setColorAt(index, color);
    });
    woodMesh.instanceColor.needsUpdate = true;
  }
  $("wood-data-note").textContent = `${matched}/${segments.length} visible segments have stem records. NSC fraction = (sugar + starch) / (structural carbon + sugar + starch).`;
  $("wood-stage-legend").hidden = !diagnostic;
  $("wood-colour-swatch").hidden = !diagnostic;
  const legend = olderOnly ? "NSC in later-born branches >365 days · pale grey: other wood · grey: missing age or NSC"
    : "Stem NSC fraction · grey: no record";
  $("wood-stage-text").textContent = legend;
  $("show-wood-nsc").disabled = matched === 0;
  $("show-older-wood-nsc").disabled = !older.some((account) => account.pools);
  renderWoodCarbonChart(accounts, totals, older, olderOnly);
  woodDisplayState = { mode, mapped_segments: matched, total_segments: segments.length,
    unique_stem_count: accounts.size, frame_totals: totals, color_stops: woodColorStops, missing_color: "#888888",
    older_branch_count: older.length, older_context_color: "#" + woodContextColor.getHexString(),
    accounts: [...accounts.values()].map(({ id, pools, ageDays, segments }) =>
      ({ id, ...pools, age_days: ageDays, segment_count: segments.length })) };
}
function appendWoodHistory(row) {
  const history = (woodHistoryByStem.get(String(row.stem_organ_id)) || [])
    .filter((record) => Number(record.frame) <= currentIndex);
  if (!history.length) return;
  const first = history[0], latest = history.at(-1), line = document.createElement("div");
  line.textContent = `Axis base diameter: first saved ${number(first.radius_m * 2000, 3)} mm (${first.date}); ${latest.frame === currentIndex ? "current" : "latest saved"} ${number(latest.radius_m * 2000, 3)} mm (${latest.date}).`;
  $("inspector").append(line);
  const points = history.filter((record) => Number.isFinite(record.stem_nsc_c_g) && Number.isFinite(record.time_h));
  if (points.length < 2) return;
  const namespace = "http://www.w3.org/2000/svg", svg = document.createElementNS(namespace, "svg"),
    start = points[0].time_h, end = points.at(-1).time_h, maximum = Math.max(...points.map((point) => point.stem_nsc_c_g));
  if (end <= start) return;
  svg.setAttribute("viewBox", "0 0 280 100"); svg.style.width = "100%"; svg.style.maxWidth = "360px";
  svg.setAttribute("role", "img");
  svg.setAttribute("aria-label", `Stem ${row.stem_organ_id} recorded NSC history, ${points.length} saved records, grams of carbon`);
  const axis = document.createElementNS(namespace, "path"); axis.setAttribute("d", "M25,10 L25,76 L270,76"); axis.setAttribute("fill", "none"); axis.setAttribute("stroke", "#b8c0c4"); svg.append(axis);
  const path = document.createElementNS(namespace, "path");
  path.setAttribute("d", points.map((point, index) => `${index ? "L" : "M"}${25 + (point.time_h - start) / (end - start) * 245},${76 - (maximum > 0 ? point.stem_nsc_c_g / maximum : 0) * 58}`).join(" "));
  path.setAttribute("fill", "none"); path.setAttribute("stroke", "#287b8a"); path.setAttribute("stroke-width", "2"); svg.append(path);
  for (const [x, y, label] of [[25, 8, number(maximum, 4) + " g C"], [25, 94, points[0].date], [210, 94, points.at(-1).date]]) {
    const text = document.createElementNS(namespace, "text"); text.setAttribute("x", x); text.setAttribute("y", y); text.setAttribute("font-size", "9"); text.setAttribute("fill", "#59666a"); text.textContent = label; svg.append(text);
  }
  const note = document.createElement("p"); note.className = "help";
  note.textContent = "NSC history through this saved state. The line connects saved model records; it does not drive branch diameter.";
  $("inspector").append(svg, note);
}
function updateLeaves() {
  $("stage-legend").hidden = true;
  $("temperature-swatch").hidden = true;
  const mode = $("color-mode").value;
  const showTemperature = mode === "temperature";
  const hasLightRecords = Boolean(DATA.optional_csv["leaf_light_hourly.csv"]);
  $("show-leaf-ppfd").disabled = !hasLightRecords;
  $("show-leaf-ppfd").setAttribute("aria-pressed", String(mode === "light"));
  $("show-leaf-temperature").setAttribute("aria-pressed", String(showTemperature));
  $("leaf-ppfd-availability").textContent = hasLightRecords ? "" : "No saved per-leaf PPFD for this run.";
  if (!leafMesh) {
    lightOverlayState = null;
    temperatureOverlayState = null;
    currentLeafPpfd.clear();
    currentLeafTemperature = new Map();
    $("light-legend").hidden = true;
    $("light-data-note").hidden = true;
    $("temperature-data-note").hidden = !showTemperature;
    $("temperature-data-note").textContent = "No leaves in this saved state.";
    return;
  }
  const leafDisplay = $("leaf-mode").value;
  leafMesh.visible = leafDisplay !== "hidden";
  const unlitOverlay = mode === "light" || showTemperature;
  const translucent = leafDisplay === "transparent" && !unlitOverlay;
  if (leafMaterial.transparent !== translucent) {
    leafMaterial.transparent = translucent;
    leafMaterial.opacity = translucent ? 0.22 : 1;
    leafMaterial.depthWrite = !translucent;
    leafMaterial.needsUpdate = true;
  }
  leafMesh.material = unlitOverlay ? ppfdMaterial : leafMaterial;
  leafMesh.castShadow = !translucent && leafMesh.visible;
  if (activeLeafColorMode !== mode) {
    botanical.setLeafDisplayMode(mode);
    activeLeafColorMode = mode;
  }
  const suppression = measurementSuppression(),
    endpoint = isTimestampedEndpoint(),
    timed = Boolean(frameTimestamp(frames[currentIndex])),
    geometryDescription = timed ? "source interval geometry" : "start-of-day geometry";
  currentLeafPpfd = new Map(
    (suppression ? [] : leafLight)
      .filter(
        (r) => r.date === frames[currentIndex].date && Number(r.hour) === hour &&
          Number.isFinite(r.absorbed_ppfd) && r.absorbed_ppfd >= 0,
      )
      .map((r) => [String(r.leaf_id), r.absorbed_ppfd]),
  );
  const matched = leafMesh.userData.rows.filter((row) =>
    currentLeafPpfd.has(String(row.id)),
  ).length;
  lightOverlayState = {
    date: frames[currentIndex].date,
    hour,
    matched,
    total: leafMesh.count,
    values: [...currentLeafPpfd],
    state_timestamp_kst: frameTimestamp(frames[currentIndex]),
    geometry_timestamp_kst: geometryTimestamp(),
    endpoint_suppressed: endpoint,
    playback_suppression: suppression,
  };
  $("light-option").disabled = !hasLightRecords || Boolean(suppression);
  $("light-option").textContent = suppression
    ? "Absorbed PPFD · unavailable for this view"
    : hasLightRecords ? "Ray-traced absorbed PPFD" : "Absorbed PPFD · no records";
  $("light-data-note").hidden = mode !== "light";
  $("light-data-note").textContent = endpoint
    ? "No record is assigned to this endpoint snapshot. Grey means unavailable, not zero light."
    : suppression
    ? "The lighting date differs from the saved tree date. Grey marks leaves without matching values."
    : matched
    ? `${frames[currentIndex].date} ${hour}:00 · ${matched}/${leafMesh.count} leaves recorded. Radiation uses the ${geometryDescription}, which may differ from this snapshot. Grey means no record.`
    : `${frames[currentIndex].date} ${hour}:00 · No record. Grey means missing data, not zero light.`;
  // Keep the interpretation beside the tree even when its settings are below
  // the fold. Missing measurements remain unknown in both places.
  $("stage-legend").hidden = !timed && !suppression && mode === "natural" && leafDisplay === "natural";
  $("stage-colour-swatch").hidden = mode !== "light" || !matched || leafDisplay === "hidden";
  const clockHour = String(hour).padStart(2, "0") + ":00";
  const lightingDate = Clock.dateKst(lightClockMs());
  const temperatureScale = updateTemperatureOverlay(showTemperature, lightingDate, clockHour);
  $("stage-legend-text").textContent = leafDisplay === "hidden"
    ? "Leaves hidden · source counts retained"
    : showTemperature
      ? temperatureOverlayState.label
      : mode === "light"
      ? `Ray-traced leaf PPFD · ${lightingDate} ${clockHour} KST · ${matched ? `${matched}/${leafMesh.count} leaves · Grey: no matching record` : "No matching record · Grey means unavailable"}`
      : endpoint
        ? "Final stored snapshot · physiological PPFD unavailable · lighting is illustrative"
        : suppression
          ? "Display lighting · saved growth geometry held"
      : mode === "age"
        ? "Recorded leaf age · grey: no record"
        : leafDisplay === "transparent"
          ? "Translucent inspection · display setting"
          : "Exact stored geometry · the lighting-hour control changes illumination only";
  leafMesh.userData.rows.forEach((row, i) => {
    let color = new THREE.Color("#ffffff");
    if (mode === "age") {
      color = Number.isFinite(row.age_days)
        ? new THREE.Color().setHSL(0.22 - row.age_days / 3000, 0.4, 0.45)
        : new THREE.Color("#777777");
    }
    if (mode === "light") {
      const value = currentLeafPpfd.get(String(row.id));
      if (value === undefined) color = missingPpfd;
      else {
        const band = value < 500 ? 0 : 1;
        const ratio = Math.min(1, value / 500 - band);
        color.copy(ppfdPalette[band]).lerp(ppfdPalette[band + 1], ratio);
      }
    }
    if (showTemperature) {
      const value = currentLeafTemperature.get(String(row.id));
      if (value === undefined) color = missingPpfd;
      else {
        const fraction = (value - temperatureScale.minimum) / (temperatureScale.maximum - temperatureScale.minimum);
        const band = fraction < 0.5 ? 0 : 1;
        color.copy(temperaturePalette[band]).lerp(temperaturePalette[band + 1], 2 * fraction - band);
      }
    }
    leafMesh.setColorAt(i, color);
  });
  leafMesh.instanceColor.needsUpdate = true;
  $("light-legend").hidden = mode !== "light";
  if (selected?.kind === "leaf" && $("inspector-leaf-ppfd")) refreshInspectedLeafOverlays(selected);
}
function updateTemperatureOverlay(showTemperature, lightingDate, clockHour) {
  $("temperature-data-note").hidden = !showTemperature;
  if (!showTemperature) {
    temperatureOverlayState = null;
    currentLeafTemperature = new Map();
    return null;
  }
  const byLeaf = temperatureMatchesGeometry(lightingDate) ? temperatureCache.get(lightingDate)?.get(hour) : null;
  currentLeafTemperature = new Map();
  let minimum = Infinity, maximum = -Infinity;
  for (const row of leafMesh.userData.rows) {
    const value = byLeaf?.get(String(row.id));
    if (!Number.isFinite(value)) continue;
    currentLeafTemperature.set(String(row.id), value);
    minimum = Math.min(minimum, value);
    maximum = Math.max(maximum, value);
  }
  const count = currentLeafTemperature.size;
  const midpoint = (minimum + maximum) / 2;
  // Keep a 1 °C span even for nearly uniform canopies, where a full-colour
  // range would overstate small numerical differences.
  if (count && maximum - minimum < 1) {
    minimum = midpoint - 0.5;
    maximum = midpoint + 0.5;
  }
  const timestamp = lightingDate + "T" + clockHour + ":00";
  const label = `Modeled leaf temperature · ${lightingDate} ${clockHour} KST · ${count
    ? `${count}/${leafMesh.count} leaves · hourly scale · Grey: no matching record`
    : "No matching record · Grey means unavailable"}`;
  $("temperature-swatch").hidden = !count || !leafMesh.visible;
  if (count) {
    $("temperature-min").textContent = number(minimum, 2) + " °C";
    $("temperature-mid").textContent = number(midpoint, 2) + " °C";
    $("temperature-max").textContent = number(maximum, 2) + " °C";
  }
  $("temperature-data-note").textContent = count
    ? "Colours use this hour’s modeled values. The temperature scale spans at least 1 °C."
    : "Select a saved state and lighting hour with temperature records.";
  temperatureOverlayState = { timestamp, label, matched: count, total: leafMesh.count,
    values: [...currentLeafTemperature], scale: count ? { minimum, maximum } : null };
  return temperatureOverlayState.scale;
}
function refreshInspectedLeafOverlays(row) {
  const ppfdLine = $("inspector-leaf-ppfd"), temperatureLine = $("inspector-leaf-temperature");
  const mode = $("color-mode").value;
  ppfdLine.hidden = mode !== "light";
  temperatureLine.hidden = mode !== "temperature";
  const interval = `${Clock.dateKst(lightClockMs())} ${String(hour).padStart(2, "0")}:00 KST`;
  if (!ppfdLine.hidden) {
    const value = currentLeafPpfd.get(String(row.id));
    ppfdLine.textContent = `Absorbed PPFD · ${Number.isFinite(value) ? number(value, 3) + " μmol m⁻² s⁻¹" : "No matching record"} · ${interval} interval`;
  }
  if (!temperatureLine.hidden) {
    const value = currentLeafTemperature.get(String(row.id));
    temperatureLine.textContent = `Modeled leaf temperature · ${Number.isFinite(value) ? number(value, 2) + " °C" : "No matching record"} · ${interval} interval`;
  }
}
function updateLighting() {
  const lightTime = lightClockMs(),
    date = Clock.dateKst(lightTime),
    midnight = Date.parse(date + "T00:00:00+09:00"),
    displayHour = (lightTime - midnight) / 3600000,
    sourceHour = Math.floor(displayHour),
    endpoint = isTimestampedEndpoint(),
    record = endpoint ? null : forcingByHour.get(date + "T" + String(sourceHour).padStart(2, "0"));
  let elevation, azimuth;
  // A source row can store a representative sample such as 12:30. Its
  // direction is appropriate only when the selected display time matches it.
  const recordedSun = Boolean(record && Number.isFinite(record.solar_sample_hour) &&
    Math.abs(displayHour - record.solar_sample_hour) < 1e-9 &&
    Number.isFinite(record.solar_elevation_deg) &&
    Number.isFinite(record.solar_azimuth_deg));
  if (recordedSun) {
    elevation = record.solar_elevation_deg;
    azimuth = record.solar_azimuth_deg;
    $("light-note").textContent =
      "Sun direction at the matching saved sample. Shadows and material brightness are illustrative.";
  } else {
    const displaySun = CitrusSolarView.displaySolarPosition(date, displayHour, solarSite.latitude, solarSite.longitude);
    elevation = displaySun.elevationDeg;
    azimuth = displaySun.azimuthDeg;
    const origin = solarSite.reference ? "Namwon reference coordinates" : "run coordinates";
    $("light-note").textContent = endpoint
      ? `Endpoint snapshot · display sun calculated from ${origin}.`
      : `Display sun calculated for the selected time from ${origin}. Saved ray-traced PPFD remains hourly.`;
  }
  const e = (elevation * Math.PI) / 180,
    a = (azimuth * Math.PI) / 180,
    centre = bounds.getCenter(new THREE.Vector3()),
    distance = Math.max(3, plantHeight * 4);
  sun.position
    .copy(centre)
    .add(
      new THREE.Vector3(
        Math.sin(a) * Math.cos(e),
        Math.cos(a) * Math.cos(e),
        Math.sin(e),
      ).multiplyScalar(distance),
    );
  sun.target.position.copy(centre);
  // Keep the solar vector, but grade display light gently through twilight.
  const night = elevation <= 0;
  const sunHeight = Math.max(0, Math.sin(e));
  const daylight = THREE.MathUtils.smoothstep(elevation, -8, 22);
  const diffuseFraction = Number.isFinite(record?.diffuse_fraction) ? record.diffuse_fraction : 0.4;
  const directBlend = 1 - 0.67 * THREE.MathUtils.clamp(diffuseFraction, 0, 1);
  // Neutral fill keeps shaded surfaces and night silhouettes readable against
  // white. Directional light still moves the highlights and ground shadow.
  // These are rendering intensities, never replacements for recorded PPFD.
  sun.intensity = night ? 0 : 3.8 * Math.sqrt(sunHeight) * directBlend;
  sun.color.copy(new THREE.Color("#ffd4a7")).lerp(new THREE.Color("#fff9ef"),
    THREE.MathUtils.smoothstep(elevation, 0, 28));
  hemi.intensity = 0.24 + 1.08 * daylight;
  hemi.color.copy(new THREE.Color("#b8c5d6")).lerp(new THREE.Color("#e8edf1"), daylight);
  scene.environmentIntensity = 0.20 + 0.55 * daylight;
  groundShadow.visible = !night;
  groundShadowMaterial.opacity = night ? 0
    : 0.40 * directBlend * THREE.MathUtils.smoothstep(elevation, 0, 6);
  const groundSpan = Math.max(20, plantHeight * 30);
  groundShadow.scale.set(groundSpan, groundSpan, 1);
  groundShadow.position.x = centre.x;
  groundShadow.position.y = centre.y;
  const span = Math.max(1, plantHeight * 1.3);
  Object.assign(sun.shadow.camera, {
    left: -span,
    right: span,
    top: span,
    bottom: -span,
    near: 0.01,
    // Low sun projects a longer path to the ground than to the canopy centre.
    far: distance + plantHeight * (3 + 1 / Math.max(sunHeight, 0.035)),
  });
  sun.shadow.camera.updateProjectionMatrix();
  const sampleHour = record?.solar_sample_hour;
  lightingState = {
    source_record: record || null,
    state_timestamp_kst: frameTimestamp(frames[currentIndex]),
    geometry_timestamp_kst: geometryTimestamp(),
    display_timestamp_kst: lightTime === null ? null : clockTimestamp(lightTime),
    light_preview: lightPreviewMs !== null,
    solar_source: recordedSun ? "recorded" : "display_calculation",
    display_hour_fractional: displayHour,
    solar_direction_time_basis: recordedSun ? "saved_interval_sample" : "display_clock",
    exposure: renderer.toneMappingExposure,
    panorama_loaded: false,
    night,
    sun_intensity: sun.intensity,
    ambient_intensity: hemi.intensity,
    environment_intensity: scene.environmentIntensity,
    ground_shadow_visible: groundShadow.visible,
    ground_shadow_opacity: groundShadowMaterial.opacity,
    ground_shadow_z_m: groundShadow.position.z,
    endpoint_suppressed: endpoint,
    elevation_deg: elevation,
    azimuth_deg: azimuth,
    unit_direction: sun.position
      .clone()
      .sub(sun.target.position)
      .normalize()
      .toArray(),
  };
  renderSolarPanel({ date, site: solarSite, hour: displayHour, recorded: recordedSun,
    sampleHour: recordedSun ? sampleHour : undefined,
    sun: { elevationDeg: elevation, azimuthDeg: azimuth } });
  $("hour-label").textContent = clockTimestamp(lightTime).slice(11, 16);
  updatePlaybackReadouts();
}
function inspect(row) {
  selected = row;
  selectedWoodId = row?.kind === "wood" ? String(row.id) : null;
  if (row?.kind === "fruit" && fruitExplorer?.state.fruit_id !== String(row.id)) {
    fruitExplorer?.selectFruit(String(row.id));
  }
  $("focus").disabled = !row && !rows.some((item) => ["bud", "flower", "ovary", "fruit"].includes(item.kind));
  $("inspector").classList.toggle("source-empty", !row);
  if (!row) {
    $("inspector").textContent = "Select an organ to inspect its CSV values and source.";
    return;
  }
  // The selector contains reproductive organs only; inspecting a leaf or wood
  // segment must not clear its legitimate selection or empty-state message.
  if (["bud", "flower", "ovary", "fruit"].includes(row.kind))
    $("organ").value = row.kind + ":" + row.id;
  const original = JSON.parse(row.record_json);
  const values = [
    ["Organ", row.kind + " · " + row.id],
    ["Parent", row.parent_id],
    ["BBCH", original.bbch],
    ["DAFB", original.dafb],
    ["Peel CCI", Number.isFinite(original.peel_cci) ? number(original.peel_cci, 2) : null],
    [
      "Source radius",
      Number.isFinite(row.radius_m)
        ? number(row.radius_m * 1000, 3) + " mm"
        : null,
    ],
    [
      "Dry mass",
      Number.isFinite(row.dry_mass_g) ? number(row.dry_mass_g, 6) + " g" : null,
    ],
    [
      "Carbon",
      Number.isFinite(row.carbon_g) ? number(row.carbon_g, 6) + " g C" : null,
    ],
    ["Water", Number.isFinite(row.water_g) ? number(row.water_g, 6) + " g" : null],
    [
      "Leaf area",
      Number.isFinite(row.area_m2) ? number(row.area_m2, 6) + " m²" : null,
    ],
    [
      ["bud", "flower", "ovary", "fruit"].includes(row.kind)
        ? "Potential flower-count source"
        : "Source",
      row.source_id,
    ],
  ];
  if (row.kind === "wood") {
    const pools = stemPools(row);
    values.push(["Physiological stem account", row.stem_organ_id]);
    if (Number(row.stem_organ_id) >= 102)
      values.push(["Model branch age", Number.isFinite(row.stem_age_days) ? number(row.stem_age_days, 0) + " days" : "Not recorded"]);
    for (const [label, key] of [["Stem structural carbon", "stem_structural_c_g"], ["Stem soluble sugar", "stem_sugar_c_g"], ["Stem starch", "stem_starch_c_g"], ["Stem NSC", "stem_nsc_c_g"]])
      values.push([label, Number.isFinite(row[key]) ? number(row[key], 6) + " g C" : "Not recorded"]);
    values.push(["Stem NSC fraction", Number.isFinite(pools?.fraction)
      ? number(pools.fraction * 100, 2) + "% of structural + sugar + starch carbon" : "Not recorded"]);
  }
  $("inspector").replaceChildren();
  for (const [key, value] of values) {
    if (value === null || value === undefined || value === "") continue;
    const line = document.createElement("div");
    line.textContent = key + " · " + displayText(value);
    $("inspector").append(line);
  }
  if (row.kind === "leaf") {
    const ppfdLine = document.createElement("div");
    const temperatureLine = document.createElement("div");
    ppfdLine.id = "inspector-leaf-ppfd";
    temperatureLine.id = "inspector-leaf-temperature";
    $("inspector").append(ppfdLine, temperatureLine);
    refreshInspectedLeafOverlays(row);
  }
  if (row.kind === "wood") appendWoodHistory(row);
  const details = document.createElement("details"),
    summary = document.createElement("summary"),
    pre = document.createElement("pre"),
    note = document.createElement("p"),
    download = document.createElement("button");
  summary.textContent = "Source record and JSON download";
  pre.textContent = JSON.stringify(englishRecordPreview(original), null, 2);
  note.textContent = "Numeric fields are unchanged. Original-language prose is retained in the download, without inferred translation.";
  note.className = "help";
  download.id = "organ-download";
  download.textContent = "Download original organ JSON";
  download.onclick = () => downloadJSON(original, "citrus-organ-record.json");
  details.append(summary, note, pre, download);
  $("inspector").append(details);
}
async function choose(index, fit = false, { playbackDriven = false } = {}) {
  if (!playbackDriven && playbackTimeline.length) {
    stopPlayback();
    cursorMs = playbackTimeline[index].epochMs;
    resetPlaybackAnchor();
  }
  const ticket = ++requestNumber;
  const retainWoodFocus = focusMode === "organs" && selectedWoodId !== null;
  $("loading").hidden = false;
  try {
    const next = await geometryRows(index);
    if (ticket !== requestNumber) return;
    currentIndex = index;
    rows = next;
    selected = null;
    const frame = frames[index];
    syncAnimatedHour();
    $("light-option").disabled = !DATA.optional_csv["leaf_light_hourly.csv"] || isTimestampedEndpoint();
    $("light-option").textContent = isTimestampedEndpoint()
      ? "Absorbed PPFD · endpoint unavailable"
      : DATA.optional_csv["leaf_light_hourly.csv"] ? "Recorded absorbed PPFD" : "Absorbed PPFD · no records";
    await loadLeafOverlay();
    if (ticket !== requestNumber) return;
    rebuild();
    const retainedWood = selectedWoodId === null ? null : rows.find((row) => row.kind === "wood" && String(row.id) === selectedWoodId);
    if (retainedWood && retainWoodFocus && !fit) focusRows([retainedWood]);
    else if (fit || focusMode === "organs") wholeTree();
    $("date").textContent = frameLabel(frame);
    updatePlaybackReadouts();
    $("counts").textContent =
      "Leaves " +
      frame.leaf_count +
      " · Buds " + (frame.bud_count || 0) + " · Ovaries " + (frame.ovary_count || 0) + " · Flowers " +
      frame.flower_count +
      " · Fruit " +
      frame.fruit_count;
    $("time").value = index;
    $("time").setAttribute("aria-valuetext", frameLabel(frame));
    $("frame-label").textContent = index + 1 + " / " + frames.length;
    for (const button of $("events").children)
      button.setAttribute("aria-current", String(Number(button.dataset.frame) === index));
    $("carbon").textContent = number(frame.total_c_g);
    $("mass").textContent = number(frame.total_dry_mass_g);
    $("area").textContent = number(frame.leaf_area_m2, 3);
    $("reserve").textContent = number(frame.nsc_c_g);
    $("organ").replaceChildren();
    for (const row of rows.filter(
      (r) => ["bud", "flower", "ovary", "fruit"].includes(r.kind),
    )) {
      const option = document.createElement("option");
      option.value = row.kind + ":" + row.id;
      option.textContent = ({bud:"Flower bud ",flower:"Open flower ",ovary:"Ovary ",fruit:"Fruit "})[row.kind] + displayText(row.id);
      $("organ").append(option);
    }
    if (!$("organ").options.length) {
      const option = document.createElement("option");
      option.textContent = "No reproductive organs in this frame";
      option.value = "";
      $("organ").append(option);
    }
    $("focus").disabled = !rows.some(
      (r) => ["bud", "flower", "ovary", "fruit"].includes(r.kind),
    );
    if (focusMode === "fruit-explorer" && fruitExplorer) {
      const fruit = rows.find((row) => row.kind === "fruit" && String(row.id) === fruitExplorer.state.fruit_id);
      if (fruit) { focusRows([fruit]); focusMode = "fruit-explorer"; inspect(fruit); }
      else { wholeTree(); inspect(null); }
    } else if (focusMode !== "cracking-demo" || !focusCrackingFruit()) inspect(retainedWood || null);
    $("loading").hidden = true;
  } catch (error) {
    $("loading").textContent = error.message;
    $("loading").classList.add("error");
    throw error;
  }
}
let pointerStart = null;
canvas.addEventListener("pointerdown", (e) => {
  pointerStart = [e.clientX, e.clientY];
});
canvas.addEventListener("pointerup", (e) => {
  if (
    !pointerStart ||
    Math.hypot(e.clientX - pointerStart[0], e.clientY - pointerStart[1]) > 5
  )
    return;
  const rect = canvas.getBoundingClientRect();
  pointer.set(
    ((e.clientX - rect.left) / rect.width) * 2 - 1,
    (-(e.clientY - rect.top) / rect.height) * 2 + 1,
  );
  raycaster.setFromCamera(pointer, camera);
  const hit = raycaster
    .intersectObjects(plant.children, false)
    .find((h) => h.object.visible);
  if (hit) inspect(hit.object.userData.rows[hit.instanceId]);
});
$("whole").onclick = wholeTree;
$("focus").onclick = () => {
  const row =
    selected || rows.find((r) => r.kind + ":" + r.id === $("organ").value);
  if (row) {
    inspect(row);
    focusRows([row]);
    // Bring the close-up into view if the viewer panels are stacked.
    $("tree").scrollIntoView({
      block: "start",
      behavior: matchMedia("(prefers-reduced-motion: reduce)").matches ? "instant" : "smooth",
    });
  }
};
$("organ").onchange = () =>
  inspect(rows.find((r) => r.kind + ":" + r.id === $("organ").value));
$("leaf-mode").onchange = updateLeaves;
$("wood-color").onchange = updateWood;
function showWoodNsc(mode) {
  $("wood-color").value = mode;
  if ($("leaf-mode").value === "natural") $("leaf-mode").value = "transparent";
  updateLeaves();
  updateWood();
  $("tree").scrollIntoView({ block: "start", behavior: "instant" });
}
$("show-wood-nsc").onclick = () => showWoodNsc("nsc");
$("show-older-wood-nsc").onclick = () => showWoodNsc("nsc_older");
async function showLeafColor() {
  await loadLeafOverlay();
  updateLeaves();
}
$("color-mode").onchange = showLeafColor;
async function toggleLeafOverlay(mode) {
  const enable = $("color-mode").value !== mode;
  $("color-mode").value = enable ? mode : "natural";
  if (enable && $("leaf-mode").value === "hidden") $("leaf-mode").value = "natural";
  await showLeafColor();
}
$("show-leaf-ppfd").onclick = () => toggleLeafOverlay("light");
$("show-leaf-temperature").onclick = () => toggleLeafOverlay("temperature");
$("hour").onfocus = () => {
  if (lightAnimationMode !== "idle") return;
  lightAnimationMode = null;
  updatePlaybackReadouts();
};
async function chooseManualLightingTime(event) {
  const control = event.target;
  if (control.disabled || !control.validity.valid || !/^\d{2}:\d{2}$/.test(control.value)) return;
  const [hours, minutes] = control.value.split(":").map(Number);
  fixedDisplayMinute = hours * 60 + minutes;
  manualTimeSelected = true;
  lightAnimationMode = null;
  lightPreviewMs = null;
  await refreshClockLighting();
}
$("hour").oninput = chooseManualLightingTime;
$("hour").onchange = chooseManualLightingTime;
$("hour").onblur = () => {
  const time = lightClockMs();
  if (time !== null) $("hour").value = clockTimestamp(time).slice(11, 16);
};
$("animate-day-night").onchange = async () => {
  const enabled = dayNightEnabled();
  manualTimeSelected = false;
  playbackRevision++;
  if (!enabled) {
    lightAnimationMode = null;
    lightAnimationDailyCycle = false;
    lightPreviewMs = null;
    previewPhase = 0;
  } else if (playing || playbackStarting) {
    beginPlaybackLight((nextGrowthDeadlineMs ?? performance.now() + GROWTH_STEP_REAL_MS) - GROWTH_STEP_REAL_MS);
  } else {
    beginIdleLighting();
  }
  await refreshClockLighting();
};
const changePlaybackInterval = async () => {
    stopPlayback();
    resetPlaybackAnchor({ preserveLight: true });
    if (!playbackInterval()) { $("playback-status").textContent = "Enter a positive whole-number interval."; return; }
    await refreshClockLighting();
  };
$("playback-step").oninput = changePlaybackInterval;
$("playback-step").onchange = changePlaybackInterval;
$("playback-unit").onchange = changePlaybackInterval;
$("time").oninput = (e) => choose(Number(e.target.value));
$("last").onclick = () => choose(frames.length - 1, true);
$("play").onclick = async () => {
  if (playing || playbackStarting) {
    stopPlayback();
    return;
  }
  if (!playbackInterval()) { $("playback-step").reportValidity(); return; }
  // Restart changes the selected frame asynchronously. A token cancels startup
  // if a second click, manual seek, or interval edit occurs while it decodes.
  const restart = playbackAtEnd()
    ? setPlaybackTime(playbackTimeline[0].epochMs) : null;
  const token = ++playbackStartToken;
  playbackStarting = true;
  manualTimeSelected = false;
  lightPreviewMs = null;
  previewPhase = 0;
  lightAnimationMode = null;
  $("play").textContent = "Ⅱ Pause";
  $("play").setAttribute("aria-pressed", "true");
  syncAnimatedHour();
  updatePlaybackReadouts();
  try {
    if (restart) await restart;
    if (token !== playbackStartToken || !playbackStarting) return;
    playbackStarting = false;
    nextGrowthDeadlineMs = performance.now() + GROWTH_STEP_REAL_MS;
    beginPlaybackLight(nextGrowthDeadlineMs - GROWTH_STEP_REAL_MS);
    const queueTick = () => {
      const deadline = nextGrowthDeadlineMs;
      playing = setTimeout(async () => {
        try {
          await playbackTick();
          if (token !== playbackStartToken || !playing) return;
          // Retain a monotonic deadline instead of adding rendering time to
          // every interval. Throttled browsers may execute a deadline late.
          nextGrowthDeadlineMs = deadline + GROWTH_STEP_REAL_MS;
          beginPlaybackLight(deadline);
          queueTick();
        } catch (error) {
          if (token !== playbackStartToken) return;
          stopPlayback();
          $("playback-status").textContent = error.message;
        }
      }, Math.max(0, deadline - performance.now()));
    };
    queueTick();
    await refreshClockLighting();
    updatePlaybackReadouts();
  } catch (error) {
    if (token !== playbackStartToken) return;
    stopPlayback();
    $("playback-status").textContent = error.message;
  }
};
function resize() {
  const rect = canvas.getBoundingClientRect();
  renderer.setSize(rect.width, rect.height, false);
  camera.aspect = rect.width / rect.height;
  camera.updateProjectionMatrix();
  if (!bounds.isEmpty() && focusMode === "whole") wholeTree();
}
new ResizeObserver(resize).observe(canvas);
if (matchMedia("(max-width: 900px)").matches) $("settings-panel").open = false;
function openLinkedPanel(hash) {
  if (hash === "#sun-path") $("sun-panel").open = true;
  if (hash === "#controls") $("settings-panel").open = true;
  if (hash === "#records" || hash === "#data") $("records-panel").open = true;
}
document.addEventListener("click", (event) => openLinkedPanel(event.target.closest("a")?.hash));
addEventListener("hashchange", () => openLinkedPanel(location.hash));
openLinkedPanel(location.hash);
function animate() {
  requestAnimationFrame(animate);
  advanceLightAnimation(performance.now());
  controls.update();
  renderer.render(scene, camera);
  const span =
    2 *
    camera.position.distanceTo(controls.target) *
    Math.tan((camera.fov * Math.PI) / 360);
  $("scale").textContent =
    "View height at target: " +
    number(span < 1 ? span * 100 : span, 1) +
    (span < 1 ? " cm" : " m");
}
animate();
(async () => {
  frames = parseCSV(await inflate(DATA.frames_csv));
  playbackTimeline = Clock.buildTimeline(frames);
  // Short recordings advance by hours so the initial Play click does not skip
  // the whole window in one second. Daily and sparse monthly defaults stay
  // unchanged; playback always holds actual saved geometry between records.
  sparseTimeline = playbackTimeline.some((frame, index) =>
    index > 0 && frame.epochMs - playbackTimeline[index - 1].epochMs > DISPLAY_DAY_MS);
  await initCrackingDemo();
  await initFruitExplorer();
  defaultPlaybackUnit = crackingDemo ? "hour" : Clock.defaultIntervalUnit(playbackTimeline);
  $("playback-unit").value = defaultPlaybackUnit;
  $("title").textContent = "CitrusFSPM";
  document.title = "CitrusFSPM";
  const englishLabel = DATA.preview_label && !containsKorean(DATA.preview_label)
    ? DATA.preview_label
    : "Previously saved simulation output. Consult the original run receipt for completion status; source labels are preserved in the JSON download.";
  $("notice").textContent = (DATA.frames < DATA.source_frames
    ? `${DATA.frames} selected source frames; not a new simulation. ` : "") + englishLabel;
  $("time").max = frames.length - 1;
  $("csv-info").textContent =
    frames.length +
    " saved frames · " +
    DATA.chunks.length +
    " CSV chunks · only requested frames are decoded.";
  $("provenance").textContent = JSON.stringify(
    {
      interface_language: "en",
      source_run: displayText(DATA.source_run),
      run_title: displayText(DATA.title),
      geometry_role: DATA.geometry_role,
      three: "0.180.0",
      original_preview_label: displayText(DATA.preview_label),
      source_sha256: DATA.source_sha256 || {},
    },
    null,
    2,
  );
  $("source-download").onclick = () => downloadJSON({
    source_run: DATA.source_run,
    source_sha256: DATA.source_sha256 || {},
    title: DATA.title,
    preview_label: DATA.preview_label,
    metadata: DATA.metadata,
  }, "citrus-source-provenance.json");
  const forcing = DATA.optional_csv["forcing.csv"]
    ? parseCSV(await inflate(DATA.optional_csv["forcing.csv"])) : [];
  for (const record of forcing) {
    const key = String(record.timestamp_kst ?? "").slice(0, 13).replace(" ", "T");
    if (!forcingByHour.has(key)) forcingByHour.set(key, record);
  }
  solarSite = CitrusSolarView.selectSite(DATA.metadata?.meta?.environment, forcing[0]);
  if (DATA.optional_csv["wood_history.csv"]) {
    for (const record of parseCSV(await inflate(DATA.optional_csv["wood_history.csv"]))) {
      const id = String(record.stem_organ_id);
      if (!woodHistoryByStem.has(id)) woodHistoryByStem.set(id, []);
      woodHistoryByStem.get(id).push(record);
    }
    for (const history of woodHistoryByStem.values()) history.sort((a, b) => a.frame - b.frame);
  }
  $("light-option").disabled = !DATA.optional_csv["leaf_light_hourly.csv"];
  if ($("light-option").disabled)
    $("light-option").textContent = "Absorbed PPFD · no records";
  $("temperature-option").disabled = !temperatureChunks.size;
  $("temperature-option").hidden = !temperatureChunks.size;
  $("show-leaf-temperature").hidden = !temperatureChunks.size;
  const blooms = frames.flatMap((f, i) =>
      f.flower_count > 0 && (i === 0 || frames[i - 1].flower_count === 0)
        ? [i]
        : [],
    ),
    harvests = frames.flatMap((f, i) => (f.harvest_count > 0 ? [i] : [])),
    fruitIndex = frames.findIndex((f) => f.fruit_count > 0);
  for (const [indices, label] of [
    [blooms, "Bloom"],
    [harvests, "Post-harvest"],
  ])
    for (const index of indices) {
      const button = document.createElement("button");
      button.dataset.frame = index;
      button.setAttribute("aria-current", "false");
      button.textContent = frameLabel(frames[index]) + " " + label;
      button.onclick = async () => {
        await choose(index, true);
        if (label === "Bloom") {
          $("leaf-mode").value = "transparent";
          updateLeaves();
          focusRows(rows.filter((r) => r.kind === "flower"));
        }
      };
      $("events").append(button);
    }
  $("bloom").disabled = !blooms.length;
  $("fruit").disabled = fruitIndex < 0;
  $("bloom").onclick = async () => {
    const next = blooms.find((i) => i >= currentIndex) ?? blooms[0];
    await choose(next, true);
    $("leaf-mode").value = "transparent";
    updateLeaves();
    focusRows(rows.filter((r) => r.kind === "flower"));
  };
  $("fruit").onclick = async () => {
    fruitExplorer.setTab("fruit");
    fruitExplorer.setView("overview");
    const i = frames[currentIndex].fruit_count > 0 ? currentIndex : fruitIndex;
    await choose(i, true);
    focusRows(rows.filter((r) => r.kind === "fruit"));
  };
  if (crackingDemo) {
    await setPlaybackTime(crackingDemo.samples[0].epochMs);
    wholeTree();
  } else {
    await choose(frames.length - 1, true);
  }
  window.__citrusViewer = {
    ready: true,
    data: DATA,
    frames,
    get index() {
      return currentIndex;
    },
    get rows() {
      return rows;
    },
    get renderedCounts() {
      return renderedCounts;
    },
    get woodState() { return woodDisplayState; },
    get woodMesh() { return woodMesh; },
    get cacheSize() {
      return csvCache.size;
    },
    get selected() {
      return selected;
    },
    get activeChunk() {
      return activeChunk;
    },
    get lightingState() {
      return lightingState;
    },
    get playbackState() {
      return playbackState();
    },
    get lightOverlayState() {
      return lightOverlayState;
    },
    get temperatureOverlayState() {
      return temperatureOverlayState;
    },
    get crackingState() {
      return crackingSample ? {
        sample: crackingSample,
        section_stage: $("cracking-section").dataset.stage,
        preview: $("cracking-time").dataset.preview === "true",
        peel_split_visible: Boolean(peelCrackMesh?.visible),
      } : null;
    },
    get fruitState() { return fruitExplorer?.state; },
    fruitExplorer,
    get camera() {
      return camera;
    },
    get renderer() {
      return renderer;
    },
    get leafMesh() {
      return leafMesh;
    },
    get appearance() {
      return {
        botanical: botanical.metadata,
        white_background: scene.background.isColor && scene.background.getHex() === 0xffffff,
        scenery_visible: false,
        ground_shadow: {
          enabled: true,
          visible: groundShadow.visible,
          opacity: groundShadowMaterial.opacity,
          plane_z_m: groundShadow.position.z,
          role: groundShadow.userData.role,
        },
        panorama_loaded: false,
        ground_image_loaded: false,
        leaf_texture_enabled: Boolean(leafMaterial.map),
        fruit_examples: plant.children.find((mesh) => mesh.material === fruitMaterial)?.userData.citrusAppearance || [],
      };
    },
    choose,
    focusRows,
    wholeTree,
    parseCSV,
    inspect,
    playbackTick,
    setPlaybackTime,
    stopPlayback,
  };
})().catch((error) => {
  console.error(error);
  $("loading").hidden = false;
  $("loading").textContent = error.message;
});
