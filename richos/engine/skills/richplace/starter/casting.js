// Sample a licensed or generated reference in its own landmark coordinates.
// Keep photo coordinates independent of render resolution and atlas packing.
function placePortrait(sheet,width=sheet.width,height=sheet.height,edge) {
  const canvas=new OffscreenCanvas(sheet.width,sheet.height);
  const ctx=canvas.getContext("2d",{willReadFrequently:true});
  ctx.drawImage(sheet,0,0);
  const d=ctx.getImageData(0,0,canvas.width,canvas.height).data;
  return (x,y,center=x)=>{
    const row=Math.min(canvas.height-1,Math.max(0,Math.floor(y*canvas.height/height)));
    for(let n=0;n<45;n++) {
      const col=Math.min(canvas.width-1,Math.max(0,Math.floor(x*canvas.width/width)));
      const i=4*(row*canvas.width+col);
      if (d[i+3]>160) return new THREE.Color(d[i]/255,d[i+1]/255,d[i+2]/255).convertSRGBToLinear();
      x+=(center-x)*.13;
    }
    if (edge !== undefined) return new THREE.Color(edge);
    throw Error("Projection outside the cutout. Check the silhouette and landmarks.");
  };
}

// Trace closed sections in an orthographic reference. Each row gives the
// station, lateral centre, low and high contour and transverse half width.
// Supply point() to register the reference in local metres at the joint.
function placeLoft({rows,parent,point,paint,uv,vertical=true,sides=72,spacing=1,shape,material}) {
  if (rows.length<2 || rows.some((r,i)=>r.length!==5 || r[4]<0 || (i && r[0]<=rows[i-1][0])) ||
      !Number.isInteger(sides) || sides<3 || !(spacing>0)) throw Error("Check section order, radii and sampling");
  if(!paint && !(uv && material?.map)) throw Error("Supply surface colours or UVs with a texture");
  const ps=[],cs=[],ix=[],coords=[];
  const count=Math.ceil((rows.at(-1)[0]-rows[0][0])/spacing);
  // Cubic interpolation suppresses facets between measured cross sections.
  function section(i,t) {
    const a=rows[i-1],b=rows[i],l=rows[Math.max(0,i-2)],r=rows[Math.min(rows.length-1,i+1)];
    const span=b[0]-a[0],u=(t-a[0])/span;
    return a.map((v,j)=>{
      const change=b[j]-v;
      const start=(b[j]-l[j])*span/(b[0]-l[0]),end=(r[j]-v)*span/(r[0]-a[0]);
      return v+change*u*u*(3-2*u)+u*(1-u)*((1-u)*start-u*end);
    });
  }
  let k=1;
  for(let i=0;i<=count;i++) {
    const q=rows[0][0]+(rows.at(-1)[0]-rows[0][0])*i/count;
    while(k<rows.length-1 && rows[k][0]<q)k++;
    const [,cx,lo,hi,r]=section(k,q);
    for(let j=0;j<sides;j++) {
      const theta=j*2*Math.PI/sides,sn=Math.sin(theta),co=Math.cos(theta);
      const v=new THREE.Vector3(cx+Math.max(0,r)*sn,q,(lo+hi+(hi-lo)*co)/2);
      if (!vertical) [v.y,v.z]=[v.z,v.y];
      if (shape) shape(v,sn,co);
      const p=point(v.x,v.y,v.z);
      ps.push(p.x,p.y,p.z);
      if (uv) {
        // Bind before articulation. Keep fine photographic detail between vertices.
        const [u,w]=uv(v.x,v.y,v.z,sn,co);
        if (!Number.isFinite(u) || !Number.isFinite(w)) throw Error("Invalid texture coordinate");
        coords.push(u,w);
      }
      if (paint) {
        const col=paint(v.x,v.y,v.z,sn,co);
        cs.push(col.r,col.g,col.b);
      }
      if(i>0) {
        const l=i*sides+j,m=i*sides+(j+1)%sides;
        if(vertical) ix.push(l-sides,l,m,m,m-sides,l-sides);
        else ix.push(l-sides,m,l,m,l-sides,m-sides);
      }
    }
  }
  const geo=new THREE.BufferGeometry();
  geo.setAttribute("position",new THREE.Float32BufferAttribute(ps,3));
  if (uv) geo.setAttribute("uv",new THREE.Float32BufferAttribute(coords,2));
  if (paint) geo.setAttribute("color",new THREE.Float32BufferAttribute(cs,3));
  geo.setIndex(ix);
  geo.computeVertexNormals();
  const mesh=new THREE.Mesh(geo,material || new THREE.MeshStandardMaterial({vertexColors:true,roughness:.86}));
  mesh.castShadow=mesh.receiveShadow=mesh.userData.dynamic=true;
  parent.add(mesh);
  return mesh;
}

// Add a local expression to the neutral fitted surface. Weight is 0..1.
// Emit offsets in metres, never screen-space displacements.
function placeExpression(mesh,offset) {
  const g=mesh.geometry,base=g.attributes.position;
  const deltas=[];
  for(let i=0;i<base.count;i++) {
    const p=new THREE.Vector3().fromBufferAttribute(base,i);
    const delta=offset(p);
    deltas.push(delta.x,delta.y,delta.z);
  }
  g.morphTargetsRelative=true;
  const shapes=(g.morphAttributes.position ??= []);
  const index=shapes.push(new THREE.Float32BufferAttribute(deltas,3))-1;
  mesh.updateMorphTargets();
  return weight=>{mesh.morphTargetInfluences[index]=weight;};
}

// Solve an elbow with a pole vector in the same space as shoulder and wrist.
// An impossible reach is reported to the maker without moving the target.
function placeReach(shoulder,wrist,pole,upper,lower) {
  const dir=wrist.clone().sub(shoulder),d=dir.length();
  if (!d || d>upper+lower || d<Math.abs(upper-lower)) return null;
  dir.normalize();
  const bend=pole.clone().sub(shoulder);
  bend.addScaledVector(dir,-bend.dot(dir));
  if (bend.lengthSq()<1e-12) throw Error("Move the elbow pole off the reach axis");
  const u=(upper*upper-lower*lower+d*d)/(2*d);
  return shoulder.clone().addScaledVector(dir,u).addScaledVector(bend.normalize(),Math.sqrt(Math.max(0,upper*upper-u*u)));
}

// Palm faces down. The index fingertip is a movable contact marker, in metres.
function placeHand(material,side=1) {
  const root=new THREE.Group();
  function segment(parent,a,b,r) {
    const link=new THREE.Mesh(new THREE.CapsuleGeometry(r,a.distanceTo(b),5,12),material);
    link.position.lerpVectors(a,b,.5);
    link.quaternion.setFromUnitVectors(new THREE.Vector3(0,1,0),b.clone().sub(a).normalize());
    link.castShadow=link.receiveShadow=link.userData.dynamic=true;
    parent.add(link);
    return link;
  }
  const palm=segment(root,new THREE.Vector3(0,0,.015),new THREE.Vector3(0,0,.069),.038);
  palm.scale.z=.42;
  const digits=[];
  for(let i=0;i<5;i++) {
    const thumb=i===4;
    const base=new THREE.Group();
    base.position.set(side*(thumb?-.032:(i-1.5)*.019),0,thumb?.028:.089);
    base.rotation.y=side*(thumb?-.7:(i-1.5)*.06);
    root.add(base);
    const joints=[];
    let parent=base;
    const length=[.075,.083,.076,.061,.061][i];
    for(const fraction of [.46,.3,.24]) {
      const end=new THREE.Vector3(0,0,length*fraction);
      segment(parent,new THREE.Vector3(),end,thumb?.011:.008);
      joints.push(parent);
      const next=new THREE.Group();
      next.position.copy(end);
      parent.add(next);
      parent=next;
    }
    digits.push({joints,tip:parent});
  }
  const tip=digits[0].tip;
  const pad=new THREE.Object3D();
  pad.position.y=-.008;
  tip.add(pad);
  function contact(target) {
    const offset=pad.getWorldPosition(new THREE.Vector3());
    const local=p=>root.parent?root.parent.worldToLocal(p.clone()):p.clone();
    root.position.add(local(target).sub(local(offset)));
    return pad.getWorldPosition(new THREE.Vector3()).distanceTo(target);
  }
  return {root,digits,pad,contact};
}
