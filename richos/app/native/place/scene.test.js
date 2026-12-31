"use strict";
const assert = require("node:assert/strict");
const {parquet,intersects,group} = require("./scene.js");
for (const [x,y] of [[.24,.6],[5.95,.25],[6.1,.3],[10.38,2.91],[3.6,11.84]]) {
  assert.equal(parquet(x,y),parquet(x+12,y));
  assert.equal(parquet(x,y),parquet(x,y+12));
}
assert.ok(parquet(3,.5)>parquet(3,0));
assert.ok(parquet(10.5,2.5)>parquet(10,2.5));
const THREE = require("../../third-party/three/three.min.js");
const point = (x,y,z) => new THREE.Vector3(x,y,z);
const box = new THREE.Box3(point(0,0,0),point(1,1,1));
assert.ok(intersects(point(-1,.5,.5),point(2,.5,.5),box,point(0,0,0)));
assert.ok(!intersects(point(-1,1,.5),point(2,1,.5),box,point(0,0,0)));
assert.ok(intersects(point(-1,1,.5),point(2,1,.5),box,point(.2,.2,.2)));
assert.deepEqual(group({"x/model.gltf":btoa('{"nodes":[]}')},"x")["model.gltf"].nodes, []);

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

// Run the bridge's actual generated script with an in-memory worker stand-in.
// GPU drawing and WebKit network isolation require the signed guest.
async function project() {
  const fs = require("node:fs");
  const vm = require("node:vm");
  const path = require("node:path");
  const source = name => fs.readFileSync(path.join(__dirname,name),"utf8");
  let blob, sample;
  const scope = {
    window:{}, Blob, btoa, ArrayBuffer,
    Image:class { async decode() { assert.equal(this.src,"data:image/png;base64,iVBORw0KGgo="); } },
    createImageBitmap:async image=>({decoded:image.src}),
    document:{createElement:()=>({getContext:()=>({drawImage(value){sample = value;}}),
                                toDataURL:()=>"data:image/png;base64,fixture"})},
    URL:{createObjectURL(value){blob = value;}, revokeObjectURL(){}},
    Worker:class {
      async postMessage(data, transfer) {
        if (data.files) {
          assert.equal(transfer.length,1);
          data = structuredClone(data);
        } else assert.equal(transfer,undefined);
        if (!this.realm) {
          const realm = {THREE, TextEncoder, placeFurniture:furniture, createImageBitmap:x=>x,
                         postMessage:value=>this.onmessage({data:value.scene ? structuredClone(value) : value})};
          realm.self = realm;
          vm.runInNewContext(await blob.text(), realm);
          this.realm = realm;
        }
        await this.realm.onmessage({data});
      }
    }
  };
  vm.runInNewContext("(" + source("bridge.js") + ")(" + JSON.stringify(source("scene.js")) + ")",scope);
  const scripts = ["studio.js","workspace.js","people.js"].map(n=>source("../../../engine/skills/richplace/starter/"+n));
  scripts.push(`
    const texture = await bitmap(files.picture);
    const seat = seated();
    const work = workstation({diagonal:24});
    const path = route([[0,0,0],[1,0,0],[2,0,0]]);
    function frame(i) {
      return {close(){}, i, texture, seat, work, note:files.note, eye:path(ease(.5))};
    }`);
  await scope.window.placeSetup({scripts,files:{note:"shared",picture:"iVBORw0KGgo=",copy:"iVBORw0KGgo="},first:43});
  for (const i of [0,1]) {
    await scope.window.placeFrame(i);
    assert.equal(sample.i,43+i);
    assert.equal(sample.note,"shared");
    assert.equal(sample.texture.decoded,"data:image/png;base64,iVBORw0KGgo=");
    assert.ok(Math.abs(sample.eye.x-1)<1e-6);
    const {width,height} = sample.work.panel.geometry.parameters;
    assert.ok(Math.abs(Math.hypot(width,height) - 24*.0254)<1e-6);
    const box = new THREE.Box3().setFromObject(sample.seat.pivot,true);
    assert.ok(Math.abs(box.min.y)<1e-5);
    assert.ok(box.max.y>1.25);
  }
  const trace = source("../../../engine/skills/richplace/starter/trace.js");
  await scope.window.placeSetup({
    files:{picture:"iVBORw0KGgo="}, first:4, frames:3, trace:true,
    scripts:[trace,`
      const world = new THREE.Scene(), mat = new THREE.MeshStandardMaterial();
      const block = new THREE.Mesh(new THREE.BoxGeometry(),mat);
      const cloth = new THREE.Mesh(new THREE.PlaneGeometry(1,1,128,128),mat);
      cloth.userData.deform = true;
      const second = new THREE.Mesh(new THREE.PlaneGeometry(),mat);
      second.userData.deform = true;
      world.add(block,cloth,second);
      function frame(first,frames) {
        return traceScene({world,first,frames,sub:1,pose(t){
          block.position.x=t;
          second.position.z=t+8;
          cloth.geometry.attributes.position.setZ(0,t*.5);
          return {eye:[0,1,3],target:[0,1,0],fov:50};
        }});
      }`]
  });
  const parts = [];
  for (;;) {
    const block = await scope.window.placeFrame(parts.length);
    if (!block) break;
    parts.push(Buffer.from(block,"base64"));
    assert.ok(parts.at(-1).length<=1024*1024);
  }
  assert.ok(parts.length>1);
  const bytes = Buffer.concat(parts);
  assert.equal(bytes.toString("ascii",0,4),"LOOK");
  const start = bytes.readUInt32LE(4)+8;
  const header = JSON.parse(bytes.toString("utf8",8,start));
  assert.equal(header.cams.length,3);
  assert.equal(header.objects[0].move[44],6);
  const cache = start+header.counts.v*32+header.counts.i*4;
  const stride = (129*129+4)*20;
  assert.equal(bytes.length,cache+stride*3);
  assert.equal(bytes.readFloatLE(cache+8),2);
  assert.equal(bytes.readFloatLE(cache+129*129*20+8),12);
  assert.equal(bytes.readFloatLE(cache+stride*2+8),3);
  assert.equal(bytes.readFloatLE(cache+stride*2+129*129*20+8),14);
}
project().catch(error=>{ console.error(error); process.exitCode = 1; });

// Geometry in metres, independent of a GPU and of any particular project.
function production() {
  const fs = require("node:fs"), path = require("node:path");
  const modules = ["casting","interiors","planting","daylight","optics","cloth","layout"].map(name =>
    fs.readFileSync(path.join(__dirname,"../../../engine/skills/richplace/starter",name+".js"),"utf8"));
  const api = new Function("THREE","placeFurniture",modules.join("\n")+"\n"+
    "return {placeLayout,placeCloth,placeLoft,placeHand,placeReach,placeExpression,placeDaylight,placePlant,placeInteriors};")(THREE,furniture);
  const root = new THREE.Scene();
  const layout = api.placeLayout(root);
  const box = layout.add("piece",new THREE.Mesh(new THREE.BoxGeometry(2,1,.2)),[0,0,0],Math.PI/4);
  const clear = {id:"clear",at:[.5,0,.5],size:[.1,1,.1]};
  assert.deepEqual(layout.check([clear]),[]);
  clear.at[2]=-.5;
  assert.deepEqual(layout.check([clear]),[["piece","clear"]]);
  const above = layout.furnish("drape",{shape:"curtain",size:[1,1,.1],color:"#999999"},[0,1.1,0]);
  assert.deepEqual(layout.check(),[]);
  above.position.y=.9;
  assert.deepEqual(layout.check(),[["piece","drape"]]);
  assert.equal(above.children[0].children.length,1);
  assert.equal(above.children[0].children[0].material.userData.look.kind,"weave");
  assert.equal(layout.remove("piece"),box);
  assert.deepEqual(layout.check(),[]);
  const sheet = new THREE.Mesh(new THREE.PlaneGeometry(1,1,6,6));
  const center = point(0,0,0);
  const drape = api.placeCloth(sheet,{frames:12,floor:-.48,self:.01,
    pin:(i,t)=>i<7 ? point(i/6-.5+t/100,.5,0) : null,
    contacts:()=>[{a:center,b:point(.05,0,0),radius:.12}]});
  const positions = drape(11).geometry.attributes.position;
  assert.ok(sheet.userData.deform);
  assert.ok(Math.abs(positions.getX(0)+.39)<1e-6);
  for (let i=0; i<positions.count; i++) {
    assert.ok(new THREE.Vector3().fromBufferAttribute(positions,i).length()>=.12299);
    assert.ok(positions.getY(i)>=-.47701);
  }
  const end = positions.array.slice();
  drape(2.5);
  assert.ok(Math.abs(positions.getX(0)+.475)<1e-6);
  assert.notDeepEqual(positions.array,end);
  drape(11);
  assert.deepEqual(positions.array,end);
  const surface = api.placeLoft({parent:root,rows:[[0,0,0,0,0],[.5,0,-.3,.3,.4],[1,0,0,0,0]],
    spacing:.04,point,paint:()=>new THREE.Color(0xbbaaff)});
  const mapped=api.placeLoft({parent:root,rows:[[0,0,0,0,0],[1,0,0,1,1]],
    point,uv:(x,y,z)=>[z,1-y],material:new THREE.MeshStandardMaterial({map:new THREE.Texture()})});
  const {position,uv}=mapped.geometry.attributes;
  assert.equal(uv.count,position.count);
  assert.equal(uv.getY(0),1);
  assert.equal(uv.getY(uv.count-1),0);
  assert.equal(uv.getX(72),1);
  assert.equal(mapped.geometry.attributes.color,undefined);
  const blink = api.placeExpression(surface,p=>point(0,-p.y*.001,0));
  blink(.5);
  assert.equal(surface.morphTargetInfluences[0],.5);
  const hand = api.placeHand(new THREE.MeshStandardMaterial());
  root.add(hand.root);
  root.rotation.y=.33;
  root.position.set(.6,.4,.7);
  hand.digits[0].joints[1].rotation.x=.28;
  const target=point(.63,.94,.21);
  assert.ok(hand.contact(target)<1e-6);
  const shoulder=point(.1,1,.4);
  const elbow=api.placeReach(shoulder,target,point(-.5,.3,0),.33,.29);
  assert.ok(Math.abs(elbow.distanceTo(shoulder)-.33)<1e-6);
  assert.ok(Math.abs(elbow.distanceTo(target)-.29)<1e-6);
  assert.equal(api.placeReach(shoulder,target,point(1,0,0),.13,.18),null);
  const plant=api.placePlant({height:1,spread:.66,seed:3});
  root.add(plant);
  const world=new THREE.Scene();
  world.add(new THREE.Mesh(new THREE.BoxGeometry(1,.5,.8),new THREE.MeshStandardMaterial()));
  const bake=api.placeDaylight({world},{bounds:new THREE.Box3(point(-1,-1,-1),point(1,1,1)),openings:[]});
  assert.ok(bake.field.image.data.includes(255));
  assert.ok(bake.field.image.data.includes(0));
  bake.dispose();
  const small={world,finish(color,roughness){return new THREE.MeshStandardMaterial({color,roughness});},place(m,p,y){m.position.set(...p);m.rotation.y=y;world.add(m);return m;}};
  const kit=api.placeInteriors(small);
  for(const shape of ["desk","chair","sofa","reading-lamp"]) {
    const prop=kit.finish({shape,size:[.85,.92,.72],color:0xa89b98,position:[0,0,0]});
    assert.ok(Number.isFinite(new THREE.Box3().setFromObject(prop).max.y));
  }
}
production();
