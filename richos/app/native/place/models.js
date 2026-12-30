/* global THREE */
// The eight pinned models use dense static glTF buffers and JPG texture maps.
// All resources come from the verified package. Never follow a URI in a model.
async function placeModel(files, THREE) {
  const source = files["model.gltf"];
  const blob = atob(files[source.buffers[0].uri]);
  const buffer = new Uint8Array(blob.length);
  for (let i=0;i<blob.length;i++) buffer[i] = blob.charCodeAt(i);
  function attribute(index) {
    const a = source.accessors[index], view = source.bufferViews[a.bufferView];
    const width = {SCALAR:1,VEC2:2,VEC3:3,VEC4:4}[a.type];
    const ArrayType = {5123:Uint16Array,5125:Uint32Array,5126:Float32Array}[a.componentType];
    if (!width || !ArrayType || view.byteStride || view.buffer !== 0) throw Error("unsupported model layout");
    const offset = (view.byteOffset || 0) + (a.byteOffset || 0);
    return new THREE.BufferAttribute(new ArrayType(buffer.buffer,offset,width*a.count),width);
  }
  const images = await Promise.all(source.images.map(async image => {
    if (!Object.hasOwn(files, image.uri)) throw Error("missing map");
    const bitmap = new Image();
    bitmap.src = "data:image/jpeg;base64," + files[image.uri];
    await bitmap.decode();
    const texture = new THREE.Texture(bitmap);
    texture.flipY = false;
    texture.wrapS = texture.wrapT = THREE.RepeatWrapping;
    texture.needsUpdate = true;
    return texture;
  }));
  const map = slot => slot ? images[source.textures[slot.index].source] : null;
  const materials = source.materials.map(m => {
    const p = m.pbrMetallicRoughness;
    const color = map(p.baseColorTexture);
    if (color) color.colorSpace = THREE.SRGBColorSpace;
    const mix = map(p.metallicRoughnessTexture);
    return new THREE.MeshStandardMaterial({
      map:color, normalMap:map(m.normalTexture), roughnessMap:mix, metalnessMap:mix,
      metalness:mix ? 1 : 0, roughness:p.roughnessFactor ?? 1, side:THREE.DoubleSide
    });
  });
  const group = new THREE.Group();
  for (const node of source.nodes) {
    for (const part of source.meshes[node.mesh].primitives) {
      const geometry = new THREE.BufferGeometry();
      geometry.setAttribute("position", attribute(part.attributes.POSITION));
      geometry.setAttribute("normal", attribute(part.attributes.NORMAL));
      geometry.setAttribute("uv", attribute(part.attributes.TEXCOORD_0));
      geometry.setIndex(attribute(part.indices));
      const mesh = new THREE.Mesh(geometry, materials[part.material]);
      if (node.translation) mesh.position.fromArray(node.translation);
      if (node.rotation) mesh.quaternion.fromArray(node.rotation);
      if (node.scale) mesh.scale.fromArray(node.scale);
      mesh.castShadow = mesh.receiveShadow = true;
      group.add(mesh);
    }
  }
  const bounds = new THREE.Box3().setFromObject(group,true);
  const center = bounds.getCenter(new THREE.Vector3());
  for (const part of group.children) part.position.sub(center);
  const dimensions = bounds.getSize(new THREE.Vector3());
  return o => {
    const model = group.clone();
    model.scale.set(...o.size).divide(dimensions);
    for (const mesh of model.children) {
      mesh.material = mesh.material.clone();
      if (o.tint) mesh.material.color.set(o.tint);
    }
    return model;
  };
}
if (typeof module === "object") module.exports = placeModel;

// The fixed catalogue contains one 1024 x 512 Radiance RGBE panorama.
// This decoder accepts that one orientation and scanline encoding only.
function placeSky(data, THREE) {
  const encoded = atob(data);
  const marker = "-Y 512 +X 1024\n";
  const start = encoded.indexOf(marker);
  if (start < 0 || start > 512) throw Error("invalid sky");
  let k = start + marker.length;
  const read = () => {
    if (k >= encoded.length) throw Error("short scanline");
    return encoded.charCodeAt(k++);
  };
  const pixels = new Uint16Array(1024 * 512 * 4);
  const row = new Uint8Array(4096);
  for (let y=0;y<512;y++) {
    if (read() !== 2 || read() !== 2 || read() !== 4 || read() !== 0) throw Error("invalid scanline");
    for (let offset=0;offset<4096;) {
      const tag = read(), count = tag > 128 ? tag-128 : tag;
      if (count === 0 || offset+count > 4096) throw Error("invalid run");
      if (tag > 128) row.fill(read(),offset,offset+count);
      else for (let i=0;i<count;i++) row[offset+i] = read();
      offset += count;
    }
    for (let x=0;x<1024;x++) {
      const scale = Math.pow(2,row[3072+x]-136);
      const at = ((511-y)*1024+x)*4;
      for (let c=0;c<3;c++) pixels[at+c] = THREE.DataUtils.toHalfFloat(Math.min(65000,row[x+c*1024]*scale));
      pixels[at+3] = 15360;
    }
  }
  const sky = new THREE.DataTexture(pixels,1024,512,THREE.RGBAFormat,THREE.HalfFloatType);
  sky.mapping = THREE.EquirectangularReflectionMapping;
  sky.needsUpdate = true;
  return sky;
}

async function placeFinish(files, THREE) {
  async function load(key) {
    const image = new Image();
    image.src = "data:image/jpeg;base64," + files[key];
    await image.decode();
    const map = new THREE.Texture(image);
    map.wrapS = map.wrapT = THREE.RepeatWrapping;
    map.needsUpdate = true;
    return map;
  }
  const map = await load("Diffuse.jpg");
  map.colorSpace = THREE.SRGBColorSpace;
  return {map,normalMap:await load("nor_gl.jpg"),roughnessMap:await load("Rough.jpg")};
}
if (typeof module === "object") Object.assign(module.exports,{placeSky,placeFinish});
