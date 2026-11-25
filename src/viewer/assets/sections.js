(() => {
  function initialize() {
    const nav = document.querySelector(".citrus-sections");
    const home = nav.dataset.home;
    const container = document.querySelector(".citrus-panel");
    const status = container.querySelector("[role=status]");
    const payloads = new Map([...document.querySelectorAll("script[data-view]")]
      .map(script => [script.dataset.view, script]));
    const frames = new Map();
    const pending = new Map();
    const homeElements = document.querySelectorAll("[data-view-home]");
    const seasonalAnchors = new Set(["daily-growth", "tree", "controls", "data", "fruit-panel", "records"]);
    let active;
    function goToAnchor(frame, anchor) {
      if (anchor) frame.contentDocument?.getElementById(anchor)?.scrollIntoView({block:"start"});
    }
    function loadFrame(key) {
      if (pending.has(key)) return pending.get(key);
      const loading = (async () => {
        const record = payloads.get(key);
        const bytes = Uint8Array.from(atob(record.textContent), ch => ch.charCodeAt(0));
        const stream = new Blob([bytes]).stream().pipeThrough(new DecompressionStream("deflate"));
        const html = await new Response(stream).text();
        const frame = document.createElement("iframe");
        frame.title = record.dataset.title;
        frame.dataset.panel = key;
        frame.hidden = active !== key;
        frame.srcdoc = html;
        const ready = new Promise(resolve => frame.addEventListener("load", resolve, {once:true}));
        frames.set(key, frame);
        container.append(frame);
        await ready;
        const attachments = document.getElementById("portable-downloads");
        if (key === "seasonal" && attachments) {
          const files = JSON.parse(attachments.textContent);
          for (const link of frame.contentDocument.querySelectorAll("a[href]")) {
            const path = link.getAttribute("href");
            if (!Object.hasOwn(files, path)) continue;
            link.href = files[path];
            link.download = path.split("/").at(-1);
          }
        }
        frame.contentDocument.addEventListener("click", e => {
          const link = e.target.closest("a[href]");
          if (!link) return;
          if (link.id === "hourly-link") {
            e.preventDefault();
            const date = link.dataset.date;
            if (date) location.hash = "hourly/" + date;
          } else if (link.getAttribute("href").startsWith("#")) {
            e.preventDefault();
            goToAnchor(frame, link.hash.slice(1));
          }
        });
        return frame;
      })();
      pending.set(key, loading);
      return loading;
    }
    async function display() {
      const route = location.hash.slice(1);
      const [section, sub] = route.split("/");
      const alias = payloads.has("seasonal") && seasonalAnchors.has(section);
      const key = alias ? "seasonal" : payloads.has(section) ? section : home;
      active = key;
      nav.querySelectorAll("a").forEach(link => {
        if (link.hash === "#" + key) link.setAttribute("aria-current", "page");
        else link.removeAttribute("aria-current");
      });
      homeElements.forEach(el => { el.hidden = key !== home; });
      container.hidden = key === home;
      const pause = doc => doc?.querySelector('#play[aria-pressed="true"]')?.click();
      if (key !== home) pause(document);
      frames.forEach((frame, name) => {
        if (!frame.hidden && name !== key) pause(frame.contentDocument);
        frame.hidden = name !== key;
      });
      status.hidden = true;
      if (key === home) {
        if (home === "hourly" && section === home && /^\d{4}-\d\d-\d\d$/.test(sub)) {
          const {manifest} = JSON.parse(document.getElementById("dataset").textContent);
          const hour = (Date.parse(sub+"T00:00:00Z")-Date.parse(manifest.start+"T00:00:00Z"))/3600000;
          if (hour >= 0 && hour <= manifest.hours) window.CitrusHourlyViewer?.show(hour);
        }
        return;
      }
      try {
        status.textContent = "Opening " + payloads.get(key).dataset.title + "…";
        status.hidden = frames.has(key);
        const frame = await loadFrame(key);
        if (active !== key) return;
        frame.hidden = false;
        status.hidden = true;
        goToAnchor(frame, alias ? section : sub);
      } catch (err) {
        if (active === key) {
          status.hidden = false;
          status.textContent = "Unable to open this section. " + err.message;
        }
      }
    }
    window.addEventListener("hashchange", display);
    display();
  }
  if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", initialize);
  else initialize();
})();
