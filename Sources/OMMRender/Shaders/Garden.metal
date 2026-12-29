// Cut paper. Time runs left to right through a bed, pitch is height, so the skyline of blossoms is the tune.
#define GARDEN_BLOOM f.p[1]
#define GARDEN_STEMS f.p[2]
#define GARDEN_WIND f.p[3]
#define GARDEN_LIFT f.p[4]
#define GARDEN_CUT f.p[5]

struct Bed { float start, end, before, crowd; };  // crowd shrinks blossoms when a bed is dense

struct Plant { float2 root, head; float grow, sink; bool visible; };
inline float2 gardenHead(float pitch, float start, constant Frame &f, constant Bed &bed) {
    bool old = start < bed.start - 0.001;
    float a = old ? bed.before : bed.start, b = old ? bed.start : bed.end;
    float t = (start - a) / max(0.5, b - a);
    float h = saturate((pitch - f.lowPitch) / max(1.0, f.highPitch - f.lowPitch));
    return float2(0.07 + 0.86 * t, 0.86 - 0.66 * h) * f.size;
}
inline float2 gardenSway(float2 head, float key, constant Frame &f) {
    float height = 1 - head.y / f.size.y;
    float gust = sin(f.wall * 0.7 + head.x / f.size.x * 4.0) * 0.6 + sin(f.wall * 1.9 + key) * 0.4;
    return float2(gust * GARDEN_WIND * height * f.size.y * 0.014, 0);
}
// Opens fast, overshoots once, settles.
inline float springOpen(float age) { return age <= 0 ? 0 : 1 - exp(-age * 8.5) * cos(age * 13.0); }
inline Plant plantOf(Note n, constant Frame &f, constant Bed &bed) {
    Plant p;
    bool old = n.start < bed.start - 0.001;
    float leaving = old ? f.time - bed.start - 0.25 * fract(n.start * 7.7) : 0;
    p.sink = old ? smoothstep(0.0, 0.9, leaving) : 0;
    p.visible = n.color.a > 0 && !(n.flags & Drum) && n.start <= f.time && n.start >= bed.before - 0.001 && p.sink < 1;
    float key = n.pitch * 1.7 + n.start * 3.1;
    p.head = gardenHead(n.pitch, n.start, f, bed);
    p.root = float2(p.head.x + (hash11(key) - 0.5) * f.size.y * 0.07, f.size.y * 1.02);
    p.head += gardenSway(p.head, key, f);
    p.head.y += p.sink * p.sink * f.size.y * 1.1;
    p.root.y += p.sink * p.sink * f.size.y * 1.1;
    p.grow = f.time - n.start;
    return p;
}

struct StemOut { float4 position [[position]]; float side, width, alpha; float3 color; };
vertex StemOut gardenStemVertex(uint vid [[vertex_id]], uint iid [[instance_id]], const device Note *notes [[buffer(0)]], constant Frame &f [[buffer(1)]],
                                constant float2 &extent [[buffer(2)]], constant Bed &bed [[buffer(4)]]) {
    Note n = notes[iid];
    Plant p = plantOf(n, f, bed);
    bool lead = n.flags & Lead;
    float u = float(vid / 2) / 24.0, side = (vid & 1) ? 1.0 : -1.0;
    // The stem is up before the flower opens, so it never looks attached afterwards.
    float reach = lead ? 1 : saturate(p.grow * 5);
    float s = u * reach;
    float2 bend = float2(p.root.x * 0.35 + p.head.x * 0.65, mix(p.root.y, p.head.y, 0.55));
    float2 q = mix(mix(p.root, bend, s), mix(bend, p.head, s), s);
    float2 d = normalize(mix(bend - p.root, p.head - bend, s) + 1e-3);
    float w = (lead ? 1.5 : 1.0) * mix(1.5, 0.8, s) * f.scale;
    StemOut o;
    o.position = p.visible && GARDEN_STEMS > 0.01 ? toClip(q + float2(-d.y, d.x) * side * (w + 1.2 * f.scale), extent) : float4(2, 2, 0, 1);
    o.side = side * (w + 1.2 * f.scale); o.width = w;
    o.alpha = GARDEN_STEMS * (lead ? 0.80 : 0.16) * mix(lead ? 0.5 : 0.0, 1.0, saturate(bed.crowd * 1.3 - 0.3));
    o.color = f.ink.rgb;
    return o;
}
fragment float4 gardenStemFragment(StemOut in [[stage_in]]) {
    float a = fill(abs(in.side) - in.width) * in.alpha;
    return float4(in.color * a, a);
}

// Each cut-out is two instances, its shadow and then itself, so every piece shades the ones beneath it.
struct CutOut { float4 position [[position]]; float2 local; float size, key; float4 color; int lead [[flat]], shadow [[flat]]; };
vertex CutOut gardenCutVertex(uint vid [[vertex_id]], uint iid [[instance_id]], const device Note *notes [[buffer(0)]], constant Frame &f [[buffer(1)]],
                              constant float2 &extent [[buffer(2)]], constant Bed &bed [[buffer(4)]], constant int &wantLead [[buffer(5)]]) {
    Note n = notes[iid / 2];
    Plant p = plantOf(n, f, bed);
    int lead = (n.flags & Lead) ? 1 : 0;
    float key = n.pitch * 1.7 + n.start * 3.1;
    float duration = min(2.5, n.end - n.start);
    CutOut o;
    o.lead = lead; o.shadow = 1 - int(iid & 1);
    float base = lead ? 0.042 * (0.75 + 0.35 * sqrt(duration)) * bed.crowd : 0.0095 * (0.8 + 0.4 * sqrt(duration));
    o.size = base * min(f.size.y, f.size.x) * GARDEN_BLOOM * mix(0.8, 1.15, n.velocity) * springOpen(p.grow);
    o.key = key; o.color = n.color;
    float turn = (hash11(key + 5) - 0.5) * (lead ? TAU : 0.7);
    float2 q = quadCorner(vid) * (o.size * 1.35 + 10 * f.scale);
    float2 offset = o.shadow ? float2(2.5, 5.0) * GARDEN_LIFT * f.scale * (lead ? 1.4 : 0.7) : float2(0);
    bool shown = p.visible && lead == wantLead && !(o.shadow && GARDEN_LIFT < 0.01);
    o.position = shown ? toClip(p.head + q + offset, extent) : float4(2, 2, 0, 1);
    o.local = rot(-turn) * q;
    return o;
}
inline float cutShape(CutOut in, constant Frame &f) {
    if (!in.lead) return (length(in.local / (in.size * float2(0.6, 1.0))) - 1) * in.size * 0.6;
    float a = atan2(in.local.y, in.local.x);
    float petals = 5 + floor(hash11(in.key) * 3.99);
    float wobble = GARDEN_CUT * (0.05 * sin(a * 2 + in.key) + 0.035 * sin(a * 5 + in.key * 2.3));
    return (length(in.local) - in.size * (0.50 + 0.50 * pow(abs(cos(a * petals * 0.5)), 0.55) + wobble)) * 0.72;
}
fragment float4 gardenCutFragment(CutOut in [[stage_in]], constant Frame &f [[buffer(1)]]) {
    float d = cutShape(in, f);
    if (in.shadow) {
        float a = (f.isLight > 0 ? 0.24 : 0.45) * GARDEN_LIFT * smoothstep(6.0, -4.0, d / f.scale);
        return float4(f.ground.rgb * 0.10 * a, a);
    }
    float cover = fill(d);
    float3 c = in.lead ? in.color.rgb : mix(f.ground.rgb, in.color.rgb, in.color.a * 1.7);
    // Paper has a lit edge on the side facing the window.
    float2 g = normalize(float2(dfdx(d), dfdy(d)) + 1e-5);
    c *= 1 + smoothstep(-1.6 * f.scale, 0.0, d) * dot(g, float2(-0.45, -0.89)) * 0.16 * GARDEN_LIFT;
    if (in.lead) c = mix(c, mix(f.ground.rgb, f.ink.rgb, 0.03), fill(length(in.local) - in.size * 0.17));
    return float4(c * (0.5 + f.s[Ambient]), 1) * cover;
}
fragment float4 gardenBackdrop(FullscreenOut in [[stage_in]], constant Frame &f [[buffer(1)]], texture2d<float> paper [[texture(1)]], texture2d<float> backdrop [[texture(20)]]) {
    if (f.transparent > 0) return float4(0);
    float4 grain = paper.sample(linearRepeat, in.uv * f.size / (f.scale * 720.0));
    float3 c = groundAt(f, in.uv, mix(f.ground2.rgb, f.ground.rgb, in.uv.y), backdrop) * (0.5 + f.s[Ambient]);
    return float4(c * (1 + ((grain.b - 0.5) * 0.10 + dot(grain.rg * 2 - 1, float2(-0.35, -0.6)) * 0.12) * (0.25 + f.s[Relief] * 2)), 1);
}
vertex DotOut gardenDotVertex(uint vid [[vertex_id]], constant Frame &f [[buffer(1)]], constant float2 &extent [[buffer(2)]], constant Bed &bed [[buffer(4)]], device float2 *spot [[buffer(9)]]) {
    float2 a = gardenHead(f.dotFrom, f.dotFromTime, f, bed), b = gardenHead(f.dotTo, f.dotToTime, f, bed);
    if (f.dotToTime >= bed.end) b = float2(0.07 * f.size.x, b.y);
    if (f.dotFromTime < bed.start) a.x = min(a.x, f.size.x * 0.05);
    a += gardenSway(a, f.dotFrom * 1.7 + f.dotFromTime * 3.1, f);
    float2 p = mix(a, b, f.dotPhase);
    p.y -= dotLift(f) * f.size.y * 0.10;
    return placeDot(spot, vid, p, dotShape(f), f, extent);
}
