// Bake indexed cloth once, then sample it in any order with at(frame).
// All positions are in mesh-local metres. Pins and collision capsules can follow a rig.
function placeCloth(mesh, {frames, pin = () => null, contacts = () => [], floor = -Infinity,
                           fps = globalThis.placeFPS ?? 24, steps = 6, iterations = 5, damping = 2, thickness = .003,
                           stretch = 1e-7, bend = .0001, gravity = [0,-9.81,0], self = 0}) {
  const g = mesh.geometry, pos = g.attributes.position;
  if (!g.index || !Number.isInteger(frames) || frames < 1 || !(fps>0) ||
      !Number.isInteger(steps) || steps<1 || !Number.isInteger(iterations) || iterations<1)
    throw Error("Use indexed triangles and positive frame, substep and iteration counts");
  const V = THREE.Vector3, dt = 1/(steps*fps), acceleration = new V(...gravity);
  const x = Array.from({length:pos.count}, (_,i)=>new V().fromBufferAttribute(pos,i));
  const prev = x.map(v=>v.clone()), weights = new Float32Array(x.length);
  const links = [], edges = new Map(), delta = new V(), axis = new V(), nearest = new V();
  const track = [];
  function link(a,b,compliance) {
    links.push({a,b,rest:x[a].distanceTo(x[b]),alpha:compliance/(dt*dt),lambda:0});
  }
  // Triangle edges resist extension. Opposite vertices across each seam resist folding.
  for (let i=0; i<g.index.count; i+=3) {
    const face = Array.from({length:3},(_,j)=>g.index.getX(i+j));
    for (let j=0; j<3; j++) {
      const a=face[j], b=face[(j+1)%3], c=face[(j+2)%3];
      const key = Math.min(a,b)*x.length+Math.max(a,b);
      if (edges.has(key)) link(edges.get(key),c,bend);
      else {edges.set(key,c); link(a,b,stretch);}
    }
  }
  function separate(a,b,diameter) {
    const sum=weights[a]+weights[b];
    delta.subVectors(x[a],x[b]);
    const d=delta.length();
    if (!sum || d>=diameter) return;
    if (d<1e-9) delta.set(1,0,0);
    delta.multiplyScalar((diameter-d)/(sum*(d<1e-9?1:d)));
    x[a].addScaledVector(delta,weights[a]);
    x[b].addScaledVector(delta,-weights[b]);
  }
  function folds() {
    const grid = new Map();
    for (let i=0; i<x.length; i++) {
      const p=x[i], a=Math.floor(p.x/self), b=Math.floor(p.y/self), c=Math.floor(p.z/self);
      for (let u=a-1;u<=a+1;u++) for (let v=b-1;v<=b+1;v++) for (let w=c-1;w<=c+1;w++) {
        const near=grid.get(u+","+v+","+w);
        if (near) for (const j of near) separate(i,j,self);
      }
      const key=a+","+b+","+c;
      if (!grid.has(key)) grid.set(key,[]);
      grid.get(key).push(i);
    }
  }
  function project(i,objects) {
    const point=x[i];
    for (const {a,b=a,radius} of objects) {
      axis.subVectors(b,a);
      const t=delta.subVectors(point,a).dot(axis)/Math.max(1e-12,axis.lengthSq());
      nearest.copy(a).addScaledVector(axis,Math.max(0,Math.min(1,t)));
      delta.subVectors(point,nearest);
      if (delta.lengthSq()<(radius+thickness)**2) {
        if (delta.lengthSq()<1e-12) delta.set(0,1,0);
        point.copy(nearest).addScaledVector(delta.normalize(),radius+thickness);
      }
    }
    point.y=Math.max(point.y,floor+thickness);
  }
  for (let n=0; n<=(frames-1)*steps; n++) {
    const t=n/steps, objects=contacts(t);
    for (let i=0; i<x.length; i++) {
      const target=pin(i,t), p=x[i];
      weights[i]=target ? 0 : 1;
      delta.subVectors(p,prev[i]);
      prev[i].copy(p);
      if (target) p.copy(target);
      else if (n) p.addScaledVector(delta,Math.exp(-damping*dt)).addScaledVector(acceleration,dt*dt);
    }
    for (const e of links) e.lambda=0;
    for (let k=0; k<iterations; k++) {
      for (const e of links) {
        const {a,b,rest,alpha}=e, w=weights[a]+weights[b];
        if (!w) continue;
        delta.subVectors(x[a],x[b]);
        const d=delta.length();
        if (!d) continue;
        const correction=(rest-d-alpha*e.lambda)/(w+alpha);
        e.lambda+=correction;
        x[a].addScaledVector(delta,weights[a]*correction/d);
        x[b].addScaledVector(delta,-weights[b]*correction/d);
      }
      if (self>0 && k===iterations-1) folds();
      for (let i=0; i<x.length; i++) if (weights[i]) project(i,objects);
    }
    if (n%steps===0) {
      const sample=new Float32Array(x.length*3);
      x.forEach((p,i)=>p.toArray(sample,i*3));
      track.push(sample);
    }
  }
  mesh.userData.deform=true;
  return function at(frame) {
    const t=Math.max(0,Math.min(frames-1,frame)), f=Math.floor(t);
    const a=track[f], b=track[Math.min(frames-1,f+1)];
    for (let i=0; i<x.length; i++) {
      delta.fromArray(a,3*i).lerp(nearest.fromArray(b,3*i),t-f);
      pos.setXYZ(i,delta.x,delta.y,delta.z);
    }
    pos.needsUpdate=true;
    g.computeVertexNormals();
    g.computeBoundingSphere();
    return mesh;
  };
}
