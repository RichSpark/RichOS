// Finish measured furniture without changing its placement or envelope.
function placeInteriors(studio, maps=new Map()) {
  const T=THREE, world=studio.world;
  const timber=new T.MeshStandardMaterial({color:0xb18d72,roughness:.4,map:maps.get("wood")||null});
  const steel=new T.MeshStandardMaterial({color:0x66594c,metalness:.64,roughness:.32});
  const ceramic=new T.MeshStandardMaterial({color:0xe9e3d8,roughness:.31});
  function put(parent,geo,mat,x,y,z) {
    const mesh=new T.Mesh(geo,mat);
    mesh.position.set(x,y,z);
    mesh.castShadow=mesh.receiveShadow=true;
    parent.add(mesh);
    return mesh;
  }
  function lathe(parent,material,profile,x=0,y=0,z=0) {
    return put(parent,new T.LatheGeometry(profile.map(p=>new T.Vector2(...p)),64),material,x,y,z);
  }
  function piping(parent,points,radius,mat,closed=false) {
    const path=new T.CatmullRomCurve3(points.map(p=>new T.Vector3(...p)),closed);
    return put(parent,new T.TubeGeometry(path,Math.max(points.length*3,24),radius,8,closed),mat,0,0,0);
  }
  function contact(parent,x,y,z,width,depth,weight=.55) {
    const canvas=new OffscreenCanvas(128,128), ctx=canvas.getContext("2d");
    const gradient=ctx.createRadialGradient(64,64,1,64,64,64);
    for(const [pos,a] of [[0,1],[.28,.63],[.6,.20],[1,0]]) gradient.addColorStop(pos,"rgba(40,23,15,"+a+")");
    ctx.fillStyle=gradient;
    ctx.fillRect(0,0,128,128);
    const mat=new T.MeshBasicMaterial({map:new T.CanvasTexture(canvas),transparent:true,opacity:weight,depthWrite:false});
    const mesh=put(parent,new T.PlaneGeometry(width,depth),mat,x,y+.0006,z);
    mesh.rotation.x=-Math.PI/2;
    mesh.castShadow=mesh.receiveShadow=false;
    return mesh;
  }
  function cup(parent,x,y,z,yaw=0) {
    const root=studio.place(new T.Group(),[x,y,z],yaw,parent);
    lathe(root,ceramic,[[0,0],[.031,0],[.035,.005],[.041,.074],[.04,.078],[.038,.078],[.037,.074],[.031,.009],[0,.009]]);
    piping(root,[[.035,.063,0],[.058,.064,0],[.067,.047,0],[.058,.028,0],[.036,.019,0]],.0047,ceramic);
    put(root,new T.CircleGeometry(.037,64),studio.finish(0x331d12,.1),0,.071,0).rotation.x=-Math.PI/2;
    contact(root,0,0,0,.18,.18);
    return root;
  }
  function table(diameter,height,center,material=timber) {
    const root=studio.place(new T.Group(),center);
    const r=diameter/2, t=Math.min(.034,height/12,r*.18);
    lathe(root,material,[[0,0],[r*.5,0],[r*.5,.009],[r*.47,.016],[r*.21,.035],[r*.14,.08],
        [r*.114,height-t-.065],[r*.16,height-t-.03],[r*.43,height-t],[0,height-t]]);
    lathe(root,material,[[0,height-t],[r-.014,height-t],[r-.002,height-t*.6],[r,height-.006],
        [r-.001,height-.002],[r-.005,height],[r-.008,height]]);
    put(root,new T.CircleGeometry(r-.0079,96),material,0,height,0).rotation.x=-Math.PI/2;
    contact(root,0,0,0,diameter*1.32,diameter*1.32,.4);
    return root;
  }
  function finish(spec) {
    const root=placeFurniture(spec,maps,T);
    const [w,h,d]=spec.size;
    const upholstery=maps.get("cloth");
    root.traverse(m=>{
      if (!m.isMesh || !m.material.isMeshStandardMaterial) return;
      const mat=m.material;
      if (upholstery && mat.map===upholstery) {
        mat.roughness=.94;
        mat.bumpScale=.0007;
      }
      if (m.geometry.type==="BoxGeometry" && mat.map===maps.get("wood") && mat.map) mat.roughness=.5;
    });
    if (spec.shape==="chair" || spec.shape==="desk") {
      const y=h*(spec.shape==="desk"?.9:.43)-h/2;
      for (const side of [-1,1]) {
        piping(root,[[side*w*.41,y,-d*.39],[side*w*.41,y-.028,0],[side*w*.41,y,d*.39]],.009,steel);
      }
    }
    if (spec.shape==="sofa" || spec.shape==="armchair") {
      const count=spec.shape==="sofa"?2:1;
      const span=w*(count===2?.86:.79)/count;
      const thread=studio.finish(spec.color,.91);
      thread.color.multiplyScalar(.83);
      for (let i=0;i<count;i++) {
        const x=(i-(count-1)/2)*span;
        const rim=Array.from({length:64},(_,j)=>{
          const a=j*Math.PI/32;
          const corner=q=>Math.sign(q)*Math.pow(Math.abs(q),.18);
          return [x+span*.488*corner(Math.sin(a)),-h*.052,d*(.095+.397*corner(Math.cos(a)))];
        });
        piping(root,rim,.002,thread,true);
      }
    }
    if (spec.shape==="reading-lamp") {
      const bulb=new T.PointLight(0xffdfae,spec.power??0,2.6,2);
      bulb.position.set(0,h*.28,d*.32);
      root.add(bulb);
    }
    return studio.place(root,spec.position,T.MathUtils.degToRad(spec.rotation?.[1]??0));
  }
  // Capture the room from the glass centre before showing the panes themselves.
  function glazing(panes,resolution=128) {
    const target=new T.WebGLCubeRenderTarget(resolution,{generateMipmaps:true,minFilter:T.LinearMipmapLinearFilter});
    const probe=new T.CubeCamera(.035,300,target);
    const mat=new T.MeshPhysicalMaterial({color:0xe4f8ff,transparent:true,opacity:.12,depthWrite:false,
      roughness:.05,metalness:.6,envMap:target.texture,envMapIntensity:1.4,side:T.DoubleSide});
    const group=new T.Group();
    world.add(group);
    for (const {size,position,rotation} of panes) {
      const vertical=size[0]<size[2];
      const pane=put(group,new T.PlaneGeometry(Math.max(size[0],size[2]),size[1]),mat,...position);
      pane.rotation.y=T.MathUtils.degToRad(rotation?.[1]??0)+(vertical?Math.PI/2:0);
      pane.castShadow=false;
    }
    function capture(position) {
      group.visible=false;
      try { probe.position.copy(position); probe.update(studio.renderer,world); }
      finally { group.visible=true; }
    }
    return {group,capture,target};
  }
  return {lathe,piping,contact,cup,table,finish,glazing,timber,steel,ceramic};
}
