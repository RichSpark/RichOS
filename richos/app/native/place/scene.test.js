"use strict";
const assert = require("node:assert/strict");
const {frameAt,photoCrop,frameSize,viewAt,parquet,pose} = require("./scene.js");
for (const [x,y] of [[.24,.6],[5.95,.25],[6.1,.3],[10.38,2.91],[3.6,11.84]]) {
  assert.equal(parquet(x,y),parquet(x+12,y));
  assert.equal(parquet(x,y),parquet(x,y+12));
}
assert.ok(parquet(3,.5)>parquet(3,0));
assert.ok(parquet(10.5,2.5)>parquet(10,2.5));
assert.deepEqual(frameSize({frames:0, mode:"preview"}), [1280,720]);
assert.deepEqual(frameSize({frames:48, mode:"animatic"}), [640,360]);
assert.deepEqual(frameSize({frames:48, mode:"film"}), [1920,1080]);
assert.deepEqual(photoCrop(1920,1080), [0,0,1920,1080]);
assert.deepEqual(photoCrop(800,1200), [0,375,800,450]);
assert.deepEqual(photoCrop(1600,720), [160,0,1280,720]);
const from = {eye:[0, 2, 4], at:[1, 1, 0]};
const to = {eye:[2, 2, 4], at:[2, 1, 0], fov:42};
const shots = [
  {from, to, seconds:1, moves:[{id:"screen", delta:[1, 0, 0]}]},
  {from:to, to:from, seconds:2, state:"before"}
];
const beat = {from,to,moves:shots[0].moves};
assert.deepEqual(pose(beat,0),frameAt(shots,0));
assert.deepEqual(pose(beat,1),frameAt(shots,23));
assert.deepEqual(pose(beat,.5).offsets.get("screen"),[.5,0,0]);
assert.deepEqual(frameSize({mode:"storyboard",frames:1}), [640,360]);
const proof = {cut:{shots}, selection:[11,23,24,59]};
for (const [index, frame] of proof.selection.entries()) {
  assert.deepEqual(viewAt(proof,index), frameAt(shots,frame));
}
assert.deepEqual(frameAt(shots, 0).eye, from.eye);
assert.deepEqual(frameAt(shots, 23).eye, to.eye);
assert.deepEqual(frameAt(shots, 23).offsets.get("screen"), [1, 0, 0]);
assert.equal(frameAt(shots, 24).state, "before");
assert.equal(frameAt(shots, 24).offsets.size, 0);
assert.equal(frameAt(shots, 24).fov, 42);
assert.deepEqual(frameAt(shots, 71).eye, from.eye);
assert.throws(() => frameAt(shots, 72), /outside/);
assert.ok(frameAt(shots, 1).eye[0] < frameAt(shots, 12).eye[0] - frameAt(shots, 11).eye[0]);

const THREE = require("../../third-party/three/three.min.js");
assert.equal(THREE.REVISION, "160");
for (const index of [0, 11, 23, 24, 71]) {
  const view = frameAt(shots, index);
  const camera = new THREE.PerspectiveCamera(view.fov, 16 / 9, 0.015, 25000);
  camera.position.set(...view.eye);
  camera.lookAt(...view.at);
  camera.updateMatrixWorld();
  const center = new THREE.Vector3(...view.at).project(camera);
  assert.ok(Math.hypot(center.x, center.y) < 1e-6);
  assert.ok(Math.abs(center.z) < 1);
}

const furniture = require("./furniture.js");
for (const shape of ["sofa","armchair","bed","table","desk","chair","shelf","rug","curtain","reading-lamp","plant","print"]) {
  const target = [1.18, .83, .71];
  const model = furniture({shape, size:target, color:"#855a36"}, new Map(), THREE);
  const bounds = new THREE.Box3().setFromObject(model, true);
  const size = bounds.getSize(new THREE.Vector3());
  assert.ok(bounds.getCenter(new THREE.Vector3()).length() < 1e-5, shape);
  assert.ok(size.distanceTo(new THREE.Vector3(...target)) < 1e-5, shape);
}

const placeModel = require("./models.js");
const coordinates = new Float32Array([0,0,0,1,1,0,1,0,1,0,0,1,0,0,1,0,0,1,0,0,1,1,0,1]);
const data = Buffer.concat([Buffer.from(coordinates.buffer), Buffer.from(new Uint16Array([0,1,2]).buffer)]);
const source = {
  buffers:[{uri:"fixture.bin"}], images:[], materials:[{pbrMetallicRoughness:{}}],
  nodes:[{mesh:0, translation:[8,6,2]}],
  meshes:[{primitives:[{attributes:{POSITION:0,NORMAL:1,TEXCOORD_0:2},indices:3,material:0}]}],
  bufferViews:[0,36,72,96].map(byteOffset=>({buffer:0,byteOffset})),
  accessors:["VEC3","VEC3","VEC2","SCALAR"].map((type,i)=>({type,bufferView:i,count:3,componentType:i===3?5123:5126}))
};
placeModel({"model.gltf":source,"fixture.bin":data.toString("base64")},THREE).then(make=>{
  const target = [1.25,2,.5];
  const model = make({size:target,tint:"#eeffff"});
  const box = new THREE.Box3().setFromObject(model,true);
  assert.ok(box.getCenter(new THREE.Vector3()).length() < 1e-6);
  assert.ok(box.getSize(new THREE.Vector3()).distanceTo(new THREE.Vector3(...target)) < 1e-6);
  assert.equal(model.children[0].material.color.getHexString(),"eeffff");
}).catch(error=>{ console.error(error); process.exitCode = 1; });
assert.throws(() => placeModel.placeSky(btoa("wrong"),THREE), /invalid sky/);
