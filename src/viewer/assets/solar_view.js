/* Local sky compass for the saved simulation site. This script runs offline.
 * The viewer passes the same current solar direction that lights the tree.
 */
(function () {
  "use strict";

  const radians = Math.PI / 180;
  const minuteOfDay = 1440;
  const referenceSite = { latitude: 33.276944444444446, longitude: 126.70416666666667 };

  function selectSite(environment, forcingRow) {
    const valid = (row) => Number.isFinite(row?.latitude_deg) && Math.abs(row.latitude_deg) <= 90 &&
      Number.isFinite(row?.longitude_deg) && Math.abs(row.longitude_deg) <= 180;
    const recorded = [environment, forcingRow].find(valid);
    return recorded
      ? { latitude: recorded.latitude_deg, longitude: recorded.longitude_deg, reference: false }
      : { ...referenceSite, reference: true };
  }

  // Port of the existing Citrus display solar calculation: NOAA fractional
  // year approximation, geometric elevation, fixed KST (UTC+09:00).
  // https://www.gml.noaa.gov/grad/solcalc/solareqns.PDF
  function displaySolarPosition(date, hour, latitude, longitude) {
    if (typeof date !== "string" || !/^\d{4}-\d{2}-\d{2}$/.test(date))
      throw new Error("Display solar date must be YYYY-MM-DD");
    const dateMs = Date.parse(date + "T00:00:00Z");
    if (!Number.isFinite(dateMs) || new Date(dateMs).toISOString().slice(0, 10) !== date)
      throw new Error("Invalid display solar calendar date");
    if (!Number.isFinite(hour) || hour < 0 || hour >= 24 ||
        !Number.isFinite(latitude) || Math.abs(latitude) > 90 ||
        !Number.isFinite(longitude) || Math.abs(longitude) > 180)
      throw new Error("Display solar hour or coordinates are out of range");
    const year = Number(date.slice(0, 4));
    const leap = year % 4 === 0 && (year % 100 !== 0 || year % 400 === 0);
    const yearStart = Date.parse(date.slice(0, 4) + "-01-01T00:00:00Z");
    const dayIndex = (dateMs - yearStart) / 86400000;
    const gamma = 2 * Math.PI / (leap ? 366 : 365) * (dayIndex + (hour - 12) / 24);
    const equationOfTime = 229.18 * (0.000075 + 0.001868 * Math.cos(gamma) -
      0.032077 * Math.sin(gamma) - 0.014615 * Math.cos(2 * gamma) - 0.040849 * Math.sin(2 * gamma));
    const declination = 0.006918 - 0.399912 * Math.cos(gamma) + 0.070257 * Math.sin(gamma) -
      0.006758 * Math.cos(2 * gamma) + 0.000907 * Math.sin(2 * gamma) -
      0.002697 * Math.cos(3 * gamma) + 0.00148 * Math.sin(3 * gamma);
    const minutes = 60 * hour + equationOfTime + 4 * longitude - 60 * 9;
    const solarMinutes = ((minutes % minuteOfDay) + minuteOfDay) % minuteOfDay;
    const hourAngleDeg = solarMinutes / 4 - 180;
    const angle = hourAngleDeg * radians;
    const lat = latitude * radians;
    const east = -Math.cos(declination) * Math.sin(angle);
    const north = Math.cos(lat) * Math.sin(declination) -
      Math.sin(lat) * Math.cos(declination) * Math.cos(angle);
    const up = Math.sin(lat) * Math.sin(declination) +
      Math.cos(lat) * Math.cos(declination) * Math.cos(angle);
    const unitUp = up / Math.hypot(east, north, up);
    const elevationDeg = Math.asin(Math.max(-1, Math.min(1, unitUp))) / radians;
    const azimuthDeg = ((Math.atan2(east, north) / radians) % 360 + 360) % 360;
    return { elevationDeg, azimuthDeg, hourAngleDeg };
  }

  function dailyPath(date, site) {
    const nextDate = new Date(Date.parse(date + "T00:00:00Z") + 86400000).toISOString().slice(0, 10);
    const position = (minute) => ({
      minute,
      ...displaySolarPosition(minute === minuteOfDay ? nextDate : date,
        (minute % minuteOfDay) / 60, site.latitude, site.longitude),
    });
    const daylightSegments = [];
    const hourMarks = [];
    let sunrise = null, noon = null, sunset = null;
    let before = position(0);
    let segment = before.elevationDeg >= 0 ? [before] : null;
    if (segment) hourMarks.push(before);
    const zero = (a, b, key) => a.minute - a[key] / (b[key] - a[key]) * (b.minute - a.minute);
    for (let minute = 5; minute <= minuteOfDay; minute += 5) {
      const point = position(minute);
      if (before.hourAngleDeg <= 0 && point.hourAngleDeg > 0)
        noon = zero(before, point, "hourAngleDeg");
      if (before.elevationDeg < 0 && point.elevationDeg >= 0) {
        sunrise = zero(before, point, "elevationDeg");
        segment = [{ ...position(sunrise), elevationDeg: 0 }];
      }
      if (point.elevationDeg >= 0) {
        segment.push(point);
        if (minute < minuteOfDay && minute % 60 === 0) hourMarks.push(point);
      } else if (segment) {
        sunset = zero(before, point, "elevationDeg");
        segment.push({ ...position(sunset), elevationDeg: 0 });
        daylightSegments.push(segment);
        segment = null;
      }
      before = point;
    }
    if (segment) daylightSegments.push(segment);
    return { daylightSegments, hourMarks, sunrise, noon, sunset };
  }

  // Orthographic view down on the upper hemisphere. North is up and east
  // right. Horizontal direction components place the Sun within the horizon.
  const centre = 111;
  const radius = 87;
  function project({ elevationDeg, azimuthDeg }) {
    const distance = radius * Math.cos(elevationDeg * radians);
    return [centre + distance * Math.sin(azimuthDeg * radians),
      centre - distance * Math.cos(azimuthDeg * radians)];
  }

  function paintCompass(canvas, path, sun) {
    const ctx = canvas.getContext("2d");
    const scale = canvas.width / (2 * centre);
    ctx.setTransform(scale, 0, 0, scale, 0, 0);
    ctx.clearRect(0, 0, 2 * centre, 2 * centre);
    const circle = (x, y, r, fill, stroke, width = 1) => {
      ctx.beginPath();
      ctx.arc(x, y, r, 0, 2 * Math.PI);
      if (fill) { ctx.fillStyle = fill; ctx.fill(); }
      if (stroke) { ctx.strokeStyle = stroke; ctx.lineWidth = width; ctx.stroke(); }
    };
    circle(centre, centre, radius, "#f7fafb", "#8c9da5");
    for (const elevation of [30, 60])
      circle(centre, centre, radius * Math.cos(elevation * radians), null, "#d9e2e6");
    ctx.beginPath();
    ctx.moveTo(centre - radius, centre); ctx.lineTo(centre + radius, centre);
    ctx.moveTo(centre, centre - radius); ctx.lineTo(centre, centre + radius);
    ctx.strokeStyle = "#d9e2e6"; ctx.lineWidth = 1; ctx.stroke();
    circle(centre, centre, 2, "#9ba9b1");
    ctx.font = "600 12px system-ui, sans-serif";
    ctx.fillStyle = "#38474f"; ctx.textAlign = "center"; ctx.textBaseline = "middle";
    ctx.fillText("N", centre, 12); ctx.fillText("S", centre, 211);
    ctx.fillText("W", 11, centre); ctx.fillText("E", 211, centre);
    ctx.beginPath();
    for (const segment of path.daylightSegments) {
      ctx.moveTo(...project(segment[0]));
      for (const point of segment.slice(1)) ctx.lineTo(...project(point));
    }
    ctx.strokeStyle = "#ac7208"; ctx.lineWidth = 1.8; ctx.stroke();
    for (const point of path.hourMarks) circle(...project(point), 2, "#ac7208");
    if (sun.elevationDeg >= 0) circle(...project(sun), 5.5, "#f8be3e", "#583600", 1.35);
  }

  const twoDigits = (n) => String(n).padStart(2, "0");
  function timeLabel(minute, unavailable = "—") {
    if (!Number.isFinite(minute)) return unavailable;
    const rounded = Math.round(minute);
    return twoDigits(Math.floor(rounded / 60)) + ":" + twoDigits(rounded % 60);
  }
  function coordinate(angle, positive, negative) {
    return `${Math.abs(angle).toFixed(4)}° ${angle < 0 ? negative : positive}`;
  }

  function createPanel(document) {
    const node = (id) => document.getElementById(id);
    const canvas = node("solar-compass");
    let cachedDate, cachedSite, path;
    return function render({ date, site, sun, hour, recorded, sampleHour }) {
      if (date !== cachedDate || site !== cachedSite) {
        cachedDate = date;
        cachedSite = site;
        path = dailyPath(date, site);
        node("solar-site").textContent = coordinate(site.latitude, "N", "S") + " · " +
          coordinate(site.longitude, "E", "W") + " · KST (UTC+09:00)" +
          (site.reference ? " · Namwon reference site" : "");
        node("solar-rise").textContent = timeLabel(path.sunrise);
        node("solar-noon").textContent = timeLabel(path.noon);
        node("solar-set").textContent = timeLabel(path.sunset);
      }
      const belowHorizon = sun.elevationDeg < 0;
      const state = belowHorizon ? "Below horizon" : "Above horizon";
      node("solar-now").textContent = date + " · " + timeLabel(Math.floor(hour * 60 + 1e-9)) + " KST";
      node("solar-elevation").textContent = sun.elevationDeg.toFixed(1) + "°";
      node("solar-azimuth").textContent = sun.azimuthDeg.toFixed(1) + "°";
      node("solar-status").textContent = state + " · " + (recorded
        ? "Recorded interval direction" + (Number.isFinite(sampleHour) ? " (" + timeLabel(sampleHour * 60) + ")" : "")
        : "Calculated display direction");
      canvas.dataset.sunVisible = String(!belowHorizon);
      canvas.dataset.pathSegments = String(path.daylightSegments.length);
      canvas.setAttribute("aria-label", "Sun path for " + date + ". North at top, east at right. Sun " +
        state.toLowerCase() + ", elevation " + sun.elevationDeg.toFixed(1) + " degrees, azimuth " +
        sun.azimuthDeg.toFixed(1) + " degrees.");
      paintCompass(canvas, path, sun);
    };
  }

  globalThis.CitrusSolarView = { selectSite, displaySolarPosition, dailyPath, project, createPanel };
})();
