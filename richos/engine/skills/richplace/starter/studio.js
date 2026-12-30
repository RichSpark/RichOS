// Editable pieces for project scripts. Metres, +Y up, furniture fronts face +Z.
const V = THREE.Vector3;

function studio(width = 1280, height = 720) {
  const canvas = new OffscreenCanvas(width, height);
  const renderer = new THREE.WebGLRenderer({canvas, antialias:true, preserveDrawingBuffer:true});
  renderer.setSize(width, height, false);
  renderer.shadowMap.enabled = true;
  renderer.shadowMap.type = THREE.PCFSoftShadowMap;
  renderer.toneMapping = THREE.ACESFilmicToneMapping;
  const world = new THREE.Scene();
  const camera = new THREE.PerspectiveCamera(48, width/height, .02, 2000);
  const finish = (color, roughness = .65, properties = {}) =>
    new THREE.MeshStandardMaterial({color, roughness, ...properties});
  function place(node, center, yaw = 0, parent = world) {
    node.position.set(...center);
    node.rotation.y = yaw;
    parent.add(node);
    return node;
  }
  function block(size, center, material, yaw, parent) {
    const mesh = new THREE.Mesh(new THREE.BoxGeometry(...size), material);
    mesh.receiveShadow = mesh.castShadow = true;
    return place(mesh, center, yaw, parent);
  }
  function furnish(shape, size, center, color, yaw, textures = new Map()) {
    return place(placeFurniture({shape, size, color}, textures, THREE), center, yaw);
  }
  function daylight(target, direction, span) {
    const sun = new THREE.DirectionalLight(0xfff1d9, 2.5);
    sun.target.position.copy(target);
    sun.position.copy(target).addScaledVector(direction.clone().normalize(), span * 2);
    sun.castShadow = true;
    sun.shadow.mapSize.set(2048,2048);
    sun.shadow.normalBias = .008;
    Object.assign(sun.shadow.camera, {left:-span,right:span,top:span,bottom:-span,far:4*span});
    sun.shadow.camera.updateProjectionMatrix();
    world.add(sun, sun.target, new THREE.HemisphereLight(0xeaf5ff,0xffdbc1,1.3));
    return sun;
  }
  function view(eye, focus, lens = camera.fov) {
    camera.position.copy(eye);
    camera.lookAt(focus);
    camera.fov = lens;
    camera.updateProjectionMatrix();
    renderer.render(world, camera);
    return canvas;
  }
  return {world,camera,renderer,finish,place,block,furnish,daylight,view};
}

// A continuous path through control points. Cross intermediate views at speed.
function route(points) {
  const path = new THREE.CatmullRomCurve3(points.map(p => new V(...p)));
  return progress => path.getPointAt(THREE.MathUtils.clamp(progress, 0, 1));
}
function ease(t) {
  const u = THREE.MathUtils.clamp(t, 0, 1);
  return u*u*(3-2*u);
}

// Center crop to a matching view without stretching either picture.
function compare(before, after) {
  const w = after.width, h = after.height;
  const pair = new OffscreenCanvas(w*2, h);
  const ctx = pair.getContext("2d");
  const k = Math.min(before.width/w, before.height/h);
  ctx.drawImage(before, (before.width-w*k)/2, (before.height-h*k)/2, w*k, h*k, 0, 0, w, h);
  ctx.drawImage(after, w, 0);
  return pair;
}
