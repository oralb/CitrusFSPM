"""Render two camera views by tracing RGB light paths through the recorded VPL mesh."""
import hashlib

import drjit as dr
import mitsuba as mi
import numpy as np
from PIL import Image, ImageDraw, ImageFilter

mi.set_variant('scalar_rgb')


def texture(a):
    value=np.ascontiguousarray(a,dtype=np.float32)
    return mi.load_dict({'type':'bitmap','bitmap':mi.Bitmap(value),'raw':True,'wrap_mode':'repeat','filter_type':'bilinear'})


def materials(peel_hexes):
    rng=np.random.default_rng(2811); n=512
    u,v=np.meshgrid((np.arange(n)+.5)/n,(np.arange(n)+.5)/n)
    # Texture coordinates follow each saved blade's longitudinal and transverse axes.
    mid=v-.5-.006*np.sin(2*np.pi*u); lateral=np.abs(mid)
    central=np.exp(-(lateral/(.007+.007*(1-u)))**2)
    rib_phase=u-(.12+.30*u)*lateral-.43*lateral**1.58
    vein_dist=np.abs((rib_phase+.052)%.104-.052)
    side=np.exp(-(vein_dist/.0055)**2)*np.exp(-2.4*lateral)*np.minimum(lateral/.026,1.)
    small=np.array(Image.fromarray(rng.integers(0,256,(24,24),dtype=np.uint8)).resize((n,n),Image.Resampling.BICUBIC),dtype=float)/255
    leaf_colour=np.array([.045,.163,.035])*(.78+.41*small[...,None])+np.array([.110,.132,.034])*(.85*central+.38*side)[...,None]
    leaf_height=.22*np.cos(np.pi*mid)+.68*central+.22*side+.035*small
    leaf={'type':'bumpmap','scale':.00023,'texture':texture(leaf_height),'bsdf':{'type':'principledthin','base_color':texture(leaf_colour),'roughness':.34,'diff_trans':.29,'spec_trans':.018}}
    # Correlated peel colour and surface relief create small oil-gland dimples.
    spots=Image.new('L',(n,n),183); pen=ImageDraw.Draw(spots)
    for x,y,r,c in zip(rng.integers(0,n,6400),rng.integers(0,n,6400),rng.choice([.65,.95,1.35,1.8],6400,p=[.32,.35,.25,.08]),rng.integers(38,142,6400)):
        pen.ellipse([x-r,y-r,x+r,y+r],fill=int(c))
    peel=np.asarray(spots.filter(ImageFilter.GaussianBlur(.65)),dtype=float)/255
    mottled=np.array(Image.fromarray(rng.integers(0,256,(23,35),dtype=np.uint8)).resize((n,n),Image.Resampling.BICUBIC),dtype=float)/255
    rind_materials={}
    for key in sorted(set(peel_hexes)):
        srgb=np.array(list(bytes.fromhex(key[1:])))/255
        linear=np.where(srgb<=.04045,srgb/12.92,((srgb+.055)/1.055)**2.4)
        rgb=linear*(.85+.26*mottled+.14*(peel-.6))[...,None]
        rind_materials[key]=mi.load_dict({'type':'bumpmap','scale':.00030,'texture':texture(peel),'bsdf':{'type':'roughplastic','distribution':'ggx','alpha':.28,'int_ior':1.43,'diffuse_reflectance':texture(np.clip(rgb,0,1))}})
    bark_colour=np.clip(.5+.22*np.sin(30*np.pi*u+4*np.sin(5*v))+.17*(small-.5),0,1)
    bark={'type':'roughplastic','alpha':.55,'diffuse_reflectance':texture(np.array([.155,.093,.048])*(.62+.6*bark_colour[...,None]))}
    petiole={'type':'diffuse','reflectance':{'type':'rgb','value':[.075,.155,.043]}}
    return {**rind_materials,**{k:mi.load_dict(m) for k,m in [('leaves',leaf),('wood',bark),('petiole',petiole)]}}


def grouped_mesh(parts,frame,mats):
    leaves={v['id']:v for v in frame['leaves']};fruits={v['id']:v for v in frame['fruits']};groups={k:[[],[],[]] for k in mats}
    for part in parts:
        vs=np.array(part['vertices']);ind=np.array(part['indices']).reshape(-1,3);pt=vs[ind];kind=part['kind']; key=part['material'] if kind=='fruits' else kind;tri=pt.shape[0]
        cross=np.cross(pt[:,1]-pt[:,0],pt[:,2]-pt[:,0]);cross/=np.maximum(np.linalg.norm(cross,axis=1,keepdims=True),1e-24)
        normals=np.repeat(cross[:,None,:],3,axis=1)
        if key=='leaves':
            leaf=leaves[part['id']]; a=np.array(leaf['major']);b=np.array(leaf['minor']);delta=pt-leaf['centre']
            texcoord=np.stack([.5+.5*(delta@a)/(a@a),.5+.5*(delta@b)/(b@b)],axis=2)
            # A small shading-normal variation suggests a midrib without changing any vertex or leaf area.
            normals=normals+.27*(2*texcoord[:,:,1:2]-1)*b/np.linalg.norm(b)+.08*(2*texcoord[:,:,0:1]-1)*a/np.linalg.norm(a)
            normals/=np.linalg.norm(normals,axis=2,keepdims=True)
        elif kind=='fruits' and key!='wood':
            f=fruits[part['id']];normals=(pt-np.array(f['centre']))/f['radius_m'];normals/=np.linalg.norm(normals,axis=2,keepdims=True)
            coord=.5+np.arctan2(normals[:,:,1],normals[:,:,0])/(2*np.pi);wrap=(np.ptp(coord,axis=1)>.5)[:,None]&(coord<.5);coord+=wrap
            texcoord=np.stack([coord,np.arccos(np.clip(normals[:,:,2],-1,1))/np.pi],axis=2)
        else:
            phi=np.arctan2(normals[:,:,1],normals[:,:,0]);texcoord=np.stack([.5+phi/(2*np.pi),pt[:,:,2]*5],axis=2)
        dest=groups[key];dest[0].append(pt.reshape(tri*3,3));dest[1].append(normals.reshape(tri*3,3));dest[2].append(texcoord.reshape(tri*3,2))
    products={}
    for k,(v,n,uv) in groups.items():
        if not v:continue
        v,n,uv=[np.vstack(a).astype(np.float32) for a in [v,n,uv]];props=mi.Properties();props['bsdf']=mats[k]
        mesh=mi.Mesh(k,len(v),len(v)//3,props,has_vertex_normals=True,has_vertex_texcoords=True);params=mi.traverse(mesh)
        params['vertex_positions']=v.ravel();params['faces']=np.arange(len(v),dtype=np.uint32);params['vertex_normals']=n.ravel();params['vertex_texcoords']=uv.ravel();params.update();products[k]=mesh
    return products


def render(frame,parts,profile,light,out,camera):
    spp=camera['samples_per_pixel'];seed=camera['seed']
    date=light['timestamp_kst'][:10]
    if frame.get('date', date) != date:
        raise ValueError('The saved canopy and daylight forcing refer to different dates.')
    if float(light['solar_elevation_deg']) <= 0:
        raise ValueError("Choose a daylight forcing hour for the daylight camera.")
    assert {p['id'] for p in parts if p['kind']=='leaves'} == {v['id'] for v in frame['leaves']}
    assert {p['id'] for p in parts if p['kind']=='fruits' and p['material']!='wood'} == {v['id'] for v in frame['fruits']}
    transforms=mi.ScalarTransform4f; mats=materials(p['peel_hex'] for p in frame['fruits']); meshes=grouped_mesh([p for p in parts if p['kind'] in ('leaves','wood','petiole','fruits')],frame,mats)
    reproductive=[p for p in parts if p['kind'] in ('buds','flowers','ovaries')]
    if reproductive:
        from ray_plates import mesh_objects
        meshes.update({'reproductive_'+k:v for k,v in mesh_objects(reproductive,profile).items()})
    vertices=np.vstack([p['vertices'] for p in parts])
    az,el=np.deg2rad([float(light['solar_azimuth_deg']),float(light['solar_elevation_deg'])]);sun=np.array([np.sin(az)*np.cos(el),np.cos(az)*np.cos(el),np.sin(el)])
    diffuse=float(light['diffuse_fraction']); level=3.0
    shared=dict(type='scene',integrator={'type':'path','max_depth':camera['path_depth'],'rr_depth':5},
        sky={'type':'constant','radiance':{'type':'rgb','value':(level*diffuse/np.pi*np.array([.965,1.,1.045])).tolist()}},
        sun={'type':'directional','direction':(-sun).tolist(),'irradiance':{'type':'rgb','value':(level*(1-diffuse)/np.sin(el)*np.array([1.05,1.,.90])).tolist()}},
        floor={'type':'rectangle','to_world':transforms.translate([0,0,float(vertices[:,2].min()-.001)])@transforms.scale(200),
               'bsdf':{'type':'diffuse','reflectance':{'type':'rgb','value':[.66,.65,.59]}}},**meshes)
    def make(view):
        pose=camera['views'][view]
        target=np.asarray(pose['target_m']);origin=np.asarray(pose['eye_m'])
        w,h=pose['pixels'];fov=pose['fov_y_deg']
        distance=float(np.linalg.norm(origin-target))
        sensor={'type':'thinlens','fov':fov,'fov_axis':'y','focus_distance':distance,'aperture_radius':pose['aperture_radius_m'],
                'to_world':transforms.look_at(origin=origin.tolist(),target=target.tolist(),up=[0,0,1]),
                'film':{'type':'hdrfilm','width':w,'height':h,'rfilter':{'type':'gaussian','stddev':.48}},'sampler':{'type':'stratified','sample_count':spp}}
        scene=mi.load_dict({**shared,'sensor':sensor});image=mi.render(scene,spp=spp,seed=seed)
        path=out/('camera_'+view+'.png');mi.util.write_bitmap(str(path),image,write_async=False)
        return {'file':path.name,'sha256':hashlib.sha256(path.read_bytes()).hexdigest(),'pixels':[w,h],'target_m':target.tolist(),'eye_m':origin.tolist(),'fov_y_deg':fov}
    views=[make('whole')]
    if frame['fruits']:views.append(make('fruit'))
    rec=dict(renderer='Mitsuba',version=mi.__version__,variant=mi.variant(),seed=seed,samples_per_pixel=spp,path_depth=camera['path_depth'],date=date,forcing=light,
             organs={'leaves':len(frame['leaves']),'fruits':len(frame['fruits']),'wood_segments':len(frame['wood'])},
             lighting='East/north/up sun vector from the crop forcing. Broadband RGB daylight is normalized to the recorded horizontal diffuse PAR fraction; intensity normalization, RGB materials, bump textures and neutral ground are display choices.',views=views)
    return rec
