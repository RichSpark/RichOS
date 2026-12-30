// Optional drawing helpers in the project worker. No job state or host bridge.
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

function intersects(start, end, box, halfSize = new THREE.Vector3()) {
  // Sweep a moving box along the segment. Touching a surface is allowed.
  const bounds = box.clone().expandByVector(halfSize);
  let lo = 0, hi = 1;
  for (const axis of ["x","y","z"]) {
    const a = start[axis], delta = end[axis] - a;
    const min = bounds.min[axis], max = bounds.max[axis];
    if (!delta) {
      if (a <= min || a >= max) return false;
    } else {
      const t = (min-a)/delta, u = (max-a)/delta;
      lo = Math.max(lo, Math.min(t,u));
      hi = Math.min(hi, Math.max(t,u));
      if (lo >= hi) return false;
    }
  }
  return true;
}

function bytes(encoded) {
  return Uint8Array.from(atob(encoded), c => c.charCodeAt(0));
}

async function bitmap(encoded, type = "image/jpeg") {
  const picture = bitmap.pictures?.get(encoded);
  if (picture) return createImageBitmap(picture);
  return createImageBitmap(new Blob([bytes(encoded)], {type}));
}

function group(files, directory) {
  const result = Object.create(null);
  for (const [path, value] of Object.entries(files)) {
    if (!path.startsWith(directory + "/")) continue;
    const name = path.slice(directory.length + 1);
    result[name] = name === "model.gltf" ? JSON.parse(new TextDecoder().decode(bytes(value))) : value;
  }
  return result;
}

if (typeof module === "object") module.exports = {parquet,intersects,group};
