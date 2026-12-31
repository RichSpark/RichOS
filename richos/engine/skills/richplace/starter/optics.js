// Depth-aware contact shading, focus and highlight roll-off. Input focus is a
// world point or positive view-space distance. Animate the subject, not a timer.
function placeLens(studio, {samples=1, shutter=.45, aperture=4, exposure=1, sun, softness=.02}={}) {
  const T=THREE, {renderer, camera, world}=studio;
  const {width:w,height:h}=renderer.domElement;
  if (!Number.isInteger(samples)||samples<1) throw Error("Choose a positive number of samples");
  const hdr = renderer.extensions.has("EXT_color_buffer_float");
  const target = new T.WebGLRenderTarget(w, h, {
    type: hdr ? T.HalfFloatType : T.UnsignedByteType,
    samples: hdr ? Math.min(4,renderer.capabilities.maxSamples) : 0,
    depthTexture: new T.DepthTexture(w, h),
  });
  const lit = new T.WebGLRenderTarget(w, h, { type: hdr ? T.HalfFloatType : T.UnsignedByteType, depthBuffer: false });
  const uniforms = {
    image: { value: target.texture },
    zTex: { value: target.depthTexture },
    planes: { value: new T.Vector2() },
    res: { value: new T.Vector2(w, h) },
    fov: { value: 1 },
    focus: { value: 1 },
    strength: { value: 1 },
    gain: { value: exposure },
  };
  const vertexShader = 'varying vec2 st;void main(){st=uv;gl_Position=vec4(position.xy,0.,1.);}';
  const common = `
 varying vec2 st;
 uniform sampler2D image,zTex;
 uniform vec2 planes,res;
 uniform float fov,focus,strength,gain;
 float depth(vec2 p){float t=texture2D(zTex,p).r;return planes.x*planes.y/(planes.y+t*(planes.x-planes.y));}
 vec3 pos(vec2 uv){return vec3((uv-.5)*res/res.y*fov,-1.)*depth(uv);}
 float noise(vec2 v){return fract(52.982*fract(dot(v,vec2(.06711056,.00583715))));}
 `;
  const occlusion = new T.ShaderMaterial({
    uniforms,
    vertexShader,
    fragmentShader:
      common +
      `
 void main(){
 vec3 p=pos(st);
 vec2 px=1./res;
 vec3 x1=pos(st+vec2(px.x,0))-p,x0=p-pos(st-vec2(px.x,0));
 vec3 y1=pos(st+vec2(0,px.y))-p,y0=p-pos(st-vec2(0,px.y));
 vec3 n=normalize(cross(abs(x1.z)<abs(x0.z)?x1:x0,abs(y1.z)<abs(y0.z)?y1:y0));
 float occ=0.;
 float angle=noise(gl_FragCoord.xy)*6.283;
 float radius=clamp(-.62/p.z,.04,.125);
 for(int i=0;i<30;i++){
 float a=angle+float(i)*2.39996;
 float k=(float(i)+1.)/30.;
 vec2 s=st+vec2(cos(a),sin(a))*radius*(k*k+.008)*res.y/res;
 vec3 d=pos(s)-p; float dist=max(.0001,length(d));
 float hit=max(0.,dot(n,d)/dist-.08);
 occ+=hit*(1.-smoothstep(.04,.46,dist));
 }
 vec3 v=texture2D(image,st).rgb;
 v*=exp(-min(occ*.104,1.5));
 gl_FragColor=vec4(v,1.);
 }`,
  });
  const finish = new T.ShaderMaterial({
    uniforms: { ...uniforms, image: { value: lit.texture } },
    vertexShader,
    fragmentShader:
      common +
      `
 void main(){
 float z=depth(st);
 float coc=min(1.,abs(z-focus)/max(z,.1))*strength;
 vec3 sum=texture2D(image,st).rgb*2.;
 float weight=2.;
 for(int i=0;i<16;i++){
 float a=float(i)*2.39996;
 vec2 uv=st+vec2(cos(a),sin(a))*max(.58,coc)*sqrt((float(i)+.5)/16.)/res;
 float r=1.-.93*smoothstep(.08,.34,abs(depth(uv)-z)/z);
 sum+=texture2D(image,uv).rgb*r;weight+=r;
 }
 vec3 col=gain*sum/weight;
 vec2 q=(st-.5)*vec2(1.1,1.);
 col*=1.19-.56*dot(q,q);
 // Soft shoulder for bright surfaces.
 col=col*(1.19+col*.04)/(1.+col*.44);
 vec3 high=max(col-.775,vec3(0.));
 col=min(col,vec3(.775))+.275*(1.-exp(-high/.275));
 col=pow(max(col,vec3(0.)),vec3(1.125,1.107,1.09));
 gl_FragColor=vec4(col,1.);
 #include <colorspace_fragment>
 gl_FragColor.rgb+=(noise(gl_FragCoord.xy)-.5)*.015;
 }`,
  });
  const screen = new T.Mesh(new T.PlaneGeometry(2, 2), occlusion),
    ortho = new T.OrthographicCamera(-1, 1, 1, -1, 0, 1);
  screen.frustumCulled = false;
  const mix = new OffscreenCanvas(w,h);
  const ctx = mix.getContext("2d");
  const origin = sun?.position.clone();
  const spread = sun ? softness*origin.distanceTo(sun.target.position) : 0;
  const forward = sun && origin.clone().sub(sun.target.position).normalize();
  const tangent = sun && new T.Vector3().crossVectors(forward,Math.abs(forward.y)<.95?
    new T.Vector3(0,1,0):new T.Vector3(1,0,0)).normalize();
  const bitangent = sun && new T.Vector3().crossVectors(forward,tangent);
  function capture(index, pose, {cut=false}={}) {
    for (let i=0;i<samples;i++) {
      const u=(i+.5)/samples, angle=2.399963*i;
      const shot=pose(index+(cut?0:(u-.5)*shutter));
      camera.position.copy(shot.eye);
      camera.lookAt(shot.target);
      camera.fov=shot.fov;
      camera.updateProjectionMatrix();
      if (samples>1) {
        camera.projectionMatrix.elements[8]+=2*(u-.5)/w;
        camera.projectionMatrix.elements[9]+=2*((i*.618034+.5)%1-.5)/h;
        camera.projectionMatrixInverse.copy(camera.projectionMatrix).invert();
      }
      camera.updateMatrixWorld();
      if (sun && samples>1) {
        sun.position.copy(origin).addScaledVector(tangent,spread*Math.sqrt(u)*Math.cos(angle))
           .addScaledVector(bitangent,spread*Math.sqrt(u)*Math.sin(angle));
      }
      const focus = shot.focus ?? shot.target;
      uniforms.planes.value.set(camera.near,camera.far);
      uniforms.fov.value=2*Math.tan(camera.fov*Math.PI/360);
      uniforms.focus.value=typeof focus==="number"?focus:-focus.clone().applyMatrix4(camera.matrixWorldInverse).z;
      uniforms.strength.value=(shot.aperture ?? aperture)*h/1080;
      renderer.setRenderTarget(target);
      renderer.render(world,camera);
      renderer.setRenderTarget(lit);
      screen.material=occlusion;
      renderer.render(screen,ortho);
      renderer.setRenderTarget(null);
      screen.material=finish;
      renderer.render(screen,ortho);
      if (samples>1) {
        ctx.globalAlpha=1/(i+1);
        ctx.drawImage(renderer.domElement,0,0);
      }
    }
    if (sun) sun.position.copy(origin);
    return samples===1?renderer.domElement:mix;
  }
  return {capture,hdr,dispose(){
    target.dispose();lit.dispose();screen.geometry.dispose();occlusion.dispose();finish.dispose();
  }};
}
