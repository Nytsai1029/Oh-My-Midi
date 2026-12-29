// Ink in shallow water over paper. A real incompressible flow carries the pigment.
#define INK_PLACE f.p[0]
#define INK_DROP f.p[1]
#define INK_FLOW f.p[2]
#define INK_SWIRL f.p[3]
#define INK_DRY f.p[4]
#define INK_STRENGTH f.p[5]
#define INK_GRAIN f.p[6]
#define INK_RIM f.p[7]

// Where a note falls, in 0...1 of the picture.
inline float2 inkPlace(float pitch, float start, constant Frame &f) {
    float t = saturate((pitch - f.lowPitch) / max(1.0, f.highPitch - f.lowPitch));
    int kind = int(INK_PLACE + 0.5);
    if (kind == 0) return float2(0.08 + 0.84 * t, 0.50 + 0.16 * sin(start * 0.9 + pitch));
    if (kind == 2) {
        float a = TAU * (fract(start / 24.0) - 0.25);
        return float2(0.5, 0.5) + float2(cos(a) * f.size.y / f.size.x, sin(a)) * (0.16 + 0.24 * t);
    }
    // A slow walk across the sheet; pitch offsets it so chords open out.
    float2 walk = float2(0.40 + 0.20 * sin(start * 0.21) + 0.07 * sin(start * 0.47 + 1.3), 0.52 + 0.17 * sin(start * 0.17 + 0.7) + 0.06 * cos(start * 0.39));
    return walk + float2((t - 0.5) * 0.52, (0.5 - t) * 0.30 + 0.05 * sin(pitch * 2.4));
}

struct Splat { float2 at; float radius, push; float4 dye; };  // at in 0...1, radius in heights

kernel void inkAdvectVelocity(texture2d<float, access::write> out [[texture(0)]], texture2d<float> velocity [[texture(1)]],
                              constant Frame &f [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    float2 size = float2(out.get_width(), out.get_height()), uv = (float2(gid) + 0.5) / size;
    float aspect = f.size.x / f.size.y;
    float2 v = velocity.sample(linearClamp, uv, level(0)).xy;
    float2 back = uv - v * f.dt / float2(aspect, 1);
    float2 u = velocity.sample(linearClamp, back, level(0)).xy * exp(-f.dt * 0.55);
    // A lazy current so still passages keep breathing.
    float2 q = float2(uv.x * aspect, uv.y) * 1.7;
    float e = 0.02, w = f.wall * 0.045;
    float n = vnoise3(float3(q, w)), nx = vnoise3(float3(q + float2(e, 0), w)), ny = vnoise3(float3(q + float2(0, e), w));
    u += float2(ny - n, -(nx - n)) / e * INK_FLOW * 0.055 * f.dt;
    // Finer eddies tease the edges out into threads.
    float2 g = q * 5.3 + 9.1;
    n = vnoise3(float3(g, w * 2)); nx = vnoise3(float3(g + float2(e, 0), w * 2)); ny = vnoise3(float3(g + float2(0, e), w * 2));
    u += float2(ny - n, -(nx - n)) / e * INK_SWIRL * 0.030 * f.dt;
    out.write(float4(u, 0, 0), gid);
}
kernel void inkForce(texture2d<float, access::write> out [[texture(0)]], texture2d<float> velocity [[texture(1)]],
                     constant Frame &f [[buffer(0)]], const device Splat *splats [[buffer(1)]], constant int &count [[buffer(2)]], uint2 gid [[thread_position_in_grid]]) {
    int2 p = int2(gid), top = int2(out.get_width(), out.get_height()) - 1;
    float2 size = float2(top + 1), uv = (float2(gid) + 0.5) / size;
    float aspect = f.size.x / f.size.y;
    #define V(i_, j_) velocity.read(uint2(clamp(p + int2(i_, j_), int2(0), top))).xy
    #define CURL(i_, j_) (((V(i_ + 1, j_).y - V(i_ - 1, j_).y) - (V(i_, j_ + 1).x - V(i_, j_ - 1).x)) * 0.5)
    float2 u = V(0, 0);
    float c = CURL(0, 0);
    float2 g = float2(abs(CURL(1, 0)) - abs(CURL(-1, 0)), abs(CURL(0, 1)) - abs(CURL(0, -1)));
    g /= length(g) + 1e-4;
    u += float2(g.y, -g.x) * c * INK_SWIRL * 5.0 * f.dt;
    #undef CURL
    #undef V
    for (int i = 0; i < count; i++) {
        float2 d = (uv - splats[i].at) * float2(aspect, 1);
        float r = splats[i].radius;
        float2 twist = float2(-d.y, d.x) / r;
        u += twist * exp(-dot(d, d) / (r * r * 2.5)) * splats[i].push * r * 0.12 * INK_SWIRL * sin(splats[i].at.x * 61 + splats[i].at.y * 37);
    }
    out.write(float4(u, 0, 0), gid);
}
kernel void inkDivergence(texture2d<float, access::write> out [[texture(0)]], texture2d<float> velocity [[texture(1)]], uint2 gid [[thread_position_in_grid]]) {
    int2 p = int2(gid), top = int2(out.get_width(), out.get_height()) - 1;
    #define V(i_, j_) velocity.read(uint2(clamp(p + int2(i_, j_), int2(0), top)))
    float h = float(top.y + 1);
    float d = ((V(1, 0).x - V(-1, 0).x) + (V(0, 1).y - V(0, -1).y)) * 0.5 * h;
    #undef V
    out.write(float4(d / (h * h), 0, 0, 0), gid);
}
kernel void inkPressure(texture2d<float, access::write> out [[texture(0)]], texture2d<float> pressure [[texture(1)]], texture2d<float> divergence [[texture(2)]], uint2 gid [[thread_position_in_grid]]) {
    int2 p = int2(gid), top = int2(out.get_width(), out.get_height()) - 1;
    #define P(i_, j_) pressure.read(uint2(clamp(p + int2(i_, j_), int2(0), top))).x
    out.write(float4((P(1, 0) + P(-1, 0) + P(0, 1) + P(0, -1) - divergence.read(gid).x) * 0.25, 0, 0, 0), gid);
    #undef P
}
kernel void inkProject(texture2d<float, access::write> out [[texture(0)]], texture2d<float> velocity [[texture(1)]], texture2d<float> pressure [[texture(2)]], uint2 gid [[thread_position_in_grid]]) {
    int2 p = int2(gid), top = int2(out.get_width(), out.get_height()) - 1;
    #define P(i_, j_) pressure.read(uint2(clamp(p + int2(i_, j_), int2(0), top))).x
    float h = float(top.y + 1);
    float2 u = velocity.read(gid).xy - float2(P(1, 0) - P(-1, 0), P(0, 1) - P(0, -1)) * 0.5 * h;
    #undef P
    out.write(float4(u, 0, 0), gid);
}

// Catmull-Rom keeps filaments crisp over thousands of steps.
inline float4 sharpSample(texture2d<float> t, float2 uv) {
    float2 size = float2(t.get_width(), t.get_height());
    float2 p = uv * size - 0.5, i = floor(p), x = p - i;
    float2 w0 = x * (-0.5 + x * (1 - 0.5 * x)), w1 = 1 + x * x * (-2.5 + 1.5 * x), w2 = x * (0.5 + x * (2 - 1.5 * x)), w3 = x * x * (-0.5 + 0.5 * x);
    float2 w12 = w1 + w2, o = w2 / w12;
    float2 a = (i - 0.5) / size, b = (i + 0.5 + o) / size, c = (i + 2.5) / size;
    float4 s = t.sample(linearClamp, float2(b.x, a.y), level(0)) * w12.x * w0.y + t.sample(linearClamp, float2(a.x, b.y), level(0)) * w0.x * w12.y
             + t.sample(linearClamp, b, level(0)) * w12.x * w12.y + t.sample(linearClamp, float2(c.x, b.y), level(0)) * w3.x * w12.y
             + t.sample(linearClamp, float2(b.x, c.y), level(0)) * w12.x * w3.y;
    return max(s / (w12.x * w0.y + w0.x * w12.y + w12.x * w12.y + w3.x * w12.y + w12.x * w3.y), 0.0);
}
// The stored flow plus the exact field of each opening drop, which shoulders older ink aside in perfect circles.
inline float2 inkFlow(texture2d<float> velocity, float2 uv, float2 aspect, const device Splat *splats, int count) {
    float2 v = velocity.sample(linearClamp, uv, level(0)).xy;
    for (int i = 0; i < count; i++) {
        if (splats[i].push < 0.02) continue;
        float2 d = (uv - splats[i].at) * aspect;
        float r2 = splats[i].radius * splats[i].radius, d2 = dot(d, d);
        v += splats[i].push * r2 * 0.5 * d / (d2 + 1e-7) * (1 - exp(-d2 / r2));
    }
    return v;
}
kernel void inkAdvectDye(texture2d<float, access::write> out [[texture(0)]], texture2d<float> dye [[texture(1)]], texture2d<float> velocity [[texture(2)]],
                         constant Frame &f [[buffer(0)]], const device Splat *splats [[buffer(1)]], constant int &count [[buffer(2)]], uint2 gid [[thread_position_in_grid]]) {
    float2 size = float2(out.get_width(), out.get_height()), uv = (float2(gid) + 0.5) / size;
    float2 aspect = float2(f.size.x / f.size.y, 1);
    float2 mid = uv - inkFlow(velocity, uv, aspect, splats, count) * f.dt * 0.5 / aspect;
    float2 back = uv - inkFlow(velocity, mid, aspect, splats, count) * f.dt / aspect;
    float4 d = sharpSample(dye, back) * exp(-f.dt * mix(0.004, 0.22, INK_DRY * INK_DRY));
    for (int i = 0; i < count; i++) {
        float2 q = (uv - splats[i].at) * aspect;
        float r = splats[i].radius;
        // No two drops meet the paper alike.
        float2 lobe = q / r * 0.9 + splats[i].at * 57.0;
        float wobble = 0.72 + 0.56 * fbm(lobe, 3) + 0.10 * sin(atan2(q.y, q.x) * 2 + splats[i].at.x * 90);
        d += splats[i].dye * smoothstep(1.0, 0.55, length(q) / (r * wobble));
    }
    out.write(d, gid);
}

fragment float4 inkFragment(FullscreenOut in [[stage_in]], constant Frame &f [[buffer(1)]], texture2d<float> dye [[texture(0)]], texture2d<float> paper [[texture(1)]], texture2d<float> backdrop [[texture(20)]]) {
    float2 uv = in.uv, px = uv * f.size;
    float2 t = 1.5 / float2(dye.get_width(), dye.get_height());
    float4 grain = paper.sample(linearRepeat, px / (f.scale * 620.0));
    float2 tooth = (grain.rg * 2 - 1);
    float2 at = uv + tooth * INK_GRAIN * 0.0011;
    float4 d = dye.sample(linearClamp, at, level(0));
    float dx = dye.sample(linearClamp, at + float2(t.x, 0), level(0)).a - dye.sample(linearClamp, at - float2(t.x, 0), level(0)).a;
    float dy = dye.sample(linearClamp, at + float2(0, t.y), level(0)).a - dye.sample(linearClamp, at - float2(0, t.y), level(0)).a;
    float amount = d.a * INK_STRENGTH;
    float3 pigment = d.a > 1e-4 ? d.rgb / d.a : f.ink.rgb;
    amount *= 1 + INK_GRAIN * ((grain.b - 0.5) * 0.9 + dot(tooth, float2(0.4, 0.7)) * 0.35);
    amount = amount * (1 - 0.30 * INK_RIM * smoothstep(0.2, 1.6, amount)) + INK_RIM * min(1.0, length(float2(dx, dy)) * 2.4) * (0.25 + amount * 0.9);
    amount = max(0.0, amount);

    float3 sheet = groundAt(f, uv, mix(f.ground2.rgb, f.ground.rgb, uv.y), backdrop) * (0.5 + f.s[Ambient]);
    sheet *= 1 + (dot(tooth, float2(-0.35, -0.6)) * 0.10 + (grain.b - 0.5) * 0.05) * (0.4 + f.s[Relief] * 3);
    float3 color = f.isLight > 0
        ? sheet * pow(clamp(pigment / max(f.ground.rgb, 0.02), 0.004, 1.0), float3(1 - exp(-amount * 1.25)) * 1.04)
        : mix(sheet, pigment, 1 - exp(-amount * 0.95));
    float cover = 1 - exp(-amount);
    return float4(f.transparent > 0 ? pigment * cover : color, f.transparent > 0 ? cover : 1);
}
vertex DotOut inkDotVertex(uint vid [[vertex_id]], constant Frame &f [[buffer(1)]], constant float2 &extent [[buffer(2)]], device float2 *spot [[buffer(9)]]) {
    float2 p = mix(inkPlace(f.dotFrom, f.dotFromTime, f), inkPlace(f.dotTo, f.dotToTime, f), f.dotPhase) * f.size;
    p.y -= dotLift(f) * f.size.y * 0.11;
    return placeDot(spot, vid, p, dotShape(f), f, extent);
}
