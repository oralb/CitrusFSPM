(function (root) {
  "use strict";
  const HOUR = 3600000, DAY = 24 * HOUR;
  const numeric = (value) => value === null || value === undefined || value === ""
    ? null : Number.isFinite(Number(value)) ? Number(value) : null;
  const timestamp = (record) => {
    const value = record.timestamp_kst || (record.date ? record.date + "T00:00:00" : "");
    return value ? Date.parse(String(value).replace(" ", "T") + "+09:00") : NaN;
  };
  const date = (epoch) => Number.isFinite(epoch)
    ? new Date(epoch + 9 * HOUR).toISOString().slice(0, 10) : "Not recorded";
  const format = (value, digits = 2) => Number.isFinite(value)
    ? value.toLocaleString("en-US", { maximumFractionDigits: digits }) : "Not recorded";

  function buildIndex(history, daily, events, frames) {
    const fruits = new Map();
    function account(id) {
      id = String(id);
      if (!fruits.has(id)) fruits.set(id, { id, samples: [], geometry: [], harvestMs: null, bornOn: null });
      return fruits.get(id);
    }
    for (const record of [...daily, ...history]) {
      const id = record.id ?? record.fruit_id;
      if (id === null || id === undefined || id === "") continue;
      const epochMs = timestamp(record);
      if (!Number.isFinite(epochMs)) continue;
      const fruit = account(id);
      const sample = { ...record, epochMs, frame: numeric(record.frame),
        dry_mass_g: numeric(record.dry_mass_g), water_g: numeric(record.water_g),
        radius_m: numeric(record.radius_m), dafb: numeric(record.dafb) };
      sample.fresh_mass_g = sample.dry_mass_g !== null && sample.water_g !== null
        ? sample.dry_mass_g + sample.water_g : null;
      sample.diameter_mm = sample.radius_m === null ? null : sample.radius_m * 2000;
      fruit.samples.push(sample);
      if (sample.frame !== null) fruit.geometry.push(sample);
      if (record.born_on) fruit.bornOn = record.born_on;
      if (record.parent_id) fruit.parentId = record.parent_id;
    }
    const elapsed = frames.length ? numeric(frames[0].time_h) : null;
    const origin = elapsed === null ? NaN : timestamp(frames[0]) - elapsed * HOUR;
    for (const event of events) {
      if (event.event !== "harvest" || !fruits.has(String(event.fruit_id))) continue;
      const hours = numeric(event.time_h);
      const time = event.timestamp_kst ? timestamp(event) : hours === null ? NaN : origin + hours * HOUR;
      if (Number.isFinite(time)) account(event.fruit_id).harvestMs = time;
    }
    for (const fruit of fruits.values()) {
      // Geometry is appended after daily records and carries the saved frame ID.
      const byTime = new Map();
      for (const sample of fruit.samples) {
        const merged = { ...byTime.get(sample.epochMs) };
        for (const [key, value] of Object.entries(sample)) {
          if (value !== null && value !== undefined) merged[key] = value;
        }
        byTime.set(sample.epochMs, merged);
      }
      fruit.samples = [...byTime.values()].sort((a, b) => a.epochMs - b.epochMs);
      fruit.geometry.sort((a, b) => a.epochMs - b.epochMs);
    }
    return new Map([...fruits].sort(([a], [b]) => a.localeCompare(b, "en", { numeric: true })));
  }

  function sampleAt(fruit, cursorMs) {
    let low = 0, high = fruit.samples.length;
    while (low < high) {
      const middle = (low + high) >>> 1;
      if (fruit.samples[middle].epochMs <= cursorMs) low = middle + 1;
      else high = middle;
    }
    return low ? fruit.samples[low - 1] : null;
  }

  function statusAt(fruit, cursorMs, visible) {
    if (fruit.harvestMs !== null && cursorMs >= fruit.harvestMs) return "Harvested";
    if (visible) return "Attached";
    if (!fruit.samples.length || cursorMs < fruit.samples[0].epochMs) return "Before fruit set";
    return "Outside saved fruit geometry";
  }

  const shootId = (sample) => sample?.shoot_id === undefined || sample.shoot_id === null || sample.shoot_id === ""
    ? null : String(sample.shoot_id);
  const branchLabel = (sample) => shootId(sample) === null ? "Not recorded" : "Branch " + shootId(sample);

  function branchCountsAt(index, visibleIds, cursorMs) {
    const counts = new Map();
    let unknown = 0;
    for (const id of visibleIds) {
      const fruit = index.get(String(id));
      const branch = shootId(fruit ? sampleAt(fruit, cursorMs) : null);
      if (branch === null) { unknown++; continue; }
      counts.set(branch, (counts.get(branch) || 0) + 1);
    }
    return { counts, unknown };
  }

  function plot(svg, samples, metric, cursorMs) {
    const ns = "http://www.w3.org/2000/svg";
    const element = (tag, attributes, text) => {
      const node = document.createElementNS(ns, tag);
      for (const [key, value] of Object.entries(attributes)) node.setAttribute(key, value);
      if (text !== undefined) node.textContent = text;
      svg.append(node);
      return node;
    };
    svg.replaceChildren();
    const available = samples.filter((sample) => Number.isFinite(sample[metric]));
    if (!available.length) {
      element("text", { x: 320, y: 105, "text-anchor": "middle" }, "No recorded values for this metric");
      return;
    }
    const first = samples[0].epochMs, span = Math.max(DAY, samples.at(-1).epochMs - first);
    const min = Math.min(0, ...available.map((sample) => sample[metric]));
    const max = Math.max(min + 1e-6, ...available.map((sample) => sample[metric]));
    const x = (value) => 64 + 552 * (value - first) / span;
    const y = (value) => 167 - 132 * (value - min) / (max - min);
    for (let tick = 0; tick <= 3; tick++) {
      const value = min + (max - min) * tick / 3;
      element("line", { x1: 64, y1: y(value), x2: 616, y2: y(value), stroke: "#e1e7e7" });
      element("text", { x: 54, y: y(value) + 4, "text-anchor": "end" }, format(value));
      element("text", { x: 64 + 552 * tick / 3, y: 190, "text-anchor": "middle" },
        format(span / DAY * tick / 3, 0));
    }
    element("polyline", { points: available.map((sample) => x(sample.epochMs) + "," + y(sample[metric])).join(" "),
      fill: "none", stroke: "#357462", "stroke-width": 2.7 });
    if (available.length === 1) element("circle", {
      cx: x(available[0].epochMs), cy: y(available[0][metric]), r: 4, fill: "#357462" });
    if (cursorMs >= first && cursorMs <= samples.at(-1).epochMs) {
      element("line", { x1: x(cursorMs), x2: x(cursorMs), y1: 28, y2: 167,
        stroke: "#bc6a2f", "stroke-dasharray": "4 4" });
    }
    element("text", { x: 340, y: 215, "text-anchor": "middle" }, "Days since first recorded fruit state");
  }

  function create({ document, index, crackingIds, onSelect, onFocus, onShowAll, onJump, onMode }) {
    const $ = (id) => document.getElementById(id);
    let activeId = index.keys().next().value ?? null, activeView = "overview";
    let cursorMs = null, visibleIds = new Set(), renderedTableKey = null;
    let activeTab = "growth", chartKey = null;
    const select = $("fruit-select");
    for (const fruit of index.values()) {
      const option = document.createElement("option");
      option.value = fruit.id;
      option.textContent = "Fruit " + fruit.id;
      select.append(option);
    }
    select.disabled = !index.size;
    $("fruit-empty").hidden = Boolean(index.size);
    $("fruit-content").hidden = !index.size;

    function setTab(tab) {
      activeTab = tab;
      $("fruit-panel").hidden = tab !== "fruit";
      $("sun-panel").hidden = tab === "fruit";
      for (const button of document.querySelectorAll("[data-viewer-tab]")) {
        const selected = button.dataset.viewerTab === tab;
        button.setAttribute("aria-selected", String(selected));
        button.tabIndex = selected ? 0 : -1;
      }
      if (tab === "fruit") render();
    }

    function selectFruit(id, { focus = false } = {}) {
      id = String(id);
      if (!index.has(id)) return;
      activeId = id;
      select.value = id;
      onSelect(id);
      chartKey = null;
      render();
      if (focus) onFocus(index.get(id));
    }

    function setView(view) {
      activeView = view;
      $("fruit-overview").hidden = view !== "overview";
      $("fruit-development").hidden = view !== "development";
      $("fruit-cracking").hidden = view !== "cracking";
      for (const button of document.querySelectorAll("[data-fruit-view]")) {
        button.setAttribute("aria-pressed", String(button.dataset.fruitView === view));
      }
      onMode(view, activeId);
      render();
    }

    function cell(row, value) {
      const entry = document.createElement("td");
      entry.textContent = value;
      row.append(entry);
      return entry;
    }

    function render() {
      if (cursorMs === null) return;
      const branches = branchCountsAt(index, visibleIds, cursorMs);
      $("fruit-summary").textContent = index.size + " recorded fruit · " + visibleIds.size + " attached in this saved scene"
        + (branches.counts.size ? " · " + branches.counts.size
          + (branches.unknown ? " identified bearing branches" : " bearing branches") : "");
      if (!index.size) return;
      const fruit = index.get(activeId), sample = sampleAt(fruit, cursorMs);
      $("fruit-growth-time").max = fruit.samples.length - 1;
      $("fruit-growth-time").value = sample ? fruit.samples.indexOf(sample) : 0;
      $("fruit-state").textContent = statusAt(fruit, cursorMs, visibleIds.has(activeId));
      $("fruit-record-time").textContent = sample ? "Values saved " + date(sample.epochMs) + " KST"
        : "No fruit values at this playback time";
      $("fruit-age").textContent = sample ? format(sample.dafb, 1) : "Not recorded";
      $("fruit-fresh").textContent = sample ? format(sample.fresh_mass_g) : "Not recorded";
      $("fruit-dry").textContent = sample ? format(sample.dry_mass_g) : "Not recorded";
      $("fruit-diameter").textContent = sample ? format(sample.diameter_mm) : "Not recorded";
      $("fruit-bloom-date").textContent = fruit.bornOn || "Not recorded";
      $("fruit-bearing-branch").textContent = branchLabel(sample);
      $("fruit-harvest-date").textContent = date(fruit.harvestMs);
      $("fruit-maturity-state").textContent = sample?.ripeness_stage || sample?.maturity_stage || "Not recorded";
      $("fruit-ripening-note").textContent = "Peel colour follows the Aoshima CCI curve against days after full bloom (130–222 DAFB). Outside this range the endpoint colour is held.";
      $("fruit-focus").disabled = !fruit.geometry.length;
      const key = activeId + ":" + $("fruit-metric").value + ":" + cursorMs;
      if (key !== chartKey && activeView === "development") {
        plot($("fruit-growth-chart"), fruit.samples, $("fruit-metric").value, cursorMs);
        chartKey = key;
      }
      const hasCracking = crackingIds.has(activeId);
      $("fruit-cracking-empty").hidden = hasCracking;
      $("cracking-demo").hidden = activeView !== "cracking" || !hasCracking;
      const tableKey = cursorMs + ":" + activeId;
      if (activeView === "overview" && tableKey !== renderedTableKey) {
        const body = $("fruit-list");
        body.replaceChildren();
        for (const item of index.values()) {
          const saved = sampleAt(item, cursorMs), row = document.createElement("tr");
          row.dataset.fruitId = item.id;
          row.setAttribute("aria-selected", String(item.id === activeId));
          const button = document.createElement("button");
          button.textContent = "Fruit " + item.id;
          button.onclick = () => { selectFruit(item.id); setView("development"); };
          const first = document.createElement("td");
          first.append(button);
          row.append(first);
          cell(row, saved ? branchLabel(saved) : "—");
          cell(row, statusAt(item, cursorMs, visibleIds.has(item.id)));
          cell(row, saved && Number.isFinite(saved.dafb) ? format(saved.dafb, 1) : "—");
          cell(row, saved && Number.isFinite(saved.fresh_mass_g) ? format(saved.fresh_mass_g) : "—");
          cell(row, crackingIds.has(item.id) ? "Available" : "Not recorded");
          body.append(row);
        }
        renderedTableKey = tableKey;
      }
    }

    document.querySelectorAll("[data-viewer-tab]").forEach((button) => {
      button.onclick = () => setTab(button.dataset.viewerTab);
      button.onkeydown = (event) => {
        if (!["ArrowLeft", "ArrowRight", "Home", "End"].includes(event.key)) return;
        event.preventDefault();
        setTab(event.key === "Home" ? "growth" : event.key === "End" ? "fruit"
          : activeTab === "growth" ? "fruit" : "growth");
        document.querySelector('[data-viewer-tab="' + activeTab + '"]').focus();
      };
    });
    document.querySelectorAll("[data-fruit-view]").forEach((button) => {
      button.onclick = () => setView(button.dataset.fruitView);
    });
    select.onchange = () => selectFruit(select.value);
    $("fruit-focus").onclick = () => onFocus(index.get(activeId));
    $("fruit-show-all").onclick = onShowAll;
    $("fruit-metric").onchange = render;
    const dateRange = $("fruit-growth-time");
    dateRange.oninput = () => onJump(index.get(activeId).samples[Number(dateRange.value)].epochMs);
    return {
      setTab, setView, selectFruit,
      update(time, rows) {
        cursorMs = time;
        visibleIds = new Set(rows.filter((row) => row.kind === "fruit").map((row) => String(row.id)));
        const fruit = index.get(activeId);
        if (fruit) {
          dateRange.max = fruit.samples.length - 1;
          const sample = sampleAt(fruit, time);
          dateRange.value = sample ? fruit.samples.indexOf(sample) : 0;
          dateRange.setAttribute("aria-valuetext", date(sample?.epochMs));
        }
        render();
      },
      get state() {
        const branches = branchCountsAt(index, visibleIds, cursorMs);
        return { tab: activeTab, view: activeView, fruit_id: activeId,
          recorded_count: index.size, attached_count: visibleIds.size,
          bearing_branch_count: branches.counts.size,
          fruit_by_branch: Object.fromEntries(branches.counts), unknown_branch_count: branches.unknown };
      },
    };
  }
  const api = { buildIndex, sampleAt, statusAt, branchCountsAt, create };
  if (typeof module !== "undefined" && module.exports) module.exports = api;
  root.CitrusFruitExplorer = api;
})(globalThis);
