// Build an adult performer in metres, facing +Z. Parse the shared CC0
// geometry once even when several performers appear together.
function placeCast(files, folder="human") {
  const V=THREE.Vector3, Q=THREE.Quaternion;
  function text(file) {
    const key=folder+"/"+file;
    if(!files[key]) throw Error("Include "+key+" from stock in assets");
    return new TextDecoder().decode(bytes(files[key]));
  }
  const spec=JSON.parse(text("default.mhskel"));
  const weights=JSON.parse(text("default_weights.mhw")).weights;
  const vertices=[], faces=[], targets=new Map();
  let body=false;
  for(const row of text("base.obj").split("\n")) {
    const [type,...args]=row.trim().split(/\s+/);
    if(type==="v") vertices.push(new V(...args.map(Number)));
    if(type==="g") body=args[0]==="body";
    if(body && type==="f") faces.push(args.map(s=>parseInt(s,10)-1));
  }
  const used=[...new Set(faces.flat())];
  function shape(points,name,weight) {
    if(!weight) return;
    if(!targets.has(name)) {
      const rows=text(name+".target").split("\n").filter(s=>/^\d/.test(s));
      targets.set(name,rows.map(row=>row.trim().split(/\s+/).map(Number)));
    }
    for(const [i,x,y,z] of targets.get(name)) {
      const p=points[i];
      p.x+=x*weight; p.y+=y*weight; p.z+=z*weight;
    }
  }
  return function actor({height=1.72, blend=.5, build=0, muscle=0, proportions=0,
                         tones={}, ease=.018, hairLength=.018}={}) {
    if(!(height>0 && blend>=0 && blend<=1 && Math.abs(build)<=1 && Math.abs(muscle)<=1 &&
         ease>=0 && hairLength>=0)) throw Error("Check actor measurements");
    const points=vertices.map(v=>v.clone());
    for(const [name,mix] of [["male",blend],["female",1-blend]]) {
      const form=name+"-young";
      for(const basis of ["african","asian","caucasian"]) shape(points,basis+"-"+form,mix/3);
      const base="universal-"+form+"-";
      const t=Math.max(1,Math.abs(build)+Math.abs(muscle));
      shape(points,base+"averagemuscle-averageweight",mix*(1-(Math.abs(build)+Math.abs(muscle))/t));
      shape(points,base+"averagemuscle-"+(build>0?"max":"min")+"weight",mix*Math.abs(build)/t);
      shape(points,base+(muscle>0?"max":"min")+"muscle-averageweight",mix*Math.abs(muscle)/t);
      shape(points,form+"-averagemuscle-averageweight-idealproportions",mix*proportions);
    }
    const box=new THREE.Box3().setFromPoints(used.map(i=>points[i]));
    for(const p of points) {
      p.y-=box.min.y;
      p.multiplyScalar(height/(box.max.y-box.min.y));
    }
    function joint(key) {
      const ids=spec.joints[key];
      return ids.reduce((v,i)=>v.add(points[i]),new V()).divideScalar(ids.length);
    }
    const root=new THREE.Group(), bones={}, rest={}, ids={}, list=[];
    function attach(name) {
      if(bones[name]) return bones[name];
      const b=spec.bones[name], parent=b.parent?attach(b.parent):root;
      const node=new THREE.Bone();
      node.name=name;
      parent.add(node);
      rest[name]=joint(b.head);
      node.position.copy(rest[name]);
      if(b.parent) node.position.sub(rest[b.parent]);
      ids[name]=list.length;
      list.push(node);
      return bones[name]=node;
    }
    Object.keys(spec.bones).forEach(attach);
    const influence=points.map(()=>[]);
    for(const [name,rows] of Object.entries(weights)) {
      if(!bones[name]) continue;
      for(const [i,w] of rows) if(w>0) influence[i].push([ids[name],w]);
    }
    for(const i of used) {
      const a=influence[i].sort((a,b)=>b[1]-a[1]).slice(0,4);
      const total=a.reduce((s,v)=>s+v[1],0);
      if(!total) throw Error("Missing skin weights for vertex "+i);
      for(const pair of a) pair[1]/=total;
      while(a.length<4) a.push([0,0]);
      influence[i]=a;
    }
    root.updateMatrixWorld(true);
    const skeleton=new THREE.Skeleton(list);
    // Keep garment seams welded under deformation. Smooth the full fabric
    // surface, then split only at material boundaries for the path tracer.
    const neighbors=points.map(()=>new Set()), normals=points.map(()=>new V());
    for(const face of faces) {
      const [a,b,c]=face.map(i=>points[i]);
      const n=new V().subVectors(b,a).cross(new V().subVectors(c,a));
      face.forEach((id,j)=>{
        normals[id].add(n);
        neighbors[id].add(face[(j+1)%face.length]).add(face[(j+face.length-1)%face.length]);
      });
    }
    const cut=[], surface=points.map(p=>p.clone());
    for(const i of used) {
      const p=points[i], kind=list[influence[i][0][0]].name, y=p.y;
      let zone="top";
      if(y>rest.neck02.y || /^(finger|wrist|metacarpal)/.test(kind)) zone="skin";
      else if(y<rest["foot.L"].y+.025) zone="shoe";
      else if(y<rest.root.y+.065 && !kind.includes("arm")) zone="trousers";
      if(y>rest["eye.L"].y+.048+Math.min(0,(p.z-rest["eye.L"].z)*.85) &&
          y>rest.head.y && hairLength>0) zone="hair";
      cut[i]=zone;
      const lift={hair:hairLength,skin:0,top:ease,trousers:ease*.8,shoe:.014}[zone];
      const ripple=zone==="skin"?0:Math.sin(93*y+16*p.x+7*p.z)*.0017;
      surface[i].addScaledVector(normals[i].normalize(),lift+ripple);
    }
    for(let pass=0;pass<6;pass++) {
      const next=[];
      for(const i of used) {
        if(cut[i]==="skin") continue;
        const p=new V();
        for(const j of neighbors[i]) p.add(surface[j]);
        next[i]=surface[i].clone().lerp(p.divideScalar(neighbors[i].size),.42);
      }
      next.forEach((p,i)=>surface[i]=p);
    }
    const palette={skin:0xb87855,top:0x5d807c,trousers:0x394358,shoe:0x392820,hair:0x382624,...tones};
    const sections={skin:[],top:[],trousers:[],shoe:[],hair:[]};
    // Split triangles where they cross a hem. Shared edge vertices get
    // identical skin weights on both sides, so the seam stays closed in motion.
    const seams=new Map();
    function seam(i,j,t) {
      const key=Math.min(i,j)+":"+Math.max(i,j);
      if(seams.has(key)) return seams.get(key);
      const id=surface.length;
      seams.set(key,id);
      surface.push(surface[i].clone().lerp(surface[j],t));
      points.push(points[i].clone().lerp(points[j],t));
      const w=new Map();
      for(const [k,s] of [[i,1-t],[j,t]]) {
        for(const [bone,weight] of influence[k]) w.set(bone,(w.get(bone)||0)+weight*s);
      }
      const row=[...w].sort((a,b)=>b[1]-a[1]).slice(0,4);
      const total=row.reduce((s,a)=>s+a[1],0);
      while(row.length<4) row.push([0,0]);
      influence.push(row.map(([b,s])=>[b,s/total]));
      return id;
    }
    function emit(zone,polygon) {
      for(let n=2;n<polygon.length;n++) sections[zone].push(polygon[0],polygon[n-1],polygon[n]);
    }
    for(const face of faces) {
      const zones=new Set(face.map(i=>cut[i]));
      if(zones.size===1) {emit(cut[face[0]],face);continue;}
      let low,high,level;
      if(zones.has("shoe")) [low,high,level]=["shoe","trousers",rest["foot.L"].y+.025];
      else if(zones.has("trousers")) [low,high,level]=["trousers","top",rest.root.y+.065];
      else if(zones.has("top") && face.every(i=>points[i].y>rest.neck01.y-.1))
        [low,high,level]=["top","skin",rest.neck02.y];
      else {emit(zones.has("hair")?"hair":"top",face);continue;}
      const a=[],b=[];
      for(let n=0;n<face.length;n++) {
        const i=face[n],j=face[(n+1)%face.length];
        const u=points[i].y-level,v=points[j].y-level;
        if(u<=0) a.push(i);
        if(u>=0) b.push(i);
        if(u*v<0) {
          const k=seam(i,j,u/(u-v));
          a.push(k); b.push(k);
        }
      }
      emit(low,a); emit(high,b);
    }
    const parts={};
    for(const [zone,indices] of Object.entries(sections)) {
      if(!indices.length) continue;
      const keys=[...new Set(indices)], index=new Map(keys.map((v,i)=>[v,i]));
      const g=new THREE.BufferGeometry();
      g.setIndex(indices.map(i=>index.get(i)));
      const values=(fn)=>keys.flatMap(fn);
      g.setAttribute("position",new THREE.Float32BufferAttribute(values(i=>surface[i].toArray()),3));
      g.setAttribute("uv",new THREE.Float32BufferAttribute(values(i=>[points[i].x,points[i].y]),2));
      g.setAttribute("skinIndex",new THREE.Uint16BufferAttribute(values(i=>influence[i].map(a=>a[0])),4));
      g.setAttribute("skinWeight",new THREE.Float32BufferAttribute(values(i=>influence[i].map(a=>a[1])),4));
      g.computeVertexNormals();
      const m=new THREE.MeshStandardMaterial({color:palette[zone],roughness:zone==="skin"?.53:.78});
      m.userData.look={kind:{skin:"skin",hair:"hair",top:"knit",trousers:"weave",shoe:"paint"}[zone]};
      const mesh=new THREE.SkinnedMesh(g,m);
      mesh.name=zone;
      mesh.castShadow=mesh.receiveShadow=true;
      mesh.frustumCulled=false;
      root.add(mesh);
      mesh.bind(skeleton,new THREE.Matrix4());
      parts[zone]=mesh;
    }
    function bead(parent,center,radii,color) {
      const mesh=new THREE.Mesh(new THREE.SphereGeometry(1,18,12),
        new THREE.MeshStandardMaterial({color,roughness:.32}));
      mesh.scale.set(...radii);
      mesh.position.set(...center);
      parent.add(mesh);
      return mesh;
    }
    const unit=height/1.72;
    for(const side of ["L","R"]) {
      const eye=bones["eye."+side];
      eye.scale.setScalar(unit);
      bead(eye,[0,0,0],[.012,.012,.012],0xdad2ca);
      bead(eye,[0,0,.011],[.006,.006,.0015],tones.iris??0x47301f);
      bead(eye,[0,0,.012],[.0025,.0025,.0009],0x151212);
    }
    const here=node=>node.getWorldPosition(new V());
    function aim(node,end,point) {
      const origin=here(node), dir=here(end).sub(origin).normalize();
      const turn=new Q().setFromUnitVectors(dir,point.clone().sub(origin).normalize());
      const world=node.getWorldQuaternion(new Q()).premultiply(turn);
      node.quaternion.copy(node.parent.getWorldQuaternion(new Q()).invert().multiply(world));
    }
    // Analytic two-link IK. The pole selects the bend plane. Report residual
    // distance for unreachable targets instead of stretching the skeleton.
    function reach(limb,side,target,pole,orientation) {
      if(!["arm","leg"].includes(limb) || !["L","R"].includes(side)) throw Error("Check limb and side");
      const a=bones["upper"+limb+"01."+side], b=bones["lower"+limb+"01."+side];
      const end=bones[(limb==="arm"?"wrist.":"foot.")+side];
      const start=here(a), first=here(b).distanceTo(start), second=here(end).distanceTo(here(b));
      const axis=target.clone().sub(start);
      if(axis.lengthSq()<1e-12) throw Error("Target coincides with limb origin");
      const length=THREE.MathUtils.clamp(axis.length(),Math.abs(first-second)+1e-6,first+second-1e-6);
      axis.normalize();
      const across=pole.clone().sub(start);
      across.addScaledVector(axis,-across.dot(axis));
      if(across.lengthSq()<1e-12) throw Error("Choose a pole off the limb axis");
      const along=(first*first-second*second+length*length)/(2*length);
      const mid=start.clone().addScaledVector(axis,along)
        .addScaledVector(across.normalize(),Math.sqrt(Math.max(0,first*first-along*along)));
      aim(a,b,mid);
      aim(b,end,start.clone().addScaledVector(axis,length));
      if(orientation) end.quaternion.copy(end.parent.getWorldQuaternion(new Q()).invert().multiply(orientation));
      return here(end).distanceTo(target);
    }
    function reset() {
      for(const node of list) node.quaternion.identity();
      bones.root.position.copy(rest.root);
    }
    return {root,bones,parts,rest,reset,reach,point:name=>here(bones[name])};
  };
}
