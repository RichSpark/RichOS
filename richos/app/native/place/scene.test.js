"use strict";
const assert = require("node:assert/strict");
const {frameAt} = require("./scene.js");
const from = {eye:[0, 2, 4], at:[1, 1, 0]};
const to = {eye:[2, 2, 4], at:[2, 1, 0], fov:42};
const shots = [
  {from, to, seconds:1, moves:[{id:"screen", delta:[1, 0, 0]}]},
  {from:to, to:from, seconds:2, state:"before"}
];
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
