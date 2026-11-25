/* Fixed-offset KST playback. UTC methods let us operate on civil dates
   without depending on the viewer's operating-system time zone. */
(function () {
  "use strict";

  const HOUR_MS = 3600000;
  const KST_OFFSET_MS = 9 * HOUR_MS;

  function buildTimeline(frames) {
    const timeline = frames.map((frame, index) => {
      const timestampKst = frame.timestamp_kst ? frame.timestamp_kst.replace(" ", "T") : frame.date + "T00:00:00";
      const epochMs = Date.parse(timestampKst + "+09:00");
      if (!Number.isFinite(epochMs)) throw new Error("Invalid KST frame timestamp: " + timestampKst);
      return { epochMs, index, timestampKst };
    });
    if (timeline.some((frame, index) => index > 0 && frame.epochMs < timeline[index - 1].epochMs)) {
      throw new Error("Saved frames must be in chronological order for playback");
    }
    return timeline;
  }

  function stepKst(epochMs, amount, unit) {
    if (!Number.isFinite(epochMs) || !Number.isSafeInteger(amount) || amount < 0) {
      throw new Error("Playback requires a valid time and a nonnegative integer interval");
    }
    if (unit === "hour") return epochMs + amount * HOUR_MS;
    if (unit === "day") return epochMs + amount * 24 * HOUR_MS;
    if (unit !== "month" && unit !== "year") throw new Error("Unknown playback unit: " + unit);

    const local = new Date(epochMs + KST_OFFSET_MS);
    const originalDay = local.getUTCDate();
    local.setUTCDate(1);
    if (unit === "month") local.setUTCMonth(local.getUTCMonth() + amount);
    else local.setUTCFullYear(local.getUTCFullYear() + amount);
    if (!Number.isFinite(local.getTime())) return Infinity;

    // Clamp the anchor's day to the last day of the target month.
    const lastDay = new Date(local.getTime());
    lastDay.setUTCMonth(lastDay.getUTCMonth() + 1, 0);
    local.setUTCDate(Math.min(originalDay, lastDay.getUTCDate()));
    return local.getTime() - KST_OFFSET_MS;
  }

  function indexAtOrBefore(timeline, epochMs) {
    let lo = 0;
    let hi = timeline.length;
    while (lo < hi) {
      const mid = lo + Math.floor((hi - lo) / 2);
      if (timeline[mid].epochMs <= epochMs) lo = mid + 1;
      else hi = mid;
    }
    return lo === 0 ? -1 : timeline[lo - 1].index;
  }

  function defaultIntervalUnit(timeline) {
    if (timeline.length > 1) {
      const durationMs = timeline[timeline.length - 1].epochMs - timeline[0].epochMs;
      // A daily step would consume an entire short hourly recording at once.
      // This selects a display interval; it never adds saved growth states.
      if (durationMs > 0 && durationMs < 24 * HOUR_MS) return "hour";
      if (timeline.some((frame, index) =>
        index > 0 && frame.epochMs - timeline[index - 1].epochMs > 24 * HOUR_MS)) return "month";
    }
    return "day";
  }

  function localIso(epochMs) {
    return new Date(epochMs + KST_OFFSET_MS).toISOString();
  }

  function formatKst(epochMs) {
    const local = localIso(epochMs);
    return local.slice(0, 10) + " " + local.slice(11, 16) + " KST";
  }

  function dateKst(epochMs) {
    return localIso(epochMs).slice(0, 10);
  }

  function hourKst(epochMs) {
    return new Date(epochMs + KST_OFFSET_MS).getUTCHours();
  }

  globalThis.CitrusPlayback = { buildTimeline, stepKst, indexAtOrBefore, defaultIntervalUnit, formatKst, dateKst, hourKst };
})();
