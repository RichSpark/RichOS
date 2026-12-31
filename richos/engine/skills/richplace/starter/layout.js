// Removable furnishings and clearance volumes in the same plan coordinates.
// Place the centre of the bottom face at [x,y,z]. Yaw in radians around +Y.
function placeLayout(world) {
  const root=new THREE.Group(), pieces=new Map(), V=THREE.Vector3;
  world.add(root);
  function add(id,node,at,yaw=0) {
    if(!id || pieces.has(id) || node.parent) throw Error("Use a unique name and an unattached piece");
    const bounds=new THREE.Box3().setFromObject(node,true);
    if(bounds.isEmpty()) throw Error("Empty piece "+id);
    const base=bounds.getCenter(new V());
    base.y=bounds.min.y;
    node.position.sub(base);
    const group=new THREE.Group();
    group.name=id;
    group.position.set(...at);
    group.rotation.y=yaw;
    group.add(node);
    root.add(group);
    pieces.set(id,group);
    return group;
  }
  function remove(id) {
    const group=pieces.get(id);
    if(group) root.remove(group);
    pieces.delete(id);
    return group;
  }
  function furnish(id,spec,at,yaw=0,maps=new Map()) {
    const mesh=placeFurniture(spec,maps,THREE);
    if(!mesh) throw Error("Unknown shape for "+id);
    return add(id,mesh,at,yaw);
  }
  // Vertically extruded rectangles. Measure child geometry in each piece's
  // plan axes at the current pose, including any moving subassemblies.
  function bounds(group) {
    group.updateWorldMatrix(true,true);
    const inverse=group.matrixWorld.clone().invert(), box=new THREE.Box3();
    group.traverseVisible(node=>{
      if(!node.isMesh) return;
      const g=node.geometry;
      g.computeBoundingBox();
      box.union(g.boundingBox.clone().applyMatrix4(inverse.clone().multiply(node.matrixWorld)));
    });
    if(box.isEmpty()) throw Error("No visible bounds for "+group.name);
    const center=box.getCenter(new V()).applyMatrix4(group.matrixWorld);
    const size=box.getSize(new V()).multiply(group.getWorldScale(new V())).multiplyScalar(.5);
    const axes=[0,2].map(i=>new V().setFromMatrixColumn(group.matrixWorld,i).normalize());
    return {center,size,axes};
  }
  function overlaps(a,b,tolerance) {
    const delta=b.center.clone().sub(a.center);
    if(Math.abs(delta.y)+tolerance>=a.size.y+b.size.y) return false;
    function half(box,axis) {
      return box.size.x*Math.abs(box.axes[0].dot(axis))+box.size.z*Math.abs(box.axes[1].dot(axis));
    }
    return [...a.axes,...b.axes].every(axis=>
      Math.abs(axis.dot(delta))+tolerance<half(a,axis)+half(b,axis));
  }
  // The caller supplies any walls, reserved space or operating clearances.
  // Dimensions are [width,height,depth]. No room, allowance or use is assumed.
  function check(zones=[],tolerance=0) {
    const placed=Array.from(pieces,([id,group])=>[id,bounds(group)]);
    const all=placed.concat(zones.map(({id,at,size,yaw=0})=>{
      const c=Math.cos(yaw),s=Math.sin(yaw);
      const half=new V(...size).multiplyScalar(.5), center=new V(...at);
      center.y+=half.y;
      return [id,{center,size:half,axes:[new V(c,0,-s),new V(s,0,c)]}];
    }));
    const findings=[];
    for(let i=0;i<placed.length;i++) for(let j=i+1;j<all.length;j++) {
      if(overlaps(placed[i][1],all[j][1],tolerance)) findings.push([placed[i][0],all[j][0]]);
    }
    return findings;
  }
  return {root,pieces,add,remove,furnish,check};
}
