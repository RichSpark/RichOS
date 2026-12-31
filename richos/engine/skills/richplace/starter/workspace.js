// A desk faces +Z. Position a separate seat facing back towards it.
// Use actual product dimensions when known. The display diagonal is in inches.
function workstation({width = 1.4, depth = .75, height = .74, diagonal = 27,
                      aspect = 16/9, finish = 0xa77755, screen = null} = {}) {
  const root = new THREE.Group();
  const desk = placeFurniture({shape:"desk",size:[width,height,depth],color:finish},new Map(),THREE);
  desk.position.y = height/2;
  root.add(desk);
  const display = new THREE.Group();
  const panelHeight = diagonal * .0254 / Math.hypot(1,aspect);
  const panelWidth = panelHeight * aspect;
  const metal = new THREE.MeshStandardMaterial({color:0x888887,metalness:.6,roughness:.31});
  const face = new THREE.MeshBasicMaterial({color:screen ? 0xffffff : 0x15181a, map:screen});
  function part(size, center, material) {
    const mesh = new THREE.Mesh(new THREE.BoxGeometry(...size),material);
    mesh.position.set(...center);
    mesh.castShadow = mesh.receiveShadow = true;
    display.add(mesh);
    return mesh;
  }
  display.position.set(0,height,-depth*.26);
  root.add(display);
  const center = .125 + panelHeight/2;
  part([.22,.009,.18],[0,.0045,0],metal);
  part([.065,center,.032],[0,center/2,-.04],metal);
  part([panelWidth+.022,panelHeight+.022,.045],[0,center,-.002],metal);
  const panel = part([panelWidth,panelHeight,.003],[0,center,.022],face);
  return {root,desk,display,panel};
}
