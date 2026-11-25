"""Print-resolution orthographic plates from the same VPL solids as the tree scene."""
from collections import defaultdict
from functools import cache
import hashlib

import drjit as dr
import mitsuba as mi
import numpy as np
from PIL import Image

mi.set_variant('scalar_rgb')
TRANSFORM=mi.ScalarTransform4f
# Linear RGB values for the common studio light and organ-identification colours.
COLOURS={'wood':[.24,.127,.065],'petiole':[.14,.24,.071],'leaves':[.085,.275,.113],
         'fruits':[.80,.27,.029],'petal':[.86,.85,.71],
         'calyx':[.13,.30,.071],'sepal':[.12,.26,.066],'floral_stem':[.14,.23,.077],
         'scale':[.20,.32,.061],'green_bud':[.23,.39,.10],'young_scale':[.32,.46,.14],
         'stigma':[.65,.54,.11],'anther':[.74,.50,.041],'filament':[.68,.61,.35],
         'style':[.43,.46,.15],'ovary':[.23,.39,.075]}


@cache
def leaf_texture():
    u,v=np.meshgrid(np.linspace(0,1,512),np.linspace(0,1,256))
    transverse=np.abs(v-.5)
    mid=np.exp(-(transverse/(.006+.005*(1-u)))**2)
    phase=u-.36*transverse-.3*transverse**2
    branch=np.exp(-(((phase+.05)%.10-.05)/.005)**2)*np.exp(-2.6*transverse)*np.minimum(transverse/.028,1.)
    rgb=COLOURS['leaves']+np.array([.065,.105,.03])[None,None,:]*(mid+.45*branch)[:,:,None]
    return mi.load_dict(dict(type='bitmap',bitmap=mi.Bitmap(np.ascontiguousarray(rgb,dtype=np.float32)),raw=True,wrap_mode='clamp'))


def mesh_objects(parts, materials):
    batches=defaultdict(list)
    for part in parts:
        material=part['material']
        if material not in COLOURS and material not in materials and not material.startswith('#'):raise ValueError(material)
        batches[material].append(part)
    output={}
    for material,group in batches.items():
        vs=[];fs=[];ns=[];uv=[];offset=0
        for part in group:
            v=np.asarray(part['vertices']);f=np.asarray(part['indices']).reshape(-1,3)
            cross=np.cross(v[f[:,1]]-v[f[:,0]],v[f[:,2]]-v[f[:,0]])
            ok=np.linalg.norm(cross,axis=1)>1e-18
            f,cross=f[ok],cross[ok]
            if not len(f):continue
            normals=np.zeros_like(v)
            for i in range(3):np.add.at(normals,f[:,i],cross)
            normals/=np.maximum(np.linalg.norm(normals,axis=1,keepdims=True),1e-24)
            if material=='leaves':
                a=v[1]-v[0];b=(v[2]-v[0]-np.cos(np.pi/8)*a)/np.sin(np.pi/8)
                q=np.column_stack([.5+.5*((v-v[0])@a)/(a@a),.5+.5*((v-v[0])@b)/(b@b)])
                uv.append(q)
                normals+=.12*(2*q[:,1:2]-1)*b/np.linalg.norm(b)
                normals/=np.maximum(np.linalg.norm(normals,axis=1,keepdims=True),1e-24)
            vs.append(v);ns.append(normals);fs.append(f+offset);offset+=len(v)
        if not vs:continue
        v,n,f=np.vstack(vs),np.vstack(ns),np.vstack(fs)
        rgb=COLOURS.get(material)
        if material.startswith('#'):
            srgb=np.array(list(bytes.fromhex(material[1:])))/255
            rgb=np.where(srgb<=.04045,srgb/12.92,((srgb+.055)/1.055)**2.4)
        elif rgb is None:rgb=(np.asarray(materials[material])/255)**2.2
        finish=leaf_texture() if material=='leaves' else {'type':'rgb','value':list(rgb)}
        surface=mi.load_dict({'type':'twosided','bsdf':{'type':'diffuse','reflectance':finish}})
        props=mi.Properties();props['bsdf']=surface
        obj=mi.Mesh(material,len(v),len(f),props,has_vertex_normals=True,has_vertex_texcoords=bool(uv))
        ps=mi.traverse(obj);ps['vertex_positions']=v.astype('float32').ravel()
        if uv:ps['vertex_texcoords']=np.vstack(uv).astype('float32').ravel()
        ps['vertex_normals']=n.astype('float32').ravel();ps['faces']=f.astype('uint32').ravel();ps.update()
        output[material]=obj
    return output


def basis(eye):
    eye=np.asarray(eye,dtype=float);eye/=np.linalg.norm(eye)
    right=np.cross([0,0,1],eye);right/=np.linalg.norm(right)
    return eye,right,np.cross(eye,right)


def bounds(parts,eye):
    eye,right,up=basis(eye)
    points=np.vstack([p['vertices'] for p in parts]);x=points@right;y=points@up;depth=points@eye
    centre=right*(x.min()+x.max())/2+up*(y.min()+y.max())/2+eye*(depth.min()+depth.max())/2
    return centre,float(max(x.max()-x.min(),y.max()-y.min()))


def render(parts,materials,eye,target,width_m,pixels,spp,file,seed):
    eye,right,up=basis(eye)
    # Mitsuba's square orthographic film covers [-1,+1] along both camera axes.
    to_world=TRANSFORM.look_at(origin=(target+eye*3).tolist(),target=target.tolist(),up=[0,0,1]) @ TRANSFORM.scale([width_m/2,width_m/2,1])
    sensor=mi.load_dict(dict(type='orthographic',to_world=to_world,near_clip=.0001,far_clip=20.,
        film=dict(type='hdrfilm',width=pixels,height=pixels,pixel_format='rgba',rfilter=dict(type='box')),
        sampler=dict(type='stratified',sample_count=spp)))
    def origin(x):
        ray,_=sensor.sample_ray(0.,.5,[x,.5],[.5,.5]);return np.asarray(ray.o)
    assert abs(np.linalg.norm(origin(.75)-origin(.25))-.5*width_m)<2e-6
    def light(d,level):
        d=np.asarray(d);d=d/np.linalg.norm(d)
        return dict(type='directional',direction=(-d).tolist(),irradiance=dict(type='rgb',value=[level]*3))
    geometry=mesh_objects(parts,materials)
    lights=[light(eye*.55-right*.7+up*1.1,2.45), light(eye*.8+right*.9+up*.1,1.15),
            light(-eye*.65+up*.85+right*.25,.74), light(eye,.62), light(eye*.8-up*.98-right*.2,.95)]
    rgb=None
    # Render each directional emitter separately so that sampling cannot turn
    # shadows or the differences among emitters into speckle on small organs.
    for emitter in lights:
        scene=mi.load_dict(dict(type='scene',integrator=dict(type='direct'),sensor=sensor,lamp=emitter,**geometry))
        layer=np.asarray(mi.render(scene,spp=spp,seed=seed),dtype=np.float32)
        if rgb is None:rgb=layer[:,:,:3].copy();alpha=layer[:,:,3:4].copy()
        else:rgb+=layer[:,:,:3]
    rgb=np.clip(rgb+(1-alpha),0,1)
    srgb=np.where(rgb<=.0031308,12.92*rgb,1.055*rgb**(1/2.4)-.055)
    Image.fromarray((255*srgb+.5).clip(0,255).astype(np.uint8)).save(file,dpi=(600,600))
    return dict(file=file.name,width_m=width_m,pixels=pixels,
                sha256=hashlib.sha256(file.read_bytes()).hexdigest())
