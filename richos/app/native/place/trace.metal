#include <metal_stdlib>
using namespace metal;
// Path tracer for RichPlace. Metres, y up, light in cd/m2 (camera exposure is applied at the end).
struct Ray {
  packed_float3 o;
  uint mask;
  packed_float3 d;
  float tmax;
};
struct Hit {
  float t;
  uint prim;
  float u, v;
};
struct Mat {
  float4 a, b, c;
  float4 relief; // normal map index, strength, flip V, reserved
}; // a: rgb rough | b: metal kind sheen pitch | c: texture scale lamp seed
struct Light {
  float4 a, b, c, d;
}; // see main.swift
struct Cam {
  float4 eye, r, u, f;
  float4 lens;
}; // r,u scaled by tan(half fov); lens: aperture radius, focus, pixel angle
struct Frame {
  uint width, height, y0, rows;
  uint sample, spp, frame, nLights;
  float cell, cellMin;
  uint hashMask, useCache;
  float4 bmin;
  float4 skyZ, skyH, skyG;
  float4 sun, sunC;
  float seeCap;
  float reserved, avgE, pad;
};
struct Path {
  packed_float3 thr;
  uint flags;
};
struct Shadow {
  packed_float3 d;
  float pad;
  packed_float3 s;
  float pad2;
};
constant uint K_PLAIN = 0, K_PLANKS = 1, K_WOOD = 2, K_WEAVE = 3, K_RUG = 4, K_STONE = 5, K_SHADE = 6,
              K_GLASS = 7, K_PAINT = 8, K_STEEL = 9, K_BULB = 10, K_TEX = 11, K_SCREEN = 12,
              K_SHEER = 13, K_SKIN = 14, K_HAIR = 15, K_KNIT = 16, K_RIB = 17;
constant uint F_DEAD = 1, F_PRIMARY = 2, F_SPEC = 4, F_OUTSIDE = 8, F_SHARP = 16, F_DEPTH = 256;
inline float lum(float3 c) { return dot(c, float3(.2126, .7152, .0722)); }
inline uint hash(uint x) {
  x ^= x >> 16;
  x *= 0x7feb352du;
  x ^= x >> 15;
  x *= 0x846ca68bu;
  x ^= x >> 16;
  return x;
}
inline uint hash2(uint a, uint b) {
  return hash(a ^ (b * 0x9e3779b9u + 0x7f4a7c15u + (a << 6) + (a >> 2)));
}
inline float h1(int i) { return float(hash(uint(i)) >> 8) / 16777216.; }
inline float h21(int2 p) { return float(hash2(uint(p.x), uint(p.y)) >> 8) / 16777216.; }
inline uint lk(uint x, uint s) {
  x += s;
  x ^= x * 0x6c50b47cu;
  x ^= x * 0xb82f1e52u;
  x ^= x * 0xc7afe638u;
  x ^= x * 0x8d22f6e6u;
  return x;
}
inline uint nus(uint x, uint s) { return reverse_bits(lk(reverse_bits(x), s)); }
// Owen-scrambled Sobol pairs (Burley 2020). Even coverage across the samples of one pixel.
inline float2 rnd(uint seed, uint index, uint dim) {
  uint s = hash2(seed, dim), i = nus(index, s), y = 0, v = 1u << 31;
  uint x = reverse_bits(i);
  for (uint k = i; k; k >>= 1, v ^= v >> 1)
    if (k & 1)
      y ^= v;
  return min(float2(nus(x, hash2(s, 1)), nus(y, hash2(s, 2))) * 2.3283064365386963e-10,
             float2(.99999994));
}
inline float vnoise(float2 p) {
  float2 i = floor(p), f = p - i;
  f = f * f * (3 - 2 * f);
  int2 q = int2(i);
  return mix(mix(h21(q), h21(q + int2(1, 0)), f.x), mix(h21(q + int2(0, 1)), h21(q + int2(1, 1)), f.x),
             f.y) *
             2 -
         1;
}
inline void basis(float3 n, thread float3 &t, thread float3 &b) {
  float s = n.z >= 0 ? 1. : -1., a = -1 / (s + n.z), c = n.x * n.y * a;
  t = float3(1 + s * n.x * n.x * a, s * c, -s * n.x);
  b = float3(c, s + n.y * n.y * a, -n.y);
}
inline float3 cosDir(float3 n, float2 r) {
  float3 t, b;
  basis(n, t, b);
  float p = 6.2831853 * r.x, s = sqrt(r.y);
  return normalize(t * (cos(p) * s) + b * (sin(p) * s) + n * sqrt(max(0., 1 - r.y)));
}

constexpr sampler rep(address::repeat, filter::linear, mip_filter::linear);
typedef array<texture2d<float>, 31> Tex;

struct Geo {
  device const packed_float4 *pos;
  device const uint *idx;
  device const short4 *nor;
  device const packed_float2 *uv;
  device const uchar4 *col;
  device const uint *triObj;
  device const uint *objMat;
};
#define GEO                                                                                            \
  device const packed_float4 *gPos [[buffer(10)]], device const uint *gIdx [[buffer(11)]],             \
      device const short4 *gNor [[buffer(12)]], device const packed_float2 *gUv [[buffer(13)]],        \
      device const uchar4 *gCol [[buffer(14)]], device const uint *gObj [[buffer(15)]],                \
      device const uint2 *gObjMat [[buffer(16)]], device const Mat *mats [[buffer(17)]],               \
      device const Light *lights [[buffer(18)]], device const uint *hKey [[buffer(19)]],               \
      device const float4 *cacheDir [[buffer(20)]], device const float4 *cacheInd [[buffer(21)]],      \
      Tex tex [[texture(0)]]
struct Surf {
  float3 p, ng, n, ns;
  float2 uv;
  float3 base;
  float rough, metal, sheen;
  uint kind, obj;
  bool moving, back;
  int lamp;
  float trans;
  float t, pass;
  float3 tan;
};

inline float weaveH(float2 q, float p) { // plain weave, height in thread units
  float2 c = q / p;
  int2 i = int2(floor(c));
  float2 f = c - floor(c) - .5;
  bool over = ((i.x + i.y) & 1) == 0;
  float a = cos(f.x * 3.14159) * (over ? 1. : .35), b = cos(f.y * 3.14159) * (over ? .35 : 1.);
  float w = 1 + .35 * (h1(i.x * 7 + 3) - .5), e = 1 + .35 * (h1(i.y * 13 + 77) - .5);
  return max(a * w, b * e);
}
inline float rugH(float2 q, float p) { // chunky flat weave: thick weft ribs crossing thin warps
  float2 c = float2(q.x / (p * 1.35), q.y / p);
  float row = floor(c.y);
  c.x += .5 * fract(row * .5) * 2;
  float2 f = fract(c) - .5;
  float g = h21(int2(int(floor(c.x)), int(row)));
  return sqrt(max(0., 1 - 3.6 * f.y * f.y)) * (.55 + .45 * cos(f.x * 6.28318)) * (.8 + .4 * g);
}
inline float ribH(float x, float p) { return smoothstep(-.35, .35, sin(6.28318 * x / (p * 4))); }
inline float knitH(float2 q, float p, bool rib, float k, float kr) {
  float c = fract(q.x / p) - .5, a = abs(c);
  float v = fract(q.y / (p * .78) + a * 1.15) - .5;
  float arm = 1 - pow(saturate(abs(a - .25) / .25), 2.);
  float h = k * sqrt(max(0., arm)) * (.55 + .45 * cos(6.28318 * v));
  if (rib)
    h += 1.6 * kr * ribH(q.x, p);
  return h;
}
inline void surface(Geo g, Hit h, float3 rd, float foot, constant Mat *unused, device const Mat *mats,
                    device const uint2 *objMat, Tex tex, bool cheap, thread Surf &s) {
  uint i0 = g.idx[h.prim * 3], i1 = g.idx[h.prim * 3 + 1], i2 = g.idx[h.prim * 3 + 2];
  float u = h.u, v = h.v, w = 1 - u - v;
  float3 a = float4(g.pos[i0]).xyz, b = float4(g.pos[i1]).xyz, c = float4(g.pos[i2]).xyz;
  s.p = a * u + b * v + c * w;
  s.t = h.t;
  float3 cr = cross(b - a, c - a);
  s.ng = normalize(cr);
  float3 n = float3(g.nor[i0].xyz) * u + float3(g.nor[i1].xyz) * v + float3(g.nor[i2].xyz) * w;
  n = length_squared(n) > 1 ? normalize(n) : s.ng;
  float2 ua = float2(g.uv[i0]), ub = float2(g.uv[i1]), uc = float2(g.uv[i2]);
  s.uv = ua * u + ub * v + uc * w;
  s.obj = g.triObj[h.prim];
  uint2 om = objMat[s.obj];
  Mat m = mats[om.x];
  s.moving = om.y != 0;
  s.back = dot(s.ng, rd) > 0;
  if (s.back) {
    s.ng = -s.ng;
  }
  if (dot(n, s.ng) < 0)
    n = -n;
  s.ns = n;
  s.n = n;
  float3 vc = float3(g.col[i0].xyz) * u + float3(g.col[i1].xyz) * v + float3(g.col[i2].xyz) * w;
  vc /= 255.;
  s.base = m.a.rgb * vc;
  s.rough = m.a.w;
  s.metal = m.b.x;
  s.kind = uint(m.b.y);
  s.sheen = m.b.z;
  s.lamp = int(m.c.z);
  s.trans = 1;
  s.pass = s.kind == K_SHEER ? m.c.w : 0;
  float2 q = s.uv;
  float seed = s.kind == K_SHEER ? 1.7 : m.c.w;
  int ti = int(m.c.x);
  if (cheap) {
    if (s.kind == K_PLANKS)
      s.base = float3(.235, .196, .162);
    else if (s.kind == K_WOOD && ti >= 0)
      s.base *= tex[ti].sample(rep, float2(.5), level(9)).rgb;
    else if (s.kind == K_STONE)
      s.base = float3(.62, .6, .57);
    return;
  }
  // Tangent frame in metres for the relief.
  float3 e1 = b - a, e2 = c - a;
  float2 d1 = ub - ua, d2 = uc - ua;
  float det = d1.x * d2.y - d1.y * d2.x;
  float3 T, B;
  if (abs(det) > 1e-12) {
    T = (e1 * d2.y - e2 * d1.y) / det;
    B = (e2 * d1.x - e1 * d2.x) / det;
  } else
    basis(n, T, B);
  float2 grad = 0;
  float ca = max(.12, abs(dot(rd, s.ng)));
  float fp = foot * h.t / sqrt(ca);
  if (s.kind == K_WEAVE || s.kind == K_SHADE || s.kind == K_SHEER) {
    float p = s.kind == K_SHADE ? .0009 : m.b.w, k = 1 - smoothstep(.35, .9, fp / p);
    float sl =
        0; // slubs: long thin irregular threads both ways, each octave dropped before it would crawl
    float4 oct = float4(1 / .0013, 1 / .0026, 1 / .0055, 1 / .012);
    for (int o = 0; o < 4; o++) {
      float f = oct[o], fade = 1 - smoothstep(.4, .9, fp * f);
      if (fade <= 0)
        continue;
      float amp = o == 0 ? .13 : o == 1 ? .10 : o == 2 ? .045 : .012;
      float2 w = q + .0016 * float2(vnoise(q.yx * 23 + o), vnoise(q.yx * 19 - o));
      float u = vnoise(float2(w.x * f * .06 + seed, w.y * f)),
            v2 = vnoise(float2(w.x * f + 31, w.y * f * .09 - seed));
      sl += fade * amp * (u * .95 + v2 * .55 + .35 * u * v2);
    }
    sl += .02 * vnoise(q * 9 + seed);
    if (k > 0) {
      float e = p * .2, h0 = weaveH(q, p), hx = weaveH(q + float2(e, 0), p),
            hy = weaveH(q + float2(0, e), p);
      grad = k * .22 * float2(hx - h0, hy - h0) / .2;
      s.base *= mix(1., .72 + .36 * h0, k);
    }
    s.base *= 1 + sl;
    s.trans = max(.3, 1 + 1.5 * sl);
  } else if (s.kind == K_RUG) {
    float p = m.b.w, k = 1 - smoothstep(.3, .75, fp / p);
    float e = p * .12, h0 = rugH(q, p), hx = rugH(q + float2(e, 0), p), hy = rugH(q + float2(0, e), p);
    grad = k * .42 * float2(hx - h0, hy - h0) / .12 * .35;
    s.base *= mix(.86, .5 + .62 * h0, k);
    // Two woven bands at each end and a slow tonal drift.
    float zz = abs(q.y - 5);
    float band =
        smoothstep(.002, 0., abs(zz - 1.06) - .022) + smoothstep(.002, 0., abs(zz - .985) - .009);
    s.base = mix(s.base, s.base * float3(.62, .40, .27), saturate(band) * .8);
    s.base *= 1 + .05 * vnoise(q * 3.1) + .045 * vnoise(float2(q.x * 2, floor(q.y / p) * 1.7));
  } else if (s.kind == K_PLANKS) {
    float2 w2 = s.p.xz;
    float W = .178, L = 1.22;
    int row = int(floor(w2.x / W));
    float zo = h1(row * 31 + 9) * L;
    float zc = (w2.y + zo) / L;
    int pi = int(floor(zc));
    float2 f = float2(fract(w2.x / W) * W, fract(zc) * L);
    int id = int(hash2(uint(row), uint(pi + 1000)) & 0xffff);
    float r1 = h1(id), r2 = h1(id + 7919), r3 = h1(id + 104729);
    float2 tq = float2(f.y / m.c.y + r1, (f.x * (r3 < .5 ? 1 : -1)) / m.c.y + r2);
    float lod = max(0., log2(fp * 1024 / m.c.y));
    float3 tx = ti >= 0 ? tex[ti].sample(rep, tq, level(lod)).rgb : float3(.3);
    float3 av = ti >= 0 ? tex[ti].sample(rep, float2(.5), level(9)).rgb : float3(.3);
    float3 d = tx / av;
    d = mix(float3(lum(d)), d, .45);
    d = pow(max(d, .02), 1.35);
    s.base = float3(.235, .196, .162) * d * (.86 + .28 * r2) * mix(float3(1), float3(1.05, 1, .93), r3);
    float ex = min(f.x, W - f.x), ez = min(f.y, L - f.y), gw = .0006, k = 1 - smoothstep(.0, .0045, fp);
    float gx = 1 - smoothstep(gw, gw + max(fp, .0006), ex),
          gz = 1 - smoothstep(gw, gw + max(fp, .0006), ez);
    s.base *= 1 - .72 * saturate(max(gx, gz) * min(1., .0016 / max(fp, .0016) + .25));
    float bv = .0022;
    if (ex < bv)
      grad.x += k * .16 * (1 - ex / bv) * (f.x < W * .5 ? -1. : 1.) * -1;
    if (ez < bv)
      grad.y += k * .16 * (1 - ez / bv) * (f.y < L * .5 ? -1. : 1.) * -1;
    grad += .0035 * float2(vnoise(float2(w2.x * 14, w2.y * 2) + r1 * 50),
                           vnoise(float2(w2.x * 5, w2.y * 3) + r2 * 50));
    s.rough = clamp(s.rough + .10 * (1 - lum(d)), .2, .7);
    T = float3(1, 0, 0);
    B = float3(0, 0, 1);
  } else if (s.kind == K_WOOD && ti >= 0) {
    float lod = max(0., log2(fp * 1024 / m.c.y));
    float2 tq = q / m.c.y;
    float3 tx = tex[ti].sample(rep, tq, level(lod)).rgb;
    s.base *= tx * float3(1.12, 1.04, .92);
    float e = .0012, k = 1 - smoothstep(.5, 1.5, fp / e);
    float l0 = lum(tx);
    if (k > 0) {
      float ly = lum(tex[ti].sample(rep, tq + float2(0, e / m.c.y), level(lod)).rgb);
      grad.y = -.35 * k * (ly - l0);
    }
    s.rough = clamp(s.rough + .35 * (.2 - l0), .25, .6);
  } else if (s.kind == K_SKIN && ti >= 0) { // scale = metres across the whole map
    float sz = m.c.y, lod = max(0., log2(fp * 2048 / sz) - .4);
    float2 tq = float2(q.x, 1 - q.y);
    float3 tx = tex[ti].sample(rep, tq, level(lod)).rgb;
    s.base *= tx;
    float2 w = q * sz;
    float k = 1 - smoothstep(.4, 1.1, fp / .0011),
          k2 = 1 - smoothstep(.4, 1.1, fp / .0035); // pores and the fine criss-cross of real skin,
                                                    // dropped before they could crawl
    grad = k * .085 * float2(vnoise(w * 950), vnoise(w * 950 + 57)) +
           k2 * .05 * float2(vnoise(w * float2(330, 210) + 9), vnoise(w * float2(210, 330) + 31));
    float e = 1.6 / 2048, l0 = lum(tx),
          lx = lum(tex[ti].sample(rep, tq + float2(e, 0), level(lod)).rgb),
          ly = lum(tex[ti].sample(rep, tq - float2(0, e), level(lod)).rgb);
    grad += clamp(float2(lx - l0, ly - l0) * 1.6, -.25, .25);
    s.rough = clamp(s.rough + .05 * vnoise(w * 160), .3, .62);
  } else if (s.kind == K_KNIT || s.kind == K_RIB) {
    float p = m.b.w, k = 1 - smoothstep(.30, .80, fp / p), kr = 1 - smoothstep(.5, 1.4, fp / (p * 4));
    bool rib = s.kind == K_RIB;
    float e = p * .12;
    float3 h = float3(knitH(q, p, rib, k, kr), knitH(q + float2(e, 0), p, rib, k, kr),
                      knitH(q + float2(0, e), p, rib, k, kr));
    grad = .95 * float2(h.y - h.x, h.z - h.x) / .12 * .16;
    s.base *= mix(.86, .62 + .42 * h.x, k) * (rib ? mix(1., .86 + .2 * ribH(q.x, p), kr) : 1.);
    float fz = 1 - smoothstep(.4, .9, fp * 700);
    s.base *= 1 + fz * .10 * vnoise(q * 700) + .05 * vnoise(q * 60) + .03 * vnoise(q * 11);
  } else if (s.kind == K_HAIR) {
    s.tan = normalize(T);
    s.ng = n; // strands are lit as a combed volume: stored normals follow the head
  } else if (s.kind == K_TEX && ti >= 0) {
    float2 coord = m.relief.z > .5 ? float2(q.x,1-q.y) : q;
    float lod = max(0., log2(fp * tex[ti].get_width() / max(.01, m.c.y)));
    s.base *= tex[ti].sample(rep, coord, level(lod)).rgb;
  } else if (s.kind == K_STONE) {
    float l = 0;
    for (int o = 0; o < 3; o++) {
      float f = o == 0 ? 420. : o == 1 ? 170. : 60.;
      l += (1 - smoothstep(.3, .8, fp * f)) * vnoise(s.p.xz * f + s.p.y * f + o * 17.) *
           (o == 0 ? .16 : .12);
    }
    s.base = float3(.62, .6, .57) * (1 + l);
  } else if (s.kind == K_PAINT) {
    float2 w2 = abs(s.ng.x) > .5 ? s.p.zy : abs(s.ng.y) > .5 ? s.p.xz : s.p.xy;
    basis(n, T, B);
    if (abs(n.x) > .5) {
      T = float3(0, 0, 1);
      B = float3(0, 1, 0);
    } else if (abs(n.y) > .5) {
      T = float3(1, 0, 0);
      B = float3(0, 0, 1);
    } else {
      T = float3(1, 0, 0);
      B = float3(0, 1, 0);
    }
    float f = 260, k = 1 - smoothstep(.3, .8, fp * f);
    grad = k * .028 * float2(vnoise(w2 * f), vnoise(w2 * f + 91)) +
           .0022 * float2(vnoise(w2 * 2.3), vnoise(w2 * 2.3 + 37));
    s.base *= 1 + .012 * vnoise(w2 * 1.3);
  } else if (s.kind == K_STEEL) { // brushed: broadened along one axis by a fine normal wobble
    float f = 900, k = 1 - smoothstep(.3, .9, fp * f);
    grad.x = .05 * k * vnoise(float2((s.p.x + s.p.z) * f, s.p.y * 6));
    s.rough = .32;
    basis(n, T, B);
  }
  if (m.relief.x >= 0) {
    int index = int(m.relief.x);
    float2 coord = s.kind == K_TEX ? q : q / m.c.y;
    if (m.relief.z > .5) coord.y = 1-coord.y;
    float lod = max(0., log2(fp * tex[index].get_width() / max(.01, m.c.y)));
    float3 detail = tex[index].sample(rep, coord, level(lod)).xyz*2-1;
    float2 slope = detail.xy * (m.relief.y / max(.25, detail.z));
    grad += float2(-slope.x, m.relief.z > .5 ? -slope.y : slope.y);
  }
  if (any(grad != 0)) {
    float3 t = normalize(T - n * dot(n, T)), bb = normalize(B - n * dot(n, B));
    float3 nn = normalize(n - t * grad.x - bb * grad.y);
    if (dot(nn, s.ng) > .05 && dot(nn, -rd) > .02)
      s.n = nn;
  }
  if (dot(s.n, -rd) < .02) {
    s.n = normalize(s.n - rd * (.03 - dot(s.n, -rd)));
  }
}
// ---- light ----
// A camera cannot separate light far beyond white. Holding it there keeps window and lamp edges smooth.
inline float3 cap(float3 c, float m) { return c * min(1., m / max(1e-6, max(c.x, max(c.y, c.z)))); }
inline float3 skyRad(float3 d, constant Frame &F) {
  float y = d.y;
  float3 c = y > 0 ? mix(F.skyH.rgb, F.skyZ.rgb, pow(saturate(y), .55))
                   : mix(F.skyH.rgb, F.skyG.rgb, smoothstep(0., -.16, y));
  // Featureless soft variation, so the outside is neutral without being a flat card.
  float a = atan2(d.x, d.z);
  c *= 1 + .10 * vnoise(float2(a * 2.2 + 3, y * 3.5)) + .05 * vnoise(float2(a * 6., y * 9 + 5));
  return c;
}
// Lamp shade: light through (outside) and off (inside) the cloth from its own bulb.
inline float3 shadeRad(device const Light &L, float3 p, bool outside, float trans) {
  float3 v = p - L.b.xyz;
  float d2 = max(1e-5, length_squared(v));
  float2 r = normalize(v.xz + 1e-6);
  float slope = (L.d.y - L.d.x) / L.d.z;
  float3 n = normalize(float3(r.x, slope, r.y));
  float E = L.b.w * max(.02, dot(n, v) / sqrt(d2)) / d2;
  E += L.b.w * .14 / (L.d.x * L.d.x + .02); // second term: light bouncing about inside
  return outside ? L.c.rgb * float3(1, .74, .44) * (E * L.a.z * trans * .31831)
                 : L.c.rgb * float3(1, .95, .86) * (E * L.a.w * .31831);
}
inline float D_ggx(float nh, float a) {
  float a2 = a * a, d = nh * nh * (a2 - 1) + 1;
  return a2 / (3.14159265 * d * d);
}
inline float V_ggx(float nl, float nv, float a) {
  float a2 = a * a;
  return .5 / max(1e-5, nl * sqrt(nv * nv * (1 - a2) + a2) + nv * sqrt(nl * nl * (1 - a2) + a2));
}
inline float3 fres(float3 f0, float c) {
  float x = pow(saturate(1 - c), 5.);
  return f0 + (1 - f0) * x;
}
// diffuse part returned WITHOUT albedo, specular complete; both include cosine
inline void bsdf(thread const Surf &s, float3 V, float3 L, thread float3 &d, thread float3 &sp) {
  float nl = dot(s.n, L), nv = max(.02, dot(s.n, V));
  d = 0;
  sp = 0;
  float3 H = normalize(V + L);
  if (s.kind ==
      K_SKIN) { // light spreads under the surface: red furthest, so the shadow edge is soft and warm
    float w0 = dot(s.ns, L);
    float3 w = float3(.17, .115, .09), q = saturate((w0 + w) / (1 + w));
    q = q * q * (3 - 2 * q) * .12 +
        saturate((mix(float3(nl), float3(w0), float3(.6, .45, .35)) + w) / ((1 + w) * (1 + w))) * .92;
    d = .31831 * q * (1 - fres(float3(.028), saturate(dot(V, H))).x);
    if (nl > 0 && dot(s.ng, L) > 0) {
      float nh = saturate(dot(s.n, H));
      float3 F = fres(float3(.028), saturate(dot(V, H)));
      float a1 = s.rough * s.rough, a2 = a1 * .38;
      sp = F * (.78 * D_ggx(nh, a1) * V_ggx(nl, nv, a1) + .22 * D_ggx(nh, a2) * V_ggx(nl, nv, a2)) * nl;
    }
    return;
  }
  if (s.kind == K_HAIR) {
    float tl = dot(s.tan, L), tv = dot(s.tan, V), sl = sqrt(max(0., 1 - tl * tl));
    float w0 = dot(s.n, L), front = saturate((w0 + .35) / 1.35);
    d = float3(.31831 * sl * front * .9);
    float c = cos(asin(clamp(tl, -1., 1.)) + asin(clamp(tv, -1., 1.)) - .12),
          c2 = cos(asin(clamp(tl, -1., 1.)) + asin(clamp(tv, -1., 1.)) + .2);
    float p1 = pow(saturate(c), 90.) * 4.6, p2 = pow(saturate(c2), 22.) * 2.2;
    sp = (float3(.040) * p1 + s.base * .32 * p2) * front * .31831 * sl;
    return;
  }
  if (nl <= 0 || dot(s.ng, L) <= 0)
    return;
  float vh = saturate(dot(V, H));
  float3 f0 = mix(float3(.04), s.base, s.metal);
  float a = max(.03, s.rough * s.rough);
  float3 F = fres(f0, vh);
  if (s.rough < .93)
    sp = F * D_ggx(saturate(dot(s.n, H)), a) * V_ggx(nl, nv, a) * nl;
  float k = (1 - s.metal) * (s.rough < .93 ? 1 - F.x : 1.);
  d = float3(.31831 * nl * k) + s.sheen * pow(1 - vh, 5.) * nl * .31831 * 2.;
}
struct LS {
  float3 dir;
  float dist;
  float3 L;
  float pdf;
  bool ok;
};
// Portal edge vectors span the opening. Their cross product points out.
inline bool outsideSky(float3 p, device const Light *lights, constant Frame &F) {
  if (F.nLights == 0 || lights[0].a.x != 0)
    return true;
  for (uint i = 0; i < F.nLights && lights[i].a.x == 0; i++) {
    device const Light &l = lights[i];
    if (dot(p - l.b.xyz, cross(l.d.xyz, l.a.yzw)) > 0)
      return true;
  }
  return false;
}
inline LS sampleLight(device const Light &l, float3 x, float2 r, constant Frame &F) {
  LS o;
  o.ok = false;
  int ty = int(l.a.x);
  o.pdf = 1;
  o.dist = 1;
  o.dir = 0;
  o.L = 0;
  if (ty == 0) { // window opening onto the sky
    float3 u = l.d.xyz, v = l.a.yzw, n = cross(u, v);
    float3 ray = l.b.xyz + u * r.x + v * r.y - x;
    float dp = dot(n, ray);
    if (dp <= .002 * length(n))
      return o;
    float d = length(ray);
    o.dir = ray / d;
    o.dist = 200;
    o.pdf = d * d * d / dp;
    o.L = skyRad(o.dir, F) * l.c.rgb;
    o.ok = true;
  } else if (ty == 1) { // bulb
    float3 v = l.b.xyz - x;
    float d2 = length_squared(v), R = l.a.y;
    if (d2 <= R * R * 1.01)
      return o;
    float d = sqrt(d2), sm = R * R / d2, cm = sqrt(max(0., 1 - sm));
    float c = 1 - r.x * (1 - cm), s = sqrt(max(0., 1 - c * c)), ph = 6.2831853 * r.y;
    float3 w = v / d, t, b;
    basis(w, t, b);
    o.dir = normalize(t * (cos(ph) * s) + b * (sin(ph) * s) + w * c);
    o.pdf = 1 / (6.2831853 * max(1e-9, 1 - cm));
    o.dist = d - R * 1.02;
    o.L = l.c.rgb * (l.b.w / (3.14159265 * R * R));
    o.ok = true;
  } else if (ty == 2) { // glowing shade cloth
    float rt = l.d.x, rb = l.d.y, h = l.d.z;
    float t = r.y;
    float rad = mix(rb, rt, t), ph = 6.2831853 * r.x;
    float3 y = l.b.xyz + float3(cos(ph) * rad, l.d.w + (t - .5) * h, sin(ph) * rad);
    float3 n = normalize(float3(cos(ph), (rb - rt) / h, sin(ph)));
    float3 v = y - x;
    float d2 = length_squared(v);
    if (d2 < 1e-6)
      return o;
    float d = sqrt(d2);
    o.dir = v / d;
    float c = dot(n, o.dir);
    float sl = sqrt(h * h + (rb - rt) * (rb - rt));
    o.pdf = d2 / max(1e-4, abs(c)) / (6.2831853 * rad * sl);
    o.dist = d - .004;
    o.L = shadeRad(l, y, c < 0, 1.);
    o.ok = true;
  } else if (ty == 3) {
    float3 t, b;
    float3 w = F.sun.xyz;
    basis(w, t, b);
    float c = 1 - r.x * (1 - F.sun.w), s = sqrt(max(0., 1 - c * c)), ph = 6.2831853 * r.y;
    o.dir = normalize(t * (cos(ph) * s) + b * (sin(ph) * s) + w * c);
    o.pdf = 1 / (6.2831853 * (1 - F.sun.w));
    o.dist = 60;
    o.L = F.sunC.rgb / (3.14159265 * (1 - F.sun.w * F.sun.w));
    o.ok = true;
  } else if (ty == 4) { // lit screen: b centre+nits, d half width, a.yzw half height
    float3 U = l.d.xyz, Vv = l.a.yzw;
    float3 y = l.b.xyz + U * (2 * r.x - 1) + Vv * (2 * r.y - 1);
    float3 nn = cross(U, Vv);
    float A = 4 * length(nn);
    nn = normalize(nn);
    float3 v = y - x;
    float d2 = length_squared(v);
    if (d2 < 1e-6)
      return o;
    float d = sqrt(d2);
    o.dir = v / d;
    float c = -dot(nn, o.dir);
    if (c <= .001)
      return o;
    o.pdf = d2 / (c * A);
    o.dist = d - .003;
    o.L = l.c.rgb * l.b.w;
    o.ok = true;
  }
  return o;
}
// Resampled choice of one light point from M candidates, one shadow ray.
inline bool direct(thread const Surf &s, float3 V, uint seed, uint index, uint dim, int M,
                   bool sharpSpec, constant Frame &F, device const Light *lights, thread float3 &cd,
                   thread float3 &cs, thread Ray &r) {
  float sum = 0;
  LS pick;
  float3 pd = 0, ps = 0;
  float pw = 0;
  bool out = outsideSky(s.p, lights, F);
  if (F.nLights == 0)
    return false;
  float jit = rnd(seed, index, dim).x;
  uint st = hash2(seed ^ index * 0x9E37u, dim + 99);
  for (int k = 0; k < M; k++) {
    float e = (k + jit) / M;
    uint li = min(uint(e * F.nLights), F.nLights - 1);
    st = hash(st + k);
    float2 q = k == 0 ? rnd(seed, index, dim + 1)
                      : float2(st & 0xffff, st >> 16) / 65536. + float2(.5 / 65536.);
    device const Light &l = lights[li];
    if (out && l.a.x < .5)
      continue;
    if (s.kind == K_SHADE && l.a.x > .5 && l.a.x < 2.5 && distance(l.b.xyz, s.p) < .42)
      continue;
    LS c = sampleLight(l, s.p, q, F);
    if (!c.ok)
      continue;
    float3 d, sp;
    bsdf(s, V, c.dir, d, sp);
    if (sharpSpec)
      sp = 0;
    float3 a = (d * s.base + sp) * c.L;
    float ph = lum(a);
    if (ph <= 0)
      continue;
    float w = ph / (c.pdf / F.nLights);
    sum += w;
    st = hash(st);
    if (float(st >> 8) / 16777216. * sum < w) {
      pick = c;
      pd = d * c.L;
      ps = sp * c.L;
      pw = ph;
    }
  }
  if (pw <= 0)
    return false;
  float W = sum / (M * pw);
  cd = pd * W;
  cs = ps * W;
  r.o = s.p + s.ng * (s.kind == K_SKIN ? .0022 : s.kind == K_HAIR ? .0035 : .0006);
  r.d = pick.dir;
  r.mask = 1;
  r.tmax = pick.dist;
  return true;
}
// ---- light cache (the bake) ----
inline uint cellKey(float3 p, float3 n, constant Frame &F) {
  int3 q = int3(floor((p - F.bmin.xyz) / F.cell));
  if (any(q < 0) || q.x > 1023 || q.y > 255 || q.z > 1023)
    return 0;
  float3 a = abs(n);
  uint ax = a.x > a.y ? (a.x > a.z ? 0 : 2) : (a.y > a.z ? 1 : 2);
  ax = ax * 2 + (n[ax] > 0 ? 1 : 0);
  return 1 + (((uint(q.x) << 18) | (uint(q.y) << 10) | uint(q.z)) * 6 + ax);
}
inline int cellFind(uint key, device const uint *hk, constant Frame &F) {
  if (key == 0)
    return -1;
  uint i = hash(key) & F.hashMask;
  for (int k = 0; k < 48; k++) {
    uint v = hk[i * 2];
    if (v == key)
      return int(hk[i * 2 + 1]);
    if (v == 0)
      return -1;
    i = (i + 1) & F.hashMask;
  }
  return -1;
}
inline int cellAt(float3 p, float3 n, float2 r, device const uint *hk, constant Frame &F) {
  float3 t, b;
  basis(n, t, b);
  int c = cellFind(cellKey(p + (t * (r.x - .5) + b * (r.y - .5)) * F.cell + n * .001, n, F), hk, F);
  if (c < 0)
    c = cellFind(cellKey(p + n * .001, n, F), hk, F);
  if (c < 0)
    c = cellFind(cellKey(p - n * .004, n, F), hk, F);
  return c;
}

kernel void raygen(constant Frame &F [[buffer(0)]], constant Cam *cams [[buffer(1)]],
                   device Ray *rays [[buffer(2)]], device Path *paths [[buffer(3)]],
                   device float4 *accD [[buffer(7)]], device float4 *accS [[buffer(8)]],
                   device float4 *accX [[buffer(9)]], device packed_float3 *prev [[buffer(4)]],
                   uint2 g [[thread_position_in_grid]]) {
  uint2 px = uint2(g.x, g.y + F.y0);
  uint i = g.y * F.width + g.x;
  uint gi = px.y * F.width + px.x;
  prev[i * 3] = accD[gi].rgb;
  prev[i * 3 + 1] = accS[gi].rgb;
  prev[i * 3 + 2] = accX[gi].rgb;
  uint seed = hash2(px.x + px.y * F.width, F.frame * 7919 + 1);
  Cam c = cams[0];
  float2 j = rnd(seed, F.sample, 0); // tent filter, one pixel radius: crisp without ringing
  j = float2(j.x < .5 ? sqrt(2 * j.x) - 1 : 1 - sqrt(2 - 2 * j.x),
             j.y < .5 ? sqrt(2 * j.y) - 1 : 1 - sqrt(2 - 2 * j.y)) *
      .85;
  float2 s = (float2(px) + .5 + j) / float2(F.width, F.height) * 2 - 1;
  float3 d = c.f.xyz + c.r.xyz * s.x - c.u.xyz * s.y;
  float3 o = c.eye.xyz;
  if (c.lens.x > 0) {
    float2 l = rnd(seed, F.sample, 2);
    float ph = 6.2831853 * l.x, rr = c.lens.x * sqrt(l.y);
    float3 fp = o + d * c.lens.y;
    o += normalize(c.r.xyz) * (cos(ph) * rr) + normalize(c.u.xyz) * (sin(ph) * rr);
    d = fp - o;
  }
  rays[i].o = o;
  rays[i].d = normalize(d);
  rays[i].mask = 0xf;
  rays[i].tmax = 200;
  paths[i].thr = float3(1);
  paths[i].flags = F_PRIMARY;
}
struct Acc {
  float4 d, s, a, c, n, e;
}; // d: irradiance+lum^2 | s: specular+hit distance | a: albedo+rough | c: albedo*irradiance+spec lum^2
   // | n: normal+hits | e: seen light
kernel void shade(constant Frame &F [[buffer(0)]], constant Cam *cams [[buffer(1)]],
                  device Ray *rays [[buffer(2)]], device Path *paths [[buffer(3)]],
                  device const Hit *hits [[buffer(4)]], device Ray *sray [[buffer(5)]],
                  device Shadow *sh [[buffer(6)]], device float4 *accD [[buffer(7)]],
                  device float4 *accS [[buffer(8)]], device float4 *accX [[buffer(9)]], GEO,
                  uint2 g [[thread_position_in_grid]]) {
  uint i = g.y * F.width + g.x;
  uint2 px = uint2(g.x, g.y + F.y0);
  uint gi = px.y * F.width + px.x;
  Path P = paths[i];
  sray[i].tmax = -1;
  sray[i].mask = 0;
  if (P.flags & F_DEAD)
    return;
  Ray R = rays[i];
  float3 rd = R.d;
  uint depth = P.flags / F_DEPTH;
  uint seed = hash2(gi, F.frame * 7919 + 1), dim = 10 + depth * 24;
  Hit h = hits[i];
  bool prim = P.flags & F_PRIMARY, spec = P.flags & F_SPEC;
  float3 thr = P.thr;
  uint n4 = F.width * F.height;
  device float4 *aA = accX;
  device float4 *aN = accX + n4 * 2;
  device float4 *aE = accX + n4 * 3;
// Secondary light goes to the diffuse or specular record of the pixel. thr excludes the first albedo.
#define ADD(v)                                                                                         \
  {                                                                                                    \
    float3 q_ = (v);                                                                                   \
    if (spec) {                                                                                        \
      accS[gi].rgb += q_;                                                                              \
    } else {                                                                                           \
      accD[gi].rgb += q_;                                                                              \
    }                                                                                                  \
  }
  if (h.t < 0) {
    float3 L = skyRad(rd, F);
    if (prim)
      aE[gi].rgb += thr * cap(L, F.seeCap);
    else if ((P.flags & F_OUTSIDE) || (spec && (P.flags & F_SHARP)))
      ADD(thr * L);
    if (spec && depth == 1)
      accS[gi].w += 30;
    paths[i].flags |= F_DEAD;
    rays[i].tmax = -1;
    rays[i].mask = 0;
    return;
  }
  Geo G = {gPos, gIdx, gNor, gUv, gCol, gObj, (device const uint *)gObjMat};
  Surf s;
  bool cheap = !prim && !(spec && (P.flags & F_SHARP));
  surface(G, h, rd, cams[0].lens.z, nullptr, mats, gObjMat, tex, cheap, s);
  if (spec && depth == 1)
    accS[gi].w += min(h.t, 30.);
  if (s.kind == K_GLASS) { // one sheet: pass or reflect, split evenly so neither is noisy
    float c = abs(dot(rd, s.ng)), f = .04 + .96 * pow(1 - c, 5.);
    f = 2 * f / (1 + f);
    bool refl = prim && ((nus(F.sample, hash2(seed, 777)) & 1) == 0);
    if (prim) {
      thr *= refl ? 2 * f : 2 * (1 - f);
    } else
      thr *= 1 - f;
    if (refl) {
      aE[gi].w += h.t;
      rays[i].o = s.p + s.ng * .001;
      rays[i].d = reflect(rd, s.ng);
      rays[i].mask = 0xd;
      rays[i].tmax = 200;
      P.flags = (P.flags & ~F_PRIMARY) | F_SPEC | F_SHARP;
      P.flags &= 0xff;
      P.flags |= 1 * F_DEPTH;
    } else {
      rays[i].o = s.p + rd * .001;
      rays[i].d = rd;
      rays[i].tmax = 200;
      rays[i].mask = 0xd;
    }
    paths[i].thr = thr;
    paths[i].flags = P.flags;
    return;
  }
  float3 V = -rd;
  bool outside = outsideSky(s.p, lights, F);
  bool seeEmit = prim || (spec && (P.flags & F_SHARP));
  if (s.kind == K_BULB && s.lamp >= 0) {
    if (seeEmit) {
      device const Light &l = lights[s.lamp];
      float3 L = l.c.rgb * (l.b.w / (3.14159265 * l.a.y * l.a.y));
      L = cap(L, F.seeCap);
      if (prim)
        aE[gi].rgb += thr * L;
      else
        ADD(thr * L);
    }
    paths[i].flags |= F_DEAD;
    rays[i].tmax = -1;
    rays[i].mask = 0;
    return;
  }
  if (s.kind == K_SHADE && s.lamp >= 0 && seeEmit) {
    device const Light &l = lights[s.lamp];
    float3 L = cap(shadeRad(l, s.p, !s.back, s.trans), F.seeCap);
    if (prim)
      aE[gi].rgb += thr * L;
    else
      ADD(thr * L);
  }
  if (s.kind == K_SCREEN && s.lamp >= 0 && seeEmit && !s.back) {
    device const Light &l = lights[s.lamp];
    float3 L = cap(l.c.rgb * l.b.w, F.seeCap);
    if (prim)
      aE[gi].rgb += thr * L;
    else
      ADD(thr * L);
  }
  float2 xi = rnd(seed, F.sample, dim);
  bool last = depth >= 3;
  // Curtain cloth: half the samples look at the light arriving on the far side and let it through,
  // tinted by the cloth.
  if (s.pass > 0 && prim) {
    bool far = ((nus(F.sample, hash2(seed, 991)) >> 1) & 1) == 0;
    float slub = clamp(s.trans, .6, 1.5);
    if (far) {
      s.n = -s.n;
      s.ng = -s.ng;
      s.ns = -s.ns;
      thr *= 2 * s.pass * slub;
    } else
      thr *= 2 * (1 - s.pass);
  }
  if (!prim) { // reached from another surface: read the baked light unless too close or moving
    bool sharp = spec && (P.flags & F_SHARP);
    int c =
        (!s.moving && F.useCache && (h.t > F.cell * 1.6 || last)) ? cellAt(s.p, s.ns, xi, hKey, F) : -1;
    float3 alb = mix(s.base, s.base * .9, s.metal);
    if (s.pass > 0 && c >= 0 && !sharp) {
      int c2 = cellAt(s.p, -s.ns, xi.yx, hKey, F);
      if (c2 >= 0)
        ADD(thr * alb * .31831 * s.pass * (cacheDir[c2].rgb + cacheInd[c2].rgb));
      alb *= 1 - s.pass;
    }
    if (c >= 0 && !sharp) {
      ADD(thr * alb * .31831 * (cacheDir[c].rgb + cacheInd[c].rgb));
      paths[i].flags |= F_DEAD;
      rays[i].tmax = -1;
      rays[i].mask = 0;
      return;
    }
    if (c < 0 && last) {
      paths[i].flags |= F_DEAD;
      rays[i].tmax = -1;
      rays[i].mask = 0;
      return;
    }
    float3 cd, cs;
    Ray r;
    if (direct(s, V, seed, F.sample, dim + 2, 4, false, F, lights, cd, cs, r)) {
      sray[i] = r;
      float3 v = thr * (cd * alb + cs * (sharp ? 1. : 0.));
      sh[i].d = spec ? float3(0) : v;
      sh[i].s = spec ? v : float3(0);
      sh[i].pad = 0;
    }
    if (c >= 0) {
      ADD(thr * alb * .31831 * cacheInd[c].rgb);
      paths[i].flags |= F_DEAD;
      rays[i].tmax = -1;
      rays[i].mask = 0;
      return;
    }
    rays[i].o = s.p + s.ng * .0006;
    rays[i].d = cosDir(s.n, xi);
    rays[i].mask = 1;
    rays[i].tmax = 200;
    paths[i].thr = thr * alb;
    paths[i].flags = (P.flags & (F_SPEC)) | (outside ? F_OUTSIDE : 0) | ((depth + 1) * F_DEPTH);
    return;
  }
  // ---- first visible surface ----
  float nv = max(.02, abs(dot(s.n, V)));
  float3 f0 = mix(float3(.04), s.base, s.metal);
  float3 Fr = fres(f0, nv);
  bool hasSpec = s.rough < .93;
  bool sharp = s.rough < .24;
  float3 alb = s.base * (1 - s.metal);
  aA[gi] += float4(alb, s.rough);
  aN[gi] += float4(dot(s.n, V) < 0 ? -s.n : s.n, 1);
  accX[n4 * 4 + gi] += float4(3 * log2(max(.05, distance(s.p, cams[0].eye.xyz))), 0, 0, 0);
  float3 cd, cs;
  Ray r;
  if (direct(s, V, seed, F.sample, dim + 2, 8, sharp, F, lights, cd, cs, r)) {
    sray[i] = r;
    if (s.metal > .5)
      cd *= 0;
    sh[i].d = thr * cd;
    sh[i].s = thr * cs;
    sh[i].pad = 1;
  }
  float ps = hasSpec
                 ? clamp(lum(Fr) * (1.2 - s.rough) / (lum(Fr) * (1.2 - s.rough) + lum(alb) * .8 + 1e-3),
                         .12, .5)
                 : 0;
  if (s.metal > .5)
    ps = 1;
  float ch = rnd(seed, F.sample, dim + 1).x;
  if (ch < ps) { // GGX visible-normal sampling
    float a = max(.03, s.rough * s.rough);
    float3 t, b;
    basis(s.n, t, b);
    float3 v = float3(dot(V, t), dot(V, b), nv);
    float3 vh = normalize(float3(a * v.x, a * v.y, v.z));
    float ph = 6.2831853 * xi.x;
    float z = (1 - xi.y) * (1 + vh.z) - vh.z;
    float st = sqrt(saturate(1 - z * z));
    float3 m = float3(st * cos(ph), st * sin(ph), z) + vh;
    m = normalize(float3(a * m.x, a * m.y, max(0., m.z)));
    float3 H = normalize(t * m.x + b * m.y + s.n * m.z);
    float3 L = reflect(-V, H);
    float nl = dot(s.n, L);
    if (nl <= 0 || dot(s.ng, L) <= 0) {
      paths[i].flags |= F_DEAD;
      rays[i].tmax = -1;
      rays[i].mask = 0;
      return;
    }
    float a2 = a * a;
    float G1 = 2 * nv / (nv + sqrt(a2 + (1 - a2) * nv * nv)),
          G2 = 2 * nl * nv / (nl * sqrt(a2 + (1 - a2) * nv * nv) + nv * sqrt(a2 + (1 - a2) * nl * nl));
    float3 w = fres(f0, saturate(dot(V, H))) * (G2 / max(1e-4, G1));
    rays[i].o = s.p + s.ng * .0006;
    rays[i].d = L;
    rays[i].mask = sharp ? 0xf : 1;
    rays[i].tmax = 200;
    paths[i].thr = thr * w / ps;
    paths[i].flags = F_SPEC | (sharp ? F_SHARP : 0) | (outside ? F_OUTSIDE : 0) | F_DEPTH;
    return;
  }
  float3 L = cosDir(s.n, xi);
  if (dot(s.ng, L) <= 0) {
    paths[i].flags |= F_DEAD;
    rays[i].tmax = -1;
    rays[i].mask = 0;
    return;
  }
  float vh = saturate(dot(V, normalize(V + L)));
  float k = (hasSpec ? 1 - fres(float3(.04), vh).x : 1.) + s.sheen * pow(1 - vh, 5.) * 2.;
  rays[i].o = s.p + s.ng * .0006;
  rays[i].d = L;
  rays[i].mask = 1;
  rays[i].tmax = 200;
  paths[i].thr = thr * k / (1 - ps);
  paths[i].flags = (outside ? F_OUTSIDE : 0) | F_DEPTH;
}
kernel void unshadow(constant Frame &F [[buffer(0)]], device const Ray *sray [[buffer(1)]],
                     device const float *hit [[buffer(2)]], device const Shadow *sh [[buffer(3)]],
                     device float4 *accD [[buffer(7)]], device float4 *accS [[buffer(8)]],
                     uint2 g [[thread_position_in_grid]]) {
  uint i = g.y * F.width + g.x, gi = (g.y + F.y0) * F.width + g.x;
  if (sray[i].tmax <= 0 || hit[i] >= 0)
    return;
  accD[gi].rgb += float3(sh[i].d);
  accS[gi].rgb += float3(sh[i].s);
}
// Per-sample bookkeeping: brightness spread for the filter, and albedo x light so edges stay exact.
kernel void endSample(constant Frame &F [[buffer(0)]], device float4 *accD [[buffer(7)]],
                      device float4 *accS [[buffer(8)]], device float4 *accX [[buffer(9)]],
                      device const packed_float3 *prev [[buffer(4)]],
                      uint2 g [[thread_position_in_grid]]) {
  uint i = g.y * F.width + g.x, gi = (g.y + F.y0) * F.width + g.x, n4 = F.width * F.height;
  float3 pD = prev[i * 3], pS = prev[i * 3 + 1], pA = prev[i * 3 + 2];
  float3 d = accD[gi].rgb - pD, s = accS[gi].rgb - pS, a = accX[gi].rgb - pA;
  // Firefly guard: one sample may not exceed 24 times the running mean.
  if (F.sample >= 4) {
    float m = lum(pD) / F.sample * 24 + F.avgE * .02, l = lum(d);
    if (l > m) {
      d *= m / l;
      accD[gi].rgb = pD + d;
    }
    m = lum(pS) / F.sample * 24 + F.avgE * .02;
    l = lum(s);
    if (l > m) {
      s *= m / l;
      accS[gi].rgb = pS + s;
    }
  }
  float ld = lum(d), ls = lum(s);
  accD[gi].w += ld * ld;
  accX[n4 + gi] += float4(a * d, ls * ls);
}
// ---- bake ----
struct BakePt {
  packed_float3 p;
  uint cell;
  packed_float3 n;
  float pad;
};
kernel void bakeGen(constant Frame &F [[buffer(0)]], device const BakePt *pts [[buffer(1)]],
                    device Ray *rays [[buffer(2)]], constant uint4 &C [[buffer(3)]],
                    uint i [[thread_position_in_grid]]) {
  BakePt b = pts[C.x + i];
  float2 r = rnd(hash2(C.x + i, C.z), C.y, 3);
  rays[i].o = float3(b.p) + float3(b.n) * .002;
  rays[i].d = cosDir(b.n, r);
  rays[i].mask = 1;
  rays[i].tmax = 200;
}
kernel void bakeShade(constant Frame &F [[buffer(0)]], device const BakePt *pts [[buffer(1)]],
                      device const Ray *rays [[buffer(2)]], constant uint4 &C [[buffer(3)]],
                      device const Hit *hits [[buffer(4)]], device Ray *sray [[buffer(5)]],
                      device Shadow *sh [[buffer(6)]], device float4 *ptInd [[buffer(7)]], GEO,
                      uint i [[thread_position_in_grid]]) {
  BakePt b = pts[C.x + i];
  Hit h = hits[i];
  uint seed = hash2(C.x + i, C.z);
  float3 e = 0;
  float ok = 1;
  sray[i].tmax = -1;
  sray[i].mask = 0;
  if (h.t < 0) {
    if (outsideSky(b.p, lights, F))
      e = skyRad(rays[i].d, F);
  } else {
    Geo G = {gPos, gIdx, gNor, gUv, gCol, gObj, (device const uint *)gObjMat};
    Surf s;
    surface(G, h, float3(rays[i].d), 0, nullptr, mats, gObjMat, tex, true, s);
    if (s.back && s.kind != K_SHADE && s.kind != K_SHEER)
      ok = 0;
    else {
      int c = cellAt(s.p, s.ns, rnd(seed, C.y, 5), hKey, F);
      if (c >= 0)
        e = s.base * (1 - s.pass) * (cacheDir[c].rgb + cacheInd[c].rgb) * .31831;
      if (s.pass > 0) {
        int c2 = cellAt(s.p, -s.ns, rnd(seed, C.y, 9), hKey, F);
        if (c2 >= 0)
          e += s.base * s.pass * (cacheDir[c2].rgb + cacheInd[c2].rgb) * .31831;
      }
    }
  }
  ptInd[C.x + i] += float4(e * 3.14159265, ok) * ok;
  Surf s;
  s.p = float3(b.p);
  s.ng = s.n = s.ns = float3(b.n);
  s.base = 1;
  s.rough = 1;
  s.metal = 0;
  s.sheen = 0;
  s.kind = b.pad > .5 ? K_SHADE : K_PLAIN;
  float3 cd, cs;
  Ray r;
  if (ok > 0 && direct(s, b.n, seed, C.y, 7, 6, true, F, lights, cd, cs, r)) {
    sray[i] = r;
    sray[i].o = s.p + s.ng * .002;
    sh[i].d = cd * 3.14159265;
  }
}
kernel void bakeUnshadow(device const BakePt *pts [[buffer(1)]], device const Ray *sray [[buffer(2)]],
                         constant uint4 &C [[buffer(3)]], device const float *hit [[buffer(4)]],
                         device const Shadow *sh [[buffer(6)]], device float4 *ptDir [[buffer(7)]],
                         uint i [[thread_position_in_grid]]) {
  if (sray[i].tmax > 0 && hit[i] < 0)
    ptDir[C.x + i].rgb += float3(sh[i].d);
}

// ---- guide, history, filter ----
struct Guide {
  packed_float3 p;
  uint id;
  packed_float3 prev;
  float t;
  packed_float3 n;
  float valid;
};
kernel void guide(constant Frame &F [[buffer(0)]], constant Cam *cams [[buffer(1)]],
                  device Ray *rays [[buffer(2)]], uint2 g [[thread_position_in_grid]]) {
  uint i = g.y * F.width + g.x;
  Cam c = cams[0];
  float2 s = (float2(g.x, g.y + F.y0) + .5) / float2(F.width, F.height) * 2 - 1;
  rays[i].o = c.eye.xyz;
  rays[i].d = normalize(c.f.xyz + c.r.xyz * s.x - c.u.xyz * s.y);
  rays[i].mask = 0xd;
  rays[i].tmax = 200;
}
kernel void guideHit(constant Frame &F [[buffer(0)]], constant Cam *cams [[buffer(1)]],
                     device const Ray *rays [[buffer(2)]], device const Hit *hits [[buffer(4)]],
                     device Guide *out [[buffer(5)]], device const packed_float4 *prevPos [[buffer(6)]],
                     GEO, uint2 g [[thread_position_in_grid]]) {
  uint i = g.y * F.width + g.x, gi = (g.y + F.y0) * F.width + g.x;
  Hit h = hits[i];
  device Guide &o = out[gi];
  if (h.t < 0) {
    o.valid = 0;
    o.id = 0xffff;
    o.t = 200;
    o.p = float3(rays[i].o) + float3(rays[i].d) * 200;
    o.prev = o.p;
    o.n = -float3(rays[i].d);
    return;
  }
  Geo G = {gPos, gIdx, gNor, gUv, gCol, gObj, (device const uint *)gObjMat};
  Surf s;
  surface(G, h, float3(rays[i].d), cams[0].lens.z, nullptr, mats, gObjMat, tex, true, s);
  o.p = s.p;
  o.id = s.obj;
  o.t = h.t;
  o.n = s.ns;
  o.valid = 1;
  uint i0 = gIdx[h.prim * 3], i1 = gIdx[h.prim * 3 + 1], i2 = gIdx[h.prim * 3 + 2];
  o.prev = float4(prevPos[i0]).xyz * h.u + float4(prevPos[i1]).xyz * h.v +
           float4(prevPos[i2]).xyz * (1 - h.u - h.v);
}
inline float2 project(constant Cam &c, float3 p, float2 res) {
  float3 v = p - c.eye.xyz;
  float z = dot(v, c.f.xyz);
  if (z < .01)
    return -1;
  float3 r = c.r.xyz, u = c.u.xyz;
  float2 s = float2(dot(v, r) / dot(r, r), -dot(v, u) / dot(u, u)) / z;
  return (s * .5 + .5) * res - .5;
}
inline bool edgeAt(device const Guide *G, int2 g, int W, int H) {
  Guide c = G[g.y * W + g.x];
  for (int k = 0; k < 8; k++) {
    int2 o = g + int2(k == 0 || k == 4 || k == 5   ? 1
                      : k == 1 || k == 6 || k == 7 ? -1
                                                   : 0,
                      k == 2 || k == 4 || k == 6   ? 1
                      : k == 3 || k == 5 || k == 7 ? -1
                                                   : 0);
    if (any(o < 0) || o.x >= W || o.y >= H)
      continue;
    Guide e = G[o.y * W + o.x];
    if (e.valid != c.valid)
      return true;
    if (c.valid < .5)
      continue;
    if (dot(float3(e.n), float3(c.n)) < .8 ||
        abs(dot(float3(c.n), float3(e.p) - float3(c.p))) > .004 + .0015 * c.t)
      return true;
  }
  return false;
}
struct Filt {
  uint width, height, step;
  float spp;
  uint hist;
  float maxN, clip;
  uint iter;
};
kernel void temporal(constant Filt &F [[buffer(0)]], constant Cam *cam [[buffer(1)]],
                     constant Cam *old [[buffer(2)]], device const float4 *accD [[buffer(3)]],
                     device const float4 *accS [[buffer(4)]], device const float4 *accX [[buffer(5)]],
                     device const Guide *G [[buffer(6)]], device const Guide *H [[buffer(7)]],
                     device const float4 *hD [[buffer(8)]], device const float4 *hS [[buffer(9)]],
                     device const float4 *hV [[buffer(10)]], device float4 *oD [[buffer(11)]],
                     device float4 *oS [[buffer(12)]], device float4 *oV [[buffer(13)]],
                     device const uint2 *objMat [[buffer(14)]], uint2 g [[thread_position_in_grid]]) {
  int W = F.width, Ht = F.height;
  uint i = g.y * W + g.x;
  float k = 1 / F.spp;
  float3 d = accD[i].rgb * k, s = accS[i].rgb * k;
  uint n4 = W * Ht;
  float vd = max(0., accD[i].w * k - pow(lum(d), 2.)) * k,
        vs = max(0., accX[n4 + i].w * k - pow(lum(s), 2.)) * k;
  float nD = 0, nS = 0;
  float3 pd = 0, ps = 0;
  float2 pv = 0;
  Guide c = G[i];
  float rough = accX[i].w / max(1., accX[n4 * 2 + i].w);
  if (F.hist) {
    float2 res = float2(W, Ht);
    for (int ch = 0; ch < 2; ch++) {
      float3 tgt = c.prev;
      if (ch == 1) {
        float ht = accS[i].w * k;
        float3 dir = normalize(float3(c.p) - cam[0].eye.xyz);
        float m = ht * saturate(1 - rough * 1.6);
        tgt = float3(c.prev) + dir * m;
        float gl = accX[n4 * 3 + i].w * k * 2;
        if (gl > 0 && c.valid < .5)
          tgt = cam[0].eye.xyz + dir * (gl + ht * 2);
      }
      float2 q = project(old[0], tgt, res);
      if (q.x < 0 || q.y < 0 || q.x > W - 1.001 || q.y > Ht - 1.001)
        continue;
      int2 b = int2(floor(q));
      float2 f = q - float2(b);
      float ws = 0;
      float4 a = 0;
      float2 v = 0;
      for (int t = 0; t < 4; t++) {
        int2 o = b + int2(t & 1, t >> 1);
        uint j = o.y * W + o.x;
        Guide e = H[j];
        float w = ((t & 1) ? f.x : 1 - f.x) * ((t >> 1) ? f.y : 1 - f.y);
        bool ok = e.id == c.id && e.valid == c.valid && dot(float3(e.n), float3(c.n)) > .9 &&
                  (c.valid < .5 || abs(dot(float3(c.n), float3(e.p) - float3(c.prev))) <
                                       .004 + .004 * c.t + (ch == 1 ? .05 : 0.));
        if (!ok || w < 1e-4 || (ch ? hS[j].w : hD[j].w) < .5)
          continue;
        a += w * (ch ? hS[j] : hD[j]);
        v += w * hV[j].xy;
        ws += w;
      }
      if (ws > .02) {
        a /= ws;
        v /= ws;
        if (ch) {
          ps = a.rgb;
          nS = a.w;
          pv.y = v.y;
        } else {
          pd = a.rgb;
          nD = a.w;
          pv.x = v.x;
        }
      }
    }
  }
  if (F.clip > 0 || (c.valid > .5 && objMat[c.id].y)) { // something is moving: keep old light within
                                                        // what this neighbourhood shows now
    float3 m = 0, m2 = 0, sm = 0, sm2 = 0;
    float n = 0;
    for (int y = -3; y <= 3; y++)
      for (int x = -3; x <= 3; x++) {
        int2 o = clamp(int2(g) + int2(x, y), int2(0), int2(W - 1, Ht - 1));
        uint j = o.y * W + o.x;
        if (G[j].id != c.id)
          continue;
        float3 v = accD[j].rgb * k;
        m += v;
        m2 += v * v;
        v = accS[j].rgb * k;
        sm += v;
        sm2 += v * v;
        n++;
      }
    m /= n;
    m2 /= n;
    sm /= n;
    sm2 /= n;
    float3 sd = sqrt(max(0., m2 - m * m)), ss = sqrt(max(0., sm2 - sm * sm));
    float e = .75;
    float3 q = clamp(pd, m - sd * e, m + sd * e);
    if (nD > 0 && lum(abs(q - pd)) > .04 * lum(pd))
      nD = min(nD, 6.);
    pd = q;
    q = clamp(ps, sm - ss * e, sm + ss * e);
    if (nS > 0 && lum(abs(q - ps)) > .04 * lum(ps))
      nS = min(nS, 6.);
    ps = q;
  }
  nD = min(nD + 1, F.maxN);
  nS = min(nS + 1, min(F.maxN, rough < .24 ? 12. : 20.));
  float aD = 1 / nD, aS = 1 / nS;
  if (edgeAt(G, int2(g), W, Ht)) { // light from two surfaces: never remembered, never shared
    oD[i] = float4(d, 0);
    oS[i] = float4(s, 0);
    oV[i] = float4(vd, vs, rough, 0);
    return;
  }
  oD[i] = float4(mix(pd, d, aD), nD);
  oS[i] = float4(mix(ps, s, aS), nS);
  oV[i] = float4((1 - aD) * (1 - aD) * pv.x + aD * aD * vd, (1 - aS) * (1 - aS) * pv.y + aS * aS * vs,
                 rough, 0);
}
kernel void atrous(constant Filt &F [[buffer(0)]], constant Cam *cam [[buffer(1)]],
                   device const float4 *iD [[buffer(2)]], device const float4 *iS [[buffer(3)]],
                   device const float4 *iV [[buffer(4)]], device const Guide *G [[buffer(5)]],
                   device const float4 *accX [[buffer(6)]], device float4 *oD [[buffer(7)]],
                   device float4 *oS [[buffer(8)]], device float4 *oV [[buffer(9)]],
                   uint2 g [[thread_position_in_grid]]) {
  int W = F.width, H = F.height;
  uint i = g.y * W + g.x;
  device const float4 *aN = accX + 2 * W * H;
  Guide c = G[i];
  float3 n0 = aN[i].xyz;
  float l = length(n0);
  n0 = l > 0 ? n0 / l : float3(c.n);
  float2 v0 = 0;
  float kw[3] = {.25, .125, .0625};
  for (int y = -1; y <= 1; y++)
    for (int x = -1; x <= 1; x++) {
      int2 o = clamp(int2(g) + int2(x, y), int2(0), int2(W - 1, H - 1));
      v0 += iV[o.y * W + o.x].xy * kw[abs(x) + abs(y)];
    }
  float rough = iV[i].z;
  float3 d0 = iD[i].rgb, s0 = iS[i].rgb;
  float sd = 3.2 * sqrt(v0.x) + 1e-4 * lum(d0) + 1e-5, ss = 2.6 * sqrt(v0.y) + 1e-5;
  float ld = lum(d0), ls = lum(s0);
  float3 D = 0, S = 0;
  float wd = 0, ws = 0;
  float2 V = 0;
  float K[3] = {.375, .25, .0625};
  float px = cam[0].lens.z * c.t * F.step;
  bool doS = F.iter < (rough < .12 ? 1u : rough < .24 ? 2u : rough < .4 ? 4u : 5u);
  for (int y = -2; y <= 2; y++)
    for (int x = -2; x <= 2; x++) {
      int2 o = int2(g) + int2(x, y) * int(F.step);
      if (any(o < 0) || o.x >= W || o.y >= H)
        continue;
      uint j = o.y * W + o.x;
      float w = K[abs(x)] * K[abs(y)];
      if (j != i) {
        if (iD[j].w < .5)
          continue;
        Guide e = G[j];
        if (e.valid != c.valid || e.id == 0xffffu && c.id != 0xffffu)
          continue;
        float3 n1 = aN[j].xyz;
        float m = length(n1);
        n1 = m > 0 ? n1 / m : float3(e.n);
        w *= pow(saturate(dot(n0, n1)), F.iter == 0 ? 90. : 48.);
        if (c.valid > .5) {
          float pd = abs(dot(float3(c.n), float3(e.p) - float3(c.p)));
          w *= exp(-pd / (.6 * px + .0008));
        }
        if (e.id != c.id)
          w *= .35;
        if (w < 1e-5)
          continue;
      }
      float a = w * exp(-abs(lum(iD[j].rgb) - ld) / sd),
            b = doS ? w * exp(-abs(lum(iS[j].rgb) - ls) / ss) * exp(-abs(iV[j].z - rough) * 12)
                    : (j == i ? 1. : 0.);
      D += a * iD[j].rgb;
      wd += a;
      S += b * iS[j].rgb;
      ws += b;
      V += float2(a * a, b * b) * iV[j].xy;
    }
  oD[i] = float4(D / max(1e-9, wd), iD[i].w);
  oS[i] = float4(S / max(1e-9, ws), iS[i].w);
  oV[i] = float4(V.x / max(1e-12, wd * wd), V.y / max(1e-12, ws * ws), rough, 0);
}
// ---- camera: light to picture ----
struct Post {
  uint width, height;
  float exposure, spp;
  float4 wb;
  float bloom, vignette, grain, contrast;
  uint frame, mode;
  float sat, pad;
};
kernel void compose(constant Post &P [[buffer(0)]], device const float4 *D [[buffer(1)]],
                    device const float4 *S [[buffer(2)]], device const float4 *accD [[buffer(3)]],
                    device const float4 *accX [[buffer(4)]], device const float4 *accS [[buffer(5)]],
                    device const Guide *G [[buffer(6)]],
                    texture2d<float, access::write> out [[texture(0)]],
                    uint2 g [[thread_position_in_grid]]) {
  uint i = g.y * P.width + g.x, n4 = P.width * P.height;
  float k = 1 / P.spp;
  float3 a = accX[i].rgb * k, c = accX[n4 + i].rgb * k, e = accX[n4 * 3 + i].rgb * k,
         rd = accD[i].rgb * k;
  float3 r = clamp(c / max(a * rd, float3(1e-6)), 0., 6.);
  r = select(r, float3(1), a * rd < 1e-5);
  // The ratio is exact at edges; inside a surface it is 1 and brings no noise back.
  float3 v = D[i].rgb * a * r + S[i].rgb + e;
  if (P.mode == 1)
    v = D[i].rgb * .31831;
  if (P.mode == 2)
    v = S[i].rgb;
  if (P.mode == 3)
    v = a * 1000;
  v *= P.exposure * P.wb.rgb;
  out.write(float4(min(v, 200.), 1), g);
}
inline float3 sq(float3 c) { return c / (1 + max(c.x, max(c.y, c.z))); }
inline float3 usq(float3 c) { return c / max(.004, 1 - max(c.x, max(c.y, c.z))); }
// A pixel split between two surfaces takes the clean colours either side, mixed by coverage.
// Coverage comes from albedo, normal and position, which carry no light noise, so edges do not sizzle.
struct Feat {
  float3 a, n, p;
  float c, e;
};
inline Feat feat(device const float4 *X, uint i, uint n4, float k, float er) {
  Feat f;
  f.e = lum(X[n4 * 3 + i].rgb) * k * er;
  f.a = X[i].rgb * k * 2;
  f.n = X[n4 * 2 + i].xyz * k;
  f.p = X[n4 * 4 + i].xyz * k;
  f.c = X[n4 * 2 + i].w * k * 1.5;
  return f;
}
inline float fd(Feat a, Feat b, Feat c) {
  return dot(a.a - c.a, b.a - c.a) + dot(a.n - c.n, b.n - c.n) + dot(a.p - c.p, b.p - c.p) +
         (a.c - c.c) * (b.c - c.c) + (a.e - c.e) * (b.e - c.e);
}
kernel void edges(constant Post &P [[buffer(0)]], device const float4 *accD [[buffer(3)]],
                  device const float4 *X [[buffer(4)]], device const float4 *accS [[buffer(5)]],
                  device const Guide *G [[buffer(6)]], texture2d<float> in [[texture(0)]],
                  texture2d<float, access::write> out [[texture(1)]],
                  uint2 g [[thread_position_in_grid]]) {
  int W = P.width, H = P.height;
  uint n4 = W * H, i = g.y * W + g.x;
  float k = 1 / P.spp;
  float3 raw = (X[n4 + i].rgb * k + accS[i].rgb * k + X[n4 * 3 + i].rgb * k) * P.exposure * P.wb.rgb;
  float sg, lr = lum(raw);
  {
    float ld = lum(accD[i].rgb) * k, vd = max(0., accD[i].w * k - ld * ld) * k,
          ls = lum(accS[i].rgb) * k, vs = max(0., X[n4 + i].w * k - ls * ls) * k, A = lum(X[i].rgb) * k;
    sg = sqrt(vd * A * A + vs) * P.exposure;
  }
  if (P.mode != 0) {
    out.write(in.read(g), g);
    return;
  }
  if (!edgeAt(G, int2(g), W,
              H)) { // features thinner than a pixel can miss its centre: the samples still saw them
    float3 q = in.read(g).rgb;
    Guide c = G[i];
    float in1 = c.valid > .5
                    ? smoothstep(.008, .03,
                                 1 - dot(X[n4 * 2 + i].xyz / max(1e-3, X[n4 * 2 + i].w), float3(c.n)))
                    : smoothstep(.01, .04, X[n4 * 2 + i].w * k);
    float e = abs(lum(q) - lr);
    out.write(float4(mix(q, raw, in1 * smoothstep(2 * sg + .02 * lr, 4 * sg + .05 * lr, e)), 1), g);
    return;
  }
  float er = 0;
  for (int y = -3; y <= 3; y++)
    for (int x = -3; x <= 3; x++) {
      int2 o = clamp(int2(g) + int2(x, y), int2(0), int2(W - 1, H - 1));
      er = max(er, lum(X[n4 * 3 + o.y * W + o.x].rgb) * k);
    }
  er = er * P.exposure > .02 ? 1 / er : 0;
  Feat me = feat(X, i, n4, k, er);
  int2 c1 = -1, c2 = -1;
  float b1 = 1e9;
  Feat f1, f2;
  float3 lo = 1e9, hi = 0;
  int2 cand[25];
  int nc = 0;
  for (int y = -3; y <= 3; y++)
    for (int x = -3; x <= 3; x++) {
      int2 o = int2(g) + int2(x, y);
      if (any(o < 0) || o.x >= W || o.y >= H || x * x + y * y > 10)
        continue;
      if (edgeAt(G, o, W, H))
        continue;
      float3 q = in.read(uint2(o)).rgb;
      lo = min(lo, q);
      hi = max(hi, q);
      if (nc < 25)
        cand[nc++] = o;
      Feat f = feat(X, o.y * W + o.x, n4, k, er);
      float d = fd(f, f, me) + .002 * (x * x + y * y);
      if (d < b1) {
        b1 = d;
        c1 = o;
        f1 = f;
      }
    }
  float3 res = 0;
  bool ok = false;
  if (nc > 1) {
    float best = 1e9;
    for (int q = 0; q < nc; q++) {
      Feat f = feat(X, cand[q].y * W + cand[q].x, n4, k, er);
      float dd = fd(f, f, f1);
      if (dd < .01)
        continue;
      float w = saturate(fd(me, f1, f) / dd);
      Feat m;
      m.a = mix(f.a, f1.a, w);
      m.n = mix(f.n, f1.n, w);
      m.p = mix(f.p, f1.p, w);
      m.c = mix(f.c, f1.c, w);
      m.e = mix(f.e, f1.e, w);
      int2 dv = cand[q] - int2(g);
      float err = fd(m, m, me) + .0008 * dot(float2(dv), float2(dv));
      if (err < best) {
        best = err;
        float3 A = in.read(uint2(c1)).rgb, B = in.read(uint2(cand[q])).rgb;
        res = usq(mix(sq(B), sq(A), w));
        ok = err < .03;
      }
    }
    if (!ok && b1 < .006) {
      res = in.read(uint2(c1)).rgb;
      ok = true;
    }
  }
  { // believe the clean mix only while it agrees with this pixel's own samples, within their measured
    // noise
    if (ok) {
      float e = abs(lum(res) - lr);
      res = mix(res, raw, smoothstep(2.2 * sg + .03 * lr, 4. * sg + .08 * lr, e));
    }
  }
  if (!ok) {
    float3 s = in.read(g).rgb;
    float d = lum(abs(raw - s)) / (lum(raw) + lum(s) + 1e-4) * 2;
    res = mix(s, raw, smoothstep(.12, .45, d));
  }
  out.write(float4(res, 1), g);
}
kernel void down(texture2d<float> in [[texture(0)]], texture2d<float, access::write> out [[texture(1)]],
                 uint2 g [[thread_position_in_grid]]) {
  constexpr sampler s(filter::linear, address::clamp_to_edge);
  float2 r = 1 / float2(out.get_width(), out.get_height());
  float2 u = (float2(g) + .5) * r;
  float3 c = 0;
  for (int y = -1; y <= 1; y++)
    for (int x = -1; x <= 1; x++)
      c += min(in.sample(s, u + float2(x, y) * r * .5).rgb, 40.) * (x == 0 ? 2. : 1.) *
           (y == 0 ? 2. : 1.) / 16;
  out.write(float4(c, 1), g);
}
kernel void up(texture2d<float> in [[texture(0)]], texture2d<float> base [[texture(1)]],
               texture2d<float, access::write> out [[texture(2)]],
               uint2 g [[thread_position_in_grid]]) {
  constexpr sampler s(filter::linear, address::clamp_to_edge);
  float2 r = 1 / float2(out.get_width(), out.get_height());
  float2 u = (float2(g) + .5) * r;
  float2 q = 1 / float2(in.get_width(), in.get_height());
  float3 c = 0;
  for (int y = -1; y <= 1; y++)
    for (int x = -1; x <= 1; x++)
      c += in.sample(s, u + float2(x, y) * q).rgb * (x == 0 ? 2. : 1.) * (y == 0 ? 2. : 1.) / 16;
  out.write(float4(mix(base.read(g).rgb, c, .62), 1), g);
}
inline float3 agx(float3 c, float contrast,
                  float sat) { // AgX base curve (T. Sobotka; polynomial fit by B. Wrensch)
  const float3x3 A = float3x3(float3(.842479062253094, .0423282422610123, .0423756549057051),
                              float3(.0784335999999992, .878468636469772, .0784336),
                              float3(.0792237451477643, .0791661274605434, .879142973793104));
  const float3x3 B = float3x3(float3(1.19687900512017, -.0528968517574562, -.0529716355144438),
                              float3(-.0980208811401368, 1.15190312990417, -.0980434501171241),
                              float3(-.0990297440797205, -.0989611768448433, 1.15107367264116));
  float3 v = A * max(c, 1e-10);
  v = clamp((log2(v) + 12.47393) / (4.026069 + 12.47393), 0., 1.);
  float3 x2 = v * v, x4 = x2 * x2;
  v = 15.5 * x4 * x2 - 40.14 * x4 * v + 31.96 * x4 - 6.868 * x2 * v + .4298 * x2 + .1191 * v - .00232;
  v = pow(max(v, 0.), float3(contrast));
  float l = lum(v);
  v = l + (v - l) * sat;
  return saturate(B * v);
}
kernel void finish(constant Post &P [[buffer(0)]], texture2d<float> in [[texture(0)]],
                   texture2d<float> glow [[texture(1)]], device uchar4 *out [[buffer(1)]],
                   uint2 g [[thread_position_in_grid]]) {
  constexpr sampler s(filter::linear, address::clamp_to_edge);
  float2 res = float2(P.width, P.height), u = (float2(g) + .5) / res;
  float3 c = in.read(g).rgb;
  c = mix(c, glow.sample(s, u).rgb, P.bloom);
  float2 q = (u - .5) * float2(res.x / res.y, 1);
  c *= 1 / pow(1 + P.vignette * dot(q, q), 2.);
  float3 v = agx(c, P.contrast, P.sat);
  uint h = hash2(g.x + g.y * P.width, P.frame * 131 + 7);
  float t = (float(h & 0xffff) + float(h >> 16)) / 65535. - 1;
  float l = lum(v);
  v += t * P.grain * (.35 + 1.3 * sqrt(max(0., l * (1 - l))));
  out[g.y * P.width + g.x] = uchar4(uchar3(saturate(v) * 255 + .5), 255);
}
