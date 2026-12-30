/* global THREE */
// Original parametric furnishings. Object size is the full bounding envelope
// in metres. Front is +Z. All components remain under the same scene identity.
function placeFurniture(o, textures, THREE) {
  "use strict";
  const root = new THREE.Group();
  const [w,h,d] = o.size, ink = o.color;
  const oak = o.trim || "#a87346";
  const accent = o.accent || "#e7c18e";
  const materials = new Map();
  function material(color, finish) {
    const key = color + finish;
    if (!materials.has(key)) {
      const map = textures.get(finish) || null;
      materials.set(key, new THREE.MeshStandardMaterial({
        color, map, bumpMap:map, bumpScale:0.0014,
        roughness:finish === "brass" ? 0.35 : 0.79,
        metalness:finish === "brass" ? 0.5 : 0
      }));
    }
    const mat = materials.get(key);
    if (finish === "cloth")
      mat.userData.look = {kind:o.shape==="rug" ? "rug" : "weave"};
    return mat;
  }
  function put(geo,x,y,z,color,finish) {
    const mesh = new THREE.Mesh(geo, material(color,finish));
    mesh.position.set(x,y-h/2,z);
    mesh.castShadow = mesh.receiveShadow = true;
    root.add(mesh);
    return mesh;
  }
  function block(x,y,z,sx,sy,sz,color,finish="wood",radius=0) {
    const r = Math.min(radius,sx*0.48,sy*0.48,sz*0.48);
    const seg = r ? 10 : 1;
    const geo = new THREE.BoxGeometry(sx,sy,sz,seg,seg,seg);
    if (r) {
      const p = geo.attributes.position, n = geo.attributes.normal;
      for (let i=0;i<p.count;i++) {
        const v = new THREE.Vector3().fromBufferAttribute(p,i);
        const b = new THREE.Vector3(sx/2-r,sy/2-r,sz/2-r);
        const inner = v.clone().clamp(b.clone().negate(),b);
        const normal = v.sub(inner).normalize();
        const rounded = inner.addScaledVector(normal,r);
        p.setXYZ(i,rounded.x,rounded.y,rounded.z);
        n.setXYZ(i,normal.x,normal.y,normal.z);
      }
    }
    return put(geo,x,y,z,color,finish);
  }
  function oval(x,y,z,sx,sy,sz,color,finish) {
    const mesh = put(new THREE.SphereGeometry(0.5,24,16),x,y,z,color,finish);
    mesh.scale.set(sx,sy,sz);
    return mesh;
  }
  function round(x,y,z,top,bottom,length,color,finish="wood") {
    return put(new THREE.CylinderGeometry(top,bottom,length,32),x,y,z,color,finish);
  }
  function feet(height,radius=.023) {
    for (const x of [-.41,.41]) for (const z of [-.39,.39]) {
      const leg = round(x*w,height/2,z*d,radius,radius*.7,height,oak);
      leg.rotation.z = Math.sign(x)*.08;
    }
  }
  function books(x,y,z,count,width,height,depth) {
    const palette = [accent,"#e7d6ae",ink,"#793c2f","#434d4a","#ba794b","#ddc6a9"];
    for (let i=0;i<count;i++) {
      const bh = height*(.73+.26*Math.abs(Math.cos(i*7)));
      block(x+width*(i+.5)/count,y+bh/2,z,width/count*.93,bh,depth,palette[i%7],"paper");
    }
  }
  if (o.shape === "sofa" || o.shape === "armchair") {
    const n = o.shape === "sofa" ? 2 : 1;
    const arm = w*(n === 2 ? .07 : .105);
    feet(h*.18,.031);
    block(0,h*.23,0,w*.98,h*.2,d*.95,ink,"cloth",.045);
    block(0,h*.58,-d*.39,w,h*.68,d*.22,ink,"cloth",.06);
    for (const sign of [-1,1]) {
      block(sign*(w-arm)/2,h*.5,.015,arm,h*.51,d*.91,ink,"cloth",.06);
    }
    const span = (w-2*arm)/n;
    for (let i=0;i<n;i++) {
      const x = (i-(n-1)/2)*span;
      block(x,h*.414,d*.095,span*.992,h*.205,d*.8,ink,"cloth",.055);
      block(x,h*.737,-d*.25,span*.995,h*.50,d*.235,ink,"cloth",.072).rotation.x=-.15;
    }
    const cushion = block(-w*.235,h*.705,.025,Math.min(.38,w*.31),h*.39,.15,accent,"cloth",.07);
    cushion.rotation.set(-.27,.2,-.16);
    if (n===2) {
      const pillow = block(w*.3,h*.705,-.01,.33,h*.4,.16,oak,"cloth",.067);
      pillow.rotation.set(-.18,-.45,.23);
    }
  } else if (o.shape === "bed") {
    feet(.12);
    block(0,h*.25,0,w,h*.24,d,oak,"wood",.018);
    block(0,h*.53,-d*.48,w,h*.91,d*.04,ink,"cloth",.04);
    block(0,h*.44,0,w*.985,h*.22,d*.95,"#fcf2dd","cloth",.05);
    block(0,h*.54,d*.103,w,h*.205,d*.78,ink,"cloth",.08);
    for (const sign of [-1,1])
      block(sign*w*.235,h*.63,-d*.335,w*.45,h*.195,d*.222,"#f5eee1","cloth",.09).rotation.x=-.14;
    block(0,h*.654,d*.30,w,h*.055,d*.22,accent,"cloth",.02);
  } else if (o.shape === "table") {
    const r = Math.min(w,d)/2;
    round(0,h*.95,0,r,r,h*.10,ink);
    round(0,h*.48,0,r*.19,r*.23,h*.89,oak);
    round(0,h*.04,0,r*.52,r*.61,h*.08,oak);
  } else if (o.shape === "desk") {
    feet(h*.96);
    block(0,h*.96,0,w,h*.08,d,ink,"wood",.018);
    block(w*.22,h*.815,0,w*.47,h*.22,d*.9,oak,"wood",.01);
    round(w*.22,h*.813,d*.47,.013,.013,.04,accent,"brass").rotation.x=Math.PI/2;
  } else if (o.shape === "chair") {
    feet(h*.48,.018);
    block(0,h*.5,d*.05,w,h*.10,d*.87,ink,"cloth",.04);
    for (const x of [-.4,.4]) round(x*w,h*.68,-d*.37,.015,.018,h*.52,oak);
    block(0,h*.85,-d*.37,w,h*.28,d*.124,oak,"wood",.023).rotation.x=-.12;
  } else if (o.shape === "shelf") {
    const tiers = Math.max(1,Math.min(8,Math.round(h/.34)));
    block(0,h/2,-d*.48,w,h,d*.04,oak);
    for (const x of [-1,1]) block(x*(w-.024)/2,h/2,0,.024,h,d,ink);
    for (let i=0;i<=tiers;i++) {
      const y = .012+i*(h-.024)/tiers;
      block(0,y,0,w,.024,d,ink);
      if (i<tiers) {
        const left = i%2===0;
        books(w*(left ? -.45 : -.05),y+.014,0,9,w*.48,(h/tiers-.05)*.95,d*.74);
        oval(w*(left ? .27 : -.27),y+h/tiers*.31,0,Math.min(w*.23,d*.6),h/tiers*.54,d*.52,accent);
      }
    }
  } else if (o.shape === "rug") {
    block(0,h*.46,0,w,h*.9,d,ink,"cloth",.004);
    for (const s of [-1,1]) for (const f of [.425,.45]) {
      block(0,h*.95,d*s*f,w,h*.1,d*.012,accent,"cloth");
    }
  } else if (o.shape === "curtain") {
    // A continuous pleated sheet with UVs measured along the folds.
    const count = Math.max(1,Math.round(w/(o.pitch || .12)));
    const cols = count*12, rows = 24;
    const geo = new THREE.PlaneGeometry(w,h,cols,rows);
    const {position,uv} = geo.attributes;
    for(let j=0;j<=rows;j++) {
      let length=0, last=0;
      for(let i=0;i<=cols;i++) {
        const k=j*(cols+1)+i, t=j/rows;
        const phase=2*Math.PI*i/12+.24*t*Math.sin(i*.29);
        const z=d*.5*Math.sin(phase)*(1-.16*t*Math.cos(i*.07));
        if(i) length+=Math.hypot(w/cols,z-last);
        last=z;
        position.setZ(k,z);
        uv.setXY(k,length,h*(1-t));
      }
    }
    geo.computeVertexNormals();
    put(geo,0,h/2,0,ink,"cloth").material.side=THREE.DoubleSide;
  } else if (o.shape === "reading-lamp") {
    const r = Math.min(w,d);
    round(0,h*.013,0,r*.32,r*.35,h*.026,ink,"brass");
    round(0,h*.46,0,.013,.013,h*.90,ink,"brass");
    round(0,h*.881,0,r*.04,r*.04,r*.74,oak,"brass").rotation.x=Math.PI/2;
    round(0,h*.865,r*.26,r*.112,r*.235,h*.141,ink,"brass").rotation.x=-.4;
    oval(0,h*.813,r*.3,.075,.068,.075,"#fff1cc").material.emissive.set("#ffce86");
  } else if (o.shape === "plant") {
    const radius = Math.min(w,d)*.23;
    round(0,h*.125,0,radius,radius*.72,h*.25,oak,"stone");
    round(0,h*.244,0,radius*1.055,radius*1.055,h*.045,oak,"stone");
    round(0,h*.269,0,radius*.95,radius*.95,.008,"#39261a");
    for (let i=0;i<18;i++) {
      const theta=i*2.39996, reach=.10+.23*(1-i/18);
      const p = new THREE.Vector3(0,h*.26,0);
      const q = new THREE.Vector3(w*reach*Math.cos(theta),h*(.41+.44*i/18),d*reach*Math.sin(theta));
      const diff=q.clone().sub(p), mid=q.clone().lerp(p,.5);
      const stem=round(mid.x,mid.y,mid.z,.003,.005,diff.length(),ink);
      stem.quaternion.setFromUnitVectors(new THREE.Vector3(0,1,0),diff.normalize());
      const leaf=oval(q.x,q.y,q.z,w*.15,h*.235,d*.045,i%4?ink:accent);
      leaf.rotation.set(0,-theta,-.7-i%3*.28,"YXZ");
    }
  } else if (o.shape === "print") {
    block(0,h/2,0,w,h,d*.62,oak);
    block(0,h/2,d*.32,w*.934,h*.944,d*.06,"#fff4dc","paper");
    block(-w*.092,h*.55,d*.376,w*.5,h*.66,d*.045,ink,"paper");
    oval(w*.105,h*.38,d*.43,w*.54,w*.54,d*.11,accent,"paper");
  } else return null;
  // Never let cushion rounding, tilted legs or fabric exceed a declared size.
  const bounds = new THREE.Box3().setFromObject(root, true);
  const mid = bounds.getCenter(new THREE.Vector3());
  for (const child of root.children) child.position.sub(mid);
  root.scale.set(w,h,d).divide(bounds.getSize(new THREE.Vector3()));
  return root;
}
if (typeof module === "object") module.exports = placeFurniture;
