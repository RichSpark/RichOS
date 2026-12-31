import CoreGraphics
// Signed, offline renderer. Scene geometry and image pixels are data.
// Only shader source embedded by package-richplace.sh can run on Metal.
import Foundation
import ImageIO
import Metal
import MetalPerformanceShaders

typealias J = [String: Any]
func fail(_ reason: String) -> Never {
  FileHandle.standardError.write(Data(("RichPlace: " + reason + "\n").utf8))
  exit(2)
}
func check(_ ok: Bool, _ reason: String) {
  if !ok { fail(reason) }
}
func number(_ value: Any?, _ name: String) -> Int {
  guard let n = value as? Int, n >= 0, n <= Int(Int32.max) else { fail("invalid " + name) }
  return n
}
func dictionary(_ data: Data) -> J {
  guard let object = try? JSONSerialization.jsonObject(with: data) as? J else {
    fail("invalid scene description")
  }
  return object
}
func file(_ path: String) -> Data {
  guard let data = try? Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe) else {
    fail("cannot read scene input")
  }
  return data
}
let argv = CommandLine.arguments
check(argv.count == 3, "expected scene and settings")
let blob = file(argv[1])
check(blob.count >= 8 && blob.starts(with: [76, 79, 79, 75]), "expected a traceScene result")
let jl = Int(blob.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self) })
check(jl <= blob.count - 8, "incomplete scene header")
let scene = dictionary(blob.subdata(in: 8..<8 + jl))
let settings = dictionary(file(argv[2]))
let state = settings["state"] as? J ?? [:]
let counts = scene["counts"] as? J ?? [:]
let nv = number(counts["v"], "vertices")
let ni = number(counts["i"], "indices")
let nt = ni / 3
check(
  nv > 0 && nt > 0 && ni % 3 == 0 && 8 + jl + nv * 32 + ni * 4 <= blob.count,
  "wrong mesh buffer length")
let W = number(settings["width"], "width")
let H = number(settings["height"], "height")
let spp = number(settings["samples"], "samples")
let warm = number(settings["warm"], "warmup")
let total = number(settings["frames"], "frames")
let sub = number(scene["sub"], "motion samples")
let fps = settings["fps"] as? Double ?? 24
check(fps.isFinite && fps > 0 && total > 0 && (total == 1 || Double(total) / fps <= 180)
  && scene["frames"] as? Int == total, "wrong frame count")
check(
  spp > 0 && sub > 0 && sub <= spp && (32...16384).contains(W) && (32...16384).contains(H),
  "invalid frame size or sampling")

let cell = num(settings["cell"], 0.08)
check(cell.isFinite && cell > 0, "invalid light cache spacing")
guard let camsAll = (scene["cams"] as? [[NSNumber]])?.map({ $0.map { $0.floatValue } }),
  camsAll.count == total * sub,
  camsAll.allSatisfy({
    $0.count == 9 && $0.allSatisfy { $0.isFinite } && $0[6] > 0 && $0[6] < 180 && $0[7] > 0
  })
else { fail("invalid camera samples") }
guard let bounds = (scene["bounds"] as? [[NSNumber]])?.map({ $0.map { $0.floatValue } }),
  bounds.count == 2, bounds.allSatisfy({ $0.count == 3 && $0.allSatisfy { $0.isFinite } })
else { fail("invalid scene bounds") }
guard let materials = scene["materials"] as? [J], !materials.isEmpty,
  let meshes = scene["objects"] as? [J]
else { fail("missing objects or materials") }
var lastVertex = 0
var lastTriangle = 0
// Optional point caches follow the shared triangles, sample by sample.
let samplesStart = 8 + jl + nv * 32 + ni * 4
var sampleStride = 0
var sampleOffsets = [Int: Int]()
for mesh in meshes {
  let v0 = number(mesh["v0"], "first vertex")
  let v1 = number(mesh["v1"], "last vertex")
  let t0 = number(mesh["t0"], "first triangle")
  let t1 = number(mesh["t1"], "last triangle")
  check(
    v0 == lastVertex && v0 < v1 && v1 <= nv && t0 == lastTriangle && t0 < t1 && t1 <= nt,
    "invalid object bounds")
  check(
    number(mesh["material"], "material") < materials.count && mesh["id"] is String,
    "invalid material or object")
  if mesh["deform"] as? Bool == true {
    let stride = (v1 - v0) * 20
    sampleOffsets[v0] = samplesStart + sampleStride
    sampleStride += stride
  }
  if let move = mesh["move"], !(move is NSNull) {
    let values = nums(move)
    check(
      values.count == total * sub * 16 && values.allSatisfy { $0.isFinite },
      "incomplete motion track")
  }
  lastVertex = v1
  lastTriangle = t1
}
check(
  sampleStride == (blob.count - samplesStart) / (total * sub)
    && (blob.count - samplesStart) % (total * sub) == 0, "invalid deformation samples")
check(lastVertex == nv && lastTriangle == nt, "incomplete object list")
for lamp in scene["lamps"] as? [J] ?? [] {
  check(num(lamp["radius"], 0.03) > 0, "invalid light radius")
  check(lamp["id"] is String && nums(lamp["p"]).count == 3, "invalid light")
  if lamp["u"] != nil {
    check(nums(lamp["u"]).count == 3 && nums(lamp["v"]).count == 3, "invalid area light")
  }
}
guard let dev = MTLCreateSystemDefaultDevice(), let queue = dev.makeCommandQueue() else {
  fail("Metal is unavailable")
}
func resource<T>(_ value: T?) -> T {
  guard let value else { fail("cannot allocate graphics resources") }
  return value
}
func buf(_ n: Int) -> MTLBuffer {
  guard let result = dev.makeBuffer(length: max(16, n), options: .storageModeShared) else {
    fail("not enough graphics memory")
  }
  return result
}
func num(_ v: Any?, _ d: Double = 0) -> Float {
  let x = Float((v as? NSNumber)?.doubleValue ?? d)
  check(x.isFinite, "invalid numeric setting")
  return x
}
func nums(_ v: Any?) -> [Float] { (v as? [NSNumber])?.map { $0.floatValue } ?? [] }
var off = 8 + jl
func take(_ n: Int) -> MTLBuffer {
  let b = buf(n)
  blob.withUnsafeBytes { b.contents().copyMemory(from: $0.baseAddress! + off, byteCount: n) }
  off += n
  return b
}
let rawPos = take(nv * 12)
let rawNor = take(nv * 8)
let uvB = take(nv * 8)
let colB = take(nv * 4)
let idxB = take(ni * 4)
let posB = buf(nv * 16)
let norB = buf(nv * 8)
let prevB = buf(nv * 16)
let rp = rawPos.contents().bindMemory(to: Float.self, capacity: nv * 3)
let rn = rawNor.contents().bindMemory(to: Int16.self, capacity: nv * 4)
let pos = posB.contents().bindMemory(to: SIMD4<Float>.self, capacity: nv)
let nor = norB.contents().bindMemory(to: SIMD4<Int16>.self, capacity: nv)
for i in 0..<nv {
  pos[i] = SIMD4(rp[i * 3], rp[i * 3 + 1], rp[i * 3 + 2], 1)
  nor[i] = SIMD4(rn[i * 4], rn[i * 4 + 1], rn[i * 4 + 2], 0)
}
let idx = idxB.contents().bindMemory(to: UInt32.self, capacity: ni)

for i in 0..<ni where Int(idx[i]) >= nv { fail("invalid triangle index") }
for i in 0..<(nv * 3) where !rp[i].isFinite { fail("invalid vertex") }
// ---- light ----
func kelvin(_ t: Float) -> SIMD3<Float> {  // Planckian locus, normalised to luminance 1, linear Rec.709
  let T = Double(max(1700, min(25000, t)))
  let x =
    T < 4000
    ? -0.2661239e9 / (T * T * T) - 0.2343589e6 / (T * T) + 0.8776956e3 / T + 0.179910
    : -3.0258469e9 / (T * T * T) + 2.1070379e6 / (T * T) + 0.2226347e3 / T + 0.240390
  let y =
    T < 2222
    ? -1.1063814 * x * x * x - 1.34811020 * x * x + 2.18555832 * x - 0.20219683
    : T < 4000
      ? -0.9549476 * x * x * x - 1.37418593 * x * x + 2.09137015 * x - 0.16748867
      : 3.0817580 * x * x * x - 5.87338670 * x * x + 3.75112997 * x - 0.37001483
  let X = x / y
  let Z = (1 - x - y) / y
  return SIMD3(
    Float(3.2406 * X - 1.5372 - 0.4986 * Z), Float(-0.9689 * X + 1.8758 + 0.0415 * Z),
    Float(0.0557 * X - 0.2040 + 1.0570 * Z)
  ).clamped(lowerBound: .init(repeating: 0.001), upperBound: .init(repeating: 20))
}
struct Light { var a = SIMD4<Float>(), b = SIMD4<Float>(), c = SIMD4<Float>(), d = SIMD4<Float>() }
var bulbAt = [String: Int]()
var shadeAt = [String: Int]()
let portals = scene["portals"] as? [J] ?? []
func vector(_ value: Any?) -> SIMD3<Float> {
  let xyz = nums(value)
  check(xyz.count == 3 && xyz.allSatisfy { $0.isFinite }, "expected a 3D vector")
  return SIMD3(xyz[0], xyz[1], xyz[2])
}
let fade = state["fade"] as? J
let fadeTo = fade?["to"] as? J
if fade != nil && fadeTo == nil { fail("fade.to must be another lighting object") }
let states = [state] + (fadeTo.map { [$0] } ?? [])
struct Set {
  var lights: [Light]
  var sky: [SIMD4<Float>]
  var sun, sunC: SIMD4<Float>
}
let lampIds = Swift.Set(
  states.flatMap { (($0["lamps"] as? J) ?? [:]).filter { num($0.value) > 0 }.map { $0.key } })
let anySky = states.contains { num(($0["sky"] as? J)?["level"]) > 0 }
let anySun = states.contains { $0["sun"] is J }
func lightsOf(_ st: J) -> Set {  // every state lists the same lights in the same order, at its own strength
  var lights = [Light]()
  let sky = st["sky"] as? J ?? [:]
  let lv = num(sky["level"])
  func c(_ k: String) -> SIMD4<Float> {
    let v = nums(sky[k])
    return v.count == 3 ? SIMD4(v[0], v[1], v[2], 0) * lv : SIMD4()
  }
  if anySky {
    for portal in portals {
      let p = vector(portal["p"])
      let u = vector(portal["u"])
      let v = vector(portal["v"])
      let area = cross(u, v)
      check((area * area).sum() > 0, "degenerate window")
      lights.append(
        Light(
          a: SIMD4(0, v.x, v.y, v.z), b: SIMD4(p, 0),
          c: SIMD4(0.86, 0.885, 0.875, 0), d: SIMD4(u, 0)))
    }
  }
  let on = st["lamps"] as? J ?? [:]
  let ks = st["kelvin"] as? J
  for l in scene["lamps"] as? [J] ?? [] {
    let id = l["id"] as! String
    if !lampIds.contains(id) { continue }
    let k = num(on[id])
    let p = nums(l["p"])
    let c = kelvin(num(ks?[id], Double(num(l["kelvin"], 2700))))
    if let u = l["u"] {
      let q = nums(u)
      let v = nums(l["v"])
      bulbAt[id] = lights.count
      lights.append(
        Light(
          a: SIMD4(4, v[0], v[1], v[2]), b: SIMD4(p[0], p[1], p[2], num(l["nits"], 120) * k),
          c: SIMD4(c, 0), d: SIMD4(q[0], q[1], q[2], 0)))
      continue
    }
    let I = num(l["lm"]) * k / (4 * .pi)
    bulbAt[id] = lights.count
    lights.append(
      Light(
        a: SIMD4(1, num(l["radius"], 0.03), 0, 0), b: SIMD4(p[0], p[1], p[2], I), c: SIMD4(c, 0)))
    if l["shade"] as? Bool == true {
      shadeAt[id] = lights.count
      lights.append(
        Light(
          a: SIMD4(2, 0, num(l["T"], 0.07), num(l["R"], 0.55)), b: SIMD4(p[0], p[1], p[2], I),
          c: SIMD4(c, 0),
          d: SIMD4(num(l["top"]), num(l["bottom"]), num(l["height"]), -num(l["shadeOffset"]))))
    }
  }
  var sun = SIMD4<Float>(0, 1, 0, 1)
  var sunC = SIMD4<Float>()
  if let s = (st["sun"] as? J) ?? (states.first { $0["sun"] is J }?["sun"] as? J) {
    let e = num(s["elevation"]) * .pi / 180
    let a = num(s["azimuth"]) * .pi / 180  // azimuth zero points toward +Z
    sun = SIMD4(
      sin(a) * cos(e), sin(e), cos(a) * cos(e), cos(max(0.03, num(s["softness"], 0.4)) * .pi / 180))
    sunC =
      st["sun"] is J ? SIMD4(kelvin(num(s["kelvin"], 4800)) * num(s["lux"], 30000), 0) : SIMD4()
    lights.append(Light(a: SIMD4(3, 0, 0, 0)))
  }
  return Set(lights: lights, sky: [c("zenith"), c("horizon"), c("ground")], sun: sun, sunC: sunC)
}
let sets = states.map(lightsOf)
var lights = sets[0].lights
let lightB = buf(max(1, lights.count) * 64)
lightB.contents().copyMemory(from: lights, byteCount: lights.count * 64)

// ---- materials and textures ----
let kinds = [
  "planks": 1, "wood": 2, "weave": 3, "rug": 4, "stone": 5, "shade": 6, "glass": 7, "paint": 8,
  "steel": 9, "bulb": 10, "texture": 11, "screen": 12, "sheer": 13, "skin": 14, "hair": 15,
  "knit": 16, "rib": 17,
]
var texNames = [String]()
var textures = [MTLTexture]()

let lib: MTLLibrary
do { lib = try dev.makeLibrary(source: richPlaceShader, options: nil) } catch {
  fail("Metal shader compilation failed: " + error.localizedDescription)
}
let pixels = settings["textures"] as? [String: String] ?? [:]
func loadTexture(_ name: String, normal: Bool) -> Int {
  let key = (normal ? "normal:" : "color:") + name
  if let i = texNames.firstIndex(of: key) { return i }
  guard textures.count < 31 else {
    fail("the shader binds 31 textures. Combine textures into an atlas")
  }
  guard let encoded = pixels[name], let data = Data(base64Encoded: encoded),
    let src = CGImageSourceCreateWithData(data as CFData, nil),
    let im = CGImageSourceCreateImageAtIndex(src, 0, nil)
  else { fail("missing texture in assets or unreadable texture") }
  let w = im.width
  let h = im.height
  check(w <= 16384 && h <= 16384, "texture exceeds Metal dimensions")
  let cs = CGColorSpace(name: CGColorSpace.sRGB)!
  let c = resource(
    CGContext(
      data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs,
      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
  c.draw(im, in: CGRect(x: 0, y: 0, width: w, height: h))
  let d = MTLTextureDescriptor.texture2DDescriptor(
    pixelFormat: normal ? .rgba8Unorm : .rgba8Unorm_srgb, width: w, height: h, mipmapped: true)
  let t = resource(dev.makeTexture(descriptor: d))
  t.replace(
    region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: c.data!, bytesPerRow: w * 4)
  let cb = resource(queue.makeCommandBuffer())
  let e = resource(cb.makeBlitCommandEncoder())
  e.generateMipmaps(for: t)
  e.endEncoding()
  cb.commit()
  done(cb)
  texNames.append(key)
  textures.append(t)
  return textures.count - 1
}
var matF = [SIMD4<Float>]()
var matKind = [Int]()
let overrides = state["materials"] as? [String: J] ?? [:]
for (i, m0) in materials.enumerated() {
  var m = m0
  for (k, v) in overrides[m0["name"] as? String ?? ""] ?? [:] { m[k] = v }
  let look = m["look"] as? J ?? [:]
  let c = nums(m["color"])
  check(c.count == 3 && c.allSatisfy { $0.isFinite }, "invalid material color")
  var kind = kinds[look["kind"] as? String ?? ""] ?? 0
  var lamp = -1
  if let id = look["lamp"] as? String {
    lamp = (kind == 10 || kind == 12 ? bulbAt[id] : shadeAt[id]) ?? -1
    if kind == 10 && lamp < 0 { kind = 0 }
  }
  check(
    num(look["pitch"], 0.001) > 0 && num(look["scale"], 1) > 0, "scale and pitch must be positive")
  let tx = (look["texture"] as? String).map { loadTexture($0, normal: false) } ?? -1
  let normal = (look["normal"] as? String).map { loadTexture($0, normal: true) } ?? -1
  matF.append(SIMD4(c[0], c[1], c[2], num(m["rough"])))
  matF.append(SIMD4(num(m["metal"]), Float(kind), num(look["sheen"]), num(look["pitch"], 0.001)))
  matF.append(
    SIMD4(
      Float(tx), num(look["scale"], 1), Float(lamp),
      kind == 13 ? num(look["pass"], 0.35) : Float(i) * 3.7))
  matF.append(
    SIMD4(Float(normal), num(look["relief"], 0.6), look["flip"] as? Bool == true ? 1 : 0, 0))
  matKind.append(kind)
}
let matB = buf(matF.count * 16)
matB.contents().copyMemory(from: matF, byteCount: matF.count * 16)
while textures.count < 31 {
  let t = resource(
    dev.makeTexture(
      descriptor: .texture2DDescriptor(
        pixelFormat: .rgba8Unorm_srgb, width: 1, height: 1, mipmapped: false)))
  textures.append(t)
}
struct Obj {
  var id: String
  var mat, v0, v1, t0, t1: Int
  var move: [Float]?
  var samples: Int?
  var moving: Bool { move != nil || samples != nil }
}
let objects = (scene["objects"] as! [J]).map { o in
  Obj(
    id: o["id"] as! String, mat: o["material"] as! Int, v0: o["v0"] as! Int, v1: o["v1"] as! Int,
    t0: o["t0"] as! Int, t1: o["t1"] as! Int,
    move: (o["move"] as? [NSNumber])?.map { $0.floatValue }, samples: sampleOffsets[o["v0"] as! Int]
  )
}
let triObjB = buf(nt * 4)
let maskB = buf(nt * 4)
let objMatB = buf(objects.count * 8)
let movers = objects.filter { $0.moving }
do {
  let a = triObjB.contents().bindMemory(to: UInt32.self, capacity: nt)
  let m = maskB.contents().bindMemory(to: UInt32.self, capacity: nt)
  let o = objMatB.contents().bindMemory(to: UInt32.self, capacity: objects.count * 2)
  for (i, b) in objects.enumerated() {
    o[i * 2] = UInt32(b.mat)
    o[i * 2 + 1] = b.moving ? 1 : 0
    let k = matKind[b.mat]
    for t in b.t0..<b.t1 {
      a[t] = UInt32(i)
      m[t] = k == 7 ? 2 : k == 10 ? 8 : 1
    }
  }
}

// ---- ray structure ----
let accel = MPSTriangleAccelerationStructure(device: dev)
accel.vertexBuffer = posB
accel.vertexStride = 16
accel.indexBuffer = idxB
accel.indexType = .uInt32
accel.triangleCount = nt
accel.maskBuffer = maskB
if !movers.isEmpty { accel.usage = .refit }
// The scene protocol keeps triangle connectivity fixed for the shot.
// Update the tree bounds after a pose without re-partitioning static geometry.
func refit() {
  let cb = resource(queue.makeCommandBuffer())
  accel.encodeRefit(commandBuffer: cb)
  cb.commit()
  done(cb)
}
let tri = MPSRayIntersector(device: dev)
tri.rayDataType = .originMaskDirectionMaxDistance
tri.rayStride = 32
tri.rayMaskOptions = .primitive
tri.intersectionDataType = .distancePrimitiveIndexCoordinates
let occ = MPSRayIntersector(device: dev)
occ.rayDataType = .originMaskDirectionMaxDistance
occ.rayStride = 32
occ.rayMaskOptions = .primitive
occ.intersectionDataType = .distance
func pose(_ step: Int, _ w: Float = 1, first: Bool = true) {  // step = frame * sub + k; blends with weight to form the mid pose
  for o in movers {
    if let start = o.samples {
      let count = o.v1 - o.v0
      blob.withUnsafeBytes { bytes in
        let offset = start + step * sampleStride
        for j in 0..<count {
          let i = o.v0 + j
          func component(_ axis: Int) -> Float {
            bytes.loadUnaligned(fromByteOffset: offset + 12 * j + 4 * axis, as: Float.self)
          }
          let p = SIMD4(component(0), component(1), component(2), 1)
          check(p.x.isFinite && p.y.isFinite && p.z.isFinite, "invalid deformation")
          pos[i] = first ? p * w : pos[i] + p * w
          nor[i] = bytes.loadUnaligned(
            fromByteOffset: offset + 12 * count + 8 * j, as: SIMD4<Int16>.self)
        }
      }
      continue
    }
    let m = o.move!
    let q = step * 16
    for i in o.v0..<o.v1 {
      let x = rp[i * 3]
      let y = rp[i * 3 + 1]
      let z = rp[i * 3 + 2]
      let p = SIMD4(
        m[q] * x + m[q + 4] * y + m[q + 8] * z + m[q + 12],
        m[q + 1] * x + m[q + 5] * y + m[q + 9] * z + m[q + 13],
        m[q + 2] * x + m[q + 6] * y + m[q + 10] * z + m[q + 14], 1)
      pos[i] = first ? p * w : pos[i] + p * w
      let a = Float(rn[i * 4])
      let b = Float(rn[i * 4 + 1])
      let c = Float(rn[i * 4 + 2])
      let n = SIMD3(
        m[q] * a + m[q + 4] * b + m[q + 8] * c, m[q + 1] * a + m[q + 5] * b + m[q + 9] * c,
        m[q + 2] * a + m[q + 6] * b + m[q + 10] * c)
      let l = max(1, (n * n).sum().squareRoot()) / 32000
      check(l.isFinite, "invalid transformed normal")
      nor[i] = SIMD4(Int16(n.x / l), Int16(n.y / l), Int16(n.z / l), 0)
    }
  }
}

if !movers.isEmpty { pose(0) }
accel.rebuild()

// ---- kernels ----
var pipes = [String: MTLComputePipelineState]()
for n in [
  "raygen", "shade", "unshadow", "endSample", "bakeGen", "bakeShade", "bakeUnshadow", "guide",
  "guideHit", "temporal", "atrous", "compose", "edges", "down", "up", "finish",
] {
  do { pipes[n] = try dev.makeComputePipelineState(function: lib.makeFunction(name: n)!) } catch {
    fail("Metal pipeline \(n): \(error)")
  }
}
struct FrameU {
  var width: UInt32, height: UInt32, y0: UInt32, rows: UInt32, sample: UInt32, spp: UInt32,
    frame: UInt32, nLights: UInt32
  var cell: Float, cellMin: Float
  var hashMask: UInt32, useCache: UInt32
  var bmin: SIMD4<Float>
  var skyZ, skyH, skyG, sun, sunC: SIMD4<Float>
  var seeCap: Float
  var reserved: Float, avgE: Float, pad: Float
}
let hashSize = 1 << 20
let hashB = buf(hashSize * 8)
memset(hashB.contents(), 0, hashSize * 8)
var fu = FrameU(
  width: UInt32(W), height: UInt32(H), y0: 0, rows: 0, sample: 0, spp: UInt32(spp), frame: 0,
  nLights: UInt32(lights.count), cell: cell, cellMin: 0, hashMask: UInt32(hashSize - 1),
  useCache: 1, bmin: SIMD4(bounds[0][0] - 1.5, bounds[0][1] - 0.6, bounds[0][2] - 3, 0),
  skyZ: sets[0].sky[0], skyH: sets[0].sky[1], skyG: sets[0].sky[2], sun: sets[0].sun,
  sunC: sets[0].sunC, seeCap: 12 * 1.2 * pow(2, num((state["picture"] as? J)?["ev100"], 8)),
  reserved: 0, avgE: 0, pad: 0)
let band = 270
let batch = max(W * band, 262144)
let rays = buf(batch * 32)
let srays = buf(batch * 32)
let hits = buf(batch * 16)
let shits = buf(batch * 4)
let paths = buf(batch * 16)
let shadows = buf(batch * 32)
let snap = buf(batch * 36)
var cacheDir = buf(16)
var cacheInd = buf(16)
func bindGeo(_ e: MTLComputeCommandEncoder) {
  for (i, b) in [
    posB, idxB, norB, uvB, colB, triObjB, objMatB, matB, lightB, hashB, cacheDir, cacheInd,
  ].enumerated() { e.setBuffer(b, offset: 0, index: 10 + i) }
  e.setTextures(textures, range: textures.indices)
}
func run(
  _ cb: MTLCommandBuffer, _ name: String, _ w: Int, _ h: Int,
  _ set: (MTLComputeCommandEncoder) -> Void
) {
  let e = resource(cb.makeComputeCommandEncoder())
  let p = pipes[name]!
  e.setComputePipelineState(p)
  set(e)
  let tw = p.threadExecutionWidth
  e.dispatchThreads(
    MTLSize(width: w, height: h, depth: 1),
    threadsPerThreadgroup: MTLSize(width: tw, height: h == 1 ? 1 : 8, depth: 1))
  e.endEncoding()
}
func trace(_ cb: MTLCommandBuffer, _ n: Int) {
  tri.encodeIntersection(
    commandBuffer: cb, intersectionType: .nearest, rayBuffer: rays, rayBufferOffset: 0,
    intersectionBuffer: hits, intersectionBufferOffset: 0, rayCount: n, accelerationStructure: accel
  )
}
func traceShadow(_ cb: MTLCommandBuffer, _ n: Int) {
  occ.encodeIntersection(
    commandBuffer: cb, intersectionType: .any, rayBuffer: srays, rayBufferOffset: 0,
    intersectionBuffer: shits, intersectionBufferOffset: 0, rayCount: n,
    accelerationStructure: accel)
}
func done(_ cb: MTLCommandBuffer) {
  cb.waitUntilCompleted()
  if let e = cb.error { fail("Metal: \(e)") }
}

// ---- bake: light on every fixed surface, kept in cells ----
struct BakePt {
  var x, y, z: Float
  var cell: UInt32
  var nx, ny, nz, pad: Float
}
func hash32(_ v: UInt32) -> UInt32 {
  var x = v
  x ^= x >> 16
  x = x &* 0x7feb_352d
  x ^= x >> 15
  x = x &* 0x846c_a68b
  x ^= x >> 16
  return x
}
func bake() {
  var pts = [BakePt]()
  var count = [UInt8]()
  var rng = UInt32(1)
  func rnd() -> Float {
    rng = rng &* 1_664_525 &+ 1_013_904_223
    return Float(rng >> 8) / 16_777_216
  }
  let hk = hashB.contents().bindMemory(to: UInt32.self, capacity: hashSize * 2)
  func key(_ p: SIMD3<Float>, _ n: SIMD3<Float>) -> UInt32 {
    let q = ((p - SIMD3(fu.bmin.x, fu.bmin.y, fu.bmin.z)) / cell).rounded(.down)
    if q.min() < 0 || q.x > 1023 || q.y > 255 || q.z > 1023 { return 0 }
    let a = SIMD3(abs(n.x), abs(n.y), abs(n.z))
    var ax = a.x > a.y ? (a.x > a.z ? 0 : 2) : (a.y > a.z ? 1 : 2)
    ax = ax * 2 + (n[ax] > 0 ? 1 : 0)
    return 1 + ((UInt32(q.x) << 18 | UInt32(q.y) << 10 | UInt32(q.z)) * 6 + UInt32(ax))
  }
  for o in objects where !o.moving && matKind[o.mat] != 7 && matKind[o.mat] != 10 {
    let thin = matKind[o.mat] == 6 || matKind[o.mat] == 13
    for t in o.t0..<o.t1 {
      let i = (0..<3).map { Int(idx[t * 3 + $0]) }
      let p = i.map { SIMD3(pos[$0].x, pos[$0].y, pos[$0].z) }
      let n = i.map { SIMD3(Float(nor[$0].x), Float(nor[$0].y), Float(nor[$0].z)) }
      let e1 = p[1] - p[0]
      let e2 = p[2] - p[0]
      let cr = SIMD3(
        e1.y * e2.z - e1.z * e2.y, e1.z * e2.x - e1.x * e2.z, e1.x * e2.y - e1.y * e2.x)
      let area = (cr * cr).sum().squareRoot() / 2
      let want = area / (cell * cell / 10)
      check(want.isFinite && want < Float(Int32.max), "check scale and cell spacing")
      var k = Int(want)
      if rnd() < want - Float(k) { k += 1 }
      for _ in 0..<k {
        var u = rnd()
        var v = rnd()
        if u + v > 1 {
          u = 1 - u
          v = 1 - v
        }
        let q = p[0] + e1 * u + e2 * v
        var nn = n[0] * (1 - u - v) + n[1] * u + n[2] * v
        nn /= max(1e-6, (nn * nn).sum().squareRoot())
        for s in thin ? [Float(1), -1] : [Float(1)] {
          let m = nn * s
          let ky = key(q + m * 0.001, m)
          if ky == 0 { continue }
          var h = Int(hash32(ky)) & (hashSize - 1)
          while hk[h * 2] != ky && hk[h * 2] != 0 { h = (h + 1) & (hashSize - 1) }
          if hk[h * 2] == 0 {
            check(count.count < hashSize - 1, "increase cell size to cover the scene")
            hk[h * 2] = ky
            hk[h * 2 + 1] = UInt32(count.count)
            count.append(0)
          }
          let c = Int(hk[h * 2 + 1])
          if count[c] < 8 {
            count[c] += 1
            pts.append(
              BakePt(
                x: q.x, y: q.y, z: q.z, cell: UInt32(c), nx: m.x, ny: m.y, nz: m.z,
                pad: matKind[o.mat] == 6 ? 1 : 0))
          }
        }
      }
    }
  }
  let nc = count.count
  let np = pts.count
  let ptB = buf(np * 32)
  let pI = buf(np * 16)
  let pD = buf(np * 16)
  if np > 0 { ptB.contents().copyMemory(from: pts, byteCount: np * 32) }
  cacheDir = buf(nc * 16)
  cacheInd = buf(nc * 16)
  let cd = cacheDir.contents().bindMemory(to: SIMD4<Float>.self, capacity: nc)
  let ci = cacheInd.contents().bindMemory(to: SIMD4<Float>.self, capacity: nc)
  let a = pI.contents().bindMemory(to: SIMD4<Float>.self, capacity: np)
  let b = pD.contents().bindMemory(to: SIMD4<Float>.self, capacity: np)
  memset(cd, 0, nc * 16)
  memset(ci, 0, nc * 16)
  let passes = [16, 16, 16, 16, 32, 32, 32, 256]
  for (it, n) in passes.enumerated() {
    memset(a, 0, np * 16)
    memset(b, 0, np * 16)
    var o = 0
    while o < np {
      let m = min(batch, np - o)
      var s = 0
      while s < n {
        let cb = resource(queue.makeCommandBuffer())
        for q in s..<min(n, s + 8) {
          var C = SIMD4<UInt32>(UInt32(o), UInt32(q), UInt32(it * 1000 + 17), 0)
          run(cb, "bakeGen", m, 1) {
            $0.setBytes(&fu, length: MemoryLayout<FrameU>.stride, index: 0)
            $0.setBuffer(ptB, offset: 0, index: 1)
            $0.setBuffer(rays, offset: 0, index: 2)
            $0.setBytes(&C, length: 16, index: 3)
          }
          trace(cb, m)
          run(cb, "bakeShade", m, 1) {
            bindGeo($0)
            $0.setBytes(&fu, length: MemoryLayout<FrameU>.stride, index: 0)
            $0.setBuffer(ptB, offset: 0, index: 1)
            $0.setBuffer(rays, offset: 0, index: 2)
            $0.setBytes(&C, length: 16, index: 3)
            $0.setBuffer(hits, offset: 0, index: 4)
            $0.setBuffer(srays, offset: 0, index: 5)
            $0.setBuffer(shadows, offset: 0, index: 6)
            $0.setBuffer(pI, offset: 0, index: 7)
          }
          traceShadow(cb, m)
          run(cb, "bakeUnshadow", m, 1) {
            $0.setBuffer(ptB, offset: 0, index: 1)
            $0.setBuffer(srays, offset: 0, index: 2)
            $0.setBytes(&C, length: 16, index: 3)
            $0.setBuffer(shits, offset: 0, index: 4)
            $0.setBuffer(shadows, offset: 0, index: 6)
            $0.setBuffer(pD, offset: 0, index: 7)
          }
        }
        cb.commit()
        done(cb)
        s += 8
      }
      o += m
    }
    memset(cd, 0, nc * 16)
    memset(ci, 0, nc * 16)
    for i in 0..<np where a[i].w > Float(n) * 0.35 {
      let c = Int(pts[i].cell)
      ci[c] += a[i]
      cd[c] += SIMD4(b[i].x, b[i].y, b[i].z, a[i].w)
    }
    for c in 0..<nc {
      if ci[c].w > 0 {
        ci[c] /= ci[c].w
        cd[c] /= cd[c].w
      }
    }
    var mean = 0.0
    for c in 0..<nc { mean += Double(ci[c].y + cd[c].y) }
    fu.avgE = Float(mean / Double(max(1, nc)))
  }
}
func apply(_ s: Set) {
  lightB.contents().copyMemory(from: s.lights, byteCount: s.lights.count * 64)
  fu.skyZ = s.sky[0]
  fu.skyH = s.sky[1]
  fu.skyG = s.sky[2]
  fu.sun = s.sun
  fu.sunC = s.sunC
}
var caches = [(MTLBuffer, MTLBuffer, Float)]()
for (i, s) in sets.enumerated() {
  apply(s)
  if i > 0 { memset(hashB.contents(), 0, hashSize * 8) }
  // Moving pieces stand where they are when this state applies: the first at its start, the second once the fade is over. "bakeFrame" overrides.
  if !movers.isEmpty {
    pose(
      max(
        0,
        min(
          camsAll.count / sub - 1,
          Int(
            min(
              Float(total),
              max(0, num(states[i]["bakeFrame"], i == 0 ? 0 : Double(num(fade?["until"]))))))))
        * sub)
    refit()
  }
  bake()
  caches.append((cacheDir, cacheInd, fu.avgE))
}
// Light adds up, so any moment of a fade is an exact blend of the two bakes. No bake per frame.
var mixAt: Float = -1
func setMix(_ u: Float) {
  if sets.count < 2 || u == mixAt { return }
  mixAt = u
  let a = sets[0]
  let b = sets[1]
  var l = a.lights
  for i in 0..<l.count {
    l[i].b.w = l[i].a.x == 0 ? l[i].b.w : a.lights[i].b.w + (b.lights[i].b.w - a.lights[i].b.w) * u
    l[i].c += (b.lights[i].c - a.lights[i].c) * u
  }
  apply(
    Set(
      lights: l, sky: zip(a.sky, b.sky).map { $0 + ($1 - $0) * u }, sun: a.sun,
      sunC: a.sunC + (b.sunC - a.sunC) * u))
  if caches.count == 2 {
    let n = caches[0].0.length / 16
    if cacheDir === caches[1].0 || cacheDir === caches[0].0 {
      cacheDir = buf(n * 16)
      cacheInd = buf(n * 16)
    }
    let o = [cacheDir, cacheInd].map {
      $0.contents().bindMemory(to: SIMD4<Float>.self, capacity: n)
    }
    let p = [caches[0].0, caches[0].1, caches[1].0, caches[1].1].map {
      $0.contents().bindMemory(to: SIMD4<Float>.self, capacity: n)
    }
    for i in 0..<n {
      o[0][i] = p[0][i] + (p[2][i] - p[0][i]) * u
      o[1][i] = p[1][i] + (p[3][i] - p[1][i]) * u
    }
    fu.avgE = caches[0].2 + (caches[1].2 - caches[0].2) * u
  }
}
func mixOf(_ frame: Int) -> Float {
  guard let f = fade else { return 0 }
  let a = num(f["from"])
  let b = num(f["until"])
  let x = max(0, min(1, (Float(frame) - a) / max(1, b - a)))
  return x * x * (3 - 2 * x)
}
// ---- frames ----
struct Cam {
  var eye = SIMD4<Float>(), r = SIMD4<Float>(), u = SIMD4<Float>(), f = SIMD4<Float>(),
    lens = SIMD4<Float>()
}
func norm(_ v: SIMD3<Float>) -> SIMD3<Float> {
  let length = (v * v).sum().squareRoot()
  return length > 0 ? v / length : SIMD3(1, 0, 0)
}
func cross(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> SIMD3<Float> {
  SIMD3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
}
func camera(_ frame: Int, _ u: Float) -> Cam {
  let a = camsAll[frame * sub]
  let b = camsAll[frame * sub + sub - 1]
  let k = sub > 1 ? 0.5 + (u - 0.5) * Float(sub) / Float(sub - 1) : 0
  let c = zip(a, b).map { $0 + ($1 - $0) * k }
  let e = SIMD3(c[0], c[1], c[2])
  let f = norm(SIMD3(c[3], c[4], c[5]) - e)
  let r = norm(cross(f, SIMD3(0, 1, 0)))
  let up = cross(r, f)
  let h = tan(c[6] * .pi / 360)
  return Cam(
    eye: SIMD4(e, 0), r: SIMD4(r * h * Float(W) / Float(H), 0), u: SIMD4(up * h, 0), f: SIMD4(f, 0),
    lens: SIMD4(c[8], c[7], 2 * h / Float(H), 0))
}
let N = W * H
let accD = buf(N * 16)
let accS = buf(N * 16)
let accX = buf(N * 80)
var gA = buf(N * 48)
var gB = buf(N * 48)
var hist = [buf(N * 16), buf(N * 16), buf(N * 16)]
var next = [buf(N * 16), buf(N * 16), buf(N * 16)]
var work = [buf(N * 16), buf(N * 16), buf(N * 16)]
var work2 = [buf(N * 16), buf(N * 16), buf(N * 16)]
var haveHist = false
var oldCam = Cam()
struct Filt {
  var width: UInt32, height: UInt32, step: UInt32
  var spp: Float
  var hist: UInt32
  var maxN: Float, clip: Float
  var iter: UInt32
}
struct Post {
  var width: UInt32, height: UInt32
  var exposure: Float, spp: Float
  var wb: SIMD4<Float>
  var bloom: Float, vignette: Float, grain: Float, contrast: Float
  var frame: UInt32, mode: UInt32
  var sat: Float, pad: Float
}
func tex(_ w: Int, _ h: Int) -> MTLTexture {
  let d = MTLTextureDescriptor.texture2DDescriptor(
    pixelFormat: .rgba16Float, width: w, height: h, mipmapped: false)
  d.usage = [.shaderRead, .shaderWrite]
  d.storageMode = .private
  return resource(dev.makeTexture(descriptor: d))
}
let hdr0 = tex(W, H)
let hdr = tex(W, H)
var downs = [MTLTexture]()
var ups = [MTLTexture]()
do {
  var w = W / 2
  var h = H / 2
  while w > 0 && h > 8 && downs.count < 7 {
    downs.append(tex(w, h))
    ups.append(tex(w, h))
    w /= 2
    h /= 2
  }
}
let outB = buf(N * 4)
func picture(_ u: Float) -> Post {  // exposure and white balance follow the light like a camera would, blended in stops and mireds
  let a = state["picture"] as? J ?? [:]
  let b = fadeTo?["picture"] as? J ?? a
  func v(_ k: String, _ d: Double) -> Float { num(a[k], d) + (num(b[k], d) - num(a[k], d)) * u }
  let m = 1e6 / num(a["whiteKelvin"], 5600) * (1 - u) + 1e6 / num(b["whiteKelvin"], 5600) * u
  let wk = kelvin(1e6 / m)
  let wb = SIMD3<Float>(repeating: 1) / wk
  let wl = wb.x * 0.2126 * wk.x + wb.y * 0.7152 * wk.y + wb.z * 0.0722 * wk.z
  let e = 1.2 * pow(2, v("ev100", 8))
  fu.seeCap = 12 * e
  return Post(
    width: UInt32(W), height: UInt32(H), exposure: 1 / e, spp: Float(spp),
    wb: SIMD4(wb / wl * SIMD3(1, v("tint", 1), 1), 0), bloom: v("bloom", 0.05),
    vignette: v("vignette", 0.10), grain: v("grain", 0.012), contrast: v("contrast", 1.12),
    frame: 0, mode: 0, sat: v("saturation", 1.1), pad: 0)
}

func render(_ frame: Int, seed: Int) {
  let u = mixOf(frame)
  let fading = fade != nil && (u > 0 && u < 1 || mixOf(frame - 1) != u)
  setMix(u)
  let post = picture(u)
  let moving = !movers.isEmpty
  memset(accD.contents(), 0, N * 16)
  memset(accS.contents(), 0, N * 16)
  memset(accX.contents(), 0, N * 80)
  fu.frame = UInt32(seed)
  let groups = moving ? sub : 1
  // Bound in-flight work and check every batch before reusing this pose.
  var pending = [MTLCommandBuffer]()
  for grp in 0..<groups {
    if moving {
      pose(frame * sub + grp)
      refit()
    }
    for y0 in stride(from: 0, to: H, by: band) {
      let rows = min(band, H - y0)
      let n = W * rows
      fu.y0 = UInt32(y0)
      fu.rows = UInt32(rows)
      for s in spp * grp / groups..<spp * (grp + 1) / groups {
        fu.sample = UInt32(s)
        var cam = camera(frame, (Float(s) + 0.5) / Float(spp))
        let cb = resource(queue.makeCommandBuffer())
        func common(_ e: MTLComputeCommandEncoder) {
          e.setBytes(&fu, length: MemoryLayout<FrameU>.stride, index: 0)
          e.setBuffer(accD, offset: 0, index: 7)
          e.setBuffer(accS, offset: 0, index: 8)
          e.setBuffer(accX, offset: 0, index: 9)
        }
        run(cb, "raygen", W, rows) {
          common($0)
          $0.setBytes(&cam, length: 80, index: 1)
          $0.setBuffer(rays, offset: 0, index: 2)
          $0.setBuffer(paths, offset: 0, index: 3)
          $0.setBuffer(snap, offset: 0, index: 4)
        }
        for _ in 0..<4 {
          trace(cb, n)
          run(cb, "shade", W, rows) {
            bindGeo($0)
            common($0)
            $0.setBytes(&cam, length: 80, index: 1)
            $0.setBuffer(rays, offset: 0, index: 2)
            $0.setBuffer(paths, offset: 0, index: 3)
            $0.setBuffer(hits, offset: 0, index: 4)
            $0.setBuffer(srays, offset: 0, index: 5)
            $0.setBuffer(shadows, offset: 0, index: 6)
          }
          traceShadow(cb, n)
          run(cb, "unshadow", W, rows) {
            common($0)
            $0.setBuffer(srays, offset: 0, index: 1)
            $0.setBuffer(shits, offset: 0, index: 2)
            $0.setBuffer(shadows, offset: 0, index: 3)
          }
        }
        run(cb, "endSample", W, rows) {
          common($0)
          $0.setBuffer(snap, offset: 0, index: 4)
        }
        cb.commit()
        pending.append(cb)
        if pending.count == 3 { done(pending.removeFirst()) }
      }
    }
    pending.forEach(done)
    pending.removeAll(keepingCapacity: true)
  }
  if moving {
    for g in 0..<sub { pose(frame * sub + g, 1 / Float(sub), first: g == 0) }
    refit()
  }
  if !haveHist { prevB.contents().copyMemory(from: posB.contents(), byteCount: nv * 16) }
  var cam = camera(frame, 0.5)
  for y0 in stride(from: 0, to: H, by: band) {
    let rows = min(band, H - y0)
    let cb = resource(queue.makeCommandBuffer())
    fu.y0 = UInt32(y0)
    run(cb, "guide", W, rows) {
      $0.setBytes(&fu, length: MemoryLayout<FrameU>.stride, index: 0)
      $0.setBytes(&cam, length: 80, index: 1)
      $0.setBuffer(rays, offset: 0, index: 2)
    }
    trace(cb, W * rows)
    run(cb, "guideHit", W, rows) {
      bindGeo($0)
      $0.setBytes(&fu, length: MemoryLayout<FrameU>.stride, index: 0)
      $0.setBytes(&cam, length: 80, index: 1)
      $0.setBuffer(rays, offset: 0, index: 2)
      $0.setBuffer(hits, offset: 0, index: 4)
      $0.setBuffer(gA, offset: 0, index: 5)
      $0.setBuffer(prevB, offset: 0, index: 6)
    }
    cb.commit()
    done(cb)
  }
  let cb = resource(queue.makeCommandBuffer())
  var f = Filt(
    width: UInt32(W), height: UInt32(H), step: 1, spp: Float(spp), hist: haveHist ? 1 : 0, maxN: 32,
    clip: moving || fading ? 1 : 0, iter: 0)
  if !haveHist { oldCam = cam }
  run(cb, "temporal", W, H) { e in
    e.setBytes(&f, length: 32, index: 0)
    e.setBytes(&cam, length: 80, index: 1)
    e.setBytes(&oldCam, length: 80, index: 2)
    for (i, b) in [
      accD, accS, accX, gA, gB, hist[0], hist[1], hist[2], next[0], next[1], next[2], objMatB,
    ].enumerated() { e.setBuffer(b, offset: 0, index: 3 + i) }
  }
  var src = next
  var dst = work
  let passes = 5
  for k in 0..<passes {
    f.step = 1 << UInt32(k)
    f.iter = UInt32(k)
    run(cb, "atrous", W, H) { e in
      e.setBytes(&f, length: 32, index: 0)
      e.setBytes(&cam, length: 80, index: 1)
      for (i, b) in [src[0], src[1], src[2], gA, accX, dst[0], dst[1], dst[2]].enumerated() {
        e.setBuffer(b, offset: 0, index: 2 + i)
      }
    }
    src = dst
    dst = k % 2 == 0 ? work2 : work
  }
  var p = post
  p.frame = UInt32(seed)
  run(cb, "compose", W, H) { e in
    e.setBytes(&p, length: MemoryLayout<Post>.stride, index: 0)
    for (i, b) in [src[0], src[1], accD, accX, accS, gA].enumerated() {
      e.setBuffer(b, offset: 0, index: 1 + i)
    }
    e.setTexture(hdr0, index: 0)
  }
  run(cb, "edges", W, H) { e in
    e.setBytes(&p, length: MemoryLayout<Post>.stride, index: 0)
    for (i, b) in [accD, accX, accS, gA].enumerated() { e.setBuffer(b, offset: 0, index: 3 + i) }
    e.setTexture(hdr0, index: 0)
    e.setTexture(hdr, index: 1)
  }
  var prev = hdr
  for d in downs {
    run(cb, "down", d.width, d.height) {
      $0.setTexture(prev, index: 0)
      $0.setTexture(d, index: 1)
    }
    prev = d
  }
  var glow = downs.last!
  for i in (0..<downs.count - 1).reversed() {
    let g = glow
    run(cb, "up", ups[i].width, ups[i].height) {
      $0.setTexture(g, index: 0)
      $0.setTexture(downs[i], index: 1)
      $0.setTexture(ups[i], index: 2)
    }
    glow = ups[i]
  }
  run(cb, "finish", W, H) {
    $0.setBytes(&p, length: MemoryLayout<Post>.stride, index: 0)
    $0.setTexture(hdr, index: 0)
    $0.setTexture(glow, index: 1)
    $0.setBuffer(outB, offset: 0, index: 1)
  }
  cb.commit()
  done(cb)
  swap(&hist, &next)
  swap(&gA, &gB)
  oldCam = cam
  haveHist = true
  prevB.contents().copyMemory(from: posB.contents(), byteCount: nv * 16)
}

if caches.count == 2 {
  check(
    caches[0].0.length == caches[1].0.length, "lighting states have incompatible surface caches")
}
let stream = FileHandle.standardOutput
for i in 0..<warm { autoreleasepool { render(0, seed: i + total) } }
for i in 0..<total {
  autoreleasepool {
    render(i, seed: i)
    do {
      try stream.write(
        contentsOf: Data(bytesNoCopy: outB.contents(), count: N * 4, deallocator: .none))
    } catch { fail("encoder closed") }
  }
}
