"use strict";

// Keep the cursor on the exact accepted hour even when plotting binned means.
function makePlot(el, onHour) {
  const ns = "http://www.w3.org/2000/svg";
  let data, geometry, selection;
  function svg(tag, attrs, text) {
    const node = document.createElementNS(ns, tag);
    for (const [key, value] of Object.entries(attrs)) node.setAttribute(key, value);
    if (text != null) node.textContent = text;
    return node;
  }

  function clear() {
    data = geometry = selection = null;
    el.removeAttribute("title");
    el.replaceChildren();
  }

  function cursor(hour, values = []) {
    selection = {hour, values};
    if (!geometry) return;
    const {x, y, marker, top, bottom} = geometry;
    marker.replaceChildren();
    if (!Number.isInteger(hour) || hour < 1 || hour > data.total) return;
    const cx = x(hour);
    marker.append(svg("line", {x1:cx, x2:cx, y1:top, y2:bottom, stroke:"#496359", "stroke-dasharray":"3 3"}));
    data.curves.forEach(({color}, i) => {
      if (Number.isFinite(values[i])) {
        marker.append(svg("circle", {cx, cy:y(values[i]), r:4.5, fill:color, stroke:"white", "stroke-width":1.6}));
      }
    });
  }

  function draw() {
    if (!data) return;
    const {curves, total, unit, stride = 1} = data;
    const width = el.clientWidth, height = el.clientHeight;
    if (!width || !height) return; // A hidden panel is redrawn when it appears.
    geometry = null;
    let lo = Infinity, hi = -Infinity;
    for (const curve of curves) {
      for (const {low, high, y} of curve.points) {
        if (!Number.isFinite(y)) continue;
        lo = Math.min(lo, Number.isFinite(low) ? low : y);
        hi = Math.max(hi, Number.isFinite(high) ? high : y);
      }
    }
    if (lo > hi || !total) {
      el.textContent = "No recorded values for this selection.";
      return;
    }
    const pad = (hi-lo)*0.08 || Math.abs(lo)*0.05 || 0.01;
    lo = lo >= 0 ? Math.max(0, lo-pad) : lo-pad;
    hi = hi <= 0 && lo < 0 ? Math.min(0, hi+pad) : hi+pad;
    const ticks = height > 120 ? 4 : 2;
    const step = (hi-lo)/ticks;
    const labels = Array.from({length:ticks+1}, (_,i) => {
      const n = lo + step*i;
      const precision = Math.ceil(Math.log10(Math.abs(n)/step)) + 2;
      return Math.abs(n) < step*1e-8 ? "0" : String(Number(n.toPrecision(Math.min(15, Math.max(2, precision)))));
    });
    const left = Math.max(36, Math.max(...labels.map(s => s.length))*7+8);
    const right = Math.max(left+1, width-10), top = 11, bottom = height-24;
    const x = h => total === 1 ? (left+right)/2 : left+(h-1)*(right-left)/(total-1);
    const y = n => bottom-(n-lo)*(bottom-top)/(hi-lo);
    const chart = svg("svg", {viewBox:"0 0 "+width+" "+height, role:"img",
      "aria-label":(unit || "Value")+" by accepted hour, KST"});
    labels.forEach((s,i) => {
      const py = y(lo+step*i);
      chart.append(svg("line", {x1:left, x2:right, y1:py, y2:py, stroke:"#e2e9e4"}),
        svg("text", {x:left-6, y:py+4, "text-anchor":"end"}, s));
    });
    const divisions = Math.min(total-1, Math.max(1, Math.floor((right-left)/78)));
    for (let i=0; i<=divisions; i++) {
      const h = divisions ? 1+Math.round(i*(total-1)/divisions) : 1;
      const anchor = !divisions ? "middle" : i === 0 ? "start" : i === divisions ? "end" : "middle";
      chart.append(svg("text", {x:x(h), y:height-5, "text-anchor":anchor}, "h"+h));
    }

    curves.forEach(({color, points}, index) => {
      let path = "", whiskers = "", previous = null;
      const singletons = svg("g", {fill:color});
      // An incomplete bin can contain a gap anywhere. Isolate its mean rather
      // than drawing a continuous trace through an unknown interval.
      const full = p => p && Number.isFinite(p.y) && (p.h-1)%stride === 0 &&
        (p.n ?? 1) === Math.min(stride, total-p.h+1);
      points.forEach((p,i) => {
        if (!Number.isFinite(p.y)) { previous = null; return; }
        const px = x(p.h), py = y(p.y);
        const next = points[i+1];
        const connected = full(p) && full(previous) && previous.h+stride === p.h;
        path += (connected ? "L" : "M")+px+" "+py+" ";
        if (!connected && !(full(p) && full(next) && p.h+stride === next.h)) {
          singletons.append(svg("circle", {cx:px, cy:py, r:2.4}));
        }
        if (stride > 1 && Number.isFinite(p.low) && Number.isFinite(p.high)) {
          whiskers += "M"+px+" "+y(p.low)+"V"+y(p.high)+" ";
        }
        previous = p;
      });
      if (whiskers) chart.append(svg("path", {d:whiskers, stroke:color, opacity:0.45, fill:"none"}));
      chart.append(svg("path", {d:path, stroke:color, fill:"none", "stroke-linejoin":"round",
        "stroke-linecap":"round", "stroke-width":2.2, "stroke-dasharray":index ? "6 4" : "none"}), singletons);
    });
    const marker = svg("g", {"pointer-events":"none"});
    chart.append(marker);
    el.replaceChildren(chart);
    geometry = {chart, width, left, right, top, bottom, x, y, marker};
    if (selection) cursor(selection.hour, selection.values);
  }

  function hourAt(event) {
    const {chart, width, left, right} = geometry;
    const rect = chart.getBoundingClientRect();
    const relative = ((event.clientX-rect.left)*width/rect.width-left)/(right-left);
    return 1 + Math.round(Math.max(0, Math.min(1, relative))*(data.total-1));
  }
  el.addEventListener("click", event => {
    if (geometry) onHour(hourAt(event));
  });
  el.addEventListener("pointermove", event => {
    if (!geometry) return;
    const h = hourAt(event);
    // KST timestamps carry no UTC offset. Use UTC arithmetic to avoid host DST.
    const t = Date.parse(data.firstKst+"Z")+(h-1)*3600000;
    el.title = "h"+h+(Number.isFinite(t) ? " · "+new Date(t).toISOString().slice(0,16).replace("T"," ")+" KST" : "");
  });
  new ResizeObserver(draw).observe(el);
  return {set(next) { clear(); data = next; draw(); }, cursor, clear};
}
