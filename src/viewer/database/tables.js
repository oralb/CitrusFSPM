"use strict";

// Results browser. Only filters that apply to the chosen table trigger a new page.
function makeTables(onSelect, onError) {
  const el = id => document.getElementById(id);
  const table = el("tables"), grid = el("grid"), hourBox = el("onlyHour"), organBox = el("onlyOrgan");
  const pageSize = 35;
  let source, selection, page, version = 0, pageKey;
  const cadence = new Set(["hour", "hour end", "accepted interval", "assay clock"]);
  const searchable = new Map([
    ["documents", ["path", "role"]], ["fields", ["table_name", "column_name"]],
    ["settings", ["document", "path"]], ["run_info", ["key"]],
    ["model_constants", ["source", "name", "basis"]]
  ]);
  // The catalog may contain arbitrary native CSV names. Quote identifiers and bind values.
  const quote = name => '"' + name.replaceAll('"', '""') + '"';
  const kinds = new Map();
  function register(names, column, ...types) {
    for (const name of names) kinds.set(name, {column, types});
  }
  register(["leaf_hourly", "leaf_light_hourly", "leaf_temperature_hourly"], "leaf_id", "leaf");
  register(["fruit_hourly", "fruit_exchange_hourly", "fruit_water_hourly", "canopy_rind_hourly",
    "canopy_fruit_surface", "fruit_surface_hourly"], "fruit_id", "fruit");
  register(["flower_hourly", "bud_development_daily", "flower_bud_sites"], "flower_id", "flower");
  register(["organ_hourly"], "organ_id", "leaf", "stem", "root");
  register(["organ_frost_hourly"], "organ_id", "leaf", "shoot", "bud", "root");
  register(["organ_daily"], "id", "leaf", "stem", "root");
  register(["fruit_daily"], "id", "fruit");
  register(["leaf_removal_events"], "id", "leaf");

  // Project flags instead of documents and frames. Fetch an individual payload by
  // its stable key on expansion. Keep short scalar settings visible in the grid.
  const frame = {columns:"timestamp_kst,time_h,frame_json IS NOT NULL AS frame_json",
    field:"frame_json", keys:["timestamp_kst"]};
  const lazy = new Map([
    ["scene_frames", frame], ["geometry_intervals", frame],
    ["documents", {columns:"path,role,sha256,content IS NOT NULL AS content,content_sha256",
      field:"content", keys:["path"]}],
    ["settings", {columns:"document,path,substr(value_json,1,141) AS value_json",
      field:"value_json", keys:["document","path"], preview:true}]
  ]);

  function cell(td, name, column, row, ticket) {
    const spec = lazy.get(name), value = row[column];
    const flag = spec?.field === column && !spec.preview;
    if (value == null || (flag && !value)) {
      td.textContent = "NULL";
      return;
    }
    const text = String(value);
    if (!flag && text.length <= 140) {
      td.textContent = text;
      return;
    }
    const details = document.createElement("details"), summary = document.createElement("summary");
    const pre = document.createElement("pre");
    summary.textContent = flag ? "Show " + column : text.slice(0,84) + "…";
    details.append(summary,pre);
    td.append(details);
    let loading = false;
    details.ontoggle = async () => {
      if (!details.open || loading || ticket !== version) return;
      loading = true;
      pre.textContent = "Loading…";
      try {
        let full = value;
        if (spec?.field === column) {
          const where = spec.keys.map(key => quote(key) + "=?").join(" AND ");
          const sql = "SELECT " + quote(column) + " FROM " + quote(name) + " WHERE " + where;
          const [result] = await source.query(sql, spec.keys.map(key => row[key]));
          full = result?.[column];
        }
        if (ticket !== version) return;
        pre.textContent = full == null ? "NULL" : String(full);
        details.ontoggle = null;
      } catch (err) {
        if (ticket !== version) return;
        loading = false;
        pre.textContent = "Could not load this value. Reopen to try again.";
        onError(err);
      }
    };
  }

  function render(name, rows, ticket) {
    const offset = page * pageSize;
    el("back").disabled = !page;
    el("forward").disabled = rows.length <= pageSize;
    el("pageInfo").textContent = rows.length ?
      (offset + 1) + "–" + (offset + Math.min(pageSize,rows.length)) : "0 rows";
    if (!rows.length) {
      grid.textContent = source.records[name].row_count ? "No records match these filters." : "No rows recorded.";
      return;
    }
    const view = document.createElement("table"), head = view.createTHead().insertRow();
    const body = view.createTBody(), columns = Object.keys(rows[0]), entity = kinds.get(name);
    for (const key of columns) {
      const th = document.createElement("th");
      th.textContent = key;
      head.append(th);
    }
    for (const row of rows.slice(0,pageSize)) {
      const tr = body.insertRow();
      // Unlinked event timestamps are never rounded to the nearest accepted hour.
      const hour = row.hour_id, id = entity && row[entity.column];
      const kind = entity?.types.length === 1 ? entity.types[0] : row.kind;
      const linked = id != null && entity?.types.includes(kind);
      const pick = async () => {
        if (ticket !== version) return;
        try { await onSelect(linked ? {hour,kind,id} : {hour}); }
        catch (err) { if (ticket === version) onError(err); }
      };
      const canSelect = Number.isSafeInteger(hour) && hour >= 1 && hour <= source.total;
      if (canSelect) {
        tr.style.cursor = "pointer";
        tr.onclick = e => { if (!e.target.closest("button,details") && !window.getSelection()?.toString()) pick(); };
      }
      for (const column of columns) {
        const td = tr.insertCell();
        if (canSelect && column === "hour_id") {
          const button = document.createElement("button");
          button.type = "button";
          button.textContent = String(hour);
          button.title = "Select hour " + hour + (linked ? " · " + kind + " #" + id : "");
          button.setAttribute("aria-label",button.title);
          button.onclick = pick;
          td.append(button);
        } else cell(td,name,column,row,ticket);
      }
    }
    grid.replaceChildren(view);
  }

  async function draw(step = 0) {
    const name = table.value;
    if (!selection || !source || !Object.hasOwn(source.records,name)) return;
    const {hour,kind,id} = selection;
    const keys = searchable.get(name), entity = kinds.get(name);
    hourBox.disabled = !cadence.has(source.records[name].cadence);
    organBox.disabled = id == null || !entity?.types.includes(kind);
    el("filterWrap").hidden = !keys;
    const filters = [], params = [];
    if (hourBox.checked && !hourBox.disabled) {
      filters.push("hour_id=?");
      params.push(hour);
    }
    if (organBox.checked && !organBox.disabled) {
      if (entity.types.length > 1) {
        filters.push("kind=?");
        params.push(kind);
      }
      filters.push(quote(entity.column) + "=?");
      params.push(id);
    }
    const term = el("filter").value.trim();
    if (keys && term) {
      filters.push("(" + keys.map(k => quote(k) + " LIKE ?").join(" OR ") + ")");
      params.push(...keys.map(() => "%" + term + "%"));
    }
    const where = filters.length ? " WHERE " + filters.join(" AND ") : "";
    const sql = "SELECT " + (lazy.get(name)?.columns || "*") + " FROM " + quote(name) + where;
    const key = JSON.stringify([sql, ...params.map(String)]);
    if (pageKey === key && !step) return;
    page = pageKey === key ? Math.max(0, page + step) : 0;
    pageKey = key;
    const ticket = ++version;
    el("back").disabled = el("forward").disabled = true;
    el("pageInfo").textContent = "Loading…";
    grid.replaceChildren();
    try {
      const rows = await source.query(sql + " LIMIT ? OFFSET ?", [...params,pageSize+1,page*pageSize]);
      if (ticket === version) render(name,rows,ticket);
    } catch (err) {
      if (ticket !== version) return;
      pageKey = null;
      el("pageInfo").textContent = "Could not read table.";
      onError(err);
    }
  }

  function close() {
    ++version;
    source = selection = pageKey = null;
    page = 0;
    table.replaceChildren();
    grid.replaceChildren();
    el("pageInfo").textContent = el("filter").value = "";
    el("back").disabled = el("forward").disabled = true;
  }
  function open(db, preferredName) {
    close();
    source = db;
    for (const name of Object.keys(db.records).sort()) {
      const count = db.records[name].row_count;
      table.add(new Option(name + " (" + count.toLocaleString() + ")", name));
    }
    if (Object.hasOwn(db.records, preferredName)) table.value = preferredName;
  }
  function update(next) {
    const entity = kinds.get(table.value);
    if (organBox.checked && entity?.types.includes(selection?.kind) && !entity.types.includes(next.kind)) {
      const names = {leaf:["leaf_hourly","organ_frost_hourly"],fruit:["fruit_hourly"],flower:["flower_hourly"],
        shoot:["organ_frost_hourly"],bud:["organ_frost_hourly"],stem:["organ_hourly"],root:["organ_hourly","organ_frost_hourly"]};
      const target = names[next.kind]?.find(name => source.records[name]?.row_count);
      if (target) table.value = target;
    }
    selection = {...next};
    return draw();
  }
  table.onchange = hourBox.onchange = organBox.onchange = el("filter").oninput = () => draw();
  el("back").onclick = () => draw(-1);
  el("forward").onclick = () => draw(1);
  return {open,update,close};
}
