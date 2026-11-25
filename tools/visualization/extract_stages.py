"""Five states of the same fruit, expanding spring leaf and developing flower."""
import csv
from datetime import date, timedelta
import json
from pathlib import Path


def build_stages(run, geometry_source, output):
    with (run/'fruit_daily.csv').open() as f:
        fruit_rows=list(csv.DictReader(f))
    if not fruit_rows:raise ValueError('No accepted fruit records in this run.')
    fruit_id=min(int(r['id']) for r in fruit_rows)
    by_age={int(r['dafb']):r for r in fruit_rows if int(r['id'])==fruit_id and r['dafb']}
    fruits=[]
    if not {100,175,193}.issubset(by_age) or min(by_age)>=100 or max(by_age)<=193:
        raise ValueError('The tracked fruit has not reached the five source ages for this plate.')
    for age in [min(by_age),100,175,193,max(by_age)]:
        r=by_age[age]
        fruits.append(dict(id=fruit_id,date=r['date'],dafb=age,radius_m=float(r['radius_m']),
            diameter_mm=2000*float(r['radius_m']),dry_mass_g=float(r['dry_mass_g']),
            water_g=float(r['water_g']),fresh_g=float(r['dry_mass_g'])+float(r['water_g']),peel_cci=float(r['peel_cci']),
            peel_hex=r['peel_hex'],colour_domain=r['peel_domain']))
    leaves=[];leaf_id=None
    with (run/'organ_daily.csv').open() as f:
        for r in csv.DictReader(f):
            if r['kind']!='leaf' or not r['leaf_expansion_gdd']:continue
            age=int(r['age_days'])
            if leaf_id is None and age==1:leaf_id=int(r['id'])
            if int(r['id'])==leaf_id and age in [1,7,14,21,35]:
                leaves.append(dict(id=leaf_id,date=r['date'],age_days=age,area_m2=float(r['area_m2']),
                    thermal_gdd=float(r['leaf_expansion_gdd']),potential_area_m2=float(r['leaf_potential_area_m2']),
                    max_area_m2=float(r['leaf_max_area_m2']),sugar_c_g=float(r['sugar_c_g']),starch_c_g=float(r['starch_c_g'])))
    if [r['age_days'] for r in leaves]!=[1,7,14,21,35]:raise ValueError('The five requested leaf ages are not available.')
    source=json.loads((Path(__file__).resolve().parents[2]/'study/provenance/flower_stage_morphology.json').read_text())
    flowers=[];bud_id=None
    with (run/'bud_development_daily.csv').open() as f:
        for r in csv.DictReader(f):
            if bud_id is None:bud_id=int(r['flower_id'])
            code=int(r['bbch'])
            if int(r['flower_id'])!=bud_id or (flowers and flowers[-1]['code']==code):continue
            description=next(stage for stage in source['bbch']['stages'] if stage['code']==code)
            flowers.append(dict(**description,id=bud_id,date=r['date'],thermal_fraction=float(r['thermal_fraction']),
                paid_fraction=float(r['paid_fraction']),retained_c_g=float(r['retained_c_g'])))
    if [r['code'] for r in flowers]!=[51,55,56,59,60]:raise ValueError('The tracked bud does not have all five recorded BBCH stages.')
    by_date={r['date']:r for r in leaves};fruit_by_date={r['date']:r for r in fruits};bud_by_date={r['date']:r for r in flowers}
    with geometry_source.open() as f:
        for line in f:
            frame=json.loads(line);d=frame['date']
            if d in by_date:
                r=by_date[d];obj=next(x for x in frame['leaves'] if x['id']==r['id'])
                assert obj['age_days']==r['age_days'] and abs(obj['area_m2']-r['area_m2'])<1e-12
                r.update({k:obj[k] for k in ('major','minor','born_on')})
            if d in fruit_by_date:
                r=fruit_by_date[d];obj=next(x for x in frame['fruits'] if x['id']==r['id'])
                assert obj['dafb']==r['dafb'] and obj['peel_hex']==r['peel_hex'] and abs(obj['radius_m']-r['radius_m'])<1e-12
                r.update(flower_id=obj['flower_id'],pedicel_length_m=obj['pedicel_length_m'],
                         full_bloom=(date.fromisoformat(d)-timedelta(days=r['dafb'])).isoformat())
            if d in bud_by_date:
                r=bud_by_date[d];obj=next(x for x in frame['buds']+frame['flowers'] if x['id']==bud_id)
                assert obj['bbch']==r['code'] and abs(obj['carbon_g']-r['retained_c_g'])<1e-12
                r['bud_on']=obj['born_on']
    assert len({r['full_bloom'] for r in fruits})==1 and all('major' in r for r in leaves) and all('bud_on' in r for r in flowers)
    stages=dict(fruit=fruits,leaf=leaves,flower=flowers,flower_evidence='study/provenance/flower_stage_morphology.json',
        thermal_evidence='study/provenance/floral_stage_thermal_fractions.json',preopening_measurement=source['miyagawa'],
        fruit_colour='Aoshima CCI used for Miyagawa display; hold the nearest 130–222 DAFB endpoint. RGB is illustrative.')
    (output/'organ_stages.json').write_text(json.dumps(stages,indent=2,ensure_ascii=False)+'\n')
    return stages


def write_development_trace(run,stages,output):
    columns=['organ','id','date','age_days','area_cm2','potential_cm2','ceiling_cm2','thermal_gdd','sugar_mg_c','starch_mg_c',
             'bbch','thermal_fraction','paid_fraction','retained_mg_c','paid_today_mg_c','donor_sugar_before_g']
    with (output/'organ_development.csv').open('w',newline='') as sink:
        rows=csv.DictWriter(sink,fieldnames=columns,lineterminator='\n');rows.writeheader()
        with (run/'organ_daily.csv').open() as f:
            for r in csv.DictReader(f):
                if r['id']!=str(stages['leaf'][0]['id']) or int(r['age_days'])>40:continue
                rows.writerow(dict(organ='leaf',id=r['id'],date=r['date'],age_days=r['age_days'],area_cm2=1e4*float(r['area_m2']),
                    potential_cm2=1e4*float(r['leaf_potential_area_m2']),ceiling_cm2=1e4*float(r['leaf_max_area_m2']),
                    thermal_gdd=r['leaf_expansion_gdd'],sugar_mg_c=1000*float(r['sugar_c_g']),starch_mg_c=1000*float(r['starch_c_g'])))
        with (run/'bud_development_daily.csv').open() as f:
            for r in csv.DictReader(f):
                if r['flower_id']!=str(stages['flower'][0]['id']):continue
                age=(date.fromisoformat(r['date'])-date.fromisoformat(stages['flower'][0]['date'])).days
                rows.writerow(dict(organ='flower',id=r['flower_id'],date=r['date'],age_days=age,bbch=r['bbch'],
                    thermal_fraction=r['thermal_fraction'],paid_fraction=r['paid_fraction'],retained_mg_c=1000*float(r['retained_c_g']),
                    paid_today_mg_c=1000*float(r['paid_today_c_g']),donor_sugar_before_g=r['donor_sugar_before_g']))
