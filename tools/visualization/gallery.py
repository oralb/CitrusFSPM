"""Build the portable Namwon gallery from the distributed PNGs and organ records."""
import base64
from html import escape
import json
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]/'study/visualization'
PLATES = ROOT/'plates'


def picture(file, label, metadata, details=()):
    data = base64.b64encode((PLATES/file).read_bytes()).decode()
    values = ''.join(f'<dt>{escape(k)}</dt><dd>{escape(v)}</dd>' for k,v in details)
    return (f'<figure><button class="picture" aria-label="Enlarge {escape(label)}">'
            f'<img alt="{escape(label)}" width="840" height="840" src="data:image/png;base64,{data}"></button>'
            f'<figcaption><strong>{escape(label)}</strong><small>{escape(metadata)}</small>'
            f'<dl>{values}</dl></figcaption></figure>')


def build():
    records = json.loads((ROOT/'inputs/organ_stages.json').read_text())
    canopy = json.loads((ROOT/'canopy_receipt.json').read_text())
    stages = ['Planting','Flowering','Fruit expansion','11 days before scheduled harvest']
    trees=[]
    for stage,image in zip(stages,canopy['images']):
        o=image['organs']
        trees.append(picture(image['file'],stage,image['date'],[('Leaves',f"{o['leaves']}"),('Open flowers',f"{o['flowers']}"),('Fruit',f"{o['fruits']}")]))
    flower_names=['Bud swelling','Green bud','White petals visible','Bud elongation','First opening']
    series=[]
    for kind,title,desc in [
        ('flower','Floral bud to anthesis','Accumulated temperature and the fraction of carbon paid determine progression through the BBCH stages.'),
        ('leaf','Leaf expansion','The records give individual leaf area, soluble sugar and starch. New leaf area is capped at 31.86 cm² in this run.'),
        ('fruit','Fruit expansion and colour','DAFB denotes days after full bloom. The display uses the Aoshima citrus colour index. Outside 130–222 DAFB it uses the nearest endpoint.')]:
        cells=[]
        for i,r in enumerate(records[kind]):
            if kind=='flower':
                label=f"BBCH {r['code']} · {flower_names[i]}"
                detail=[('Thermal progress',f"{r['thermal_fraction']:.0%}"),('Carbon cost paid',f"{r['paid_fraction']:.0%}"),('Retained carbon',f"{1000*r['retained_c_g']:.2f} mg C")]
            elif kind=='leaf':
                label=f"Day {r['age_days']} of expansion"
                detail=[('Leaf area',f"{10000*r['area_m2']:.2f} cm²"),('Thermal time',f"{r['thermal_gdd']:.1f} °C d"),('Soluble sugar',f"{1000*r['sugar_c_g']:.2f} mg C"),('Starch',f"{1000*r['starch_c_g']:.2f} mg C")]
            else:
                label=f"{r['dafb']} DAFB"
                detail=[('Diameter',f"{r['diameter_mm']:.1f} mm"),('Dry mass',f"{r['dry_mass_g']:.2f} g"),('Water mass',f"{r['water_g']:.2f} g"),('Fresh mass',f"{r['fresh_g']:.2f} g")]
            cells.append(picture(f'{kind}_{i+1}.png',label,r['date'],detail))
        ident=records[kind][0]['id']
        series.append(f'<section><h3>{title} <span>Organ {ident}</span></h3><p>{desc}</p><div class="grid five">{"".join(cells)}</div></section>')
    shots=[picture('camera_whole.png','Whole canopy','2016.11.24 · 12:00 KST'),picture('camera_fruit.png','Fruit detail','Same canopy and light environment')]
    page='''<!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>CitrusFSPM · Namwon canopy and organ development</title>
<style>
*{box-sizing:border-box}body{margin:0;color:#182c24;background:#f6f7f4;font:15px/1.6 Inter,-apple-system,BlinkMacSystemFont,"Apple SD Gothic Neo","Malgun Gothic",sans-serif}main{max-width:1250px;margin:auto;padding:40px clamp(15px,3.5vw,52px) 65px}
h1,h2,h3,p,figure{margin:0}h1{font-size:clamp(27px,4vw,46px);letter-spacing:-.055em;line-height:1.26}h2{font-size:clamp(23px,2.6vw,33px);letter-spacing:-.04em}h3{font-size:20px;margin-top:20px}h3 span,small{font-size:12px;font-weight:500;color:#4d6459;margin-left:6px}p{color:#4a6055;max-width:88ch;margin:5px 0 16px}.grid{display:grid;gap:10px}.four{grid-template-columns:repeat(4,1fr)}.five{grid-template-columns:repeat(5,1fr)}.two{grid-template-columns:1fr 1.48fr}.group{border-top:1px solid #bbc8bf;padding-top:22px;margin-top:29px}
figure{background:white;border:1px solid #d9e0d9;border-radius:6px;overflow:hidden;min-width:0}.picture{display:block;padding:0;border:0;width:100%;background:white;cursor:zoom-in}.picture:focus-visible,.close:focus-visible{outline:3px solid #3b7d62;outline-offset:-3px}.picture img{width:100%;height:auto;display:block;aspect-ratio:1;object-fit:contain}.two .picture img{height:clamp(260px,37vw,440px);aspect-ratio:auto;object-fit:contain;background:#fff}figcaption{padding:9px 12px 13px}figcaption strong,small{display:block}figcaption small{margin:2px 0 5px}dl{display:grid;grid-template-columns:auto auto;gap:2px 6px;margin:6px 0 0;font-size:13px}dt{color:#526559}dd{text-align:right;margin:0;font-variant-numeric:tabular-nums}
dialog{border:0;border-radius:8px;max-width:min(94vw,1024px);max-height:94vh;padding:12px;color:inherit}dialog::backdrop{background:#10261cbe}dialog img{display:block;max-width:82vw;max-height:72vh;margin:0 auto;object-fit:contain}dialog h3{margin:0}dialog header{display:flex;align-items:center;justify-content:space-between;gap:12px}.close{padding:5px 12px;cursor:pointer;background:white;color:inherit;border:1px solid #aebeb1;border-radius:4px}.caption{color:#4a6055;font-size:13px}
@media(max-width:850px){.five{grid-template-columns:repeat(3,minmax(0,1fr))}.four{grid-template-columns:repeat(2,minmax(0,1fr))}}
@media(max-width:520px){.five{grid-template-columns:repeat(2,minmax(0,1fr))}.two{grid-template-columns:1fr}main{padding-top:24px}.grid{gap:7px}figcaption{padding:7px}dl{font-size:12px}}
</style><main><h1>Namwon canopy and organ development</h1><p>CitrusFSPM 0.1.0 · Miyagawa Wase · VirtualPlantLab / Mitsuba</p>
<div class="group"><h2>Canopy development</h2><p>Four recorded states of the tree planted in March 2015 share one camera position and scale. Select an image to inspect it at full resolution.</p><div class="grid four">TREES</div></div>
<div class="group"><h2>Five stages of flower, leaf and fruit development</h2><p>Each series follows one organ from the January 2015 Namwon planting at a fixed scale. Relative bud size and petal and sepal shapes illustrate the BBCH stages.</p>SERIES</div>
<div class="group"><h2>Preharvest canopy in daylight</h2><p>Sun direction and diffuse light fraction come from the January planting. Surface texture, aperture and background are rendering settings.</p><div class="grid two">SHOTS</div></div>
</main><dialog><header><h3></h3><button class="close" type="button">Close</button></header><img alt=""><div class="caption"></div></dialog>
<script>const modal=document.querySelector("dialog");for(const b of document.querySelectorAll(".picture")){b.addEventListener("click",()=>{const c=b.nextElementSibling;const img=b.querySelector("img");modal.querySelector("h3").textContent=img.alt;modal.querySelector("img").src=img.src;modal.querySelector("img").alt=img.alt;modal.querySelector(".caption").textContent=c.querySelector("small").textContent;modal.showModal();});}modal.querySelector(".close").addEventListener("click",()=>modal.close());modal.addEventListener("click",e=>{if(e.target===modal)modal.close();});</script></html>'''
    page=page.replace('TREES',''.join(trees)).replace('SERIES',''.join(series)).replace('SHOTS',''.join(shots))
    return page
