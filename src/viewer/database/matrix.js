// The two flags are saved outcomes. Never infer a crossing from a rounded strain.
function makeMatrix(onSelect, onError) {
  const root = document.getElementById("matrix");
  const windowSize = 96, pageSize = 30, eventPage = 5;
  const labels = {
    none: "No crossing", new: "New crossing", past: "Earlier crossing",
    missing: "No record", unknown: "Unavailable flag"
  };
  const state = r => r.first_flag === 1 ? "new" : r.persistent === 1 && r.first_flag === 0 ? "past" :
    r.persistent === 0 && r.first_flag === 0 ? "none" : "unknown";
  let source, view, start, end, offset, rows, revision = 0, eventRevision = 0;
  const find = selector => root.querySelector(selector);

  function close() {
    revision++;
    eventRevision++;
    source = view = null;
    rows = new Map();
    start = end = offset = 0;
    root.hidden = true;
    root.replaceChildren();
  }

  function open(db) {
    close();
    if (!db.total || !(db.records.fruit_exchange_hourly?.row_count > 0)) return;
    source = db;
    root.innerHTML = `
      <div class="tools"><h2>Fruit by hour</h2><span class="grow"></span>
        <span class="matrixFile"></span><span>Albedo · 48 h</span></div>
      <div class="matrixLayout">
        <div>
          <div class="tools">
            <span class="matrixBounds"></span><span class="grow"></span>
            <button class="prevFruit">Previous IDs</button><button class="nextFruit">Next IDs</button>
          </div>
          <div id="fruitGrid"></div>
          <div class="matrixKey"></div>
          <p class="note">Select a fruit ID or a point on its row. The window follows the selected hour.</p>
        </div>
        <div class="eventSummary">
          <h3>First crossings · full run</h3>
          <div id="events"></div>
          <div class="tools eventPages">
            <button class="prevEvents">Earlier</button><button class="nextEvents">Later</button>
          </div>
          <p class="note">Each jump selects the lowest fruit ID with a new simulated crossing in that interval. Times are interval starts in KST.</p>
        </div>
      </div>`;
    find(".matrixFile").textContent = db.file?.name || "";
    for (const [key, label] of Object.entries(labels)) {
      const item = document.createElement("span");
      item.className = key;
      item.textContent = label;
      find(".matrixKey").append(item);
    }
    find(".prevFruit").onclick = () => loadPage(offset - pageSize);
    find(".nextFruit").onclick = () => loadPage(offset + pageSize);
    root.hidden = false;
    loadEvents(0, []);
  }

  // Limit each scan as well as the returned rows. This lets other selections
  // use the same worker even if a very long run has no first crossings.
  async function loadEvents(after, previous) {
    const token = ++eventRevision;
    const list = find("#events"), nav = find(".eventPages");
    list.textContent = "Looking for crossings…";
    nav.hidden = true;
    try {
      const events = [];
      for (let lo = after + 1; lo <= source.total && events.length <= eventPage; lo += 720) {
        const batch = await source.query(`
          SELECT hour_id, min(interval_start_kst) AS stamp, min(fruit_id) AS first_id,
                 count(DISTINCT fruit_id) AS n
          FROM fruit_exchange_hourly
          WHERE hour_id BETWEEN ? AND ? AND albedo_first_crack_48h = 1
          GROUP BY hour_id ORDER BY hour_id LIMIT ?`, [lo, lo + 719, eventPage + 1 - events.length]);
        if (token !== eventRevision) return;
        events.push(...batch);
      }
      list.replaceChildren();
      if (!events.length) list.textContent = "No first crossings recorded.";
      for (const e of events.slice(0, eventPage)) {
        const b = document.createElement("button");
        const count = document.createElement("b"), time = document.createElement("span");
        count.textContent = "h" + e.hour_id + " · " + e.n + " new";
        time.textContent = e.stamp?.replace("T", " ").slice(0, 16) || "Time unavailable";
        b.append(count, time);
        b.dataset.event = e.hour_id;
        b.classList.toggle("active", e.hour_id === view?.hour);
        b.onclick = () => onSelect({hour: e.hour_id, kind: "fruit", id: e.first_id});
        list.append(b);
      }
      nav.hidden = !previous.length && events.length <= eventPage;
      find(".prevEvents").disabled = !previous.length;
      find(".nextEvents").disabled = events.length <= eventPage;
      find(".prevEvents").onclick = () => loadEvents(previous.at(-1), previous.slice(0, -1));
      find(".nextEvents").onclick = () => loadEvents(events[eventPage - 1].hour_id, [...previous, after]);
    } catch (e) {
      if (token === eventRevision) { list.textContent = "Crossings unavailable."; onError(e); }
    }
  }

  function drawRows() {
    const grid = find("#fruitGrid"), width = end - start + 1;
    grid.replaceChildren();
    if (!rows.size) {
      grid.textContent = "No fruit records in this time window.";
      return;
    }
    const head = document.createElement("div");
    head.className = "matrixRow axis";
    head.innerHTML = "<span>Fruit ID</span><div></div>";
    for (let h = start; h <= end; h += 24) {
      const label = document.createElement("span");
      label.textContent = "h" + h;
      label.style.left = 100 * (h - start) / width + "%";
      head.lastElementChild.append(label);
    }
    grid.append(head);
    for (const [id, flags] of rows) {
      const row = document.createElement("div"), button = document.createElement("button");
      const track = document.createElement("div");
      row.className = "matrixRow";
      row.dataset.id = id;
      button.textContent = "#" + id;
      button.onclick = () => onSelect({hour: view.hour, kind: "fruit", id});
      track.className = "track";
      // Merge consecutive identical states without averaging over sparse gaps.
      for (let i = 0; i < width;) {
        let j = i + 1;
        while (j < width && flags[i] === flags[j]) j++;
        const block = document.createElement("i");
        block.className = flags[i];
        block.style.width = 100 * (j - i) / width + "%";
        track.append(block);
        i = j;
      }
      const index = e => {
        const box = track.getBoundingClientRect();
        return Math.min(width - 1, Math.max(0, Math.floor((e.clientX - box.left) / box.width * width)));
      };
      track.onpointermove = e => {
        const i = index(e);
        track.title = "#" + id + " · h" + (start + i) + " · " + labels[flags[i]];
      };
      track.onclick = e => onSelect({hour: start + index(e), kind: "fruit", id});
      row.append(button, track);
      grid.append(row);
    }
    highlight();
  }

  function highlight() {
    const grid = find("#fruitGrid");
    grid.style.setProperty("--cursor", 100 * (view.hour - start + .5) / (end - start + 1) + "%");
    for (const el of grid.querySelectorAll("[data-id]")) {
      const id = Number(el.dataset.id);
      el.classList.toggle("active", view.kind === "fruit" && id === view.id);
      el.firstElementChild.setAttribute("aria-label",
        "Select fruit " + id + " at h" + view.hour + " · " + labels[rows.get(id)[view.hour - start]]);
    }
  }

  async function loadPage(requested) {
    const token = ++revision;
    const prev = find(".prevFruit"), next = find(".nextFruit");
    const bounds = find(".matrixBounds"), grid = find("#fruitGrid");
    prev.disabled = next.disabled = true;
    grid.textContent = "Loading fruit records…";
    rows = new Map();
    const range = " FROM fruit_exchange_hourly WHERE hour_id BETWEEN ? AND ?";
    bounds.textContent = "h" + start + "–" + end;
    try {
      // Only count preceding IDs when a selection moves outside the visible page.
      if (requested == null && view.kind === "fruit" && view.id != null) {
        const [rank] = await source.query("SELECT count(DISTINCT fruit_id) AS n" + range +
          " AND fruit_id < ?", [start, end, view.id]);
        if (token !== revision) return;
        requested = Math.floor(rank.n / pageSize) * pageSize;
      }
      offset = requested || 0;
      const page = await source.query("SELECT DISTINCT fruit_id" + range +
        " ORDER BY fruit_id LIMIT ? OFFSET ?", [start, end, pageSize + 1, offset]);
      if (token !== revision) return;
      if (!page.length && offset) return loadPage(0);
      const ids = page.slice(0, pageSize).map(r => r.fruit_id);
      if (ids.length) {
        const data = await source.query("SELECT fruit_id,hour_id,albedo_first_crack_48h AS first_flag," +
          "albedo_cracked_48h AS persistent" + range + " AND fruit_id IN (" + ids.map(() => "?").join(",") +
          ")", [start, end, ...ids]);
        if (token !== revision) return;
        for (const id of ids) rows.set(id, Array(end - start + 1).fill("missing"));
        for (const r of data) rows.get(r.fruit_id)[r.hour_id - start] = state(r);
        bounds.textContent += " · IDs " + (offset + 1) + "–" + (offset + ids.length);
      }
      prev.disabled = !offset;
      next.disabled = page.length <= pageSize;
      drawRows();
    } catch (e) {
      if (token === revision) { grid.textContent = "Fruit records unavailable."; onError(e); }
    }
  }

  function update({hour, kind, id}) {
    if (!source) return;
    const newFruit = kind === "fruit" && (view?.kind !== kind || view?.id !== id);
    view = {hour, kind, id};
    for (const b of find("#events").children) b.classList.toggle("active", Number(b.dataset.event) === hour);
    if (hour < start || hour > end || (newFruit && !rows.has(id))) {
      start = Math.floor((hour - 1) / windowSize) * windowSize + 1;
      end = Math.min(start + windowSize - 1, source.total);
      return loadPage();
    }
    highlight();
  }

  return {open, update, close};
}
