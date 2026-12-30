// Export one shot to the bundled Metal renderer. Metres, +Y up, vertical FOV in degrees.
// pose(frame) sets absolute poses and returns {eye, target, fov, focus?, aperture?}.
function traceScene({world, pose, first = 0, frames = 1, portals = [], shutter = .5,
                     sub = frames === 1 ? 1 : 2}) {
  if (!Number.isInteger(sub) || sub < 1 || !Number.isInteger(frames) || frames < 1)
    throw Error("Use positive frame and motion sample counts");
  const V = THREE.Vector3, entries = [], lamps = [], cams = [], materials = [], objects = [];
  const vec = v => v.isVector3 ? v : new V(...v);
  const at = time => {
    const camera = pose(time);
    world.updateMatrixWorld(true);
    return camera;
  };
  at(first);
  const bounds = new THREE.Box3();
  let vertices = 0, indices = 0;
  world.traverseVisible(mesh => {
    if (mesh.userData.lookSkip) return;
    const lamp = mesh.userData.lamp;
    if (lamp) {
      if (!lamp.id) throw Error("Name each light with lamp.id");
      const spec = {...lamp, p:mesh.getWorldPosition(new V()).toArray()};
      if (lamp.rect) {
        const edge = k => new V().setFromMatrixColumn(mesh.matrixWorld,k).multiplyScalar(lamp.rect[k]/2).toArray();
        spec.u = edge(0);
        spec.v = edge(1);
      }
      lamps.push(spec);
    }
    if (!mesh.isMesh) return;
    const g = mesh.geometry, m = mesh.material;
    if (Array.isArray(m) || mesh.isInstancedMesh)
      throw Error("Split instances and material groups into meshes for tracing: " + mesh.name);
    const v = g.attributes.position.count, n = g.index?.count ?? v;
    if (!v || !n || n%3) throw Error("Expected triangles: " + mesh.name);
    const look = lamp ? {kind:lamp.rect ? "screen" : "bulb", lamp:lamp.id} : (m.userData.look || {});
    const material = materials.length;
    materials.push({name:m.name, color:m.color.toArray(), rough:m.roughness ?? .6, metal:m.metalness ?? 0, look});
    const deform = Boolean(mesh.userData.deform || mesh.isSkinnedMesh || mesh.morphTargetInfluences?.length);
    entries.push({mesh, initial:mesh.matrixWorld.clone(), tracks:[], samples:[]});
    objects.push({id:mesh.name, material, deform, v0:vertices, v1:vertices+v, t0:indices/3, t1:(indices+n)/3});
    vertices += v;
    indices += n;
  });
  if (!vertices) throw Error("No visible mesh");
  const positions = new Float32Array(vertices*3), normals = new Int16Array(vertices*4);
  const uv = new Float32Array(vertices*2), colors = new Uint8Array(vertices*4).fill(255);
  const triangles = new Uint32Array(indices);
  function geometry(mesh, g, matrix, p, n, offset) {
    const nm = new THREE.Matrix3().getNormalMatrix(matrix), v = new V();
    if (!g.attributes.normal) g.computeVertexNormals();
    for (let k=0; k<g.attributes.position.count; k++) {
      v.fromBufferAttribute(g.attributes.position,k).applyMatrix4(matrix).toArray(p,(offset+k)*3);
      bounds.expandByPoint(v);
      v.fromBufferAttribute(g.attributes.normal,k).applyMatrix3(nm).normalize().multiplyScalar(32000);
      v.toArray(n,(offset+k)*4);
    }
  }
  for (let f=0; f<frames; f++) for (let k=0; k<sub; k++) {
    const view = at(first + f + ((k+.5)/sub-.5)*shutter);
    const eye = vec(view.eye), target = vec(view.target);
    const focus = typeof view.focus === "number" ? view.focus : eye.distanceTo(vec(view.focus ?? target));
    cams.push([...eye.toArray(),...target.toArray(),view.fov,focus,view.aperture ?? 0]);
    entries.forEach(({mesh,initial,tracks,samples}, i) => {
      const obj = objects[i], matrix = mesh.matrixWorld;
      if (!obj.deform) {
        if (!tracks.length && matrix.equals(initial)) return;
        while (tracks.length < (cams.length-1)*16) tracks.push(...initial.elements);
        tracks.push(...matrix.elements);
        obj.move = tracks;
        return;
      }
      // Capture skinned bodies, morph targets and simulated cloth at every shutter sample.
      const g = mesh.geometry, count = obj.v1-obj.v0;
      if (g.attributes.position.count !== count) throw Error("Keep deforming mesh topology fixed");
      const sample = new THREE.BufferGeometry();
      sample.setIndex(g.index);
      const local = new THREE.BufferAttribute(new Float32Array(count*3),3);
      const vertex = new V();
      for (let j=0; j<count; j++) mesh.getVertexPosition(j,vertex).toArray(local.array,j*3);
      sample.setAttribute("position",local);
      const p = new Float32Array(count*3), n = new Int16Array(count*4);
      geometry(mesh,sample,matrix,p,n,0);
      samples.push(p,n);
    });
  }
  at(first);
  entries.forEach(({mesh,initial}, i) => {
    const obj = objects[i], g = mesh.geometry, {uv:tex,color} = g.attributes;
    if (!obj.deform) geometry(mesh,g, obj.move ? new THREE.Matrix4() : initial,positions,normals,obj.v0);
    for (let j=0; j<obj.v1-obj.v0; j++) {
      const k = j+obj.v0;
      if (tex) uv.set([tex.getX(j),tex.getY(j)],k*2);
      if (mesh.material.vertexColors && color)
        colors.set([color.getX(j),color.getY(j),color.getZ(j)].map(x=>Math.round(255*Math.min(1,Math.max(0,x)))),k*4);
    }
    const flip = initial.determinant()<0;
    for (let j=0; j<(obj.t1-obj.t0)*3; j++) {
      const k = flip && j%3 ? j+(j%3===1 ? 1 : -1) : j;
      triangles[obj.t0*3+j] = obj.v0 + (g.index ? g.index.getX(k) : k);
    }
  });
  const header = {counts:{v:vertices,i:indices}, frames, sub, cams, objects, materials, lamps,
    portals:portals.map(({p,u,v})=>({p:vec(p).toArray(),u:vec(u).toArray(),v:vec(v).toArray()})),
    bounds:[bounds.min.toArray(),bounds.max.toArray()]};
  const json = new TextEncoder().encode(JSON.stringify(header)), pad = (4-json.length%4)%4;
  const parts = [new Uint32Array([0x4b4f4f4c,json.length+pad]),json,new Uint8Array(pad).fill(32),
    positions,normals,uv,colors,triangles,...entries.flatMap(e=>e.samples)];
  const bytes = new Uint8Array(parts.reduce((n,a)=>n+a.byteLength,0));
  let offset = 0;
  for (const part of parts) {
    bytes.set(new Uint8Array(part.buffer,part.byteOffset,part.byteLength),offset);
    offset += part.byteLength;
  }
  return bytes.buffer;
}
