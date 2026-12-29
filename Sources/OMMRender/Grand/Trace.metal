#include <metal_stdlib>
#include <metal_raytracing>
using namespace metal;
using namespace raytracing;

struct Camera {
    float4 origin, right, up, forward; // right and up span half the picture at unit distance
    float lens, focus;
    uint width, height, first, count, seed, lights;
    uint2 offset, band;
};
struct Light { float4 center, u, v, color; }; // center.w: 1 for a disc, color.w: group

enum Material : uint {
    Lacquer, Plate, Spruce, Steel, Copper, Nickel, RedFelt, Brass, Damper, WhiteFelt, Maple, Graphite,
    WhiteKey, BlackKey, KeyWood, Mahogany, Floor, DarkWood, DarkFelt, Leather, Slot
};

// MARK: Random numbers: Owen-scrambled Sobol points, a fresh pair for each decision

inline uint mixBits(uint x) { x ^= x >> 16; x *= 0x7feb352du; x ^= x >> 15; x *= 0x846ca68bu; return x ^ (x >> 16); }
inline uint join(uint a, uint b) { return mixBits(a * 0x9e3779b9u ^ (b + 0x7f4a7c15u + (a << 6) + (a >> 2))); }
inline uint scramble(uint x, uint seed) {
    x = reverse_bits(x);
    x += seed; x ^= x * 0x6c50b47cu; x ^= x * 0xb82f1e52u; x ^= x * 0xc7afe638u; x ^= x * 0x8d22f6e6u;
    return reverse_bits(x);
}
struct Sampler {
    uint index, seed, dimension;
    float2 next() {
        uint s = join(seed, dimension++);
        uint i = scramble(index, s);
        uint x = reverse_bits(i), y = 0;
        for (uint v = 1u << 31, k = i; k != 0; k >>= 1, v ^= v >> 1) { if (k & 1) y ^= v; }
        return min(float2(scramble(x, join(s, 1)), scramble(y, join(s, 2))) * 2.3283064365386963e-10, 0.99999994);
    }
};

// MARK: Procedural texture

inline float hash1(float2 p) { uint2 q = as_type<uint2>(p + 0.0); return float(join(q.x, q.y) >> 8) / 16777216.0; }
inline float2 hash2(float2 p) { float a = hash1(p); return float2(a, hash1(p + 37.17 + a)); }
inline float noise(float2 p) {
    float2 i = floor(p), f = p - i;
    f = f * f * f * (f * (f * 6 - 15) + 10);
    return mix(mix(hash1(i), hash1(i + float2(1, 0)), f.x), mix(hash1(i + float2(0, 1)), hash1(i + 1), f.x), f.y);
}
inline float fbm(float2 p, int octaves) {
    float s = 0, a = 0.5;
    for (int k = 0; k < octaves; k++) { s += a * noise(p); p = float2(0.8, 0.6) * p.x * 2.03 + float2(-0.6, 0.8) * p.y * 2.03 + 11.3; a *= 0.5; }
    return s;
}

struct Surface {
    float3 base = 0.5, normal = 0, coatNormal = 0;
    float metal = 0, rough = 0.4, coat = 0, coatRough = 0.1, sheen = 0;
};

// Bends a normal by the slope of a height, sampled in plan.
inline float3 bend(float3 n, float2 slope) { return normalize(n - float3(slope, 0) * abs(n.z)); }
#define SLOPE(expr, e) float2((expr(p.xy + float2(e, 0)) - expr(p.xy - float2(e, 0))) / (2 * e), (expr(p.xy + float2(0, e)) - expr(p.xy - float2(0, e))) / (2 * e))

inline float wood(float2 q, float ring, float wander, thread float &fleck) {
    // q.y runs with the grain.
    float x = q.x + wander * (fbm(float2(q.x * 6, q.y * 0.9), 3) - 0.5);
    float r = x / ring + 1.6 * noise(float2(x / ring * 0.13, 3.7));
    float phase = fract(r), id = floor(r);
    float late = smoothstep(0.35, 0.93, phase) * (1 - smoothstep(0.93, 1.0, phase));
    fleck = noise(float2(q.x * 900, q.y * 26)) * 0.6 + noise(float2(q.x * 2600, q.y * 60)) * 0.4;
    return late * (0.55 + 0.45 * hash1(float2(id, 1.5)));
}
inline float dust(float2 p, float cell, float chance) {
    float2 i = floor(p / cell), h = hash2(i);
    float d = length((fract(p / cell) - 0.15 - 0.7 * h) * cell);
    return hash1(i + 9.1) < chance ? smoothstep(0.00016, 0.00006, d) : 0.0;
}
inline float plateHills(float2 q) { return 0.00016 * noise(q * 55) + 0.00005 * noise(q * 210); }
inline float leatherHills(float2 q) {
    float best = 1;
    float2 c = q / 0.0016, i = floor(c);
    for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) best = min(best, length(i + float2(x, y) + hash2(i + float2(x, y)) - c));
    return 0.00016 * best;
}

inline Surface surface(uint id, float3 p, float3 n) {
    uint material = id & 0xFF;
    float part = float(id >> 8);
    Surface s;
    s.normal = n; s.coatNormal = n;
    float2 shift = float2(part * 1.713, part * 0.917);
    switch (material) {
    case Lacquer: {
        float smear = fbm(p.xy * float2(9, 7) + shift, 4);
        float speck = n.z > 0.7 ? dust(p.xy, 0.0085, 0.16) + dust(p.xy + 3.3, 0.0041, 0.04) : 0;
        s.base = mix(float3(0.0045, 0.0045, 0.0050), float3(0.22, 0.21, 0.19), speck * 0.7);
        s.rough = 0.5; s.coat = 1;
        s.coatRough = 0.035 + 0.05 * smoothstep(0.42, 0.75, smear);
        s.coatNormal = bend(n, 0.0016 * (float2(noise(p.xy * 38), noise(p.xy * 38 + 50)) - 0.5) + 0.0040 * (float2(noise(p.xy * 6), noise(p.xy * 6 + 50)) - 0.5));
        break; }
    case Plate: {
        float cloud = fbm(p.xy * 7, 4), fine = noise(p.xy * 2600), grain = noise(p.xy * 900 + 7);
        s.base = float3(0.470, 0.283, 0.105) * (0.88 + 0.18 * cloud + 0.10 * (fine - 0.5));
        s.metal = 0.88; s.rough = 0.31 + 0.09 * cloud;
        s.normal = bend(n, SLOPE(plateHills, 0.0015) + 0.10 * (float2(fine, noise(p.xy * 2600 + 31)) - 0.5) + 0.05 * (float2(grain, noise(p.xy * 900 + 71)) - 0.5));
        s.coat = 0.75; s.coatRough = 0.17;
        s.coatNormal = bend(n, SLOPE(plateHills, 0.0015));
        float speck = n.z > 0.8 ? dust(p.xy, 0.009, 0.10) : 0;
        s.base = mix(s.base, float3(0.35, 0.33, 0.28), speck * 0.6); s.metal *= 1 - speck;
        break; }
    case Spruce: {
        float2 g = normalize(float2(-0.63, 0.777)), q = float2(dot(p.xy, float2(g.y, -g.x)), dot(p.xy, g));
        float fleck, late = wood(q, 0.0021 + 0.0011 * noise(float2(q.x * 9, 1)), 0.006, fleck);
        float plank = floor(q.x / 0.098), tone = hash1(float2(plank, 4.2));
        s.base = mix(float3(0.600, 0.372, 0.150), float3(0.300, 0.140, 0.040), late * 0.95) * (0.90 + 0.16 * tone) * (0.94 + 0.12 * fleck);
        s.base *= 0.92 + 0.16 * fbm(p.xy * 4, 3);
        s.coat = 0.9; s.coatRough = 0.12; s.rough = 0.6;
        s.coatNormal = bend(n, float2(g.y, -g.x) * (late - 0.4) * 0.010);
        break; }
    case Steel: s.base = float3(0.600, 0.585, 0.560) * (0.86 + 0.14 * hash1(float2(part, 2))); s.metal = 1; s.rough = 0.17; break;
    case Copper: {
        if (part > 899) { s.base = float3(0.70, 0.47, 0.34); s.metal = 1; s.rough = 0.22; break; }
        float tarnish = noise(float2(part * 3.1, p.y * 7)) * 0.6 + 0.4 * noise(float2(part, p.y * 60));
        s.base = mix(float3(0.830, 0.455, 0.300), float3(0.560, 0.285, 0.180), tarnish * 0.75); s.metal = 1; s.rough = 0.24;
        s.normal = normalize(n + float3(0.10, 0.52, 0) * sin(p.y * 6.2831853 / 0.00115 + part));
        break; }
    case Nickel: s.base = float3(0.640, 0.610, 0.560); s.metal = 1; s.rough = 0.13 + 0.10 * noise(p.xy * 400 + shift); break;
    case Brass:
        // Pedals are polished, and worn along the foot.
        if (part == 60) { s.base = float3(0.790, 0.600, 0.335); s.metal = 1; s.rough = 0.13 + 0.05 * fbm(p.xy * float2(420, 60), 3); break; }
        s.base = float3(0.800, 0.560, 0.235); s.metal = 1; s.rough = 0.20 + 0.12 * noise(p.xy * 260 + shift); break;
    case RedFelt: {
        float a = noise(p.xy * 1500), b = noise(p.xy * 420 + 9), c = fbm(p.xy * 26, 3);
        s.base = float3(0.350, 0.017, 0.021) * (0.66 + 0.36 * a + 0.24 * b + 0.20 * c);
        s.normal = bend(n, 0.9 * (float2(a, noise(p.xy * 1500 + 40)) - 0.5) + 0.4 * (float2(b, noise(p.xy * 420 + 60)) - 0.5));
        s.sheen = 0.35;
        break; }
    case Damper: {
        s.base = float3(0.0060); s.rough = 0.5; s.coat = 0.85; s.coatRough = 0.15 + 0.10 * noise(p.xy * 60 + shift);
        s.coatNormal = bend(n, 0.012 * (float2(noise(p.xy * float2(900, 90) + shift), noise(p.xy * 160 + shift)) - 0.5));
        float speck = n.z > 0.7 ? dust(p.xy, 0.0062, 0.14) : 0;
        s.base = mix(s.base, float3(0.2), speck * 0.7);
        break; }
    case WhiteFelt: {
        float a = noise(p.xy * 1700 + shift), b = fbm(p.xy * 300 + shift, 3);
        s.base = float3(0.690, 0.665, 0.600) * (0.76 + 0.20 * a + 0.22 * b);
        s.normal = bend(n, 0.7 * (float2(a, noise(p.xy * 1700 + 45)) - 0.5));
        s.sheen = 0.15;
        break; }
    case Maple: {
        float fleck, late = wood(p.yx * float2(1, 1) + shift, 0.004, 0.02, fleck);
        s.base = mix(float3(0.560, 0.360, 0.180), float3(0.430, 0.245, 0.110), late * 0.6) * (0.86 + 0.24 * fleck);
        s.coat = 0.5; s.coatRough = 0.25;
        break; }
    case Graphite: s.base = float3(0.026, 0.028, 0.032) * (0.7 + 0.6 * noise(p.xy * 900)); s.coat = 1; s.coatRough = 0.34; break;
    case WhiteKey: {
        float tone = hash1(float2(part, 6.0));
        s.base = float3(0.800, 0.775, 0.715) * (0.975 + 0.035 * tone);
        s.base *= 1 - 0.035 * smoothstep(0.55, 0.85, fbm(p.xy * float2(60, 25) + shift, 3));
        s.coat = 1; s.coatRough = 0.11 + 0.10 * fbm(p.xy * float2(50, 30) + shift * 3, 3);
        s.coatNormal = bend(n, 0.0030 * (float2(noise(p.xy * 70 + shift), noise(p.xy * 70 + shift + 20)) - 0.5));
        break; }
    case BlackKey: {
        float streak = noise(float2(p.x * 3200, p.y * 60) + shift), pore = smoothstep(0.80, 0.95, noise(float2(p.x * 5200, p.y * 260) + shift));
        s.base = float3(0.0085, 0.0078, 0.0072) * (0.6 + 0.8 * streak);
        s.coat = 0.9 - 0.4 * pore; s.coatRough = 0.20 + 0.08 * streak + 0.06 * fbm(p.xy * 60 + shift, 2);
        break; }
    case KeyWood: s.base = float3(0.560, 0.375, 0.195) * (0.8 + 0.3 * noise(float2(p.x * 900, p.y * 30) + shift)); break;
    case Mahogany: {
        float a = fbm(float2((p.x + p.y) * 3.0, p.z * 60), 4), b = noise(float2((p.x + p.y) * 24, p.z * 900));
        s.base = mix(float3(0.165, 0.050, 0.020), float3(0.075, 0.020, 0.009), a) * (0.75 + 0.5 * b);
        s.coat = 1; s.coatRough = 0.10;
        break; }
    case Floor: {
        // Planks lie across the length of the instrument.
        float width = 0.138, row = floor(p.y / width), length_ = 1.9 + 0.5 * hash1(float2(row, 2)), along = p.x + 5.3 * hash1(float2(row, 8));
        float board = floor(along / length_), key = hash1(float2(row, board));
        float2 q = float2(p.y + key * 3.1, along + key * 17);
        float fleck, late = wood(q, 0.0062, 0.090, fleck);
        float pore = smoothstep(0.62, 0.95, noise(float2(q.x * 1500, q.y * 7)) * 0.7 + noise(float2(q.x * 700, q.y * 15)) * 0.3);
        fleck = noise(float2(q.x * 520, q.y * 4)) * 0.6 + noise(float2(q.x * 1900, q.y * 6)) * 0.4;
        float3 tone = mix(float3(0.190, 0.104, 0.052), float3(0.265, 0.156, 0.084), key);
        s.base = tone * (1 - 0.30 * late) * (0.80 + 0.34 * fleck) * (1 - 0.40 * pore) * (0.82 + 0.34 * fbm(p.xy * 2.1, 3));
        float seam = min(min(fract(p.y / width), 1 - fract(p.y / width)) * width, min(fract(along / length_), 1 - fract(along / length_)) * length_);
        s.base *= mix(0.12, 1.0, smoothstep(0.0004, 0.0015, seam));
        float2 scuff = float2(fbm(p.xy * 5 + 30, 4), fbm(p.xy * float2(80, 14), 3));
        // The stage falls away into the dark.
        float pool = smoothstep(6.4, 1.9, length((p.xy - float2(0.0, 1.2)) * float2(1.0, 0.85)));
        s.base *= pool;
        s.coat = 0.9 * pool; s.coatRough = 0.27 + 0.10 * scuff.x + 0.06 * scuff.y;
        s.coatNormal = bend(n, 0.006 * (float2(noise(p.xy * 40), noise(p.xy * 40 + 9)) - 0.5) + float2(0, 0.010 * (fract(p.y / width) - 0.5) + 0.004 * (key - 0.5)));
        break; }
    case DarkWood: s.base = float3(0.045, 0.028, 0.017); s.coat = 0.3; s.coatRough = 0.4; break;
    case DarkFelt: s.base = float3(0.016, 0.015, 0.015) * (0.6 + 0.8 * noise(p.xy * 1500)); break;
    case Leather: {
        s.base = float3(0.0085, 0.0080, 0.0078); s.coat = 0.9; s.coatRough = 0.30 + 0.10 * fbm(p.xy * 20, 3);
        s.coatNormal = bend(n, SLOPE(leatherHills, 0.0003)); s.normal = s.coatNormal;
        break; }
    default: s.base = float3(0.006); break;
    }
    return s;
}

// MARK: Reflection

inline float luma(float3 c) { return dot(c, float3(0.229, 0.692, 0.079)); }
inline float schlick(float f0, float c) { float k = 1 - c, k2 = k * k; return f0 + (1 - f0) * k2 * k2 * k; }
inline float ggxD(float nh, float a) { float a2 = a * a, d = nh * nh * (a2 - 1) + 1; return a2 / (M_PI_F * d * d); }
inline float smithG1(float c, float a) { float a2 = a * a; return 2 * c / (c + sqrt(a2 + (1 - a2) * c * c)); }
inline void frame(float3 n, thread float3 &t, thread float3 &b) {
    float s = n.z >= 0 ? 1 : -1, a = -1 / (s + n.z), c = n.x * n.y * a;
    t = float3(1 + s * n.x * n.x * a, s * c, -s * n.x); b = float3(c, s + n.y * n.y * a, -n.y);
}
inline float3 sampleNormal(float3 v, float3 n, float a, float2 u) { // visible normals of GGX
    float3 t, b; frame(n, t, b);
    float3 w = normalize(float3(a * dot(v, t), a * dot(v, b), dot(v, n)));
    float phi = 2 * M_PI_F * u.x, z = fma(1 - u.y, 1 + w.z, -w.z), r = sqrt(saturate(1 - z * z));
    float3 h = float3(r * cos(phi), r * sin(phi), z) + w;
    h = normalize(float3(a * h.x, a * h.y, max(1e-6, h.z)));
    return t * h.x + b * h.y + n * h.z;
}
inline float ggxPdf(float3 v, float3 n, float3 h, float a) {
    float nv = max(1e-4, dot(n, v));
    return ggxD(saturate(dot(n, h)), a) * smithG1(nv, a) / (4 * nv);
}
inline float coatShare(thread const Surface &s, float3 v) {
    if (s.coat <= 0) return 0;
    float c = s.coat * schlick(0.04, saturate(dot(s.coatNormal, v)));
    return clamp(c / (c + (1 - c) * luma(s.base) + 1e-4), 0.10, 0.90);
}
// Reflectance times cosine, and the density `sampleSurface` would give this direction.
inline float3 evaluate(thread const Surface &s, float3 v, float3 l, thread float &pdf) {
    pdf = 0;
    float3 h = normalize(v + l), result = 0;
    float share = coatShare(s, v), fcv = 0, fcl = 0;
    if (s.coat > 0) {
        float nl = dot(s.coatNormal, l), nv = max(1e-4, dot(s.coatNormal, v)), a = max(0.0009, s.coatRough * s.coatRough);
        fcv = s.coat * schlick(0.04, saturate(nv)); fcl = s.coat * schlick(0.04, saturate(nl));
        if (nl > 0) {
            result += s.coat * schlick(0.04, saturate(dot(v, h))) * ggxD(saturate(dot(s.coatNormal, h)), a) * smithG1(nv, a) * smithG1(nl, a) / (4 * nv);
            pdf += share * ggxPdf(v, s.coatNormal, h, a);
        }
    }
    float nl = dot(s.normal, l), nv = max(1e-4, dot(s.normal, v));
    if (nl > 0) {
        float through = (1 - fcv) * (1 - fcl);
        if (s.metal > 0) {
            float a = max(0.0009, s.rough * s.rough), k = 1 - saturate(dot(v, h)), k5 = k * k * k * k * k;
            float3 f = s.base + (1 - s.base) * k5;
            result += through * s.metal * f * ggxD(saturate(dot(s.normal, h)), a) * smithG1(nv, a) * smithG1(nl, a) / (4 * nv);
            pdf += (1 - share) * s.metal * ggxPdf(v, s.normal, h, a);
        }
        float3 diffuse = s.base / M_PI_F;
        if (s.sheen > 0) { float k = 1 - saturate(dot(l, h)); diffuse += s.sheen * k * k * k * k * k * mix(float3(1), s.base * 2, 0.6) / M_PI_F; }
        result += through * (1 - s.metal) * diffuse * nl;
        pdf += (1 - share) * (1 - s.metal) * nl / M_PI_F;
    }
    return result;
}
inline float3 sampleSurface(thread const Surface &s, float3 v, float pick, float2 u) {
    float share = coatShare(s, v);
    if (pick < share) return reflect(-v, sampleNormal(v, s.coatNormal, max(0.0009, s.coatRough * s.coatRough), u));
    pick = (pick - share) / (1 - share);
    if (pick < s.metal) return reflect(-v, sampleNormal(v, s.normal, max(0.0009, s.rough * s.rough), u));
    float3 t, b; frame(s.normal, t, b);
    float r = sqrt(u.x), phi = 2 * M_PI_F * u.y;
    return normalize(t * r * cos(phi) + b * r * sin(phi) + s.normal * sqrt(1 - u.x));
}

// MARK: Light

// A dim hall: slatted ceiling, darker walls, tall lamps along them that only reflections see.
inline float3 hall(float3 d, bool isSeen) {
    if (isSeen) return float3(0.0042, 0.0036, 0.0032) * (1 + 2.0 * smoothstep(-0.1, 0.5, d.z));
    if (d.z <= 0) return float3(0.020, 0.016, 0.012);
    float2 q = d.xy / max(d.z, 0.05) * 6.0;
    float slat = smoothstep(0.06, 0.12, abs(fract(q.y * 0.55) - 0.5)), bay = 0.75 + 0.25 * smoothstep(0.02, 0.05, abs(fract(q.x * 0.16) - 0.5));
    float3 ceiling = float3(0.250, 0.228, 0.205) * (0.55 + 0.45 * slat) * bay * (0.8 + 0.4 * noise(q * 0.35));
    float2 c = d.xy / max(d.z, 0.05), e = abs(fract(c * float2(0.62, 0.86) + float2(0.5, 0.22)) - 0.5);
    ceiling += float3(1.00, 0.92, 0.80) * 1.5 * smoothstep(0.30, 0.24, e.x) * smoothstep(0.13, 0.09, e.y);
    float turn = fract(atan2(d.y, d.x) / (2 * M_PI_F) * 7.0 + 0.18), column = smoothstep(0.085, 0.060, abs(turn - 0.5)) * smoothstep(0.03, 0.07, d.z) * smoothstep(0.46, 0.34, d.z);
    return mix(float3(0.075, 0.062, 0.050), ceiling, smoothstep(0.10, 0.45, d.z)) + float3(1.0, 0.84, 0.64) * 2.2 * column;
}
inline float hitLight(constant Light &light, float3 o, float3 d, thread float &cosine) {
    float3 n = normalize(cross(light.u.xyz, light.v.xyz));
    cosine = -dot(d, n);
    if (cosine <= 1e-4) return -1;
    float t = dot(light.center.xyz - o, n) / -cosine;
    if (t <= 0) return -1;
    float3 q = o + d * t - light.center.xyz;
    float a = dot(q, light.u.xyz) / dot(light.u.xyz, light.u.xyz), b = dot(q, light.v.xyz) / dot(light.v.xyz, light.v.xyz);
    bool inside = light.center.w > 0 ? a * a + b * b < 1 : abs(a) < 1 && abs(b) < 1;
    return inside ? t : -1;
}
inline float lightArea(constant Light &light) { return length(cross(light.u.xyz, light.v.xyz)) * (light.center.w > 0 ? M_PI_F : 4); }
// A big diffuser is brighter in the middle.
inline float3 emission(constant Light &light, float3 q) {
    float3 r = q - light.center.xyz;
    float a = dot(r, light.u.xyz) / dot(light.u.xyz, light.u.xyz), b = dot(r, light.v.xyz) / dot(light.v.xyz, light.v.xyz);
    return light.color.rgb * (light.center.w > 0 ? 1.0 : 1.12 - 0.36 * (a * a + b * b));
}

kernel void trace(texture2d<float, access::read_write> group0 [[texture(0)]], texture2d<float, access::read_write> group1 [[texture(1)]],
                  texture2d<float, access::read_write> group2 [[texture(2)]], texture2d<float, access::read_write> albedoOut [[texture(3)]],
                  texture2d<float, access::read_write> normalOut [[texture(4)]],
                  constant Camera &camera [[buffer(0)]], constant Light *lights [[buffer(1)]], constant uint2 *groups [[buffer(2)]],
                  const device packed_float3 *normals [[buffer(3)]], const device packed_uint3 *indices [[buffer(4)]],
                  const device uint *materials [[buffer(5)]], const device packed_float3 *positions [[buffer(6)]],
                  primitive_acceleration_structure world [[buffer(7)]], uint2 position [[thread_position_in_grid]]) {
    uint2 gid = position + camera.band;
    float3 sum[3] = { 0, 0, 0 }, albedoSum = 0, normalSum = 0;
    uint2 pixel = gid + camera.offset;
    uint seed = join(join(pixel.x, pixel.y), camera.seed);
    intersector<triangle_data> tracer;
    tracer.assume_geometry_type(geometry_type::triangle);
    tracer.force_opacity(forced_opacity::opaque);
    intersector<triangle_data> shadow = tracer;
    shadow.accept_any_intersection(true);

    for (uint n = 0; n < camera.count; n++) {
        Sampler random = { camera.first + n, seed, 0 };
        float2 u = random.next();
        float2 jitter = sqrt(-2 * log(max(1e-6, 1 - u.x))) * 0.42 * float2(cos(2 * M_PI_F * u.y), sin(2 * M_PI_F * u.y));
        float2 ndc = (float2(pixel) + 0.5 + jitter) / float2(camera.width, camera.height) * 2 - 1;
        float3 aim = camera.forward.xyz + camera.right.xyz * ndc.x - camera.up.xyz * ndc.y;
        u = random.next();
        float2 lens = sqrt(u.x) * camera.lens * float2(cos(2 * M_PI_F * u.y), sin(2 * M_PI_F * u.y));
        float3 origin = camera.origin.xyz + normalize(camera.right.xyz) * lens.x + normalize(camera.up.xyz) * lens.y;
        float3 target = camera.origin.xyz + aim * camera.focus;
        ray r(origin, normalize(target - origin), 0.0, 100.0);
        float3 through = 1;
        float bsdfPdf = 0;
        for (int bounce = 0; bounce < 7; bounce++) {
            auto hit = tracer.intersect(r, world);
            bool missed = hit.type == intersection_type::none;
            float distance = missed ? 1e9 : hit.distance;
            float3 limit = bounce > 1 ? 6.0 : 60.0;
            if (bounce > 0) {
                for (uint i = 0; i < camera.lights; i++) {
                    float cosine, t = hitLight(lights[i], r.origin, r.direction, cosine);
                    if (t < 0 || t > distance) continue;
                    uint g = uint(lights[i].color.w);
                    float pdf = t * t / (cosine * lightArea(lights[i])) / float(groups[g].y);
                    float weight = bsdfPdf * bsdfPdf / (bsdfPdf * bsdfPdf + pdf * pdf);
                    sum[g] += min(through * emission(lights[i], r.origin + r.direction * t) * weight, limit);
                }
            }
            if (missed) { sum[2] += min(through * hall(r.direction, bounce == 0), limit); break; }

            uint3 tri = indices[hit.primitive_id];
            float2 bary = hit.triangle_barycentric_coord;
            float3 a = positions[tri.x], b = positions[tri.y], c = positions[tri.z];
            float3 p = a + (b - a) * bary.x + (c - a) * bary.y;
            float3 face = normalize(cross(b - a, c - a));
            float3 shade = normalize(float3(normals[tri.x]) * (1 - bary.x - bary.y) + float3(normals[tri.y]) * bary.x + float3(normals[tri.z]) * bary.y);
            float3 v = -r.direction;
            if (dot(face, v) < 0) face = -face;
            if (dot(shade, face) < 0) shade = -shade;
            Surface s = surface(materials[hit.primitive_id], p, shade);
            // Bent normals must still face the viewer.
            if (dot(s.normal, v) < 0.01) s.normal = normalize(s.normal + v * (0.02 - dot(s.normal, v)));
            if (dot(s.coatNormal, v) < 0.01) s.coatNormal = normalize(s.coatNormal + v * (0.02 - dot(s.coatNormal, v)));
            if (bounce == 0) { albedoSum += s.base + s.coat * 0.04; normalSum += s.coat > 0 ? s.coatNormal : s.normal; }
            float3 start = p + face * 4e-5;

            for (uint g = 0; g < 3; g++) {
                float2 q = random.next();
                if (groups[g].y == 0) continue;
                float scaled = q.x * groups[g].y;
                uint i = groups[g].x + min(groups[g].y - 1, uint(scaled));
                q.x = fract(scaled);
                constant Light &light = lights[i];
                float2 e = q * 2 - 1;
                if (light.center.w > 0) { float k = sqrt(q.x), phi = 2 * M_PI_F * q.y; e = k * float2(cos(phi), sin(phi)); }
                float3 point = light.center.xyz + light.u.xyz * e.x + light.v.xyz * e.y, d = point - start;
                float d2 = dot(d, d), l = sqrt(d2);
                d /= l;
                float cosine = -dot(d, normalize(cross(light.u.xyz, light.v.xyz)));
                if (cosine <= 1e-4 || dot(d, face) <= 0) continue;
                float other, pdf = d2 / (cosine * lightArea(light)) / float(groups[g].y);
                float3 f = evaluate(s, v, d, other);
                if (max(f.x, max(f.y, f.z)) <= 0) continue;
                if (shadow.intersect(ray(start, d, 0.0, l - 1e-3), world).type != intersection_type::none) continue;
                float weight = pdf * pdf / (pdf * pdf + other * other);
                sum[g] += min(through * f * emission(light, point) * weight / pdf, limit);
            }

            float2 pick = random.next();
            float3 d = sampleSurface(s, v, pick.x, random.next());
            if (dot(d, face) <= 0) break;
            float3 f = evaluate(s, v, d, bsdfPdf);
            if (bsdfPdf <= 1e-6) break;
            through *= f / bsdfPdf;
            if (bounce > 2) {
                float keep = min(0.95, max(through.x, max(through.y, through.z)));
                if (pick.y > keep) break;
                through /= keep;
            }
            r = ray(start, d, 0.0, 100.0);
        }
    }
    float w = 1.0 / camera.count, k = float(camera.count) / float(camera.first + camera.count);
    group0.write(mix(group0.read(gid), float4(sum[0] * w, 1), k), gid);
    group1.write(mix(group1.read(gid), float4(sum[1] * w, 1), k), gid);
    group2.write(mix(group2.read(gid), float4(sum[2] * w, 1), k), gid);
    albedoOut.write(mix(albedoOut.read(gid), float4(albedoSum * w, 1), k), gid);
    normalOut.write(mix(normalOut.read(gid), float4(normalSum * w, 1), k), gid);
}

inline ray sight(constant Camera &camera, uint2 gid) {
    float2 ndc = (float2(gid + camera.offset) + 0.5) / float2(camera.width, camera.height) * 2 - 1;
    return ray(camera.origin.xyz, normalize(camera.forward.xyz + camera.right.xyz * ndc.x - camera.up.xyz * ndc.y), 0.0, 100.0);
}

// Which key each pixel shows: note number, 255 for parts that hide every string, 253 for those that keep its glow in as well,
// 254 for bass strings, which hide the tenor ones below, or 0.
kernel void keyMap(texture2d<uint, access::write> out [[texture(0)]], constant Camera &camera [[buffer(0)]],
                   const device uint *materials [[buffer(5)]], primitive_acceleration_structure world [[buffer(7)]], uint2 gid [[thread_position_in_grid]]) {
    ray r = sight(camera, gid);
    intersector<triangle_data> tracer;
    auto hit = tracer.intersect(r, world);
    bool missed = hit.type == intersection_type::none;
    uint id = missed ? 0xFF : materials[hit.primitive_id], material = id & 0xFF;
    // How far the line of sight goes before it meets the level of the strings.
    float level = r.direction.z < -1e-4 ? (0.130 - r.origin.z) / r.direction.z : 1e9;
    bool isWire = material == Steel || (material == Copper && (id >> 8) < 900);
    bool hides = !isWire && (missed || hit.distance < level - 0.010 / max(0.05, -r.direction.z) || ((material == Damper || material == WhiteFelt) && r.origin.z + r.direction.z * hit.distance > 0.125));
    uint value = material == WhiteKey || material == BlackKey ? (id >> 8) & 0xFF : hides ? (missed || material == Lacquer || material == Mahogany || material == Floor ? 253 : 255) : material == Copper && isWire ? 254 : 0;
    out.write(uint4(value), gid);
}

// How much of each pixel the instrument and its bench cover, from 0 to 255. The rest is floor or nothing.
kernel void coverMap(texture2d<uint, access::write> out [[texture(0)]], constant Camera &camera [[buffer(0)]],
                     const device uint *materials [[buffer(5)]], primitive_acceleration_structure world [[buffer(7)]], uint2 gid [[thread_position_in_grid]]) {
    intersector<triangle_data> tracer;
    uint covered = 0;
    for (int k = 0; k < 16; k++) {
        float2 at = (float2(gid + camera.offset) + (float2(k & 3, k >> 2) + 0.5) / 4) / float2(camera.width, camera.height) * 2 - 1;
        auto hit = tracer.intersect(ray(camera.origin.xyz, normalize(camera.forward.xyz + camera.right.xyz * at.x - camera.up.xyz * at.y), 0.0, 100.0), world);
        covered += hit.type != intersection_type::none && (materials[hit.primitive_id] & 0xFF) != Floor;
    }
    out.write(uint4(covered * 255 / 16), gid);
}

// The note whose key, hammer or damper shows at each pixel, or 0. The top bit marks dampers. Strings in front are looked through.
kernel void ownerMap(texture2d<uint, access::write> out [[texture(0)]], constant Camera &camera [[buffer(0)]],
                     const device uint *materials [[buffer(5)]], primitive_acceleration_structure world [[buffer(7)]], uint2 gid [[thread_position_in_grid]]) {
    ray r = sight(camera, gid);
    intersector<triangle_data> tracer;
    uint value = 0;
    for (int layer = 0; layer < 12; layer++) {
        auto hit = tracer.intersect(r, world);
        if (hit.type == intersection_type::none) break;
        uint id = materials[hit.primitive_id], material = id & 0xFF, part = id >> 8;
        if (material == Steel || material == Copper) { r.min_distance = hit.distance + 1e-4; continue; }
        if (material == WhiteKey || material == BlackKey || material == KeyWood) value = part;
        else if ((material == WhiteFelt || material == Maple) && part > 300) value = part - 300;
        else if (material == Damper || (material == WhiteFelt && part > 0)) value = part | 128;
        break;
    }
    out.write(uint4(value), gid);
}

struct NoteLine { float4 line; float4 key; }; // front end and direction of the strings; x of the key
kernel void nearMap(texture2d<uint, access::write> out [[texture(0)]], constant Camera &camera [[buffer(0)]], constant NoteLine *notes [[buffer(1)]],
                    primitive_acceleration_structure world [[buffer(7)]], uint2 gid [[thread_position_in_grid]]) {
    ray r = sight(camera, gid);
    intersector<triangle_data> tracer;
    auto hit = tracer.intersect(r, world);
    if (hit.type == intersection_type::none) { out.write(uint4(0), gid); return; }
    float3 p = r.origin + r.direction * hit.distance;
    bool onKeys = p.y < 0.3;
    float4 best = 1e9;
    uint4 found = 0;
    for (uint n = 1; n <= 88; n++) {
        constant NoteLine &note = notes[n - 1];
        float d = onKeys ? abs(p.x - note.key.x) : abs((p.x - note.line.x) * note.line.w - (p.y - note.line.y) * note.line.z);
        uint state = n % 4;
        if (d < best[state]) { best[state] = d; found[state] = n; }
    }
    out.write(found + (onKeys ? 0u : 128u), gid);
}
