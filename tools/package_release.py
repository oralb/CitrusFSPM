"""Verify and export the CitrusFSPM Julia source package."""
import argparse
import base64
import hashlib
import json
import re
import sqlite3
import zlib
import subprocess
import sys
from pathlib import Path
from zipfile import ZIP_DEFLATED, ZipFile


ROOT = Path(__file__).resolve().parents[1]
ROOT_FILES = {".gitignore", "AGENTS.md", "CITATION.cff", "LICENSE", "NOTICE.md",
              "Project.toml", "Manifest.toml", "README.md", "run.jl", "run.sh", "run_logged.jl"}
SOURCE_DIRS = {".agents", "config", "data", "docs", "evidence", "examples", "scenarios",
               "src", "study", "test", "tools", "viewer"}


def inputs():
    items = [p for p in ROOT.iterdir() if p.is_file() and p.name in ROOT_FILES]
    for directory in sorted(SOURCE_DIRS):
        for p in (ROOT / directory).rglob("*"):
            relative = p.relative_to(ROOT)
            if ("node_modules" in relative.parts or "__pycache__" in relative.parts or ".git" in relative.parts or
                    relative.parts[:2] == ("data", "cache") or p.name == ".DS_Store" or
                    p.suffix in {".pyc", ".log", ".jls"}):
                continue
            if p.is_symlink():
                raise ValueError(f"Release paths must contain portable files: {relative}")
            if p.is_file():
                items.append(p)
    return sorted(items, key=lambda p: p.relative_to(ROOT).as_posix())


def check_viewer():
    viewer = ROOT / "viewer"
    page = viewer / "index.html"
    if [path for path in inputs() if path.suffix == ".html"] != [page]:
        raise ValueError("The release must provide one simulation viewer entry.")
    markup = page.read_bytes()
    records = re.findall(rb'<script type="application/octet-stream" data-view="([^"]+)" data-title="[^"]+">([^<]+)</script>', markup)
    sections = {name.decode(): hashlib.sha256(zlib.decompress(base64.b64decode(raw, validate=True))).hexdigest()
                for name, raw in records}
    if len(records) != 4 or set(sections) != {"results", "seasonal", "frost", "plates"}:
        raise ValueError("The unified viewer section contents are incomplete.")
    reference = json.loads((ROOT / "study/visualization/reference.json").read_bytes())["viewer_section"]
    if sections["plates"] != reference["html_sha256"]:
        raise ValueError("The ray-traced plate section differs from its locked reference.")
    dataset_match = re.search(rb'<script id="dataset" type="application/json">(.*?)</script>', markup, re.S)
    if not dataset_match:
        raise ValueError("Missing hourly dataset manifest in viewer/index.html.")
    manifest = json.loads(dataset_match[1])["manifest"]
    if len(manifest["months"]) != 60:
        raise ValueError("Expected 60 monthly viewer chunks.")
    for entry in manifest["months"]:
        chunk = viewer / "months" / (entry["month"] + ".js")
        if not chunk.is_file() or hashlib.sha256(chunk.read_bytes()).hexdigest() != entry["sha256"]:
            raise ValueError(f"Monthly viewer chunk missing or mismatched: {entry['month']}")


def check_result_examples():
    """Check the three published experiment files independently of the viewer."""
    from results_database import APP, VERSION
    from contextlib import closing
    folder=ROOT/"data/samples/results"
    starts=[]
    for case,dose in (("namwon_irrigation_22mm",22),("namwon_irrigation_72mm",72),("namwon_frost_february_minus10",None)):
        file=folder/(case+".sqlite")
        with closing(sqlite3.connect(file.resolve().as_uri()+"?mode=ro",uri=True)) as db:
            def one(sql):
                return db.execute(sql).fetchone()[0]
            info=dict(db.execute("SELECT * FROM run_info"))
            if (one("PRAGMA application_id")!=APP or one("PRAGMA user_version")!=VERSION or
                    one("PRAGMA quick_check")!="ok" or one("SELECT count(*) FROM hours")!=72 or
                    info["status"]!="COMPLETE_PHASE1_COUPLED_REFERENCE"):
                raise ValueError(f"Incomplete example database: {case}")
            if dose is None:
                if not one("SELECT count(*) FROM organ_frost_hourly WHERE vitality='dead'"):
                    raise ValueError("Winter example has no simulated organ deaths.")
            else:
                starts.append(info["branch_tree_sha256"])
                if not (abs(one("SELECT sum(irrigation_mm) FROM soil_water_hourly")-dose)<1e-9 and
                        one("SELECT count(*) FROM fruit_hourly")==one("SELECT sum(fruit_count) FROM clock_hourly")):
                    raise ValueError(f"Unmatched irrigation or fruit records: {case}")
                first=one("SELECT sum(albedo_first_crack_48h) FROM fruit_hourly")
                cracked=one("SELECT count(distinct fruit_id) FROM fruit_hourly WHERE albedo_cracked_48h")
                if first!=cracked or (dose==22 and cracked!=0) or (dose==72 and not cracked):
                    raise ValueError(f"Crack onset and persistent status do not match the recorded treatment: {case}")
    if not starts[0] or starts[0]!=starts[1]:
        raise ValueError("The paired irrigation databases must use the same starting tree.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--write-inventory", action="store_true",
                        help="Record reviewed source and input changes in SHA256SUMS")
    parser.add_argument("--zip", type=Path, help="New path outside the package for the portable ZIP")
    args = parser.parse_args()
    subprocess.run([sys.executable, str(ROOT / "tools/visualization/render.py"), "verify"], check=True)
    check_viewer()
    check_result_examples()
    selected = inputs()
    inventory = ROOT / "SHA256SUMS"
    text = "".join(f"{hashlib.sha256(p.read_bytes()).hexdigest()}  {p.relative_to(ROOT).as_posix()}\n"
                   for p in selected)
    if args.write_inventory:
        inventory.write_text(text, encoding="utf-8")
    if not inventory.is_file() or inventory.read_text(encoding="utf-8") != text:
        raise SystemExit("Release contents differ from SHA256SUMS. Review the changes before packaging.")
    if args.zip:
        output = args.zip.resolve()
        if ROOT in output.parents:
            raise SystemExit("Choose an archive destination outside the package root.")
        with ZipFile(output, "x", compression=ZIP_DEFLATED, compresslevel=6) as archive:
            for p in [inventory] + selected:
                archive.write(p, "CitrusFSPM/" + p.relative_to(ROOT).as_posix())
    print(f"Verified {len(selected)} portable source, input and viewer files.")


if __name__ == "__main__":
    main()
