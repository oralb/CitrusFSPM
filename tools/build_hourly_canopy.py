"""Pack the Namwon Figure 3 replay as 60 offline months. NumPy is needed only to pack raw runs."""
import argparse
import base64
import csv
import gzip
from datetime import date, datetime, timedelta
import hashlib
from itertools import groupby
import json
import math
import os
from pathlib import Path
import struct
from tempfile import TemporaryDirectory
import tomllib
import zlib
from visualization.gallery import build as render_plates

ROOT = Path(__file__).resolve().parents[1]
ASSETS = ROOT / "src/viewer/assets"
TEMPLATES = ROOT / "tools/hourly_canopy"
FIRST = date(2015, 1, 1)
CLOSE = date(2020, 1, 1)
HOURS = (CLOSE - FIRST).days * 24
WEATHER = ("air_temperature_C", "relative_humidity_percent", "horizontal_ppfd",
           "solar_azimuth_deg", "solar_elevation_deg")
SAMPLE_TIMES = {
    "2015-01-01T00", "2015-02-01T00", "2016-02-29T23", "2016-04-18T12",
    "2016-05-11T00", "2016-05-11T23", "2016-06-02T17", "2016-06-02T18",
    "2017-09-15T12", "2018-09-15T12",
    "2019-09-15T12", "2019-11-15T12", "2019-11-25T00", "2019-11-25T01", "2019-12-31T23",
    "2020-01-01T00",
}


def file_hash(path):
    h = hashlib.sha256()
    with path.open("rb") as f:
        for block in iter(lambda: f.read(1024 * 1024), b""):
            h.update(block)
    return h.hexdigest()


def compact(data):
    return json.dumps(data, separators=(",", ":"), ensure_ascii=False, allow_nan=False)


def render_sections(seasonal_html):
    """Package independent study views as lazy, offline sections of the same document."""
    from results_database import render_viewer
    views = ROOT / "src/viewer"
    winter = gzip.decompress((ROOT / "study/frost_integration/namwon_winter.json.gz").read_bytes()).decode()
    winter_html = (views / "frost_panel.html.in").read_text().replace(
        "__FROST_DATA__", winter.replace("</", "<\\/")).replace(
        "__FROST_SCRIPT__", (ASSETS / "frost_viewer.js").read_text())
    winter_html = winter_html.replace('<div class="workspace">',
        '<p class="note">These three-day treatments use separately saved winter trees. '
        'Within each period, treatments share the starting tree and the preceding 500-hour air-temperature history.</p>'
        '<div class="workspace">', 1)
    seasonal_html = seasonal_html.replace('<button id="show-canopy"',
        '<a id="hourly-link" href="#hourly">Hourly canopy on this date</a> <button id="show-canopy"', 1)
    sections = [("results", "Open simulation", render_viewer()), ("seasonal", "Seasonal scenes", seasonal_html),
                ("frost", "Frost injury", winter_html), ("plates", "Ray-traced plates", render_plates())]
    links = ['<a href="#hourly">Hourly canopy</a>']
    contents = []
    identities = {}
    for name, title, html in sections:
        raw = html.encode()
        identities[name] = hashlib.sha256(raw).hexdigest()
        encoded = base64.b64encode(zlib.compress(raw, 6)).decode("ascii")
        links.append(f'<a href="#{name}">{title}</a>')
        contents.append(f'<script type="application/octet-stream" data-view="{name}" data-title="{title}">{encoded}</script>')
    shell = (views / "sections.html.in").read_text().replace("__HOME__", "hourly")
    shell = shell.replace("__LINKS__", "".join(links)).replace("__CONTENTS__", "".join(contents))
    return shell.replace("__PANEL_CONTROLLER__", (ASSETS / "sections.js").read_text()), identities


def render_index(directory, manifest, render_settings, seasonal_html):
    text = (TEMPLATES / "canopy.html.in").read_text()
    sections, identities = render_sections(seasonal_html)
    embedded = {"manifest": manifest, "flower": render_settings["flower_geometry"],
                "peel": render_settings["peel_profile"]}
    for marker, value in {
        "__METADATA__": compact(embedded).replace("</", "<\\/"),
        "__THREE__": (ASSETS / "three-r180.bundle.js").read_text(),
        "__SHAPES__": (ASSETS / "citrus_materials.js").read_text(),
        "__PEEL__": (ASSETS / "peel_appearance.js").read_text(),
        "__VIEWER_SECTIONS__": sections,
        "__CONTROLLER__": (TEMPLATES / "canopy.js").read_text(),
    }.items():
        text = text.replace(marker, value)
    (directory / "index.html").write_text(text)
    return identities


def single_html(source, destination):
    """Embed all monthly replay chunks in a portable copy of the unified viewer."""
    if destination.exists():
        raise FileExistsError(destination)
    manifest = json.loads((source/"hourly.json").read_bytes())
    page = (source/"index.html").read_text()
    page = page.replace('href="hourly.json"', 'id="download-manifest" download="hourly.json"')
    # A portable copy also supplies the files linked by the archived daily-results panel.
    downloads = {}
    for name, mime in [("source.json", "application/json"), ("THREE_LICENSE.txt", "text/plain"),
                       ("csv/daily.csv", "text/csv"), ("csv/annual_summary.csv", "text/csv")]:
        data = base64.b64encode((source/name).read_bytes()).decode("ascii")
        downloads[name] = f"data:{mime};base64,{data}"
    attachment = '<script type="application/json" id="portable-downloads">' + compact(downloads) + '</script>'
    page = page.replace("</body>", attachment + "</body>", 1)
    boundary = '<script id="dataset"'
    before, after = page.split(boundary,1)
    destination.parent.mkdir(parents=True,exist_ok=True)
    with TemporaryDirectory(dir=destination.parent) as temp:
        staged=Path(temp)/"canopy.html"
        _write_embedded_html(staged,source,manifest,before,boundary+after)
        with destination.open("xb"):
            pass
        try:
            os.replace(staged,destination)
        except OSError:
            destination.unlink(missing_ok=True)
            raise


def _write_embedded_html(staged,source,manifest,before,after):
    with staged.open("x", encoding="utf-8") as out:
        out.write(before)
        for entry in manifest["months"]:
            key = entry["month"]
            chunk = source/"months"/(key+".js")
            if file_hash(chunk)!=entry["sha256"]:
                raise ValueError("Incorrect chunk: "+key)
            wrapped=chunk.read_text()
            prefix=f'globalThis.CitrusCanopyMonth("{key}","'
            if not wrapped.startswith(prefix) or not wrapped.endswith('");\n'):
                raise ValueError("Unexpected monthly file format")
            out.write(f'<script type="application/octet-stream" id="month-{key}">')
            out.write(wrapped[len(prefix):-4])
            out.write('</script>\n')
        out.write('<!--\n'+(ROOT/"LICENSE").read_text()+'\n'+(ASSETS/"THREE_LICENSE.txt").read_text()+'\n-->\n')
        out.write(after)


def mesh_values(frame):
    wood = {r["id"]: (*r["base"], *r["tip"], r["radius_m"]) for r in frame["wood"]}
    leaves = {r["id"]: (*r["centre"], *r["major"], *r["minor"], *r["petiole_start"],
                        *r["petiole_end"], r["area_m2"]) for r in frame["leaves"]}
    return wood, leaves


def organ_pose(frame, mesh):
    blossoms = [[r["id"], r["radius_m"], r["centre"], r["flower_normal"], r["pedicel_base"]]
                for r in frame["flowers"]]
    sites = [[r["id"], r["attachment_point"], r["dafb"]] for r in frame["fruits"]]
    return [mesh, frame["total_leaf_area_m2"], blossoms, sites]


class Month:
    def __init__(self, key, start):
        self.key, self.start = key, start
        self.meshes, self.poses, self.hours = [], [], []
        self.leaf_birth = {}

    def add_geometry(self, frame):
        for leaf in frame["leaves"]:
            key = leaf["id"]
            if self.leaf_birth.setdefault(key, leaf["born_on"]) != leaf["born_on"]:
                raise ValueError(f"Conflicting birth dates for leaf {key}")
        mesh = mesh_values(frame)
        if not self.meshes or self.meshes[-1] != mesh:
            self.meshes.append(mesh)
        pose = organ_pose(frame, len(self.meshes)-1)
        if not self.poses or self.poses[-1] != pose:
            self.poses.append(pose)
        return len(self.poses)-1

    def encode_group(self, group, width):
        import numpy as np
        ids = sorted({organ for mesh in self.meshes for organ in mesh[group]})
        positions = {organ: i for i, organ in enumerate(ids)}
        cube = np.full((len(self.meshes), len(ids), width), np.nan, dtype="<f8")
        for t, mesh in enumerate(self.meshes):
            for organ, values in mesh[group].items():
                cube[t, positions[organ]] = values
        # XOR changes successive IEEE-754 bit patterns reversibly. Byte shuffling
        # puts the same byte of one coordinate from adjoining states together.
        bits = cube.view("<u8")
        change = bits.copy()
        change[1:] = np.bitwise_xor(bits[1:], bits[:-1])
        shuffled = change.view("u1").reshape(*cube.shape, 8).transpose(1, 2, 3, 0)
        packed = shuffled.tobytes()
        restored = np.frombuffer(packed,dtype="u1").reshape(len(ids),width,8,len(self.meshes))
        restored = restored.transpose(3,0,1,2).copy().reshape(cube.shape[0],len(ids),width*8).view("<u8")
        if not np.array_equal(np.bitwise_xor.accumulate(restored,axis=0),bits):
            raise ValueError("Canopy coordinates failed a lossless round trip")
        return ids, packed

    def write(self, folder):
        wood, wood_bytes = self.encode_group(0, 7)
        leaves, leaf_bytes = self.encode_group(1, 16)
        meta = {"start": self.start, "meshCount": len(self.meshes), "wood": wood, "leaves": leaves,
                "leafBirthDays": [(date.fromisoformat(self.leaf_birth[k])-FIRST).days for k in leaves],
                "poses": self.poses, "hours": self.hours}
        head = compact(meta).encode()
        raw = struct.pack("<I", len(head)) + head + wood_bytes + leaf_bytes
        zipped = zlib.compress(raw, 6)
        blob = base64.b64encode(zipped).decode("ascii")
        path = folder / f"{self.key}.js"
        path.write_text(f'globalThis.CitrusCanopyMonth("{self.key}","{blob}");\n')
        return {"month": self.key, "start": self.start, "states": len(self.hours),
                "meshes": len(self.meshes), "bytes": path.stat().st_size,
                "sha256": file_hash(path), "compressed_sha256": hashlib.sha256(zipped).hexdigest()}


def fruit_values(frame):
    return [[r["id"], r["radius_m"], r["water_g"], r["dry_mass_g"], r["carbon_g"]]
            for r in frame["fruits"]]


def fruit_series(path):
    with path.open() as f:
        for h, rows in groupby(csv.reader(f), key=lambda r: float(r[0])):
            if not h.is_integer():
                raise ValueError(f"Non-hourly fruit record {h}")
            yield int(h), [[int(r[1]), *map(float, r[2:])] for r in rows]


def frame_stream(path):
    with path.open() as file:
        for line in file:
            yield json.loads(line)


def compare_archive(run, reference):
    """Independently compare the historical summary and retained physical coordinates."""
    summary = {"daily_states_compared": 0, "daily_count_mismatches": {},
               "max_abs_daily_difference": {}, "archive_geometry_dates": 0,
               "dates_with_different_organ_ids": 0, "max_distance_m": {}}
    counts = ("leaf_count", "flower_count", "fruit_count", "harvest_count")
    metrics = ("total_dry_mass_g", "total_c_g", "leaf_area_m2")
    with (run/"daily.csv").open() as a, (reference/"csv/daily.csv").open() as b:
        for new, old in zip(csv.DictReader(a), csv.DictReader(b), strict=True):
            if new["date"] != old["date"]:
                raise ValueError("Mismatched archived date")
            for k in counts:
                different = int(new[k]) != int(old[k])
                summary["daily_count_mismatches"][k] = summary["daily_count_mismatches"].get(k, 0) + different
            for k in metrics:
                delta = abs(float(new[k])-float(old[k]))
                summary["max_abs_daily_difference"][k] = max(summary["max_abs_daily_difference"].get(k,0.),delta)
            summary["daily_states_compared"] += 1
    def archived_rows():
        for path in sorted((reference/"csv").glob("geometry_*.csv")):
            with path.open() as f:
                yield from csv.DictReader(f)
    samples = iter(groupby(archived_rows(), key=lambda row: row["date"]))
    sample = next(samples, None)
    for scene in frame_stream(run/"scene_frames.jsonl"):
        if sample is None or scene["date"] != sample[0]:
            continue
        source = {(kind, str(r["id"])): r for kind, key in
                  (("wood","wood"), ("leaf","leaves"), ("flower","flowers"), ("fruit","fruits")) for r in scene[key]}
        old_ids = set()
        for row in sample[1]:
            key = row["kind"], row["id"]
            old_ids.add(key)
            if key not in source:
                continue
            old, new = json.loads(row["record_json"]), source[key]
            for field in ("base", "tip", "centre", "major", "minor", "petiole_start", "petiole_end", "radius_m"):
                if field not in old:
                    continue
                delta = abs(new[field]-old[field]) if field=="radius_m" else math.dist(new[field],old[field])
                name = row["kind"]+"_"+field
                summary["max_distance_m"][name] = max(summary["max_distance_m"].get(name,0.), delta)
        summary["dates_with_different_organ_ids"] += set(source) != old_ids
        summary["archive_geometry_dates"] += 1
        sample = next(samples, None)
    if sample is not None or summary["daily_states_compared"] != HOURS//24+1 or summary["archive_geometry_dates"] != 77:
        raise ValueError("Incomplete comparison with the Figure 3 archive")
    return summary


def build(run, reference, output):
    if output.exists():
        raise FileExistsError(f"Choose a new output directory: {output}")
    source = json.loads((reference / "source.json").read_text())
    original = source["original_run"]
    options = tomllib.loads((run / "pipeline_options.toml").read_text())
    receipt = tomllib.loads((run / "run_receipt.toml").read_text())
    for key in ("weather_sha256", "start_date", "end_date_exclusive", "flowering_profile",
                "ray_count_per_component_per_band", "sky_zenith_bands", "sky_azimuth_sectors",
                "leaf_temperature_enabled", "light_gpu_implementation_sha256", "light_gpu_manifest_sha256"):
        if options[key] != original["run_options"][key]:
            raise ValueError(f"Different run conditions for {key}")
    if receipt["duration_h"] != HOURS or file_hash(run/"forcing.csv") != file_hash(reference/"csv/forcing.csv"):
        raise ValueError("Incomplete simulation or different hourly forcing")
    output.mkdir(parents=True)
    chunks = output / "months"
    chunks.mkdir()
    starts = frame_stream(run/"canopy_day_starts.jsonl")
    ends = frame_stream(run/"scene_frames.jsonl")
    fruits = fruit_series(run/"canopy_fruit_hours.csv")
    next_fruit = next(fruits, None)
    entries, ids, fruit_rows, hour = [], set(), 0, 0
    samples = []
    previous_fruit_count = 0
    month = None
    with (run/"forcing.csv").open() as wf, (run/"hourly_balance.csv").open() as hf:
        weather = iter(csv.DictReader(wf))
        hourly = iter(csv.DictReader(hf))
        for day in range(HOURS//24 + 1):
            now = FIRST + timedelta(days=day)
            midnight = next(ends)
            final = now == CLOSE
            if not final and (month is None or month.key != now.isoformat()[:7]):
                if month:
                    entries.append(month.write(chunks))
                month = Month(now.isoformat()[:7], day*24)
            typical = None if final else next(starts)
            if any(frame["date"] != now.isoformat() or round(frame["time_h"],6) != day*24
                   for frame in (midnight, typical) if frame is not None):
                raise ValueError("Missing or mistimed geometry")
            pose = month.add_geometry(midnight)
            for tod in range(1 if final else 24):
                hour = day*24+tod
                if tod==1:
                    pose = month.add_geometry(typical)
                if hour and float(next(hourly)["time_h"]) != hour:
                    raise ValueError(f"Missing accepted hour {hour}")
                stock = []
                if next_fruit is not None and next_fruit[0] == hour:
                    stock = next_fruit[1]
                    next_fruit = next(fruits, None)
                if not hour:
                    stock = fruit_values(midnight)
                if (tod==0 and sorted(stock) != sorted(fruit_values(midnight)) or
                        sorted(x[0] for x in stock) != sorted(x[0] for x in month.poses[pose][3]) or
                        any(len(x)!=5 or any(not math.isfinite(v) or v<0 for v in x[1:]) for x in stock)):
                    raise ValueError(f"Fruit identity, size or mass disagrees at hour {hour}")
                forcing = None
                if not final:
                    w = next(weather)
                    if datetime.fromisoformat(w["timestamp_kst"]) != datetime.combine(now, datetime.min.time())+timedelta(hours=tod):
                        raise ValueError("Incorrect forcing timestamp")
                    forcing = [float(w[k]) for k in WEATHER]
                month.hours.append([pose, stock, forcing])
                if (f"{now}T{tod:02d}" in SAMPLE_TIMES or
                        (previous_fruit_count == 0) != (len(stock) == 0)):
                    source_frame = midnight if tod==0 else typical
                    woody = source_frame["wood"][-1]
                    leaf = source_frame["leaves"][-1] if source_frame["leaves"] else None
                    samples.append({"hour":hour,"leaf_count":len(source_frame["leaves"]),
                        "leaf_area":source_frame["total_leaf_area_m2"],"flower_count":len(source_frame["flowers"]),
                        "fruit_count":len(stock),"first_fruit":stock[0] if stock else None,
                        "wood_id":woody["id"],"wood_tip":woody["tip"],
                        "leaf_id":leaf["id"] if leaf else None,"leaf_centre":leaf["centre"] if leaf else None,
                        "weather":forcing})
                previous_fruit_count = len(stock)
                ids.update(x[0] for x in stock)
                fruit_rows += len(stock)
        if any(next(it, None) is not None for it in (starts, ends, weather, hourly)) or next_fruit is not None:
            raise ValueError("Extra records past the closing boundary")
    entries.append(month.write(chunks))
    if len(entries)!=60 or sum(r["states"] for r in entries)!=HOURS+1:
        raise ValueError("Incomplete month archive")
    audit = compare_archive(run,reference)
    with (run/"annual_summary.csv").open() as f:
        harvest = [int(r["harvest_count"]) for r in csv.DictReader(f)]
    manifest = {"schema":1,"start":str(FIRST),"end":str(CLOSE),"timezone":"Asia/Seoul",
                "hours":HOURS,"states":HOURS+1,"individual_fruit":len(ids),"fruit_hour_records":fruit_rows,
                "harvests":harvest,"months":entries,"comparison_with_figure_3":audit,
                "verification_samples":samples,
                "model":"Historical Namwon Figure 3 settings, archived CitrusFSPM test.25, Julia 1.12.7",
                "runner_sha256":receipt["runner_sha256"],
                "bundled_historical_sources_sha256":file_hash(ROOT/"study/namwon_figure3_replay_sources.zip"),
                "run_settings":{k:options[k] for k in ("weather_sha256","flowering_profile","julia_threads",
                    "light_backend_selected","light_backend_device","light_backend_rng","ray_count_per_component_per_band",
                    "sky_zenith_bands","sky_azimuth_sectors","leaf_temperature_enabled")},
                "storage":{"geometry":"Little-endian Float64. Months start independently. Consecutive poses use temporal XOR and byte shuffling before compression.",
                    "hour":"Initial or accepted endpoint in elapsed hours from 2015-01-01 00:00 KST",
                    "fruit":["id","radius_m","water_g","dry_mass_g","carbon_g"],
                    "weather_hour_beginning":list(WEATHER),
                    "wood":["base_xyz_m","tip_xyz_m","radius_m"],
                    "leaf":["centre_xyz_m","major_xyz_m","minor_xyz_m","petiole_start_xyz_m","petiole_end_xyz_m","area_m2"]},
                "original_run_receipt_sha256":original["source_sha256"]["run_receipt.toml"],
                "replay_file_sha256":{k:file_hash(run/k) for k in ("run_receipt.toml","pipeline_options.toml",
                  "daily.csv","annual_summary.csv","birth_events.csv","forcing.csv","scene_frames.jsonl",
                  "canopy_day_starts.jsonl","canopy_fruit_hours.csv","hourly_balance.csv")}}
    (output/"hourly.json").write_text(json.dumps(manifest,indent=2)+"\n")
    from build_viewer_example import rebuild_from_tables, install_hourly
    with TemporaryDirectory(dir=output) as temp:
        scenes = Path(temp) / "scenes"
        rebuild_from_tables(reference, scenes)
        for asset in scenes.iterdir():
            asset.rename(output / asset.name)
    install_hourly(output, output, verify_published=False)
    print(f"Packed {HOURS+1:,} states, {len(ids)} fruit and {fruit_rows:,} fruit-hour records.")
    print(json.dumps(audit))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command",required=True)
    pack = commands.add_parser("pack", help="Package raw output of the historical Figure 3 replay")
    for arg in ("run","reference","output"):
        pack.add_argument(arg, type=Path)
    portable=commands.add_parser("single-html",help="Write a self-contained hourly HTML from packaged data")
    portable.add_argument("source",type=Path)
    portable.add_argument("destination",type=Path)
    args = parser.parse_args()
    if args.command=="pack":
        build(args.run, args.reference, args.output)
    else:
        single_html(args.source,args.destination)
