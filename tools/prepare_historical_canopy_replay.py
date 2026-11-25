"""Install output-only recorders in a disposable copy of the Figure 3 runner (test.25)."""
import argparse
import hashlib
from pathlib import Path
import shutil
from tempfile import TemporaryDirectory
from zipfile import ZipFile


ORIGINAL = "171a28d5c65e04924572aaf7c3544b43f46b66dc523b0b8275c7aca44b26e1b3"
ROOT = Path(__file__).resolve().parents[1]
SHIPPED_SOURCE_SHA256 = "3e618f96b7c7b68ba0d49740cb0494f9c77cf662e65d4e5854904cc0f7d509d0"
WEATHER_SHA256 = "35663a17ed2dbdf2540be04bea1079cddfd12332a6d1bd989ada8f1009a483ec"


def prepare(disposable_copy):
    path = disposable_copy / "Phase1/run_phase1.jl"
    raw = path.read_bytes()
    if hashlib.sha256(raw).hexdigest() != ORIGINAL:
        raise ValueError("Expected an unmodified copy of the archived test.25 crop runner")
    code = raw.decode()
    # Reuse the historical viewer's exact site selection, pedicels and radius equation.
    # The daily diagnostic writes no result rows and receives the live model as read-only.
    organs = code[code.index("        wood=Dict(w.id=>w"):code.index("            if !isnothing(fruit)\n                fruit_row=")]
    additions = """    function record_canopy_day_start(date, g)
        frame=geometry_frame(g;date=date,time_h=plant.state.time_h)
        frame["flowers"]=Any[];frame["fruits"]=Any[]
""" + organs + """        end
        J.print(streams["canopy_day_starts.jsonl"],frame);println(streams["canopy_day_starts.jsonl"])
    end
"""
    edits = {
        'stream_names=("organ_daily.csv","scene_frames.jsonl","radiation.csv")':
            'stream_names=("organ_daily.csv","scene_frames.jsonl","radiation.csv","canopy_day_starts.jsonl","canopy_fruit_hours.csv")',
        "    function record(day,date,": additions + "    function record(day,date,",
        "            # Exact reuse only:": "            record_canopy_day_start(date,g)\n            # Exact reuse only:",
        "                plant=update_planting_state(plant,hour_result.state,hourly_parameters)":
            """                plant=update_planting_state(plant,hour_result.state,hourly_parameters)
                for fruit in plant.state.fruits
                    mass=fruit.state.dry_mass_g
                    water=fruit.state.water_g
                    radius=cbrt(3*(water+mass)/(4pi*fruit.bulk_density_g_cm3))/100
                    println(streams["canopy_fruit_hours.csv"],join((plant.state.time_h,fruit.id,radius,water,mass,mass*plant.parameters.fruit_carbon_fraction),','))
                end""",
    }
    for before, after in edits.items():
        if code.count(before) != 1:
            raise ValueError(f"Unexpected recorder location: {before}")
        code = code.replace(before, after)
    path.write_text(code)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("new_copy", type=Path, help="New directory for the runnable historical model")
    parser.add_argument("--archive", type=Path, help="Optional existing test.25 source directory")
    args=parser.parse_args()
    source = args.archive.resolve() if args.archive else None
    destination = args.new_copy.resolve()
    if destination.exists() or source in destination.parents:
        parser.error("Choose a new directory outside the historical source")
    destination.parent.mkdir(parents=True,exist_ok=True)
    with TemporaryDirectory(dir=destination.parent) as work:
        staged=Path(work)/"replay-source"
        if source:
            shutil.copytree(source,staged)
        else:
            snapshot=ROOT/"study/namwon_figure3_replay_sources.zip"
            if hashlib.sha256(snapshot.read_bytes()).hexdigest() != SHIPPED_SOURCE_SHA256:
                raise ValueError("The packaged historical sources differ from their recorded checksum")
            with ZipFile(snapshot) as bundle:
                bundle.extractall(staged)
            name="namwon_2015_2025_hourly.csv"
            weather=ROOT/"data/optional/weather"/name
            if hashlib.sha256(weather.read_bytes()).hexdigest() != WEATHER_SHA256:
                raise ValueError("The Namwon weather differs from the Figure 3 input")
            weather_dir=staged/"examples/weather"
            weather_dir.mkdir(parents=True)
            shutil.copyfile(weather,weather_dir/name)
        prepare(staged)
        staged.rename(destination)
