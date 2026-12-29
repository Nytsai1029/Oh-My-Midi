// One string per pitch in range, tuned by length like a harp. The dot is the finger that plucks.
#define STR_SWING f.p[0]
#define STR_RING f.p[1]
#define STR_GAUGE f.p[2]
#define STR_CURVE f.p[3]
#define STR_LEAN f.p[4]
#define STR_OVERTONES f.p[5]

struct Course { float2 top, bottom; };
inline Course stringCourse(float pitch, constant Frame &f) {
    float t = (pitch - f.lowPitch) / max(1.0, f.highPitch - f.lowPitch);
    // The harp stands right of centre; its neck sags from the long bass strings to the short treble ones.
    float lean = STR_LEAN * 0.16;
    float x = mix(0.24, 0.91 - lean, t);
    float neck = 0.10 + STR_CURVE * (0.12 * sin(t * PI * 0.9) + 0.42 * pow(t, 2.2));
    float foot = 0.90 - STR_CURVE * 0.10 * t;
    return { float2(x + lean * (1 - neck), neck) * f.size, float2(x + lean * (1 - foot), foot) * f.size };
}
// Shape of the vibration at u along the string: a fundamental with overtones that die sooner.
inline float stringShape(float u, float age, float pitch, constant Frame &f) {
    float t = (pitch - f.lowPitch) / max(1.0, f.highPitch - f.lowPitch);
    float w = TAU * mix(5.5, 11.0, t);
    float slow = age / STR_RING;
    float y = sin(PI * u) * cos(w * age) * exp(-slow * 1.4);
    y += STR_OVERTONES * 0.42 * sin(2 * PI * u) * cos(2 * w * age + 0.4) * exp(-slow * 2.6);
    y += STR_OVERTONES * 0.24 * sin(3 * PI * u) * cos(3 * w * age + 1.1) * exp(-slow * 4.2);
    return y;
}

struct StringOut { float4 position [[position]]; float side, halfWidth, level, u; float3 color; float2 px; int lead [[flat]]; };
constant int GHOSTS = 9;
inline StringOut placeString(uint vid, uint iid, const device Key *keys, constant Frame &f, float2 extent, bool light) {
    constexpr int segments = 72;
    int pitch = int(f.lowPitch) + int(iid) / GHOSTS, ghost = int(iid) % GHOSTS;
    float u = float(vid / 2) / float(segments), side = (vid & 1) ? 1.0 : -1.0;
    Key k = keys[pitch];
    Course c = stringCourse(float(pitch), f);
    float age = k.age;
    // Ghosts sample the string across one shutter interval, which gives true motion blur.
    float at = max(0.0, age - float(ghost) / float(GHOSTS) * 0.030);
    float amplitude = age < 60 ? k.velocity * STR_SWING * f.size.y * 0.013 : 0;
    float offset = amplitude * stringShape(u, at, float(pitch), f);
    float2 dir = normalize(c.bottom - c.top), normal = float2(-dir.y, dir.x);
    float t = (float(pitch) - f.lowPitch) / max(1.0, f.highPitch - f.lowPitch);
    float w = mix(1.25, 0.45, t) * STR_GAUGE * f.scale;
    float reach = w + (light ? 2.5 : 1.2) * f.scale;
    float2 p = mix(c.top, c.bottom, u) + normal * (offset + side * reach);
    StringOut o;
    o.position = toClip(p, extent);
    o.side = side * reach; o.halfWidth = w; o.u = u; o.px = p;
    o.level = age < 60 ? k.velocity * exp(-age / STR_RING * 1.4) : 0;
    o.color = k.color.rgb;
    o.lead = 0;
    return o;
}
vertex StringOut stringVertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant Frame &f [[buffer(1)]],
                              constant float2 &extent [[buffer(2)]], const device Key *keys [[buffer(3)]]) {
    return placeString(vid, iid, keys, f, extent, false);
}
vertex StringOut stringLightVertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant Frame &f [[buffer(1)]],
                                   constant float2 &extent [[buffer(2)]], const device Key *keys [[buffer(3)]]) {
    return placeString(vid, iid * GHOSTS, keys, f, extent, true);
}
fragment float4 stringFragment(StringOut in [[stage_in]], constant Frame &f [[buffer(1)]], texture2d<float> cascade [[texture(0)]]) {
    float3 e = diffuse(irradianceAt(cascade, in.px, f), float2(0));
    float3 still = mix(f.ground.rgb, f.ink.rgb, f.isLight > 0 ? 0.42 : 0.30) * (1 + e * 1.4);
    float on = saturate(in.level * 2.4);
    float3 c = mix(still, in.color, on);
    // Nine ghosts together make one opaque string at rest.
    float a = 1 - pow(1 - 0.94, 1.0 / float(GHOSTS));
    a = mix(a, 0.30, on) * fill(abs(in.side) - in.halfWidth);
    return float4(c * a, a);
}
fragment LightOut stringLight(StringOut in [[stage_in]], constant Frame &f [[buffer(1)]]) {
    if (in.level < 0.02) discard_fragment();
    return emitter(noteLight(f, in.color, distance(in.color, f.accent.rgb) < 0.02 ? Lead : 0, in.level * 2.4 * sin(PI * in.u)), 0.35);
}

struct PinOut { float4 position [[position]]; float2 local; float radius; };
vertex PinOut stringPinVertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant Frame &f [[buffer(1)]], constant float2 &extent [[buffer(2)]]) {
    Course c = stringCourse(f.lowPitch + float(iid / 2), f);
    float r = 1.6 * f.scale;
    float2 q = quadCorner(vid) * (r + 1.5 * f.scale);
    return { toClip((iid & 1 ? c.bottom : c.top) + q, extent), q, r };
}
fragment float4 stringPinFragment(PinOut in [[stage_in]], constant Frame &f [[buffer(1)]]) {
    float a = fill(length(in.local) - in.radius) * 0.75;
    return float4(mix(f.ground.rgb, f.ink.rgb, 0.7) * a, a);
}
fragment float4 stringBackdrop(FullscreenOut in [[stage_in]], constant Frame &f [[buffer(1)]], texture2d<float> cascade [[texture(0)]], texture2d<float> wall [[texture(1)]], texture2d<float> backdrop [[texture(20)]]) {
    float2 px = in.uv * f.size;
    return float4(wallColor(f, px, irradianceAt(cascade, px, f), wall, backdrop), f.transparent > 0 ? 0 : 1);
}
vertex DotOut stringDotVertex(uint vid [[vertex_id]], constant Frame &f [[buffer(1)]], constant float2 &extent [[buffer(2)]], device float2 *spot [[buffer(9)]]) {
    Course a = stringCourse(f.dotFrom, f), b = stringCourse(f.dotTo, f);
    float2 p = mix(mix(a.top, a.bottom, 0.5), mix(b.top, b.bottom, 0.5), f.dotPhase);
    p.y -= dotLift(f) * f.size.y * 0.14;
    // While it rests the dot rides the string it just plucked.
    if (f.dotPhase <= 0) p.x += f.dotVelocity * STR_SWING * f.size.y * 0.013 * stringShape(0.5, f.dotRest, f.dotFrom, f);
    return placeDot(spot, vid, p, dotShape(f).yx, f, extent);
}
