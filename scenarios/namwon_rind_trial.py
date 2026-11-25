"""Rebuild a paired leaf-, fruit- and soil-coupled irrigation experiment in Namwon."""
import argparse
import csv
from datetime import datetime, timedelta
import os
from pathlib import Path
import re
import subprocess


PACKAGE = Path(__file__).resolve().parents[1]
STUDY = PACKAGE / 'study/canopy_irrigation'
WEATHER = PACKAGE / 'data/optional/weather'
AIR = WEATHER / 'namwon_2015_2025_hourly_with_precipitation.csv'
SOIL = PACKAGE / 'config/soil_profiles.toml'
START = datetime(2015, 1, 1)


def soil_profile(inputs, theta):
    output = inputs / f'soil_{theta:.3f}.toml'
    lines = SOIL.read_text().splitlines()
    inside = False
    count = 0
    for i, line in enumerate(lines):
        if line.startswith('['):
            inside = line.strip() == '[soils.volcanic]'
        if inside and line.split('=', 1)[0].strip() == 'initial_theta':
            lines[i] = f'initial_theta = {theta}'
            count += 1
    assert count == 1
    output.write_text('\n'.join(lines) + '\n')
    return output


def schedule(inputs, dose, when):
    path = inputs / f'irrigation_{dose:g}mm_{when:%m%d%H}.csv'
    with path.open('w', newline='') as f:
        out = csv.writer(f)
        out.writerow(['timestamp_kst', 'irrigation_mm'])
        if dose:
            for h in range(8):
                out.writerow([(when + timedelta(hours=h)).isoformat(), dose / 8])
    return path


def rain_shelter(inputs, end):
    path = inputs / 'sheltered_weather.csv'
    with AIR.open(newline='') as source, path.open('w', newline='') as dest:
        rows = csv.DictReader(source)
        output = csv.DictWriter(dest, rows.fieldnames)
        output.writeheader()
        for row in rows:
            if row['timestamp_kst'] >= end.isoformat():
                break
            row['precipitation_mm'] = 0
            output.writerow(row)
    return path


def simulate(folder, weather, soil, water, end, cutoff, *, donor=None, substrate='carry', old_tree=False):
    julia = [str(PACKAGE / 'run.sh'), 'script']
    args = [
        '--start-date', '2015-01-01', '--end-date', end.date().isoformat(),
        '--weather', str(weather), '--thermal-weather', str(WEATHER / 'namwon_2015_2025_leaf_energy_hourly.csv'),
        '--fruit-weather', str(WEATHER / 'namwon_2015_2025_canopy_fruit_weather.csv'),
        '--minimum-temperature', 'raw', '--reserve-trunk-maintenance', '--soil-type', 'volcanic-ash',
        '--soil-profile', str(soil), '--irrigation', str(water), '--fruit-water-model', 'elastic',
        '--fruit-water-hourly', '--fruit-active-clock', 's2_miyagawa', '--fruit-vmax', '0.00515',
        '--fruit-clock-scale', '0.025', '--flowering-profile', 'high', '--rays', '2000',
        '--light-backend', os.environ.get('CITRUS_LIGHT_BACKEND', 'cpu'),
        '--threads', os.environ.get('CITRUS_THREADS', '1'), '--checkpoint-days', '7', '--output', str(folder),
    ]
    runner = [*julia, str(STUDY / 'run_to_boundary.jl'), str(PACKAGE)]
    if old_tree:
        args += ['--no-frost']
    if donor is not None:
        subprocess.run([*runner, '0', *args], check=True)
        subprocess.run([*julia, str(STUDY / 'establish_boundary.jl'), str(PACKAGE), str(donor),
                        str(folder), str(substrate), str(AIR)], check=True)
        args += ['--resume']
    subprocess.run([*runner, str(cutoff), *args], check=True)
    return folder / 'checkpoints/latest.toml'


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('output', type=Path, help='A new directory for the inputs and both canopy trajectories.')
    p.add_argument('--design', choices=['bearing'], default='bearing', help='Figure 8 bearing-fruit treatment.')
    p.add_argument('--prepare-only', action='store_true', help='Write both irrigation schedules and all soil and weather inputs.')
    p.add_argument('--april-checkpoint', type=Path, help='Optional already-saved 25 April 2016 Namwon tree (completed day 480).')
    p.add_argument('--intervention-checkpoint', type=Path,
                   help='Accepted bearing tree at the start of the published treatment on completed day 497.')
    args = p.parse_args()
    if args.intervention_checkpoint and args.april_checkpoint:
        p.error('Select only one starting checkpoint.')
    home = args.output.resolve()
    home.mkdir(parents=True, exist_ok=False)
    inputs = home / 'inputs'
    inputs.mkdir()
    event = datetime(2016, 5, 12, 4)
    end = datetime(2016, 5, 15)
    rainout = rain_shelter(inputs, end)
    moderate = soil_profile(inputs, .330)
    treatment_soil = soil_profile(inputs, .250)
    no_water = schedule(inputs, 0, event)
    arms = [(dose, schedule(inputs, dose, event)) for dose in (22, 72)]
    if args.prepare_only:
        print(inputs)
        return
    if args.intervention_checkpoint:
        may = args.intervention_checkpoint.resolve()
        if not re.search(r'^completed_days\s*=\s*497\s*$', may.read_text(), re.MULTILINE):
            raise ValueError('Expected an intervention checkpoint on completed day 497.')
    else:
        if args.april_checkpoint:
            april = args.april_checkpoint.resolve()
            if re.search(r'^completed_days\s*=\s*480\s*$', april.read_text(), re.MULTILINE) is None:
                raise ValueError('Expected the January 2015 planting on completed day 480.')
        else:
            april = simulate(home / 'january_planting', AIR, SOIL, no_water, end, 480, old_tree=True)
        may = simulate(home / 'may9_tree', AIR, SOIL, no_water, end, 494, donor=april)
        may = simulate(home / 'may12_bearing_tree', rainout, moderate, no_water, end, 497, donor=may, substrate=moderate)
    for dose, water in arms:
        simulate(home / f'dose_{dose}mm', rainout, treatment_soil, water, end, 'end', donor=may, substrate=treatment_soil)


if __name__ == '__main__':
    main()
