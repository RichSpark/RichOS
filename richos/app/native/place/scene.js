/* global THREE, placeFurniture, placeModel, placeFinish, placeSky */
// Every frame is a pure function of the editable project and its frame number.
// There is no animation clock, remote asset loader or executable project input.
(() => {
  "use strict";
  const size = [1280, 720];
  // Interlocking six-to-one boards. A twelve-cell square repeats seamlessly.
  function parquet(x, y) {
    const i = Math.floor(x), j = Math.floor(y);
    const slot = ((i-j)%12+12)%12;
    const horizontal = slot < 6;
    const length = horizontal ? slot+x-i : 11-slot+y-j;
    const width = horizontal ? y-j : x-i;
    const board = horizontal ? j%12 : 12+i%12;
    const grain = Math.sin(width*51 + board + 2*Math.sin(length*1.7) + Math.sin(width*14));
    const light = 215 + 15*Math.sin(board*93) + 8*grain + (horizontal ? 6 : -6);
    const edge = Math.min(length,6-length,width,1-width);
    return Math.round(light*(.64+.36*Math.min(1,edge*38)));
  }
  function frameSize(input) {
    if (!input.frames) return size;
    return ["storyboard","animatic"].includes(input.mode) ? [640, 360] : [1920, 1080];
  }
  const interpolate = (a, b, t) => a.map((v, i) => v + (b[i] - v) * t);
  function viewAt(input, index) {
    return frameAt(input.cut.shots, input.selection ? input.selection[index] : index);
  }
  function pose(shot, f) {
    const t = f * f * (3 - 2 * f);
    const a = shot.from, b = shot.to;
    const lens = a.fov || 48;
    return {
      state: shot.state || "after", label: shot.label || "",
      eye: interpolate(a.eye, b.eye, t), at: interpolate(a.at, b.at, t),
      fov: lens + ((b.fov || 48) - lens) * t,
      shift: (a.shift || 0) + ((b.shift || 0) - (a.shift || 0)) * t,
      offsets: new Map((shot.moves || []).map(m => [m.id, m.delta.map(v => v * t)]))
    };
  }
  function frameAt(shots, frame) {
    for (const shot of shots) {
      const count = Math.round(shot.seconds * 24);
      if (frame >= count) {
        frame -= count;
        continue;
      }
      const f = frame / (count - 1);
      return pose(shot, f);
    }
    throw Error("frame outside edit");
  }
  // Center-crop to the comparison lens. Never stretch a reference photo.
  function photoCrop(w,h) {
    const scale = Math.min(w/size[0], h/size[1]);
    const width = size[0]*scale, height = size[1]*scale;
    return [(w-width)/2, (h-height)/2, width, height];
  }
  if (typeof module === "object") {
    module.exports = {frameAt,photoCrop,frameSize,viewAt,parquet,pose};
    return;
  }

  function canvas(width, height) {
    const c = document.createElement("canvas");
    c.width = width;
    c.height = height;
    return c;
  }
  function texture(finish) {
    const c = canvas(512, 512);
    const ctx = c.getContext("2d");
    const data = ctx.createImageData(512, 512);
    let seed = 97;
    for (let y = 0; y < 512; y++) {
      for (let x = 0; x < 512; x++) {
        seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0;
        const grain = seed / 4294967296;
        const wave = Math.sin(y * 0.36 + Math.sin(x / 62) + 1.8 * Math.sin(y / 11 + x / 120));
        const value = finish === "herringbone" ? parquet((x+.5)*12/512,(y+.5)*12/512) + 8*grain :
          finish === "wood" ? 222 + 19 * wave + 14 * grain :
          finish === "cloth" ? 199 + 21 * (x % 2 + y % 2) + 14 * grain :
          235 + 9 * Math.sin(x / 30 + y / 49 + wave / 6) + 10 * grain;
        const index = 4 * (512 * y + x);
        data.data.fill(value, index, index + 3);
        data.data[index + 3] = 255;
      }
    }
    ctx.putImageData(data, 0, 0);
    return new THREE.CanvasTexture(c);
  }
  window.placeSetup = async input => {
    let original;
    if (!input.frames && input.original) {
      original = new Image();
      original.src = "data:image/jpeg;base64," + input.original;
      await original.decode();
    }
    const models = new Map();
    const finishes = new Map();
    let sky;
    for (const [name,files] of Object.entries(input.assets || {})) {
      if (files["environment.hdr"]) sky = placeSky(files["environment.hdr"],THREE);
      else if (files["Diffuse.jpg"]) finishes.set(name,await placeFinish(files,THREE));
      else models.set(name,await placeModel(files,THREE));
    }
    const board = input.mode === "storyboard";
    const draft = board || input.mode === "animatic";
    const [width, height] = frameSize(input);
    const renderer = new THREE.WebGLRenderer({antialias: !draft, preserveDrawingBuffer: true});
    renderer.setSize(width, height);
    renderer.shadowMap.enabled = !draft;
    renderer.shadowMap.type = THREE.PCFSoftShadowMap;
    renderer.toneMapping = THREE.ACESFilmicToneMapping;
    const daylight = input.scene.daylight;
    renderer.toneMappingExposure = daylight?.exposure ?? 1.1;
    const world = new THREE.Scene();
    world.background = new THREE.Color(0xe6edf2);
    if (sky) {
      world.environment = sky;
      world.background = sky;
      world.backgroundBlurriness = .34;
    }
    world.add(new THREE.HemisphereLight(0xfffaf0, 0xd4c9c4, daylight?.ambient ?? (sky ? .62 : 1.9)));
    const camera = new THREE.PerspectiveCamera(48, 16 / 9, 0.015, 25000);
    const textures = new Map(["wood", "cloth", "stone"].map(name => [name, texture(name)]));
    const geometry = {
      box: new THREE.BoxGeometry(), panel: new THREE.BoxGeometry(),
      ball: new THREE.SphereGeometry(0.5, 32, 20),
      cone: new THREE.ConeGeometry(0.5, 1, 48),
      cylinder: new THREE.CylinderGeometry(0.5, 0.5, 1, 48)
    };
    let lights = 0;
    // Contact fades smoothly across the footprint instead of painting a
    // second directional shadow. Only use it at the actual ground plane.
    const soft = canvas(128,128);
    const brush = soft.getContext("2d");
    const radial = brush.createRadialGradient(64,64,0,64,64,64);
    radial.addColorStop(0,"rgba(30,21,12,.59)");
    radial.addColorStop(.48,"rgba(39,29,22,.41)");
    radial.addColorStop(1,"rgba(40,30,20,0)");
    brush.fillStyle = radial;
    brush.fillRect(0,0,128,128);
    const shade = new THREE.MeshBasicMaterial({map:new THREE.CanvasTexture(soft),transparent:true,depthWrite:false});
    const items = input.scene.objects.map(o => {
      let node;
      if (o.shape === "light") {
        if (++lights > 12) throw Error("too many lamps");
        node = new THREE.PointLight(o.color, o.power, 24, 2);
        node.castShadow = lights <= 2;
      } else {
        if (o.asset) {
          node = models.get(o.asset)(o);
        } else if (!Object.hasOwn(geometry, o.shape)) {
          node = placeFurniture(o, textures, THREE);
          if (!node) throw Error("invalid primitive");
        } else {
          const glass = o.finish === "glass", metal = o.finish === "metal";
          let map = textures.get(o.finish) || null;
          if (o.finish === "herringbone") {
            if (!map) textures.set(o.finish, texture(o.finish));
            map = textures.get(o.finish).clone();
            map.wrapS = map.wrapT = THREE.RepeatWrapping;
            const scale = 12 * (o.boardWidth ?? .075);
            map.repeat.set(o.size[0]/scale, o.size[2]/scale);
            map.anisotropy = Math.min(8,renderer.capabilities.getMaxAnisotropy());
          }
          const surface = new THREE.MeshStandardMaterial({
            color: o.color, roughness: metal ? 0.31 : 0.76, metalness: metal ? 0.65 : 0,
            transparent: glass, opacity: glass ? 0.23 : 1, depthWrite: !glass,
            map, bumpMap: map, bumpScale: 0.002
          });
          if (o.surface) {
            for (const [key,tex] of Object.entries(finishes.get(o.surface))) {
              surface[key] = tex.clone();
              surface[key].repeat.set(...(o.tile || [1,1]));
            }
          }
          node = new THREE.Mesh(geometry[o.shape], surface);
          node.scale.set(...o.size);
          node.castShadow = !glass;
          node.receiveShadow = true;
        }
        node.rotation.set(...(o.rotation || [0, 0, 0]).map(v => v * Math.PI / 180));
      }
      world.add(node);
      if (node.isGroup && !["rug","curtain","print"].includes(o.shape) &&
          Math.abs(o.position[1]-o.size[1]/2)<.002 && !o.rotation?.[0] && !o.rotation?.[2]) {
        const effect = new THREE.Mesh(new THREE.PlaneGeometry(1.48*o.size[0]/node.scale.x,
                                                               1.55*o.size[2]/node.scale.z),shade);
        effect.rotation.x = -Math.PI/2;
        effect.position.y = (.017-o.size[1]/2)/node.scale.y;
        node.add(effect);
      }
      return {node, o};
    });
    // The light is a direction from a point in the model, never attached to
    // the moving lens. Fit the shadow map to the part of the site being lit.
    const sun = new THREE.DirectionalLight(daylight?.color ?? 0xffefdc, daylight?.power ?? 2.4);
    sun.castShadow = true;
    sun.shadow.mapSize.set(2048, 2048);
    const radius = (daylight?.span ?? 36)/2;
    const distance = Math.max(20, radius*2);
    Object.assign(sun.shadow.camera, {left:-radius, right:radius, top:radius, bottom:-radius,
                                     near:0.1, far:distance*2});
    sun.shadow.camera.updateProjectionMatrix();
    sun.shadow.normalBias = Math.min(.012,radius/800);
    sun.target.position.set(...(daylight?.target ?? input.scene.view.at));
    const direction = new THREE.Vector3(...(daylight?.direction ?? [-9,14,6]));
    sun.position.copy(sun.target.position).addScaledVector(direction.normalize(),distance);
    world.add(sun, sun.target);
    const output = canvas(board ? width * 3 : input.frames ? width : width * 2, height);
    const context = output.getContext("2d");
    context.scale(width / size[0], height / size[1]);
    function draw(view, x) {
      for (const {node, o} of items) {
        node.visible = (!o.state || o.state === "both" || o.state === view.state) &&
          (!o.ceiling || view.eye[1] < o.position[1]);
        node.position.set(...o.position);
        const delta = view.offsets && view.offsets.get(o.id);
        if (delta) node.position.add(new THREE.Vector3(...delta));
      }
      camera.position.set(...view.eye);
      camera.lookAt(...view.at);
      camera.fov = view.fov || 48;
      camera.updateProjectionMatrix();
      camera.projectionMatrix.elements[9] += view.shift || 0;
      renderer.render(world, camera);
      if (renderer.getContext().isContextLost()) throw Error("renderer unavailable");
      context.drawImage(renderer.domElement, x, 0, ...size);
      label(view.label, x);
    }
    function label(text, x) {
      if (text) {
        context.font = "500 30px -apple-system, sans-serif";
        context.fillStyle = "rgba(14,20,28,0.78)";
        context.fillRect(x + 32, 632, Math.min(1216, context.measureText(text).width + 40), 58);
        context.fillStyle = "#fff";
        context.fillText(text, x + 52, 670, 1176);
      }
    }
    window.placeFrame = index => {
      if (board) {
        // Block the move in the actual model before assigning any duration.
        const shot = input.cut.shots[input.selection[0]];
        for (let i=0; i<3; i++) draw(pose(shot, i/2), i * size[0]);
      } else if (input.frames) {
        draw(viewAt(input, index), 0);
        if (draft) {
          context.fillStyle = "rgba(14,20,28,0.8)";
          context.fillRect(32, 30, 210, 58);
          context.fillStyle = "#fff";
          context.font = "600 32px -apple-system, sans-serif";
          context.fillText("ANIMATIC", 52, 70);
        }
      } else {
        if (original) {
          context.drawImage(original, ...photoCrop(original.naturalWidth, original.naturalHeight), 0, 0, ...size);
          label("Existing photo", 0);
        } else {
          draw({...input.scene.view, state:"before", label:"Existing (modeled)"}, 0);
        }
        draw({...input.scene.view, state:"after", label:input.mode === "preview" ? "Preview" : "Proposed"}, 1280);
      }
      return output.toDataURL("image/png").split(",")[1];
    };
  };
})();
