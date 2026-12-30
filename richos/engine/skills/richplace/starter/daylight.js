// Metres, Y up. Bake only fixed objects. Keep the moving cast out of the field.
function placeDaylight(studio, {bounds, openings, staticRoot = studio.world, cell = .04, bounce = 1}) {
  if (!(cell > 0) || !Number.isFinite(cell) || bounds.isEmpty()) throw Error("Invalid daylight volume");
  const min = bounds.min.clone().addScalar(-cell*3);
  const span = bounds.getSize(new THREE.Vector3()).addScalar(cell*6);
  const step = Math.max(cell, ...span.toArray().map(d=>d/508), Math.cbrt(span.x*span.y*span.z/20000000));
  const dims = span.toArray().map(d=>Math.max(4,Math.ceil(d/step)));
  const [nx,ny,nz] = dims;
  const grid = new Uint8Array(nx*ny*nz);
  const box = new THREE.Box3();
  staticRoot.updateWorldMatrix(true,true);
  staticRoot.traverseVisible(o=>{
    if (!o.isMesh || o.isSkinnedMesh || o.isInstancedMesh || o.userData.dynamic ||
        !o.material.isMeshStandardMaterial || o.material.transparent) return;
    if (!o.geometry.boundingBox) o.geometry.computeBoundingBox();
    box.copy(o.geometry.boundingBox).applyMatrix4(o.matrixWorld);
    if (!box.intersectsBox(bounds)) return;
    const from = box.min.sub(min).divideScalar(step).toArray().map(v=>Math.max(0,Math.round(v)));
    const to = box.max.sub(min).divideScalar(step).toArray().map((v,i)=>Math.min(dims[i],Math.round(v)));
    if (to.some((v,i)=>v<=from[i])) return;
    for (let z=from[2];z<to[2];z++) for (let y=from[1];y<to[1];y++) {
      const offset = (z*ny+y)*nx;
      grid.fill(255,offset+from[0],offset+to[0]);
    }
  });
  const field = new THREE.Data3DTexture(grid,nx,ny,nz);
  Object.assign(field,{format:THREE.RedFormat,generateMipmaps:true,minFilter:THREE.LinearMipmapLinearFilter,
                       magFilter:THREE.LinearFilter,needsUpdate:true});
  const uniforms = {
    occupancy:{value:field}, fieldStart:{value:min}, spacing:{value:step},
    floorLevel:{value:bounds.min.y}, bounceScale:{value:bounce}
  };
  let light = "";
  for (const [i,{center,normal,area,intensity=1}] of openings.entries()) {
    if (!(area>0) || !normal.lengthSq()) throw Error("Give each opening an area and inward normal");
    uniforms["portal"+i] = {value:new THREE.Vector4(...center.toArray(),area*intensity)};
    uniforms["facing"+i] = {value:normal.clone().normalize()};
    light += "skyLight+=windowLight(pDay,nDay,portal"+i+",facing"+i+");\n";
  }
  const declarations = openings.map((_,i)=>'uniform vec4 portal'+i+';uniform vec3 facing'+i+';').join('\n');
  const lib = declarations + `
    uniform highp sampler3D occupancy;
    uniform vec3 fieldStart;
    uniform float spacing,floorLevel,bounceScale;
    float density(vec3 p,float mip){
      vec3 uv=(p-fieldStart)/(spacing*vec3(textureSize(occupancy,0)));
      if(any(lessThan(uv,vec3(0.)))||any(greaterThan(uv,vec3(1.))))return 0.;
      return textureLod(occupancy,uv,mip).r;
    }
    float visibility(vec3 p,vec3 n){
      vec3 o=p+n*spacing*1.38;
      float v=0.;
      for(int j=0;j<5;j++){
        float r=spacing*1.3*exp2(float(j));
        vec3 q=o+n*r*.82;
        vec3 a=vec3(r*1.16,0.,0.);
        vec3 b=a.yxz;
        vec3 c=a.yzx;
        a-=n*dot(a,n); b-=n*dot(b,n); c-=n*dot(c,n);
        float m=float(j)+.48;
        float hit=density(q+a,m)+density(q-a,m)+density(q+b,m)+density(q-b,m)+density(q+c,m)+density(q-c,m);
        v+=hit*(.176-.012*float(j));
      }
      return .12+.88*exp(-1.41*v);
    }
    float hash21(vec2 p){
      vec3 a=fract(vec3(p.xyx)*vec3(.1031,.1030,.0973));
      a+=dot(a,a.yzx+33.33);return fract((a.x+a.y)*a.z);
    }
    float perlin(vec2 p){
      vec2 i=floor(p),f=fract(p);f=f*f*(3.-2.*f);
      return mix(mix(hash21(i),hash21(i+vec2(1.,0.)),f.x),
      mix(hash21(i+vec2(0.,1.)),hash21(i+1.),f.x),f.y);
    }

    float windowLight(vec3 p,vec3 n,vec4 opening,vec3 inward){
      vec3 delta=opening.xyz-p;
      float distance2=max(.001,dot(delta,delta));
      vec3 ray=delta*inversesqrt(distance2);
      float area=opening.w;
      float light=area/(distance2*.56+area+.001);
      return light*max(0.,-dot(inward,ray))*(.32+max(dot(n,ray),0.));
    }
  `;
  const fragment = `
    vec3 pDay=cameraPosition-(vec4(vViewPosition,0.)*viewMatrix).xyz;
    vec3 nDay=normalize((vec4(normal,0.)*viewMatrix).xyz);
    float vis=visibility(pDay,nDay);
    float skyLight=0.;
    ${light}
    vec3 sky=vec3(.86,.97,1.12)*(.11+skyLight);
    float height=max(0.,pDay.y-floorLevel);
    vec3 warm=vec3(1.,.86,.71)*(.16+.23*skyLight)*(.68-.44*nDay.y)/(1.+.13*height);
    float tooth=1.+.04*(perlin((pDay.xz+pDay.y)*105.)-.5);
    reflectedLight.indirectDiffuse=(reflectedLight.indirectDiffuse+diffuseColor.rgb*(sky+warm)*bounceScale)*vis*tooth;
    reflectedLight.directDiffuse*=mix(vis,sqrt(vis),.4)*tooth;
    reflectedLight.indirectSpecular*=max(.24,vis);
    reflectedLight.directSpecular*=sqrt(vis);
  `;
  const installed = new Map();
  studio.world.traverse(o=>{
    for (const m of [].concat(o.material || [])) {
      if (!m.isMeshStandardMaterial || installed.has(m)) continue;
      const old = m.onBeforeCompile, key = m.customProgramCacheKey;
      const previous = m.customProgramCacheKey();
      installed.set(m,()=>{m.onBeforeCompile=old; m.customProgramCacheKey=key; m.needsUpdate=true;});
      m.customProgramCacheKey=()=>previous+"-daylight-"+openings.length;
      m.onBeforeCompile=function(shader, renderer){
        old.call(this,shader,renderer);
        Object.assign(shader.uniforms,uniforms);
        const marker="#include <lights_fragment_end>";
        shader.fragmentShader=lib+shader.fragmentShader.replace(marker,marker+"\n"+fragment);
      };
      m.needsUpdate=true;
    }
  });
  return {field,dispose(){for (const restore of installed.values()) restore(); field.dispose();}};
}
