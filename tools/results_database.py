"""Create a portable SQLite database from the accepted output of one CitrusFSPM run."""
import argparse
import base64
import csv
import hashlib
import json
import os
import re
import sqlite3
import tempfile
import tomllib
from datetime import datetime, timedelta
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
APP = 0x4353504D
VERSION = 1
SCHEMA = ROOT / "src/results/tables.json"
ASSETS = ROOT / "src/viewer/database"
HOUR = timedelta(hours=1)


def quote(name):
    return '"' + name.replace('"', '""') + '"'


def packed(obj):
    return json.dumps(obj, ensure_ascii=False, separators=(",", ":"), default=str, allow_nan=False)


def optional_toml(path):
    return tomllib.loads(path.read_text()) if path.exists() else {}


def stamp(value):
    return datetime.fromisoformat(value).isoformat(timespec="seconds")


def key_type(name):
    if name == "source_day":
        return "NUMERIC"
    if name in {"date","kind","label","status","assessment","mode","band","season","cohort","flush",
                "vitality","metric","reference","value_json","event","source","stage","bud_stage"} or any(
            x in name for x in ("sha256","timestamp","_kst","_date","_on","source","provenance","_by_cell")):
        return "TEXT"
    return "NUMERIC"


def cell(value, affinity):
    if value is None or value.strip() in {"", "missing", "nothing"}:
        return None
    if affinity == "TEXT":
        return value
    if value in ("true", "false"):
        return int(value == "true")
    try:
        if re.fullmatch(r"[-+]?\d+", value):
            n = int(value)
            return n if -(1 << 63) <= n < (1 << 63) else value
        return float(value)
    except ValueError:
        return value


def read_clock(run, replay, receipt):
    clock = run / "clock_hourly.csv"
    if clock.is_file():
        with clock.open(newline="") as stream:
            return [(stamp(r["interval_start_kst"]), stamp(r["interval_end_kst"])) for r in csv.DictReader(stream)]
    if replay:
        first, last = (datetime.fromisoformat(replay[k]) for k in ("start_kst","last_kst"))
        ticks = (first + i*HOUR for i in range((last-first)//HOUR+1))
        return [(t.isoformat(), (t+HOUR).isoformat()) for t in ticks]
    raise ValueError("This run predates the accepted-hour recorder. Its historical viewer remains available.")


def example_paths(run):
    """Translate local package and experiment paths in distributable example metadata."""
    prefixes = [(str(ROOT),"package"),(str(run.parent),"trial"),(str(Path.home()),"user-home")]
    relative_trial = os.path.relpath(run.parent,ROOT)
    if relative_trial != ".":
        prefixes.append((relative_trial,"trial"))
    return sorted(prefixes,key=lambda pair:len(pair[0]),reverse=True)


def configuration(db, run, receipt, checkpoint, replay, options, path_prefixes):
    def portable(text):
        for source, label in path_prefixes:
            text=text.replace(source+"/",label+"/")
            if text == source:
                text=label
        return text
    snapshot_path=run/"source_inputs.json"
    snapshots=json.loads(snapshot_path.read_text()) if snapshot_path.exists() else {}
    sources = receipt.get("checkpoint_sources_sha256", checkpoint.get("identity", {}).get("source_sha256", {}))
    if replay:
        sources = {"evidence/frost_response.toml": replay["table_sha256"]}
        for opt, key in (("frost-replay","source_sha256"),("weather","weather_sha256"),("frost-root-profile","root_profile_sha256")):
            if options.get(opt) and replay.get(key):
                sources[str(Path(options[opt]).resolve())] = replay[key]
    db.execute("CREATE TABLE documents (path TEXT PRIMARY KEY, role TEXT, sha256 TEXT, content TEXT, content_sha256 TEXT)")
    db.execute("CREATE TABLE settings (document TEXT, path TEXT, value_json TEXT, PRIMARY KEY(document,path)) WITHOUT ROWID")

    def flat(doc, parts, obj):
        if isinstance(obj, dict):
            for k, v in obj.items():
                flat(doc, [*parts, str(k)], v)
        else:
            path = "/" + "/".join(k.replace("~","~0").replace("/","~1") for k in parts)
            db.execute("INSERT INTO settings VALUES (?,?,?)", (doc, path, packed(obj)))

    def add(label, role, digest, raw=None, flatten=False):
        label=portable(label)
        if raw is not None and role=="run document":
            raw=portable(raw)
        content_hash=hashlib.sha256(raw.encode()).hexdigest() if raw is not None else None
        db.execute("INSERT INTO documents VALUES (?,?,?,?,?)",(label,role,digest,raw,content_hash))
        if flatten and raw is not None:
            if label.endswith(".toml"):
                flat(label, [], tomllib.loads(raw))
            elif label.endswith(".json"):
                flat(label, [], json.loads(raw))

    for label, digest in sorted(sources.items()):
        path = Path(label)
        candidates = [ROOT / path, run / path]
        role = "source fingerprint"
        raw = None
        if (label.startswith(("config/","evidence/","src/")) and path.suffix in (".jl",".json",".toml",".csv")) or (
                path.suffix == ".toml" or any(path.name == Path(str(options.get(k,""))).name and options.get(k)
                for k in ("soil-profile","frost-root-profile","frost-organs","irrigation","light-csv"))):
            if digest in snapshots:
                saved=snapshots[digest]
                if hashlib.sha256(saved.encode()).hexdigest()!=digest:
                    raise ValueError(f"Source snapshot failed its recorded SHA-256: {label}")
                raw=saved
                role="model source" if path.suffix==".jl" else "input snapshot"
            for candidate in candidates:
                if raw is None and candidate.is_file():
                    data = candidate.read_bytes()
                    if hashlib.sha256(data).hexdigest() == digest:
                        raw = data.decode()
                        role = "model source" if path.suffix == ".jl" else "input snapshot"
                        break
        add(label, role, digest, raw, role == "input snapshot" and label != "Manifest.toml")
    for name in ("LICENSE","NOTICE.md","CITATION.cff"):
        data=(ROOT/name).read_bytes()
        add("release/"+name,"software distribution notice",hashlib.sha256(data).hexdigest(),data.decode())
    for path in sorted(run.iterdir()):
        if path.name=="source_inputs.json" or not path.is_file() or (path.suffix not in (".toml",".json") and path.name != "failure.txt"):
            continue
        raw = path.read_bytes()
        add("run/" + path.name, "run document", hashlib.sha256(raw).hexdigest(), raw.decode(),
            path.name in ("requested_options.toml","pipeline_options.toml","model_constants.toml","scenario.toml","effective_structure.json",
                          "run_receipt.toml","trial_start.toml","frost_receipt.toml","frost_terminal.toml"))


def import_native_tables(db, run, schema, starts, ends, clock_by_elapsed, day_set, last_date, start, catalog):
    """Stream native CSVs and keep only rows belonging to this accepted clock."""
    paths = {p.stem:p for p in run.glob("*.csv")}
    for name in sorted(paths.keys() | schema.keys()):
        spec = schema.get(name, {})
        cadence = spec.get("cadence","run summary")
        path = paths.get(name)
        stream = path.open(newline="") if path else None
        try:
            rows = csv.reader(stream) if stream else iter(())
            header = next(rows, [])
            if header and (not header[0] or not re.match(r"^[a-zA-Z_]",header[0])):
                raise ValueError(f"Missing CSV header in {path.name}")
            names = header or spec.get("columns",[])
            schema_names = list(dict.fromkeys([*names,*spec.get("columns",[])]))
            if not names:
                continue
            indexed = cadence in ("hour","hour end")
            prefix = "hour_id INTEGER NOT NULL REFERENCES hours(hour_id)," if indexed else ""
            types = [key_type(c) for c in names]
            db.execute(f"CREATE TABLE {quote(name)} ({prefix}" +
                       ",".join(f"{quote(k)} {key_type(k)}" for k in schema_names)+")")
            pos = {n:i for i,n in enumerate(names)}
            size = len(names)+int(indexed)
            marks = ",".join("?" for _ in range(size))
            insert_names = (["hour_id"] if indexed else []) + names
            insert = f"INSERT INTO {quote(name)} ("+",".join(map(quote,insert_names))+f") VALUES ({marks})"
            batch = []
            count = 0
            for values in rows:
                if not values:
                    continue
                if len(values)!=len(names):
                    raise ValueError(f"{name}: expected {len(names)} fields, found {len(values)}")
                if indexed:
                    if "interval_start_kst" in pos:
                        h = starts.get(values[pos["interval_start_kst"]])
                    elif "timestamp_kst" in pos:
                        h = (ends if cadence=="hour end" else starts).get(values[pos["timestamp_kst"]])
                    elif "hour" in pos and "date" in pos:
                        h = starts.get(f'{values[pos["date"]]}T{int(values[pos["hour"]]):02d}:00:00')
                    elif "time_h" in pos:
                        h = clock_by_elapsed.get(float(values[pos["time_h"]]))
                    else:
                        raise ValueError(f"No interval key for {name}")
                    if h is None:
                        continue
                    result = [h]
                else:
                    date = None
                    if cadence in ("day","event","year"):
                        for k in ("interval_start_kst","date","timestamp_kst","end_date"):
                            if k in pos:
                                date = values[pos[k]][:10]
                                break
                        if date is None and "time_h" in pos:
                            date=(start+timedelta(hours=float(values[pos["time_h"]]))).date().isoformat()
                        if date is not None and date not in day_set and date!=last_date:
                            continue
                    result = []
                result.extend(cell(v,a) for v,a in zip(values,types))
                batch.append(result)
                count+=1
                if len(batch)==1024:
                    db.executemany(insert,batch)
                    batch.clear()
            if batch:
                db.executemany(insert,batch)
            if indexed:
                ids=[k for k in ("kind","organ_id","leaf_id","fruit_id","flower_id","node","cell_id","band") if k in names]
                key = ["hour_id",*ids]
                unique = "UNIQUE " if name in {"clock_hourly","organ_hourly","hydraulic_hourly","fruit_exchange_hourly",
                    "fruit_water_hourly","canopy_rind_hourly","fruit_surface_hourly","flower_hourly","organ_frost_hourly",
                    "leaf_temperature_hourly","leaf_light_hourly","soil_water_hourly","thermal_radiation_hourly","forcing","hourly_balance"} else ""
                db.execute(f"CREATE {unique}INDEX {quote('ix_'+name)} ON {quote(name)} ("+",".join(map(quote,key))+")")
                if ids:
                    db.execute(f"CREATE INDEX {quote('series_'+name)} ON {quote(name)} ("+",".join(map(quote,[*ids,"hour_id"]))+")")
            catalog(name,cadence,count,path.name if path else "not recorded in this run")
        finally:
            if stream:
                stream.close()


def named_constants(db):
    """Distinguish evaluated run values from literal declarations in matching model sources."""
    db.execute("""CREATE TABLE model_constants (source TEXT, name TEXT, value_json TEXT, basis TEXT,
        PRIMARY KEY(source,name,basis)) WITHOUT ROWID""")
    for path, value in db.execute("SELECT path,value_json FROM settings WHERE document='run/model_constants.toml'"):
        module, name = path[1:].rsplit("/",1)
        db.execute("INSERT INTO model_constants VALUES (?,?,?,?)",(module,name,value,"loaded module"))
    number=r"[+-]?(?:\d+\.?\d*|\.\d+)(?:[eE][+-]?\d+)?"
    expression=number+r"(?:[ \t]*\*[ \t]*"+number+r")*"
    literal=re.compile(r"(?:^|;)\s*const\s+([A-Za-z_]\w*)\s*=\s*(true|false|"+expression+
                       r")(?=[ \t]*(?:#|;|$))",re.M)
    for path, text in db.execute("SELECT path,content FROM documents WHERE role='model source' AND content IS NOT NULL"):
        if not path.startswith(("src/core/","src/components/","src/thermal/","src/frost/","src/soil/","src/tree/","src/nursery/","src/simulation/")):
            continue
        for name, token in literal.findall(text):
            basis="verified source literal"
            if "*" in token:
                factors=token.split("*")
                val=float(factors[0])
                for factor in factors[1:]:
                    val*=float(factor)
                basis="product of verified source literals"
            elif token in ("true","false"):
                val = token=="true"
            else:
                val = float(token) if any(c in token for c in ".eE") else int(token)
            db.execute("INSERT OR IGNORE INTO model_constants VALUES (?,?,?,?)",
                       (path,name,packed(val),basis))
    return db.execute("SELECT count(*) FROM model_constants").fetchone()[0]


def reproductive_events(db, run, times, starts, clock_by_elapsed):
    db.execute("""CREATE TABLE reproduction_events (event_key INTEGER PRIMARY KEY, hour_id INTEGER REFERENCES hours(hour_id),
        timestamp_kst TEXT, date TEXT, event TEXT, event_id TEXT, flower_id INTEGER, fruit_id INTEGER, event_json TEXT)""")
    path=run/"reproduction_events.json"
    if not path.exists() or not times or not clock_by_elapsed:
        return 0
    origin=datetime.fromisoformat(times[0][1])-timedelta(hours=min(clock_by_elapsed))
    count=0
    for event in json.loads(path.read_text()):
        t=event.get("time_h")
        exact=(origin+timedelta(hours=t)).isoformat() if t is not None else None
        if exact:
            if not times[0][0]<=exact<=times[-1][1]:
                continue
        elif not times[0][0][:10]<=event.get("date","")<=times[-1][1][:10]:
            continue
        count+=1
        db.execute("INSERT INTO reproduction_events VALUES (?,?,?,?,?,?,?,?,?)",(count,starts.get(exact),
            exact,event.get("date"),event.get("event"),event.get("event_id"),event.get("flower_id"),
            event.get("fruit_id"),packed(event)))
    return count


def add_organ_views(db, catalog, tables):
    """One row per accepted fruit/leaf and hour, independent of optional solver modules."""
    def columns(table):
        return [r[1] for r in db.execute("PRAGMA table_info("+quote(table)+")")]

    def projection(sources):
        known=set()
        expressions=[]
        for alias, table, prefix, skip in sources:
            for name in columns(table):
                label=prefix+name
                if name in skip or label.lower() in known:
                    continue
                known.add(label.lower())
                expressions.append(alias+"."+quote(name)+" AS "+quote(label))
        return ",".join(expressions)

    f = projection([("h","hours","",set()),("e","fruit_exchange_hourly","",set()),
                    ("r","canopy_rind_hourly","",set()),("w","fruit_water_hourly","",set()),
                    ("s","fruit_surface_hourly","",set())])
    db.execute("CREATE VIEW fruit_hourly AS SELECT "+f+""" FROM fruit_exchange_hourly e
        JOIN hours h USING(hour_id) LEFT JOIN canopy_rind_hourly r USING(hour_id,fruit_id)
        LEFT JOIN fruit_water_hourly w USING(hour_id,fruit_id)
        LEFT JOIN fruit_surface_hourly s USING(hour_id,fruit_id)""")
    catalog("fruit_hourly","hour",tables["fruit_exchange_hourly"],"joined fruit carbon, water, heat, surface cells and cracking")
    leaf = projection([("h","hours","",set()),("o","organ_hourly","",set()),
                       ("l","leaf_temperature_hourly","",{"timestamp_kst","leaf_id"}),
                       ("f","organ_frost_hourly","frost_",{"hour_id","organ_id","kind","timestamp_kst"})])
    db.execute("CREATE VIEW leaf_hourly AS SELECT o.organ_id AS leaf_id,"+leaf+""" FROM organ_hourly o JOIN hours h USING(hour_id)
        LEFT JOIN leaf_temperature_hourly l ON l.hour_id=o.hour_id AND l.leaf_id=o.organ_id
        LEFT JOIN organ_frost_hourly f ON f.hour_id=o.hour_id AND f.organ_id=o.organ_id AND f.kind='leaf'
        WHERE o.kind='leaf'""")
    count=db.execute("SELECT count(*) FROM organ_hourly WHERE kind='leaf'").fetchone()[0]
    catalog("leaf_hourly","hour",count,"joined leaf stocks, carbon exchange, temperature and frost assessment")


def describe_fields(db):
    """Document unambiguous units and the sampling basis; leave other units unspecified."""
    db.execute("CREATE TABLE fields (table_name TEXT, column_name TEXT, storage_affinity TEXT, units TEXT, timing TEXT, PRIMARY KEY(table_name,column_name)) WITHOUT ROWID")
    suffixes = [("_umol_m2_s","µmol m⁻² s⁻¹"),("_mol_m2_s","mol m⁻² s⁻¹"),
                ("_g_gdw_h","g gDW⁻¹ h⁻¹"),("_umol_co2_mol_water","µmol CO₂ mol⁻¹ H₂O"),
                ("_w_m2","W m⁻²"),("_c_g_h","g C h⁻¹"),("_c_g","g C"),("_g_h_mpa","g h⁻¹ MPa⁻¹"),
                ("_g_h_bar","g h⁻¹ bar⁻¹"),("_g_h","g h⁻¹"),("_per_h","h⁻¹"),("_mpa","MPa"),
                ("_kpa","kPa"),("_bar","bar"),("_m2","m²"),("_cm2","cm²"),("_cm3","cm³"),
                ("_days","d"),("_h","h"),("_mm","mm"),("_m","m"),("_g","g"),("_j","J"),("_sr","sr")]
    exact = {"temperature_C_by_cell":"°C","rind_C":"°C","core_C":"°C","last_live_node":None,
             "age_fraction":"1","maintenance_q10":"1","prior_cool_hours_500":"h","cold_hours":"h",
             "death_probability":"1","living_fraction":"1","hour_id":None,"end_turgor_bar":"bar",
             "net_sugar_c_g":"g C","maintenance_c_g":"g C","growth_respiration_c_g":"g C"}
    known = db.execute("SELECT name,cadence FROM catalog").fetchall()
    for name,cadence in known:
        for _,col,type_,*rest in db.execute("PRAGMA table_info("+quote(name)+")"):
            lower = col.lower()
            unit = exact.get(col)
            if col not in exact:
                if col.endswith("_C"):
                    unit = "°C"
                elif "_strain_pct_" in lower:
                    unit = "%"
                elif lower.startswith("reference_radius_mm_"):
                    unit = "mm"
                elif lower.endswith("_per_structural_c") or lower.endswith("_fraction"):
                    unit = "1"
                elif type_ != "TEXT":
                    unit = next((u for suffix,u in suffixes if lower.endswith(suffix)),None)
            timing = cadence
            if name=="fruit_exchange_hourly" and col.startswith("parameter_"):
                timing = "applied fruit parameter"
            elif col.startswith("last_") and name=="fruit_exchange_hourly":
                timing = "last accepted rate evaluation"
            elif name=="organ_hourly" and col.endswith("_c_g_h"):
                timing = "last accepted rate evaluation"
            elif name=="organ_hourly" and col in {"gross_c_g","respiration_c_g","loading_c_g","storage_c_g",
                    "mobilization_c_g","structural_growth_c_g","growth_respiration_c_g"}:
                timing = "integral over accepted substeps"
            elif name=="fruit_water_hourly" and col in {"xylem_water_g","phloem_water_approx_g","surface_water_loss_g"}:
                timing = "integral over accepted substeps"
            db.execute("INSERT INTO fields VALUES (?,?,?,?,?)",(name,col,type_,unit,timing))
    return db.execute("SELECT count(*) FROM fields").fetchone()[0]


def build(run, target, status=None, *, public_example=False):
    schema = json.loads(SCHEMA.read_text())
    run = run.resolve()
    receipt = optional_toml(run / "run_receipt.toml")
    checkpoint = optional_toml(run / "checkpoints/latest.toml")
    replay = optional_toml(run / "frost_receipt.toml")
    options = optional_toml(run / "requested_options.toml")
    trial = optional_toml(run / "trial_start.toml")
    effective = optional_toml(run / "pipeline_options.toml")
    clock_file = run/"clock_hourly.csv"
    clock_source = clock_file.stat() if clock_file.exists() else None
    if not (status or receipt or replay or (run/"failure.txt").exists() or (run/"frost_terminal.toml").exists()):
        existing = target if target.exists() else run/"results.sqlite"
        previous_status = None
        if existing.is_file():
            with sqlite3.connect(existing.resolve().as_uri()+"?mode=ro",uri=True) as db:
                previous_status = db.execute("SELECT value FROM run_info WHERE key='status'").fetchone()
        if previous_status != ("STOPPED_AT_ACCEPTED_CHECKPOINT",):
            raise ValueError("The solver has not published a completed or stopped horizon yet.")
    times = read_clock(run, replay, receipt)
    starts = {t: i for i, (t, _) in enumerate(times,1)}
    ends = {t: i for i, (_, t) in enumerate(times,1)}
    if len(starts) != len(times) or any(datetime.fromisoformat(t)+HOUR!=datetime.fromisoformat(e)
            or (i and t!=times[i-1][1]) for i,(t,e) in enumerate(times)):
        raise ValueError("The recorded intervals are discontinuous or duplicated.")
    start = datetime.fromisoformat(effective.get("start_date","2000-01-01")).replace(hour=0)
    status = status or receipt.get("status") or ("FROST_EXPOSURE_REPLAY" if replay else
             "WHOLE_ROOT_SYSTEM_DEAD" if (run/"frost_terminal.toml").exists() else
             "STOPPED_WITH_ERROR" if (run/"failure.txt").exists() else "STOPPED_AT_ACCEPTED_CHECKPOINT")
    tables = {}
    target = target.resolve()
    if target.exists():
        with sqlite3.connect(target.as_uri()+"?mode=ro",uri=True) as previous:
            if previous.execute("PRAGMA application_id").fetchone()[0] != APP:
                raise ValueError("The destination already contains an unrelated file.")
    def catalog(name, cadence, count, native):
        tables[name] = count
        db.execute("INSERT INTO catalog VALUES (?,?,?,?)", (name,cadence,count,native))
    with tempfile.NamedTemporaryFile(dir=target.parent, prefix=".citrus-results-",suffix=".sqlite",delete=False) as tmp:
        temporary = Path(tmp.name)
    try:
        db = sqlite3.connect(temporary)
        try:
            db.executescript(f"""
                PRAGMA application_id={APP}; PRAGMA user_version={VERSION}; PRAGMA journal_mode=OFF;
                PRAGMA synchronous=OFF; PRAGMA temp_store=FILE;
                CREATE TABLE run_info (key TEXT PRIMARY KEY,value TEXT);
                CREATE TABLE hours (hour_id INTEGER PRIMARY KEY,interval_start_kst TEXT UNIQUE,interval_end_kst TEXT UNIQUE);
                CREATE TABLE catalog (name TEXT PRIMARY KEY,cadence TEXT,row_count INTEGER,native_source TEXT);
            """)
            db.executemany("INSERT INTO hours VALUES (?,?,?)",((i,*t) for i,t in enumerate(times,1)))
            catalog("hours","accepted interval" if not replay else "assay clock",len(times),"one-hour intervals, KST")
            for k,v in dict(status=status, schema_version=VERSION, run_kind="frost exposure replay" if replay else "canopy",
                            hours=len(times),first_kst=times[0][0] if times else None,
                            end_exclusive_kst=times[-1][1] if times else None, requested_start=effective.get("start_datetime_kst",effective.get("start_date")),
                            requested_end_exclusive=effective.get("end_datetime_exclusive_kst",effective.get("end_date_exclusive")),
                            light_backend_requested=effective.get("light_backend_requested"),light_backend_selected=effective.get("light_backend_selected"),
                            threads=effective.get("julia_threads"),julia=receipt.get("julia_version",checkpoint.get("identity",{}).get("julia_version")),
                            metadata_paths="package and trial relative" if public_example else "as recorded",
                            branch_start_kst=trial.get("start_kst"),branch_tree_sha256=trial.get("tree_sha256")).items():
                db.execute("INSERT INTO run_info VALUES (?,?)",(k,v))
            configuration(db,run,receipt,checkpoint,replay,options,example_paths(run) if public_example else [])
            day_set = {t[:10] for t in starts}
            last_date = times[-1][1][:10] if times else ""
            # Use the solver's interval labels. Native files may share a checkpoint's earlier summary history.
            clock_by_elapsed = {}
            if (run/"clock_hourly.csv").is_file():
                with (run/"clock_hourly.csv").open(newline="") as handle:
                    clock_by_elapsed={float(r["time_h"]):starts[stamp(r["interval_start_kst"])] for r in csv.DictReader(handle)}
            import_native_tables(db,run,schema,starts,ends,clock_by_elapsed,day_set,last_date,start,catalog)
            for name in ("geometry_intervals","scene_frames"):
                db.execute(f"CREATE TABLE {name} (timestamp_kst TEXT PRIMARY KEY, time_h REAL, frame_json TEXT)")
                file = run / (name+".jsonl")
                count = 0
                if file.exists() and times:
                    with file.open() as handle:
                        for line in handle:
                            frame = json.loads(line)
                            absolute = frame.get("timestamp_kst") or (start+timedelta(hours=frame["time_h"])).isoformat()
                            if times[0][0]<=absolute<=times[-1][1] and (name!="geometry_intervals" or absolute in starts):
                                db.execute(f"INSERT INTO {name} VALUES (?,?,?)",(absolute,frame["time_h"],line.strip()))
                                count += 1
                catalog(name,"geometry at interval start" if name=="geometry_intervals" else "saved scene boundary",count,file.name)
            if not replay and times:
                for column, name in (("organ_count","organ_hourly"),("fruit_count","fruit_exchange_hourly"),("fruit_count","fruit_water_hourly")):
                    mismatch = db.execute(f"""SELECT c.hour_id FROM clock_hourly c LEFT JOIN
                        (SELECT hour_id,count(*) n FROM {name} GROUP BY hour_id) t USING(hour_id)
                        WHERE c.{column} != coalesce(t.n,0) LIMIT 1""").fetchone()
                    if mismatch:
                        raise ValueError(f"{name} coverage differs from the accepted solver at hour {mismatch[0]}")
                if db.execute("SELECT count(*) FROM clock_hourly").fetchone()[0]!=len(times):
                    raise ValueError("The database clock does not match the solver.")
            catalog("reproduction_events","event",reproductive_events(db,run,times,starts,clock_by_elapsed),"reproduction_events.json")
            add_organ_views(db,catalog,tables)
            for name, cadence in (("settings","parameter or option"),("documents","source or run record"),("run_info","run metadata")):
                catalog(name,cadence,db.execute("SELECT count(*) FROM "+name).fetchone()[0],name)
            catalog("model_constants","run constant or verified source declaration",named_constants(db),"loaded module snapshot and exact model sources")
            catalog("fields","field dictionary",describe_fields(db),"column names, source cadence and available units")
            db.commit()
            if db.execute("PRAGMA quick_check").fetchone()!=("ok",):
                raise ValueError("SQLite integrity check failed.")
        finally:
            db.close()
        if clock_source:
            final = clock_file.stat()
            if (clock_source.st_mtime_ns,clock_source.st_size)!=(final.st_mtime_ns,final.st_size):
                raise ValueError("The solver advanced during packaging. Repeat after it stops.")
        os.replace(temporary,target)
    finally:
        temporary.unlink(missing_ok=True)
    print(f"{target} | {status} | {len(times)} hours")


def render_viewer():
    # Make one classic worker so file:// pages with opaque origins never import sibling URLs.
    # The release retains the original pinned upstream ES modules.
    vendor = ASSETS / "vendor"
    constants = (vendor/"sqlite-constants.js").read_text()
    exports = re.findall(r"^export const (\w+)\s*=",constants,re.M)
    constants = constants.replace("export const ","const ")
    def namespace(name, aliases, exports):
        module = (vendor/name).read_text()
        module = re.sub(r"^(?:import .+|export \* .+);$", "", module, flags=re.M)
        module = re.sub(r"^export (class|function|const) ",r"\1 ",module,flags=re.M)
        return "(()=>{"+aliases+"\n"+module+"\nreturn {"+exports+"};})()"
    engine=(vendor/"wa-sqlite.mjs").read_text().replace("import.meta.url","self.location.href").replace("export default Module;","")
    worker = "\n".join(["const SQLiteConstants=(()=>{",constants,"return {"+",".join(exports)+"};})();",
        "const API="+namespace("sqlite-api.js","const SQLite=SQLiteConstants;","Factory,SQLiteError")+";",
        "const VFS="+namespace("VFS.js","const VFS=SQLiteConstants;","...VFS,Base")+";",
        engine, (ASSETS/"worker.js").read_text()])
    files = {"worker.js":base64.b64encode(worker.encode()).decode(),
             "wa-sqlite.wasm":base64.b64encode((vendor/"wa-sqlite.wasm").read_bytes()).decode()}
    return (ASSETS/"panel.html.in").read_text().replace("__SQLITE_ASSETS__",packed(files)).replace(
        "__RESULT_CLIENT__",(ASSETS/"client.js").read_text()).replace("__VENDOR_LICENSE__",(vendor/"LICENSE").read_text())


def write_viewer(directory):
    directory.mkdir(parents=True,exist_ok=True)
    path=directory/"index.html"
    with tempfile.NamedTemporaryFile("w",dir=directory,encoding="utf-8",delete=False) as handle:
        handle.write(render_viewer())
    os.replace(handle.name,path)


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    sub=parser.add_subparsers(dest="action",required=True)
    create=sub.add_parser("build")
    create.add_argument("run",type=Path)
    create.add_argument("--destination-dir",type=Path)
    create.add_argument("--status")
    create.add_argument("--viewer",action="store_true")
    sample=sub.add_parser("example",help="Package a recorded run with portable paths in its provenance documents")
    sample.add_argument("run",type=Path)
    sample.add_argument("output",type=Path)
    view=sub.add_parser("viewer")
    view.add_argument("database",type=Path)
    view.add_argument("directory",type=Path)
    args=parser.parse_args()
    if args.action=="build":
        work = args.run/"work" if (args.run/"work/clock_hourly.csv").exists() else args.run
        target = args.destination_dir or args.run
        build(work,target/"results.sqlite",args.status)
        if args.viewer:
            write_viewer(target/"viewer")
    elif args.action=="example":
        if args.output.exists():
            parser.error("Choose a new example database path.")
        work=args.run/"work" if (args.run/"work/clock_hourly.csv").exists() else args.run
        build(work,args.output,public_example=True)
    else:
        if args.directory.exists():
            parser.error("Choose a new viewer directory.")
        with sqlite3.connect(args.database.resolve().as_uri()+"?mode=ro",uri=True) as conn:
            if conn.execute("PRAGMA application_id").fetchone()[0]!=APP or conn.execute("PRAGMA user_version").fetchone()[0]!=VERSION:
                parser.error("Choose a CitrusFSPM results database with a supported schema.")
        write_viewer(args.directory)
        (args.directory/"viewer_receipt.json").write_text(packed({"source":"CitrusFSPM SQLite", "schema_version":VERSION,
            "index_sha256":hashlib.sha256((args.directory/"index.html").read_bytes()).hexdigest()})+"\n")
        print(args.directory/"index.html")


if __name__=="__main__":
    main()
