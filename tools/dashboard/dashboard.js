"use strict";

const element = (id) => document.getElementById(id);
const form = element("simulation-form");
const jobs = new Map();
let selectedJobId = null;
let pollTimer = null;
let starting = false;
let historySignature = "";

function showFields(id, enabled) {
  const group = element(id);
  group.hidden = !enabled;
  for (const input of group.querySelectorAll("input, select")) input.disabled = !enabled;
}

function updateForm() {
  const period = element("period-format").value;
  showFields("calendar-origin", period !== "hours");
  showFields("period-days", period === "days");
  showFields("period-years", period === "years");
  showFields("period-end-date", period === "end-date");
  showFields("hour-window", period === "hours");
  showFields("gpu-workgroup", element("light-backend").value !== "cpu");

  const customWeather = element("weather-source").value === "custom";
  const lightSource = element("light-source").value;
  showFields("weather-path", customWeather);
  showFields("light-path", lightSource === "csv");
  showFields("synthetic-light", lightSource === "synthetic");

  const rootZoneEnabled = Boolean(element("soil-type").value);
  showFields("root-zone-files", rootZoneEnabled);
  const precipitation = element("precipitation-hint");
  precipitation.hidden = !rootZoneEnabled;
  precipitation.textContent = customWeather
    ? "Include a precipitation_mm column for the selected soil model."
    : "Uses the Namwon weather file with NASA POWER precipitation.";

  const temperature = element("leaf-temperature");
  const incompatibleLight = temperature.checked && lightSource !== "weather-par";
  temperature.setCustomValidity(incompatibleLight ? "Choose weather PAR or deselect leaf temperature for this comparison." : "");
  element("leaf-temperature-hint").textContent = incompatibleLight
    ? temperature.validationMessage
    : "Each leaf uses weather PAR, wind and longwave radiation.";
  const thermalEnabled = temperature.checked;
  showFields("thermal-path", thermalEnabled);
  showFields("fruit-path", element("fruit-temperature").checked);
  const coordinatesChanged = ["latitude", "longitude"].some((name) => {
    const input = form.elements.namedItem(name);
    return Number(input.value) !== Number(input.defaultValue);
  });
  const thermalPathRequired = customWeather || coordinatesChanged;
  element("thermal-path-hint").textContent = thermalPathRequired
    ? "Use local leaf weather or the local fruit weather file for wind and longwave."
    : "Leave blank to use the installed companion with the default Namwon weather and coordinates.";

  for (const [startName, endName] of [["start-date", "end-date"], ["start-datetime", "end-datetime"]]) {
    const start = form.elements.namedItem(startName);
    const end = form.elements.namedItem(endName);
    const reversed = !end.disabled && start.value && end.value && end.value <= start.value;
    end.setCustomValidity(reversed ? "The exclusive end must come after the start." : "");
  }
}

function selectedOptions() {
  const options = Object.fromEntries(new FormData(form));
  for (const [name, value] of Object.entries(options)) {
    if (typeof value === "string") {
      if (value.trim()) options[name] = value.trim();
      else delete options[name];
    }
  }
  if (element("light-source").value !== "csv") options["light-source"] = element("light-source").value;
  if (element("weather-source").value === "bundled") options.weather = "2015_2025";
  options["parallel-light"] = String(form.elements.namedItem("parallel-light").checked);
  options["leaf-temperature"] = element("leaf-temperature").checked;
  options["fruit-temperature"] = element("fruit-temperature").checked;
  return options;
}

async function request(path, options) {
  const response = await fetch(path, options);
  const data = await response.json();
  if (!response.ok) throw new Error(data.error || `Dashboard request failed (${response.status}).`);
  return data;
}

function actionError(message) {
  const notice = element("action-error");
  notice.textContent = message || "";
  notice.hidden = !message;
}

function jobLabel(job) {
  if (job.state === "running") return job.mode === "check" ? "Checking inputs" : "Running";
  if (job.state === "failed") return job.mode === "check" ? "Input check failed" : "Run failed";
  if (job.status === "CHECK_PASSED") return "Inputs passed";
  if (job.status === "RUN_COMPLETE") return "Complete";
  return job.status || job.state;
}

function runningJob() {
  return [...jobs.values()].find((job) => job.state === "running");
}

function updateActions() {
  const busy = starting || Boolean(runningJob());
  element("check-inputs").disabled = busy;
  element("run-simulation").disabled = busy;
}

function sameOriginLink(id, url) {
  const link = element(id);
  const target = url ? new URL(url, location.href) : null;
  link.hidden = !target || target.origin !== location.origin || !["http:", "https:"].includes(target.protocol);
  if (link.hidden) link.removeAttribute("href");
  else link.href = target.href;
}

function renderPath(rowId, valueId, path) {
  element(rowId).hidden = !path;
  element(valueId).textContent = path || "";
}

function displayUsage(id, value, running) {
  const field = element(id);
  field.textContent = Number.isFinite(value) ? `${value}%` : running ? "n/a" : "—";
}

function renderJob(job) {
  const progress = job.progress;
  const running = job.state === "running";
  const badge = element("job-state");
  badge.dataset.state = job.state;
  badge.textContent = jobLabel(job);

  const progressBar = element("progress-bar");
  progressBar.hidden = job.mode === "check";
  if (Number.isFinite(progress?.percent)) {
    progressBar.value = progress.percent;
    element("progress-value").textContent = `${progress.percent.toFixed(2)}%`;
  } else {
    if (running) progressBar.removeAttribute("value");
    else progressBar.value = 0;
    element("progress-value").textContent = "—";
  }
  const stageLabel = job.mode === "check" ? "Validation" : "Progress";
  element("stage-label").textContent = progress?.stage || stageLabel;
  const interval = Number.isFinite(progress?.accepted_hours) && Number.isFinite(progress?.total_hours)
    ? `${progress.accepted_hours} of ${progress.total_hours} hours accepted`
    : "";
  const timeDetails = [interval, progress?.weather_time].filter(Boolean).join(" · ");
  if (job.mode === "check") {
    element("run-context").textContent = running
      ? "Checking input coverage and compute settings."
      : job.status === "CHECK_PASSED"
        ? "Validation finished for the selected inputs. Review the applied settings below."
        : "Review the log to resolve the failed check.";
  } else {
    element("run-context").textContent = timeDetails || (running
      ? "Waiting for the first progress report."
      : "Review the log and run outputs below.");
  }
  displayUsage("cpu-value", progress?.cpu_percent, running && job.mode === "run");
  displayUsage("gpu-value", progress?.gpu_percent, running && job.mode === "run");
  element("runtime").hidden = !progress && !job.backend;
  element("selected-backend").textContent = ({ cpu: "CPU", metal: "Metal", cuda: "CUDA" })[job.backend] || "—";
  element("clock-value").textContent = progress?.clock || "—";
  element("elapsed-value").textContent = progress?.elapsed || "—";
  element("remaining-value").textContent = progress?.remaining || "—";
  element("eta-value").textContent = progress?.eta || "—";

  element("results-panel").hidden = false;
  element("results-heading").textContent = job.mode === "check" ? "Input check output" : "Run output";
  sameOriginLink("viewer-link", job.viewer_url);
  sameOriginLink("database-link", job.database_url);
  sameOriginLink("receipt-link", job.receipt_url);
  element("receipt-link").textContent = job.mode === "check" ? "Input check receipt" : "Run receipt";
  sameOriginLink("log-link", job.log_url);
  renderPath("output-path", "output-directory", job.output_directory);
  renderPath("log-path", "log-directory", job.log_directory);
  element("command-details").hidden = !job.command;
  element("command").textContent = job.command || "";
  const consoleLog = element("job-log");
  const logText = job.logs?.length ? job.logs.join("\n") : running ? "Waiting for output…" : "No console output.";
  if (consoleLog.textContent !== logText) {
    const followTail = consoleLog.scrollHeight - consoleLog.scrollTop - consoleLog.clientHeight < 32;
    consoleLog.textContent = logText;
    if (followTail) consoleLog.scrollTop = consoleLog.scrollHeight;
  }
}

function selectJob(job) {
  selectedJobId = job.id;
  renderJob(job);
  renderHistory();
}

function renderHistory() {
  const recent = [...jobs.values()].reverse().slice(0, 6);
  const signature = JSON.stringify([selectedJobId, recent.map((job) => [job.id, job.status, job.state])]);
  if (signature === historySignature) return;
  historySignature = signature;
  element("history-panel").hidden = !recent.length;
  element("job-history").replaceChildren(...recent.map((job) => {
    const row = document.createElement("li");
    const button = document.createElement("button");
    const label = document.createElement("span");
    const state = document.createElement("small");
    button.type = "button";
    if (job.id === selectedJobId) button.setAttribute("aria-current", "true");
    label.textContent = job.mode === "check" ? "Input check" : "Simulation";
    button.title = job.id;
    state.textContent = jobLabel(job);
    button.append(label, state);
    button.addEventListener("click", () => selectJob(jobs.get(job.id)));
    row.append(button);
    return row;
  }));
}

function schedulePoll() {
  if (pollTimer !== null || !runningJob()) return;
  pollTimer = window.setTimeout(async () => {
    const pending = runningJob();
    try {
      if (pending) {
        const job = await request(`/api/jobs/${encodeURIComponent(pending.id)}`);
        jobs.set(job.id, job);
        if (element("action-error").textContent.startsWith("Could not refresh the active job.")) actionError("");
        if (job.id === selectedJobId) renderJob(job);
        renderHistory();
      }
    } catch (error) {
      actionError(`Could not refresh the active job. Retrying. ${error.message}`);
    } finally {
      pollTimer = null;
      updateActions();
      schedulePoll();
    }
  }, 1000);
}

async function startJob(mode) {
  if (starting || runningJob()) return;
  updateForm();
  if (!form.reportValidity()) return;
  actionError("");
  starting = true;
  updateActions();
  try {
    const job = await request("/api/jobs", {
      method: "POST",
      headers: { "Content-Type": "application/json", "X-Citrus-Request": "dashboard" },
      body: JSON.stringify({ mode, options: selectedOptions() }),
    });
    jobs.set(job.id, job);
    selectJob(job);
    schedulePoll();
  } catch (error) {
    actionError(error.message);
  } finally {
    starting = false;
    updateActions();
  }
}

async function restoreJobs() {
  try {
    const response = await request("/api/jobs");
    // The API lists newest first. The map is kept in insertion order so new
    // submissions and restored jobs appear in the same order in the monitor.
    for (const job of [...response.jobs].reverse()) {
      if (!jobs.has(job.id)) jobs.set(job.id, job);
    }
    if (!selectedJobId) {
      const selected = runningJob() || [...jobs.values()].at(-1);
      if (selected) selectJob(selected);
    }
    schedulePoll();
  } catch (error) {
    actionError(`Could not connect to the CitrusFSPM dashboard server. ${error.message}`);
  } finally {
    updateActions();
  }
}

form.addEventListener("input", updateForm);
form.addEventListener("change", updateForm);
form.addEventListener("invalid", (event) => {
  const details = event.target.closest("details");
  if (details) details.open = true;
}, true);
form.addEventListener("submit", (event) => {
  event.preventDefault();
  startJob("run");
});
element("check-inputs").addEventListener("click", () => startJob("check"));
updateForm();
restoreJobs();
