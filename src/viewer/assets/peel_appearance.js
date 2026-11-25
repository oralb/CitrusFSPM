/* Empirical CCI and illustrative display colour. Never modifies growth or optics. */
(function(root){'use strict';
 function finite(x){return typeof x==='number'&&Number.isFinite(x);}
 function interpolate(points,key,value,outkey){
  if(value<=points[0][key])return points[0][outkey];
  if(value>=points.at(-1)[key])return points.at(-1)[outkey];
  const hi=points.findIndex(p=>p[key]>=value),a=points[hi-1],b=points[hi],f=(value-a[key])/(b[key]-a[key]);
  if(b[key]===value)return b[outkey];
  return Array.isArray(a[outkey])?a[outkey].map((v,i)=>v+(b[outkey][i]-v)*f):a[outkey]+(b[outkey]-a[outkey])*f;
 }
 function validate(profile){
  if(!profile||!Array.isArray(profile.points)||profile.points.length<2||!Array.isArray(profile.palette)||profile.palette.length<2)throw Error('Explicit colour curve and palette required');
  for(const [rows,key] of [[profile.points,'dafb'],[profile.palette,'cci']])for(let i=0;i<rows.length;i++){
   if(!finite(rows[i][key])||(i&&rows[i][key]<=rows[i-1][key]))throw Error('Finite strictly ordered colour coordinates required');
  }
  if(profile.points.some(p=>p.dafb<0||!finite(p.cci)))throw Error('Invalid DAFB or CCI');
  if(profile.palette.some(p=>!Array.isArray(p.rgb)||p.rgb.length!==3||p.rgb.some(v=>!Number.isInteger(v)||v<0||v>255)))throw Error('Invalid display RGB');
  if(profile.source?.reference_stage!=='full_bloom'||typeof profile.source.id!=='string'||!profile.source.id.trim()||typeof profile.display?.palette_description!=='string'||!profile.display.palette_description.trim())throw Error('Full-bloom origin and display palette provenance required');
  return profile;
 }
 function atDAFB(profile,dafb){
  if(dafb===null||dafb===undefined)return {status:'unknown_full_bloom',dafb:null,cci:null,rgb:null};
  if(!finite(dafb)||dafb<0)throw Error('DAFB must be finite and nonnegative');
  const first=profile.points[0].dafb,last=profile.points.at(-1).dafb;
  const status=dafb<first?'before_source_range':dafb>last?'after_source_range':'within_source_range';
  const cci=interpolate(profile.points,'dafb',dafb,'cci');
  return {status,dafb,cci,rgb:interpolate(profile.palette,'cci',cci,'rgb').map(Math.round)};
 }
 function atElapsed(profile,elapsed_h,full_bloom_elapsed_h){
  if(!finite(elapsed_h)||elapsed_h<0)throw Error('Finite nonnegative elapsed time required');
  if(full_bloom_elapsed_h===null||full_bloom_elapsed_h===undefined)return atDAFB(profile,null);
  if(!finite(full_bloom_elapsed_h))throw Error('Finite full-bloom time required');
  if(elapsed_h<full_bloom_elapsed_h)return {status:'not_yet_bloomed',dafb:null,cci:null,rgb:null};
  return atDAFB(profile,(elapsed_h-full_bloom_elapsed_h)/24);
 }
 const api={validate,atDAFB,atElapsed};
 if(typeof module!=='undefined'&&module.exports)module.exports=api;else root.CitrusAppearance=api;
})(globalThis);
