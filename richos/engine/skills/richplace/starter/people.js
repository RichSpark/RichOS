// Editable blocking rig. +Z is forward. All positions are in local metres.
// Set body, chair and gaze together. Replace placeholder surfaces for close-ups.
function person({seat = 0, skin = 0xb87852, hair = 0x312722, shirt = 0x687d84,
                 trousers = 0x363944, shoes = 0x272525} = {}) {
  const root = new THREE.Group();
  function joint(parent, x,y,z) {
    const node = new THREE.Group();
    parent.add(node);
    node.position.set(x,y,z);
    return node;
  }
  function mass(parent, color, center, radii) {
    const model = new THREE.Mesh(new THREE.SphereGeometry(1,24,16),
      new THREE.MeshStandardMaterial({color, roughness:.78}));
    model.position.set(...center);
    model.scale.set(...radii);
    model.castShadow = model.receiveShadow = true;
    parent.add(model);
    return model;
  }
  const hip = joint(root,0,seat ? seat + .095 : .94,0);
  mass(hip,trousers,[0,0,0],[.165,.095,.115]);
  const chest = joint(hip,0,.04,0);
  mass(chest,shirt,[0,.215,0],[.185,.295,.123]);
  mass(chest,shirt,[0,.418,0],[.233,.105,.128]);
  const neck = joint(chest,0,.5,0);
  mass(neck,skin,[0,.035,0],[.061,.092,.059]);
  const head = joint(neck,0,.16,.015);
  mass(head,skin,[0,0,0],[.091,.124,.102]);
  mass(head,hair,[0,.046,-.018],[.096,.094,.099]);
  mass(head,skin,[0,-.015,.099],[.015,.025,.018]);
  const arms = [], legs = [];
  for (const side of [-1,1]) {
    mass(head,skin,[side*.092,-.012,0],[.013,.028,.015]);
    mass(head,0x36261d,[side*.033,.009,.095],[.009,.005,.005]);
    const shoulder = joint(chest,side*.205,.415,0);
    mass(shoulder,shirt,[0,-.135,0],[.064,.208,.067]);
    const elbow = joint(shoulder,0,-.305,0);
    mass(elbow,skin,[0,-.12,0],[.045,.17,.047]);
    const wrist = joint(elbow,0,-.26,0);
    mass(wrist,skin,[0,-.07,0],[.027,.092,.045]);
    if (seat) {
      shoulder.rotation.x = -.18;
      elbow.rotation.x = -1.46;
    }
    arms.push({shoulder,elbow,wrist});
    const thigh = joint(hip,side*.091,0,0);
    mass(thigh,trousers,[0,-.2,0],[.091,.29,.09]);
    const knee = joint(thigh,0,-.43,0);
    const shin = seat ? seat+.095-.08 : .43;
    mass(knee,trousers,[0,-shin/2,0],[.066,shin/2+.053,.073]);
    const ankle = joint(knee,0,-shin,0);
    mass(ankle,shoes,[0,-.028,.07],[.065,.052,.141]);
    if (seat) {
      thigh.rotation.x = -Math.PI/2;
      knee.rotation.x = Math.PI/2;
    }
    legs.push({thigh,knee,ankle});
  }
  return {root,hip,chest,neck,head,arms,legs};
}

// Pose the seat and sitter about their shared floor pivot.
function seated({height = .46, color = 0x72685b, ...appearance} = {}) {
  const pivot = new THREE.Group();
  const chair = placeFurniture({shape:"chair",size:[.49,height/.55,.51],color}, new Map(), THREE);
  chair.position.y = height/1.1;
  const sitter = person({...appearance,seat:height});
  pivot.add(chair,sitter.root);
  return {pivot,chair,sitter};
}
