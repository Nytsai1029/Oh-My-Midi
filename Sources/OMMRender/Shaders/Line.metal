// The melody as one drawn line that passes the playhead; other voices are hairlines.
#define LINE_SECONDS f.p[0]
#define LINE_PLAYHEAD f.p[1]
#define LINE_WEIGHT f.p[2]
#define LINE_SPREAD f.p[3]
#define LINE_SWAY f.p[4]
#define LINE_VOICES f.p[5]
#define LINE_TRAIL f.p[6]

struct Link { float4 a, b; float4 color; };  // a, b: start, end, pitch, velocity

inline float lineX(float t, constant Frame &f) { return f.size.x * (LINE_PLAYHEAD + (t - f.time) / LINE_SECONDS); }
inline float lineY(float pitch, constant Frame &f) {
    float t = (pitch - f.lowPitch) / max(1.0, f.highPitch - f.lowPitch);
    return f.size.y * (0.52 + LINE_SPREAD * 0.5 - t * LINE_SPREAD);
}
// Holds the pitch, then swings to the next one in time to arrive on its onset.
inline float linePitch(float t, float4 a, float4 b) {
    float gap = b.x - a.x;
    float from = a.x + max(gap - 0.55, gap * 0.38);
    float k = saturate((t - from) / max(1e-3, b.x - from));
    return mix(a.z, b.z, k * k * k * (k * (k * 6 - 15) + 10));
}

struct LineOut { float4 position [[position]]; float side, halfWidth, t; float4 color; float2 px; int lead [[flat]]; float strength; };
vertex LineOut lineVertex(uint vid [[vertex_id]], uint iid [[instance_id]], const device Link *links [[buffer(0)]],
                          constant Frame &f [[buffer(1)]], constant float2 &extent [[buffer(2)]], constant int &wantLead [[buffer(4)]]) {
    constexpr int segments = 40;
    Link k = links[iid];
    float u = float(vid / 2) / float(segments), side = (vid & 1) ? 1.0 : -1.0;
    int lead = k.color.a > 0.5 ? 1 : 0;
    float t = mix(k.a.x, k.b.x, u);
    float e = 0.004 * LINE_SECONDS;
    float2 p = float2(lineX(t, f), lineY(linePitch(t, k.a, k.b), f));
    float2 q = float2(lineX(t + e, f), lineY(linePitch(t + e, k.a, k.b), f));

    // A plucked note keeps trembling after it is struck.
    float since = f.time - k.a.x;
    float tremble = since > 0 ? exp(-since * 2.2) * sin(since * 40) * sin(PI * u) * LINE_SWAY * k.a.w : 0;
    p.y += tremble * f.size.y * (lead ? 0.012 : 0.006);

    float2 normal = normalize(float2(-(q.y - p.y), q.x - p.x));
    float velocity = mix(k.a.w, k.b.w, smoothstep(0.7, 1.0, u));
    float age = f.time - t;
    float w = lead ? mix(1.4, 3.6, velocity) * LINE_WEIGHT : 0.7 * mix(0.8, 1.4, velocity);
    if (lead && age > 0) w *= 1 + 0.5 * exp(-age * 2.0);
    w *= f.scale;

    LineOut o;
    o.position = lead != wantLead ? float4(2, 2, 0, 1) : toClip(p + normal * side * (w + 1.5 * f.scale), extent);
    o.side = side * (w + 1.5 * f.scale); o.halfWidth = w; o.t = t; o.color = k.color; o.px = p; o.lead = lead;
    // Drawn so far: full. Still to come: faint. Long gone: fades with the afterimage.
    float past = age > 0 ? mix(0.10, 1.0, exp(-age / (0.4 + LINE_TRAIL * 5.0))) : 0;
    float coming = lead ? 0.26 : 0.16;
    o.strength = lead ? mix(coming, max(past, coming), smoothstep(-0.02, 0.02, age)) : (age > 0 ? max(0.16, 0.55 * past) : coming) * LINE_VOICES;
    float edge = smoothstep(0.0, 0.06, p.x / f.size.x) * smoothstep(1.0, 0.92, p.x / f.size.x);
    o.strength *= edge;
    return o;
}
fragment float4 lineFragment(LineOut in [[stage_in]], constant Frame &f [[buffer(1)]]) {
    float a = fill(abs(in.side) - in.halfWidth) * in.strength;
    return float4(in.color.rgb * a, a);
}
fragment LightOut lineLight(LineOut in [[stage_in]], constant Frame &f [[buffer(1)]]) {
    float age = f.time - in.t;
    if (age < 0) discard_fragment();
    return emitter(noteLight(f, in.color.rgb, in.lead ? Lead : 0, 2.6 * exp(-age * 2.4)), 0.35);
}

// Onsets of the other voices: a small bead that fills when it sounds.
struct BeadOut { float4 position [[position]]; float2 local; float radius; float4 color; float on; };
vertex BeadOut lineBeadVertex(uint vid [[vertex_id]], uint iid [[instance_id]], const device Note *notes [[buffer(0)]],
                              constant Frame &f [[buffer(1)]], constant float2 &extent [[buffer(2)]]) {
    Note n = notes[iid];
    float age = f.time - n.start;
    float hit = age > 0 ? exp(-age * 5) : 0;
    float r = (1.2 + 2.0 * n.velocity + 3.0 * hit * n.velocity) * f.scale;
    float2 c = float2(lineX(n.start, f), (n.flags & Drum) ? f.size.y * 0.965 : lineY(n.pitch, f));
    float2 q = quadCorner(vid) * (r + 1.5 * f.scale);
    BeadOut o;
    bool hidden = n.color.a <= 0 || (n.flags & Lead) || (n.flags & Drum);
    o.position = hidden ? float4(2, 2, 0, 1) : toClip(c + q, extent);
    o.local = q; o.radius = r; o.color = n.color;
    float edge = smoothstep(0.0, 0.06, c.x / f.size.x) * smoothstep(1.0, 0.92, c.x / f.size.x);
    o.on = (age > 0 ? mix(0.18, 0.9, exp(-age * 1.1)) : 0.20) * LINE_VOICES * edge;
    return o;
}
fragment float4 lineBeadFragment(BeadOut in [[stage_in]]) {
    float a = fill(length(in.local) - in.radius) * in.on;
    return float4(in.color.rgb * a, a);
}

fragment float4 lineBackdrop(FullscreenOut in [[stage_in]], constant Frame &f [[buffer(1)]], texture2d<float> cascade [[texture(0)]], texture2d<float> wall [[texture(1)]], texture2d<float> backdrop [[texture(20)]]) {
    float2 px = in.uv * f.size;
    return float4(wallColor(f, px, irradianceAt(cascade, px, f), wall, backdrop), f.transparent > 0 ? 0 : 1);
}

vertex DotOut lineDotVertex(uint vid [[vertex_id]], constant Frame &f [[buffer(1)]], constant float2 &extent [[buffer(2)]], device float2 *spot [[buffer(9)]]) {
    float k = f.dotPhase;
    float y = mix(lineY(f.dotFrom, f), lineY(f.dotTo, f), k * k * k * (k * (k * 6 - 15) + 10));
    float r = dotRadius(f);
    float rest = f.dotRest;
    y += exp(-rest * 2.2) * sin(rest * 40) * LINE_SWAY * f.dotVelocity * f.size.y * 0.006;
    return placeDot(spot, vid, float2(f.size.x * LINE_PLAYHEAD, y - r * 0.2 - dotLift(f) * f.size.y * 0.075), dotShape(f), f, extent);
}
