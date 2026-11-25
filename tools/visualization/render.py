"""Render accepted CitrusFSPM states with the fixed manuscript cameras and materials."""
import argparse
import csv
from datetime import date, datetime
import gzip
import hashlib
import importlib.metadata
import json
import os
from pathlib import Path
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
STUDY = ROOT / 'study' / 'visualization'
INPUT = STUDY / 'inputs'
STYLE = json.loads((HERE / 'studio.json').read_text())


def sha(path):
    with path.open('rb') as source:
        digest = hashlib.sha256()
        for block in iter(lambda: source.read(1048576), b''):
            digest.update(block)
    return digest.hexdigest()


def read_json(path):
    with (gzip.open(path, 'rt') if path.suffix == '.gz' else path.open()) as source:
        return json.load(source)


def write_json(path, data):
    path.write_text(json.dumps(data, ensure_ascii=False, indent=2) + '\n')


def state_digest(frame):
    return hashlib.sha256(json.dumps(frame, sort_keys=True, separators=(',', ':')).encode()).hexdigest()


def verify():
    records = read_json(STUDY / 'reference.json')
    for name, expected in records['files'].items():
        if sha(ROOT / name) != expected:
            raise ValueError(f'Published visualization differs from the reference: {name}')
    print(f"Verified {len(records['files'])} illustration sources, settings and reference files.")


def check_reference_images(args, receipt, reference):
    if args.mode == 'canopy':
        accepted = {r['state_sha256']:r['sha256'] for r in read_json(STUDY/'canopy_receipt.json')['images']}
        for image in receipt['images']:
            expected = accepted.get(image['state_sha256'])
            if expected and image['sha256'] != expected:
                raise ValueError(f"Rendering changed for the accepted scene on {image['date']}.")
    elif args.run is None and (args.mode == 'camera' or args.stages is None):
        images = receipt['camera']['views'] if args.mode == 'camera' else receipt['images']
        for image in images:
            name = 'study/visualization/plates/' + image['file']
            if image['sha256'] != reference['files'][name]:
                raise ValueError(f'Rendering differs from the archived reference: {name}')


def read_scenes(path, dates):
    if len(set(dates)) != len(dates):
        raise ValueError('Each requested date must be distinct.')
    for day in dates:
        if date.fromisoformat(day).isoformat() != day:
            raise ValueError(f'Use an ISO calendar date: {day}')
    if path.suffix == '.jsonl':
        frames = {}
        with path.open() as source:
            for line in source:
                if not line.strip():
                    continue
                frame = json.loads(line)
                day = frame['date']
                if day in dates and day not in frames:
                    frames[day] = frame
                if len(frames) == len(dates):
                    break
    else:
        frames = read_json(path)
    missing = set(dates) - frames.keys()
    if missing:
        raise ValueError(f'No saved scene on {sorted(missing)}')
    return {day: frames[day] for day in dates}


def export_meshes(mode, data, temp):
    source = temp / 'scene.json'
    write_json(source, data)
    meshes = temp / 'meshes'
    env = dict(os.environ)
    env['JULIA_LOAD_PATH'] = '@:@stdlib'
    if 'CITRUS_RENDER_DEPOT' in env:
        env['JULIA_DEPOT_PATH'] = env['CITRUS_RENDER_DEPOT']
    elif env.get('JULIA_DEPOT_PATH') == str(ROOT/'.runtime/depot'):
        env['JULIA_DEPOT_PATH'] = os.pathsep.join([env['JULIA_DEPOT_PATH'],str(Path.home()/'.julia'),''])
    subprocess.run([env.get('CITRUS_JULIA', 'julia'), '--startup-file=no',
                    '--project=' + str(HERE / 'vpl'), str(HERE / 'vpl/export_meshes.jl'),
                    mode, str(source), str(meshes)], env=env, check=True)
    return meshes


def render(args, temp, out):
    import ray_plates as studio
    import numpy as np
    from extract_stages import build_stages, write_development_trace
    versions = {}
    for requirement in (HERE / 'requirements.txt').read_text().splitlines():
        name, expected = requirement.split('==')
        versions[name] = importlib.metadata.version(name)
        if versions[name] != expected:
            raise ValueError(f'Use {name}=={expected}; found {versions[name]}.')
    studio.dr.set_thread_count(4)
    profile = read_json(ROOT / 'config/flower_geometry.json')['materials']
    preset = HERE / ('daylight.json' if args.mode == 'camera' else 'studio.json')
    receipt = dict(mode=args.mode, style_sha256=sha(preset),
                   rendering_manifest_sha256=sha(HERE/'vpl/Manifest.toml'), python_packages=versions)
    run = args.run.resolve() if args.run else None
    if args.mode == 'organs':
        if run:
            data = build_stages(run, run/'scene_frames.jsonl', out)
            write_development_trace(run, data, out)
            source = out/'organ_stages.json'
        else:
            source = args.stages or INPUT/'organ_stages.json'
            data = read_json(source)
        if [s['code'] for s in data['flower']] != [51,55,56,59,60]:
            raise ValueError('Expected the five recorded BBCH stages 51, 55, 56, 59 and 60.')
        meshes = export_meshes('organs', data, temp)
        images = []
        for kind in ('leaf','flower','fruit'):
            states = data[kind]
            if len(states) != 5 or len({s['id'] for s in states}) != 1:
                raise ValueError(f'Expected five states of one identified {kind}.')
            eye = STYLE['leaf_eye' if kind == 'leaf' else 'floral_fruit_eye']
            groups = read_json(meshes/(kind+'.json'))
            boxes = [studio.bounds(parts, eye) for parts in groups]
            width = STYLE['organ_field_width_m'][kind]
            for i, (parts, (target, _)) in enumerate(zip(groups, boxes)):
                image = studio.render(parts, profile, eye, target, width, STYLE['organ_pixels'],
                                      STYLE['samples_per_pixel'], out/f'{kind}_{i+1}.png', STYLE['render_seed'])
                images.append(dict(**image, kind=kind, organ_id=states[i]['id'], date=states[i]['date']))
        return dict(**receipt, input_sha256=sha(source), images=images)

    if args.mode == 'canopy':
        source = run/'scene_frames.jsonl' if run else args.scenes or INPUT/'canopy_stages.json.gz'
        if run and not args.dates:
            raise ValueError('Supply the saved --dates to render from this run.')
        dates = args.dates or STYLE['stage_dates']
    else:
        if run and not args.time:
            raise ValueError('Supply a daylight --time from the saved forcing.csv.')
        if run:
            with (run/'forcing.csv').open() as stream:
                light = next((r for r in csv.DictReader(stream) if r['timestamp_kst']==args.time),None)
            if light is None:raise ValueError('No forcing row at the requested time.')
            source = run/'scene_frames.jsonl'
        else:
            light = read_json(INPUT/'camera_light.json')
            source = INPUT/'camera_scene.json.gz'
        dates = [datetime.fromisoformat(light['timestamp_kst']).date().isoformat()]
    frames = read_scenes(source, dates)
    mesh_folder = export_meshes('canopy', frames, temp)
    if args.mode == 'camera':
        import photograph
        day = dates[0]
        photograph_record = photograph.render(frames[day],read_json(mesh_folder/(day+'.json')),profile,light,out,read_json(HERE/'daylight.json'))
        return dict(**receipt, input_sha256=sha(source), camera=photograph_record)
    images = []
    eye = np.array(STYLE['eye_direction'])
    target = np.array(STYLE['centre_m'])
    for day in dates:
        mesh = read_json(mesh_folder/(day+'.json'))
        image = studio.render(mesh,profile,eye,target,STYLE['field_width_m'],STYLE['pixels'],
                              STYLE['samples_per_pixel'],out/f'canopy_{day}.png',STYLE['render_seed'])
        images.append(dict(**image, date=day, state_sha256=state_digest(frames[day]), organs={k:len(frames[day].get(k,[])) for k in
                           ('leaves','buds','flowers','ovaries','fruits')}))
    regions = {day:STYLE['detail_regions'][day] for day in dates if day in STYLE['detail_regions']}
    return dict(**receipt, input_sha256=sha(source), images=images, detail_regions=regions)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    modes = parser.add_subparsers(dest='mode', required=True)
    modes.add_parser('verify',help='Check reference files without rendering dependencies.')
    for name in ('canopy','organs','camera'):
        mode = modes.add_parser(name)
        mode.add_argument('--output',type=Path,required=True,help='New directory for images and the rendering receipt.')
        source = mode.add_mutually_exclusive_group()
        source.add_argument('--run',type=Path,help='Use this crop run instead of the distributed reference.')
        if name == 'canopy':
            source.add_argument('--scenes',type=Path,help='Saved scene JSONL or a date-keyed JSON(.gz).')
            mode.add_argument('--dates',nargs='+',help='ISO dates in the saved geometry.')
        elif name == 'organs':
            source.add_argument('--stages',type=Path,help='Saved five-stage organ records in the supplied JSON format.')
        else:
            mode.add_argument('--time',help='Saved daylight timestamp, Korea standard time.')
    args=parser.parse_args()
    if args.mode == 'verify':
        verify()
        return
    if args.mode=='camera' and args.time and not args.run:
        parser.error('--time requires --run. The bundled camera has a fixed daylight exposure.')
    dest=args.output.resolve()
    if dest.exists():
        parser.error('Choose a new output directory.')
    reference = read_json(STUDY/'reference.json')
    for name in reference['render_recipe']:
        if sha(ROOT/name) != reference['files'][name]:
            raise ValueError(f'The publication rendering settings or implementation changed: {name}')
    dest.parent.mkdir(exist_ok=True,parents=True)
    with tempfile.TemporaryDirectory(prefix='.citrus-render-',dir=dest.parent) as folder:
        temp=Path(folder)
        images=temp/'images'
        images.mkdir()
        receipt=render(args,temp,images)
        check_reference_images(args,receipt,reference)
        write_json(images/'render_receipt.json',receipt)
        images.rename(dest)
    print(f'Rendered {args.mode} into {dest}')


if __name__ == '__main__':
    main()
