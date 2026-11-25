"""Build the offline five-year Namwon viewer from the paper's archived example.

Use the shipped viewer folder, or the historical research export with daily.csv,
annual_summary.csv, birth_events.csv, provenance.json and viewer/index.html.
Python 3.11+; standard library.
"""
import argparse
import base64
import csv
from datetime import date, timedelta
import hashlib
import io
import json
from pathlib import Path
import re
import shutil
import tomllib
import zlib
from build_hourly_canopy import render_index

ROOT = Path(__file__).resolve().parents[1]
MODEL_VIEWER = ROOT / "src" / "viewer"
ASSETS = MODEL_VIEWER / "assets"
TABLES = ("daily.csv", "annual_summary.csv", "birth_events.csv")
FRUIT_COLUMNS = (
    "frame", "date", "time_h", "timestamp_kst", "id", "parent_id", "shoot_id",
    "node_rank", "flower_id", "born_on", "dafb", "dry_mass_g", "water_g",
    "carbon_g", "radius_m",
)


def digest(data):
    return hashlib.sha256(data).hexdigest()


def checked(data, expected, name):
    if digest(data) != expected:
        raise ValueError(f"Checksum mismatch in {name}")
    return data


def csv_rows(data):
    return csv.DictReader(io.StringIO(data.decode("utf-8-sig"), newline=""))


def write_json(path, value):
    path.write_text(json.dumps(value, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")


def packed_csv(name, data):
    return {"csv": "csv/" + name, "sha256": digest(data),
            "deflate_base64": base64.b64encode(zlib.compress(data)).decode("ascii")}


def unpack_table(entry, receipt):
    name = entry["csv"]
    if Path(name).parent != Path("csv") or entry["sha256"] != receipt["csv_sha256"][name]:
        raise ValueError(f"Unexpected archived table {name}")
    raw = zlib.decompress(base64.b64decode(entry["deflate_base64"], validate=True))
    return checked(raw, entry["sha256"], name)


def render_html(payload):
    template = (MODEL_VIEWER / "canopy.html.in").read_text()
    section = (ROOT / "tools/hourly_canopy/daily_series.html.in").read_text()
    template = template.replace('</main>', section + '\n</main>', 1)
    template = template.replace('<a class="nav-data" href="#data">Growth data</a>',
                                '<a class="nav-data" href="#daily-growth">Five-year data</a>')
    def script(name):
        return (ASSETS / name).read_text()
    substitutions = {
        "__THREE_BUNDLE__": script("three-r180.bundle.js"),
        "__VIEWER_SECTIONS__": "",
        "__VIEWER_TIMELINE__": script("playback_clock.js"),
        "__CITRUS_MATERIALS__": script("peel_appearance.js") + "\n" + script("citrus_materials.js"),
        "__SOLAR_VIEW__": script("solar_view.js"),
        "__FRUIT_EXPLORER__": script("fruit_explorer.js"),
        "__VIEWER_SCRIPT__": script("viewer.js"),
        "__CSV_PAYLOAD__": json.dumps(payload, ensure_ascii=False, separators=(",", ":")).replace("</", "<\\/"),
    }
    return re.sub(r'__(?:[A-Z_]+)__', lambda m: substitutions[m.group()], template)


def write_renderer(output, layout, entries, receipt):
    payload = dict(layout["base"])
    payload["chunks"] = [{**entries[c["csv"]], "frames": c["frames"]} for c in layout["geometry"]]
    payload["frames_csv"] = entries[layout["frames"]]
    payload["optional_csv"] = {k: entries[v] for k, v in layout["series"].items()}
    html = render_html(payload).encode()
    (output / "index.html").write_bytes(html)
    shutil.copyfile(ASSETS / "THREE_LICENSE.txt", output / "THREE_LICENSE.txt")
    write_json(output / "viewer_receipt.json", {**receipt, "html_sha256": digest(html)})


def install_hourly(product, output, *, verify_published):
    source = json.loads((output/"source.json").read_bytes())
    receipt = json.loads((output/"viewer_receipt.json").read_bytes())
    raw = (product/"hourly.json").read_bytes()
    if verify_published and "hourly_viewer" in source:
        checked(raw, source["hourly_viewer"]["manifest_sha256"], "hourly manifest")
    manifest = json.loads(raw)
    if (manifest["schema"] != 1 or manifest["hours"] != source["simulation_hours"] or
            manifest["original_run_receipt_sha256"] != source["original_run"]["source_sha256"]["run_receipt.toml"]):
        raise ValueError("Hourly product differs from the reference Namwon scenario")
    same_product = product.resolve() == output.resolve()
    (output/"months").mkdir(exist_ok=same_product)
    start = date.fromisoformat(source["start_date_kst"])
    cursor = 0
    for i, entry in enumerate(manifest["months"]):
        date_at_start = start+timedelta(days=cursor//24)
        expected = date_at_start.strftime("%Y-%m")
        next_month = (date_at_start.replace(day=28)+timedelta(days=4)).replace(day=1)
        count = (next_month-date_at_start).days*24 + int(i==59)
        if (date_at_start.day != 1 or entry["month"] != expected or
                entry["start"] != cursor or entry["states"] != count):
            raise ValueError("Unexpected month or discontinuous hourly coverage")
        name = expected + ".js"
        data = checked((product/"months"/name).read_bytes(),entry["sha256"],name)
        if not same_product:
            (output/"months"/name).write_bytes(data)
        cursor += entry["states"]
    if cursor != manifest["states"] or cursor != source["simulation_hours"] + 1 or len(manifest["months"])!=60:
        raise ValueError("Incomplete five-year hourly product")
    if not same_product:
        (output/"hourly.json").write_bytes(raw)
    source.setdefault("archive_scope",source["scope"])
    source["default_view"] = "hourly_replay"
    source["hourly_3d_states"] = cursor
    source["archived_3d_scenes"] = source["saved_3d_scenes"]
    source["scope"] = ("The hourly and seasonal views cover the historical five-year Namwon scenario. The winter treatments and ray-traced studies have separate source runs. The default timeline contains all "
        "43,825 initial and hourly replay states. The geometry_dates list, saved_3d_scenes count and "
        "daily CSV tables describe the original Figure 3 archive.")
    source["hourly_viewer"] = {"entry":"index.html","manifest":"hourly.json","manifest_sha256":digest(raw),
        "states":cursor,"monthly_files":len(manifest["months"]),"seasonal_archive":"index.html#seasonal",
        "historical_model_sources":"../study/namwon_figure3_replay_sources.zip",
        "scope":"Independent replay using the archived Figure 3 settings. Leaf and branch poses follow the daily model. Attached fruit size and mass use hourly accepted states."}
    write_json(output/"source.json",source)
    sections = render_index(output, manifest, source["render_settings"]["base"], (output/"index.html").read_text())
    for obsolete in ("archived_scenes_page", "archived_scenes_html_sha256", "publication_gallery", "publication_gallery_sha256"):
        receipt.pop(obsolete, None)
    receipt.update({"entry":"index.html", "html_sha256":digest((output/"index.html").read_bytes()),
        "section_sha256":sections, "sections":{name:"index.html#"+name for name in sections},
        "geometry_frames_scope":"Original archived seasonal scenes in the Seasonal scenes section",
        "hourly_states":cursor, "hourly_manifest_sha256":digest(raw),
        "winter_records_sha256":digest((ROOT/"study/frost_integration/namwon_winter.json.gz").read_bytes())})
    write_json(output/"viewer_receipt.json",receipt)


def rebuild_from_tables(source, output):
    """Render solely from the CSV tables and metadata shipped in the release."""
    info = json.loads((source / "source.json").read_bytes())
    receipt = json.loads((source / "viewer_receipt.json").read_bytes())
    layout = info["render_settings"]
    output.mkdir(parents=True)
    (output / "csv").mkdir()
    entries = {}
    for relative, expected in receipt["csv_sha256"].items():
        if Path(relative).parent != Path("csv"):
            raise ValueError(f"Unexpected viewer table {relative}")
        data = checked((source / relative).read_bytes(), expected, relative)
        (output / relative).write_bytes(data)
        entries[relative] = packed_csv(Path(relative).name, data)
    shutil.copyfile(source / "source.json", output / "source.json")
    write_renderer(output, layout, entries, receipt)
    print(f"Rebuilt {info['daily_states']} daily states and {len(info['geometry_dates'])} canopy scenes from release tables.")


def build(source, output):
    if output.exists():
        raise FileExistsError(f"Choose a new viewer directory: {output}")
    if (source / "source.json").is_file():
        return rebuild_from_tables(source, output)
    provenance = json.loads((source / "provenance.json").read_bytes())
    native_receipt = json.loads((source / "viewer/viewer_receipt.json").read_bytes())
    reference = json.loads((ROOT / "viewer/source.json").read_bytes())
    for key in ("source_sha256", "results_sha256"):
        if reference["original_run"][key] != provenance[key]:
            raise ValueError("The supplied source differs from the historical Namwon viewer run")
    old_html = checked((source / "viewer/index.html").read_bytes(), reference["archived_viewer_sha256"], "archived scene viewer")
    checked(old_html, native_receipt["html_sha256"], "archived viewer receipt")
    match = re.search(rb'<script id="csv-payload"[^>]*>(.*?)</script>', old_html, re.S)
    if not match:
        raise ValueError("Missing native canopy CSV payload")
    payload = json.loads(match[1])
    tables = {n: checked((source/n).read_bytes(), provenance["results_sha256"][n], n) for n in TABLES}
    daily = list(csv_rows(tables["daily.csv"]))
    annual = list(csv_rows(tables["annual_summary.csv"]))
    start = date.fromisoformat(provenance["start_date_kst"])
    end = date.fromisoformat(provenance["end_date_exclusive_kst"])
    days = (end - start).days
    dates = [(start + timedelta(days=i)).isoformat() for i in range(days+1)]
    if (start.replace(year=start.year+5) != end or provenance["simulation_hours"] != days*24 or
        [r["date"] for r in daily] != dates or [int(r["year"]) for r in annual] != list(range(start.year, end.year))):
        raise ValueError("Incomplete five-year Namwon series")
    if Path(provenance["run_options"]["weather_csv"]).name != "namwon_2015_2025_hourly.csv":
        raise ValueError("Expected Namwon site forcing")

    entries = {}
    output.mkdir(parents=True)
    (output / "csv").mkdir()
    def save_table(relative, data):
        (output / relative).write_bytes(data)
        entries[relative] = packed_csv(Path(relative).name, data)

    frame_bytes = unpack_table(payload["frames_csv"], native_receipt)
    frames = list(csv_rows(frame_bytes))
    if ([int(r["source_index"]) for r in frames] != provenance["viewer_source_indices"] or
        [r["date"] for r in frames] != [dates[int(r["source_index"])] for r in frames] or
        (frames[0]["date"], frames[-1]["date"]) != (dates[0], dates[-1])):
        raise ValueError("Archived geometry dates disagree with the original daily states")
    save_table("csv/frames.csv", frame_bytes)
    fruit_csv = io.StringIO(newline="")
    writer = csv.DictWriter(fruit_csv, fieldnames=FRUIT_COLUMNS, lineterminator="\n")
    writer.writeheader()
    counts = [{"leaf": 0, "fruit": 0} for row in frames]
    ids = set()
    for entry in payload["chunks"]:
        data = unpack_table(entry, native_receipt)
        save_table(entry["csv"], data)
        for row in csv_rows(data):
            frame = int(row["frame"])
            if row["date"] != frames[frame]["date"]:
                raise ValueError("Organ and frame dates disagree")
            kind = row["kind"]
            if kind in counts[frame]:
                counts[frame][kind] += 1
            if kind == "fruit":
                organ = json.loads(row["record_json"])
                fields = {k: organ.get(k) for k in FRUIT_COLUMNS}
                fields.update({k: row[k] for k in ("frame","date","id","parent_id")})
                fields.update({k: frames[frame][k] for k in ("time_h","timestamp_kst")})
                writer.writerow(fields)
                ids.add(row["id"])
    for frame, count in zip(frames, counts):
        tree = daily[int(frame["source_index"])]
        for kind in ("leaf","fruit"):
            if count[kind] != int(tree[kind + "_count"]):
                raise ValueError(f"Organ count mismatch on {frame['date']}")
        for field in ("total_dry_mass_g","leaf_area_m2"):
            if float(tree[field]) != float(frame[field]):
                raise ValueError(f"Canopy and daily {field} disagree on {frame['date']}")
    for entry in payload["optional_csv"].values():
        save_table(entry["csv"], unpack_table(entry, native_receipt))
    for name, data in {**tables, "fruit_history.csv": fruit_csv.getvalue().encode()}.items():
        save_table("csv/" + name, data)
        if name != "birth_events.csv":
            payload["optional_csv"][name] = packed_csv(name, data)

    run_label = "Namwon 2015–2019 · manuscript Figure 3 historical run"
    label = (f"{len(daily):,} daily states from {start} through the closing boundary on {end}. "
             f"{len(frames)} saved 3D scenes cover monthly and reproductive events. "
             "This run used the earlier fruit-water formulation. Individual leaf temperatures and rind strain were not recorded.")
    peel_display = ROOT / "config/aoshima_dafb.toml"
    payload.update(title="CitrusFSPM · Five years in Namwon", source_run=run_label, preview_label=label,
                   peel_profile=tomllib.loads(peel_display.read_text()), reproduction_events=[],
                   fruit_cracking_source=None)
    # The research archive used its own relative weather path. Add the path in this release.
    release_weather = "../data/optional/weather/namwon_2015_2025_hourly.csv"
    with (ROOT / "data/optional/weather/namwon_2015_2025_hourly.csv").open("rb") as weather:
        weather_hash = hashlib.file_digest(weather, "sha256").hexdigest()
    if weather_hash != provenance["run_options"]["weather_sha256"]:
        raise ValueError("Release weather differs from the recorded five-year forcing")
    metadata = {
        "site": "Namwon, Jeju, Republic of Korea", "run": run_label,
        "timezone": "UTC+09:00", "start_date_kst": str(start),
        "end_date_exclusive_kst": str(end), "daily_states": len(daily),
        "simulation_hours": days*24, "saved_3d_scenes": len(frames),
        "geometry_dates": [r["date"] for r in frames], "fruit_ids_in_scenes": len(ids),
        "harvests_per_tree": {r["year"]: int(r["harvest_count"]) for r in annual},
        "weather_in_release": release_weather, "scope": label,
        "peel_colour_display": {"config": "../config/aoshima_dafb.toml", "sha256": digest(peel_display.read_bytes()),
                                "role": "The current viewer colours historical fruit from recorded DAFB using the package's illustrative Aoshima palette."},
        "archived_viewer_sha256": digest(old_html), "original_run": provenance,
    }
    metadata["render_settings"] = {
        "base": {k:v for k,v in payload.items() if k not in ("frames_csv", "chunks", "optional_csv")},
        "geometry": [{"csv": c["csv"], "frames": c["frames"]} for c in payload["chunks"]],
        "frames": payload["frames_csv"]["csv"],
        "series": {k:e["csv"] for k,e in payload["optional_csv"].items()},
    }
    write_json(output / "source.json", metadata)
    write_renderer(output, metadata["render_settings"], entries, {
        "source_run": run_label, "offline": True,
        "daily_states": len(daily), "geometry_frames": len(frames),
        "source_frame_count": provenance["scene_frame_count"], "csv_sha256": {path: entry["sha256"] for path, entry in entries.items()},
        "frame_counts": [{"date": f["date"], "source_index": int(f["source_index"]), **c}
                         for f,c in zip(frames,counts)],
    })
    print(f"Exported {len(daily)} daily states, {len(frames)} canopy scenes and {len(ids)} individual fruit.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--hourly",type=Path,help="A verified replay product with hourly.json and months/")
    args = parser.parse_args()
    build(args.source, args.output)
    product = args.hourly or (args.source if (args.source/"hourly.json").is_file() else None)
    if product is not None:
        install_hourly(product,args.output,verify_published=args.hourly is None)
