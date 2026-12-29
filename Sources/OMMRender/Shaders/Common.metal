#include <metal_stdlib>
using namespace metal;

constant float PI = 3.14159265359;
constant float TAU = 6.28318530718;

// Layouts mirror GPUTypes.swift.
struct Frame {
    float2 size;
    float2 lightExtent;
    float time, wall, dt, scale;
    float4 ground, ground2, ink, accent;
    float4 palette[8];
    float sig[12];
    float beatPhase, barPhase, bpm, duration;
    float p[16];
    float s[16];
    float headroom, playing, seed, transparent;
    int bar, beat, paletteCount, trackCount;
    float lowUnit, highUnit, lowPitch, highPitch;
    int chordRoot, chordQuality; float chordAge, keyTonic;
    float dotFrom, dotTo, dotPhase, dotHop;
    float dotRest, dotShow, dotVelocity, isLight;
    float dotFromTime, dotToTime;
    float titleBar, titleShade;  // points kept clear at the top for the window's title, and how strongly
    float isLive; float4 backdrop; // 1 if there is a picture behind everything, how dim and how soft it is, and its width over its height
};

struct Note {
    float start, end, pitch, velocity;
    float4 color;
    int track, voice, next, flags;  // color.a is the note's presence while it waits: 0 hides it
};

// A note held on a live keyboard has no known end, so it is drawn only up to now.
inline float shownEnd(Note n, constant Frame &f) { return f.isLive > 0 ? min(n.end, f.time) : n.end; }

struct Key {
    float level, age, held, velocity;
    float4 color;
};

struct BeatLine { float time, bar; };

enum SignalIndex { Loudness, Bass, Mids, Treble, Attack, Density, Height, Tension, Beat, Bar };
enum SharedParam { Glow, Reach, Ambient, Relief, Wall, Bloom, Grain, Vignette, Fringe, Exposure, Saturation, Contrast, Dot, Temperature, Fade, Cinema };
enum NoteFlag { Drum = 1, Lead = 2 };

constexpr sampler linearClamp(filter::linear, mip_filter::linear, address::clamp_to_edge);
constexpr sampler linearRepeat(filter::linear, mip_filter::linear, address::repeat);
constexpr sampler linearZero(filter::linear, mip_filter::linear, address::clamp_to_zero);

inline float hash11(float p) { p = fract(p * 0.1031); p *= p + 33.33; p *= p + p; return fract(p); }
inline float2 hash21(float p) { float3 q = fract(float3(p) * float3(0.1031, 0.1030, 0.0973)); q += dot(q, q.yzx + 33.33); return fract((q.xx + q.yz) * q.zy); }
inline float3 hash31(float p) { float3 q = fract(float3(p) * float3(0.1031, 0.1030, 0.0973)); q += dot(q, q.yzx + 33.33); return fract((q.xxy + q.yzz) * q.zyx); }
inline float hash12(float2 p) { float3 q = fract(float3(p.xyx) * 0.1031); q += dot(q, q.yzx + 33.33); return fract((q.x + q.y) * q.z); }
inline float2 hash22(float2 p) { float3 q = fract(float3(p.xyx) * float3(0.1031, 0.1030, 0.0973)); q += dot(q, q.yzx + 33.33); return fract((q.xx + q.yz) * q.zy); }

inline float vnoise(float2 p) {
    float2 i = floor(p), f = fract(p);
    f = f * f * (3 - 2 * f);
    return mix(mix(hash12(i), hash12(i + float2(1, 0)), f.x), mix(hash12(i + float2(0, 1)), hash12(i + float2(1, 1)), f.x), f.y);
}
inline float fbm(float2 p, int octaves) {
    float sum = 0, amp = 0.5;
    for (int i = 0; i < octaves; i++) { sum += amp * vnoise(p); p = float2x2(1.6, 1.2, -1.2, 1.6) * p + 17.3; amp *= 0.5; }
    return sum;
}
inline float vnoise3(float3 p) {
    float3 i = floor(p), f = fract(p);
    f = f * f * (3 - 2 * f);
    float n = i.x + i.y * 157.0 + 113.0 * i.z;
    return mix(mix(mix(hash11(n), hash11(n + 1), f.x), mix(hash11(n + 157), hash11(n + 158), f.x), f.y),
               mix(mix(hash11(n + 113), hash11(n + 114), f.x), mix(hash11(n + 270), hash11(n + 271), f.x), f.y), f.z);
}

inline float sdRoundBox(float2 p, float2 b, float r) {
    r = min(r, min(b.x, b.y));
    float2 q = abs(p) - b + r;
    return min(max(q.x, q.y), 0.0) + length(max(q, 0.0)) - r;
}
inline float2x2 rot(float a) { float c = cos(a), s = sin(a); return float2x2(c, s, -s, c); }
inline float luma(float3 c) { return dot(c, float3(0.2290, 0.6917, 0.0793)); }
inline float fill(float d) { return saturate(0.5 - d); }

inline float3 paletteAt(constant Frame &f, float t) {
    int n = max(1, f.paletteCount);
    float x = saturate(t) * float(n - 1);
    int i = min(int(x), max(0, n - 2));
    return mix(f.palette[i].rgb, f.palette[min(i + 1, n - 1)].rgb, smoothstep(0.0, 1.0, x - float(i)));
}

// Horizontal position of a key's centre, in white-key widths from C-1.
inline bool isBlack(int pc) { return pc == 1 || pc == 3 || pc == 6 || pc == 8 || pc == 10; }
inline float keyUnit(float pitch) {
    constexpr float centers[12] = {0.5, 0.94, 1.5, 2.06, 2.5, 3.5, 3.91, 4.5, 5.0, 5.5, 6.09, 6.5};
    int p = int(pitch + 0.5);
    return float(p / 12) * 7.0 + centers[p % 12];
}

struct FullscreenOut { float4 position [[position]]; float2 uv; };
vertex FullscreenOut fullscreenVertex(uint id [[vertex_id]]) {
    float2 uv = float2((id << 1) & 2, id & 2);
    return { float4(uv * 2 - 1, 0, 1), float2(uv.x, 1 - uv.y) };
}

inline float4 toClip(float2 px, float2 extent) { return float4(px.x / extent.x * 2 - 1, 1 - px.y / extent.y * 2, 0, 1); }
inline float2 quadCorner(uint id) { return float2(id & 1, id >> 1) * 2 - 1; }

// What a lit scene writes into the light buffers: glowing matter, plus coloured glass that filters light.
struct LightOut {
    float4 emission [[color(0)]];   // rgb premultiplied by density, a = density per light texel
    float4 tint [[color(1)]];       // extra extinction per channel
};
inline LightOut emitter(float3 radiance, float density) { return { float4(radiance * density, density), float4(0) }; }
inline LightOut glass(float3 color, float density) {
    float3 c = color / max(0.05, max(color.r, max(color.g, color.b)));
    return { float4(0, 0, 0, density * 0.12), float4((1 - c) * density, 0) };
}

// Radiance arriving from the four diagonal directions, held in the 2x2 tiles of cascade 0.
struct Irradiance { float3 d[4]; };
inline Irradiance irradianceAt(texture2d<float> cascade, float2 px, constant Frame &f) {
    float2 uv = clamp(px / f.lightExtent, 0.002, 0.998);
    float2 tile = float2(cascade.get_width(), cascade.get_height()) * 0.5;
    float2 inset = 0.5 / tile;
    uv = clamp(uv, inset, 1 - inset) * 0.5;
    Irradiance out;
    for (int i = 0; i < 4; i++) out.d[i] = cascade.sample(linearClamp, uv + float2(i & 1, i >> 1) * 0.5, level(0)).rgb;
    return out;
}
inline float3 diffuse(Irradiance i, float2 slope) {
    constexpr float2 dirs[4] = {float2(0.7071, 0.7071), float2(-0.7071, 0.7071), float2(-0.7071, -0.7071), float2(0.7071, -0.7071)};
    float3 sum = 0;
    for (int k = 0; k < 4; k++) sum += i.d[k] * max(0.0, 1.0 + dot(slope, dirs[k]));
    sum *= 0.25;
    return sum / (1 + 0.9 * luma(sum));  // eyes adapt: a big chord must not flood the room
}
inline float2 lightDirection(Irradiance i) {
    constexpr float2 dirs[4] = {float2(0.7071, 0.7071), float2(-0.7071, 0.7071), float2(-0.7071, -0.7071), float2(0.7071, -0.7071)};
    float2 sum = 0; float total = 1e-4;
    for (int k = 0; k < 4; k++) { float l = luma(i.d[k]); sum += dirs[k] * l; total += l; }
    return sum / total;
}

// A cubic B-spline over one of the smaller versions of a picture, which hides the squares it is made of.
inline float4 softened(texture2d<float> picture, sampler s, float2 uv, uint lod) {
    float2 size = float2(picture.get_width(lod), picture.get_height(lod)), x = uv * size - 0.5, f = fract(x), i = x - f;
    float2 a = (1 - f) * (1 - f) * (1 - f) / 6, b = (4 + f * f * (3 * f - 6)) / 6, d = f * f * f / 6, c = 1 - a - b - d;
    float2 low = (i - 0.5 + b / (a + b)) / size, high = (i + 1.5 + d / (c + d)) / size;
    float2 near = a + b, far = c + d;
    auto at = [&](float u, float v) { return picture.sample(s, float2(u, v), level(lod)); };
    return near.y * (near.x * at(low.x, low.y) + far.x * at(high.x, low.y)) + far.y * (near.x * at(low.x, high.y) + far.x * at(high.x, high.y));
}

// The ground of a scene, or the picture that takes its place. That fills the whole and is cut evenly where the shapes differ.
inline float3 groundAt(constant Frame &f, float2 uv, float3 plain, texture2d<float> backdrop) {
    if (f.backdrop.x <= 0) return plain;
    float want = f.size.x / f.size.y, has = f.backdrop.w, height = float(backdrop.get_height());
    uv = (uv - 0.5) * (want > has ? float2(1, has / want) : float2(want / has, 1)) + 0.5;
    float sharp = max(0.0, log2(height * (want > has ? has / want : 1.0) / f.size.y)), soft = f.backdrop.z * max(0.0, log2(height) - 3.0);
    float3 c;
    if (soft <= sharp) c = backdrop.sample(linearClamp, uv, level(sharp)).rgb;
    else {
        uint lod = uint(soft), next = min(lod + 1, backdrop.get_num_mip_levels() - 1);
        c = mix(softened(backdrop, linearClamp, uv, lod).rgb, softened(backdrop, linearClamp, uv, next).rgb, fract(soft));
    }
    return mix(c, plain, f.backdrop.y);
}

// Takes a colour apart into the ground and the least that has to lie over it.
inline float4 withoutGround(float3 color, float3 ground) {
    float3 apart = select((ground - color) / max(ground, 1e-4), (color - ground) / max(1 - ground, 1e-4), color > ground);
    float cover = saturate(max(apart.r, max(apart.g, apart.b)));
    return float4(max(color - ground * (1 - cover), 0.0), cover);
}

// The surface behind a lit scene. `wall` holds height gradient (rg) and albedo variation (b).
inline float3 wallColor(constant Frame &f, float2 px, Irradiance light, texture2d<float> wall, texture2d<float> backdrop) {
    float2 uv = px / f.size;
    float3 albedo = groundAt(f, uv, mix(f.ground2.rgb, f.ground.rgb, smoothstep(0.0, 1.0, uv.y)), backdrop);
    float relief = f.s[Relief];
    float4 near = wall.sample(linearRepeat, px / (f.scale * 900.0));
    float4 far = wall.sample(linearRepeat, px / (f.scale * 2600.0) + 0.37);
    float2 slope = (near.rg * 2 - 1) * 1.4 + (far.rg * 2 - 1) * 1.3;
    float3 e = diffuse(light, slope * relief * (f.isLight > 0 ? 1.4 : 2.6));
    float grainy = 1 + ((near.b - 0.5) * 0.10 + (far.b - 0.5) * 0.30) * relief;
    float raking = 1 + dot(slope, float2(-0.35, -0.6)) * relief * (f.isLight > 0 ? 0.22 : 0.7);
    float3 day = albedo * grainy * raking * (0.5 + f.s[Ambient]);
    // Without a background only the light that falls on it is left.
    if (f.transparent > 0) day = 0;
    if (f.isLight > 0) return day + albedo * e * 0.85;
    float3 bounce = mix(albedo, float3(luma(albedo)), 0.3) * 1.6 + 0.04;
    return day + bounce * e * 2.4;
}

// Light given off by a sounding note. Ink on paper does not shine, so on light grounds only colour carries.
inline float3 noteLight(constant Frame &f, float3 color, int flags, float strength) {
    float lead = (flags & Lead) ? 1.0 : 0.16;
    if (f.isLight > 0) {
        float top = max(color.r, max(color.g, color.b)), low = min(color.r, min(color.g, color.b));
        lead *= saturate((top - low) / max(top, 0.02) * 1.2 - 0.25);
    }
    return color * strength * lead * f.s[Glow];
}

// MARK: The dot

struct DotOut { float4 position [[position]]; float2 local; float2 center; float radius; };
inline float dotRadius(constant Frame &f) { return min(f.size.y, f.size.x) * 0.0125 * f.s[Dot]; }
// Squash on landing, settling like a dropped ball. Returns (across, along) scale.
inline float2 dotShape(constant Frame &f) {
    float squash = f.dotHop > 0 && f.dotPhase > 0 ? -0.10 * abs(1 - 2 * f.dotPhase) * f.dotHop : 0.30 * exp(-f.dotRest * 13) * cos(f.dotRest * 34);
    return float2(1 + squash * 0.8, 1 - squash);
}
inline float dotLift(constant Frame &f) { return 4 * f.dotPhase * (1 - f.dotPhase) * f.dotHop; }
// `spot` tells the final pass where the dot is, so that a new scene can open from it.
inline DotOut placeDot(device float2 *spot, uint vid, float2 center, float2 shape, constant Frame &f, float2 extent) {
    float r = dotRadius(f);
    if (vid == 0) *spot = center / f.size;
    float2 q = quadCorner(vid) * (r + 3 * f.scale) * 1.4;
    DotOut o;
    o.position = f.dotShow > 0.001 && f.s[Dot] > 0.01 ? toClip(center + q * shape, extent) : float4(2, 2, 0, 1);
    o.local = q; o.center = center; o.radius = r;
    return o;
}
fragment LightOut dotLight(DotOut in [[stage_in]], constant Frame &f [[buffer(1)]]) {
    if (length(in.local) > in.radius) discard_fragment();
    float strike = 1 + 1.6 * exp(-f.dotRest * 5) * f.dotVelocity;
    return emitter(f.accent.rgb * f.dotShow * f.s[Glow] * strike * (f.isLight > 0 ? 2.6 : 4.2), 0.7);
}
fragment float4 dotFragment(DotOut in [[stage_in]], constant Frame &f [[buffer(1)]]) {
    float d = length(in.local) - in.radius;
    float a = fill(d) * f.dotShow;
    float3 c = f.accent.rgb * (f.isLight > 0 ? 1.0 : 1.12 + 0.5 * exp(-f.dotRest * 6));
    // A sliver of ground keeps the dot legible where it crosses its own colour.
    float gap = max(a, fill(d - 1.6 * f.scale) * f.dotShow * smoothstep(0.16, 0.34, dotLift(f)));
    return float4(c * a + f.ground.rgb * (gap - a), gap);
}
