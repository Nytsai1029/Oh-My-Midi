// The score pressed into a disc. Time is angle, pitch is radius, and the dot is the needle.
#define REC_TURN f.p[0]
#define REC_GROOVE f.p[1]
#define REC_SIZE f.p[2]
#define REC_OFFSET f.p[3]
#define REC_THICK f.p[4]
#define REC_MEMORY f.p[5]

struct Disc { float2 center; float radius, inner, needle; };
inline Disc discOf(constant Frame &f) {
    Disc d;
    d.radius = min(f.size.y, f.size.x) * 0.46 * REC_SIZE;
    // Offset slides a large disc off the right edge so the composition is asymmetric.
    d.center = f.size * float2(mix(0.5, 0.72, REC_OFFSET), mix(0.5, 0.56, REC_OFFSET));
    d.inner = d.radius * 0.30;
    d.needle = mix(-PI * 0.5, -PI * 0.86, REC_OFFSET);
    return d;
}
inline float discRadius(float pitch, constant Frame &f, Disc d) {
    float t = (pitch - f.lowPitch) / max(1.0, f.highPitch - f.lowPitch);
    return mix(d.inner * 1.12, d.radius * 0.95, t);
}

struct ArcOut { float4 position [[position]]; float2 local; float2 half_; float4 color; float age, tail, velocity; int flags [[flat]]; float2 px; };
vertex ArcOut recordArcVertex(uint vid [[vertex_id]], uint iid [[instance_id]], const device Note *notes [[buffer(0)]],
                              constant Frame &f [[buffer(1)]], constant float2 &extent [[buffer(2)]], constant int &wantLead [[buffer(4)]]) {
    constexpr int segments = 32;
    Note n = notes[iid];
    Disc d = discOf(f);
    float u = float(vid / 2) / float(segments), side = (vid & 1) ? 1.0 : -1.0;
    float r = discRadius(n.pitch, f, d);
    float step = (d.radius * 0.95 - d.inner * 1.12) / max(12.0, f.highPitch - f.lowPitch);
    float h = min(step * 0.42, 5.0 * f.scale) * REC_THICK * mix(0.6, 1.0, n.velocity) * ((n.flags & Lead) ? 1.45 : 0.85);
    float w = TAU / REC_TURN;
    float a0 = (n.start - f.time) * w, a1 = max((shownEnd(n, f) - f.time) * w - 1.5 * f.scale / r, a0 + 2 * h / r);
    float ahead = PI * 0.9, behind = TAU - ahead - 0.12;
    a0 = clamp(a0, -behind, ahead); a1 = clamp(a1, -behind, ahead);
    float pad = 1.5 * f.scale;
    float mid = (a0 + a1) * 0.5, halfAngle = (a1 - a0) * 0.5;
    float a = mid + (halfAngle + pad / r) * (u * 2 - 1);
    float rr = r + side * (h + pad);
    float angle = d.needle + a;
    ArcOut o;
    float2 p = d.center + float2(cos(angle), sin(angle)) * rr;
    bool hidden = n.color.a <= 0 || (n.flags & Drum) || a1 - a0 < 1e-5 || ((n.flags & Lead) ? 1 : 0) != wantLead;
    o.position = hidden ? float4(2, 2, 0, 1) : toClip(p, extent);
    o.local = float2((a - mid) * r, side * (h + pad)); o.half_ = float2(halfAngle * r, h);
    o.color = n.color; o.velocity = n.velocity; o.flags = n.flags; o.px = p;
    o.age = -a / w;                                         // seconds since this point passed the needle
    o.tail = smoothstep(-behind, -behind + 0.9, a) * smoothstep(ahead, ahead - 0.9, a);
    return o;
}
inline float arcShape(ArcOut in) { return sdRoundBox(in.local, in.half_, in.half_.y); }
fragment float4 recordArcFragment(ArcOut in [[stage_in]], constant Frame &f [[buffer(1)]]) {
    float cover = fill(arcShape(in));
    float played = smoothstep(-0.01, 0.02, in.age);
    float memory = mix(0.0, in.color.a, REC_MEMORY) + (1 - REC_MEMORY * in.color.a) * exp(-max(0.0, in.age) * 0.9);
    // Arcs swell as they pass the needle, which is what draws the eye there.
    float ringing = played * exp(-max(0.0, in.age) * 0.7);
    memory *= mix((in.flags & Lead) ? 0.9 : 0.55, 1.0, ringing);
    float a = mix(in.color.a * ((in.flags & Lead) ? 0.85 : 0.5), memory, played) * in.tail * cover;
    return float4(in.color.rgb * a, a);
}
fragment LightOut recordArcLight(ArcOut in [[stage_in]], constant Frame &f [[buffer(1)]]) {
    if (in.age < 0 || arcShape(in) > 0.5 * f.scale) discard_fragment();
    return emitter(noteLight(f, in.color.rgb, in.flags, (0.4 + in.velocity) * 3.4 * exp(-in.age * 1.9)), 0.6);
}

fragment float4 recordBackdrop(FullscreenOut in [[stage_in]], constant Frame &f [[buffer(1)]], texture2d<float> cascade [[texture(0)]], texture2d<float> wall [[texture(1)]], texture2d<float> backdrop [[texture(20)]]) {
    float2 px = in.uv * f.size;
    Irradiance light = irradianceAt(cascade, px, f);
    float3 color = wallColor(f, px, light, wall, backdrop);
    Disc d = discOf(f);
    float2 q = px - d.center;
    float r = length(q), s = f.scale;
    // Soft contact shadow, then the disc itself a shade away from the ground.
    float shadow = smoothstep(d.radius + 34 * s, d.radius - 6 * s, length(q - float2(4, 10) * s));
    color *= 1 - shadow * (f.isLight > 0 ? 0.10 : 0.28);
    float3 e = diffuse(light, float2(0));
    float day = 0.5 + f.s[Ambient];
    float3 face = mix(f.ground.rgb, f.isLight > 0 ? float3(1) : f.ground2.rgb * 0.55, f.isLight > 0 ? 0.30 : 0.75) * day;
    float2 radial = q / max(r, 1.0);
    // Concentric grooves catch light only where it runs along them.
    float2 tangent = float2(-radial.y, radial.x);
    float sheen = pow(abs(dot(tangent, normalize(float2(0.55, -0.83)))), 26.0);
    float groove = 0.5 + 0.5 * sin(r / s * 2.6);
    face *= 1 + REC_GROOVE * (sheen * (0.16 + 0.10 * groove) - 0.035 * groove);
    face += face * e * (f.isLight > 0 ? 0.85 : 3.0) * (1 + REC_GROOVE * 0.25 * (groove - 0.5));
    float inside = fill(r - d.radius);
    float label = fill(r - d.inner);
    face = mix(face, mix(face, f.ground.rgb * day, 0.28), label);
    face = mix(face, color, fill(r - 5.0 * s));
    return float4(mix(color, face, inside), f.transparent > 0 ? inside : 1);
}

vertex DotOut recordDotVertex(uint vid [[vertex_id]], constant Frame &f [[buffer(1)]], constant float2 &extent [[buffer(2)]], device float2 *spot [[buffer(9)]]) {
    Disc d = discOf(f);
    float r = mix(discRadius(f.dotFrom, f, d), discRadius(f.dotTo, f, d), f.dotPhase);
    float2 axis = float2(cos(d.needle), sin(d.needle)), across = float2(-axis.y, axis.x);
    // It leaps back over the past, away from the notes about to arrive.
    float2 p = d.center + axis * r - across * dotLift(f) * f.size.y * 0.09;
    return placeDot(spot, vid, p, dotShape(f), f, extent);
}
