// A long concrete hall. Notes are glass fins standing on the floor; they light up as they reach you.
#define NAVE_SPEED f.p[0]
#define NAVE_EYE f.p[1]
#define NAVE_HAZE f.p[2]
#define NAVE_RIBS f.p[3]
#define NAVE_POLISH f.p[4]
#define NAVE_SWAY f.p[5]

constant float HALL = 7.0, ROOF = 8.5, NOW = 9.0;
// How much of a fin is left past the place where it sounds. `lamps` in MatterScenes.swift uses the same lengths.
constant float TAIL = 1.4, LEAD_TAIL = 3.2;

// Written music comes towards the eye. Played music has no future, so it leaves from here and recedes.
inline float naveZ(float t, constant Frame &f) { return NOW + (f.isLive > 0 ? f.time - t : t - f.time) * NAVE_SPEED; }

struct Lamp { float4 a; float4 color; };  // a: x, height, near z, far z. color.a: intensity
struct LampList { int count; float pad[3]; };

inline float3 naveEye(constant Frame &f) {
    float t = f.wall * 0.16;
    return float3(-1.6 + sin(t) * 0.8 * NAVE_SWAY, 0.7 + NAVE_EYE * 1.1 + sin(t * 1.7) * 0.10 * NAVE_SWAY, 0);
}
inline float4 naveProject(float3 p, constant Frame &f) {
    float3 q = p - naveEye(f);
    float yaw = 0.085 + 0.02 * NAVE_SWAY * sin(f.wall * 0.11), pitch = 0.045;
    q.xz = rot(yaw) * q.xz;
    q.yz = rot(pitch) * q.yz;
    float k = 1.45, aspect = f.size.x / f.size.y, near = 0.15, far = 160;
    return float4(q.x * k / aspect, q.y * k, q.z * far / (far - near) - near * far / (far - near), q.z);
}
inline float naveX(float pitch, constant Frame &f) {
    float t = (pitch - f.lowPitch) / max(1.0, f.highPitch - f.lowPitch);
    return (t - 0.5) * (HALL * 1.55);
}

struct NaveOut { float4 position [[position]]; float3 world, normal; float4 color; float lit, kind; };

constant float3 cubeNormal[6] = {float3(0,0,-1), float3(0,0,1), float3(-1,0,0), float3(1,0,0), float3(0,-1,0), float3(0,1,0)};
inline float3 cubeCorner(uint vid, thread float3 &normal) {
    constexpr int order[6] = {0, 1, 2, 2, 1, 3};
    uint face = vid / 6; int c = order[vid % 6];
    float2 q = float2(c & 1, c >> 1) * 2 - 1;
    normal = cubeNormal[face];
    if (face < 2) return float3(q.x, q.y, normal.z);
    if (face < 4) return float3(normal.x, q.y, q.x);
    return float3(q.x, normal.y, q.y);
}

vertex NaveOut naveFinVertex(uint vid [[vertex_id]], uint iid [[instance_id]], const device Note *notes [[buffer(0)]],
                             constant Frame &f [[buffer(1)]], constant float &mirror [[buffer(2)]]) {
    Note n = notes[iid];
    float3 normal, c = cubeCorner(vid, normal);
    bool lead = n.flags & Lead;
    float z0 = naveZ(n.start, f), z1 = naveZ(shownEnd(n, f), f);
    if (f.isLive > 0) { float t = z0; z0 = z1; z1 = t; }
    // Music that has sounded is used up, or held chords would pile up in front of the melody.
    else z0 = max(z0, min(NOW - (lead ? LEAD_TAIL : TAIL), z1 - 0.24));
    z1 = max(z0 + 0.12, z1 - 0.12);
    float height = lead ? 2.3 : 0.35 + 0.8 * n.velocity;
    // Spent fins sink back into the floor before they crowd the foreground.
    float spent = f.isLive > 0 ? 0.0 : saturate((f.time - n.end) * (lead ? 2.2 : 4.5));
    height *= 1 - spent * spent * (3 - 2 * spent);
    float3 p = float3(naveX(n.pitch, f) + c.x * (lead ? 0.055 : 0.035), (c.y * 0.5 + 0.5) * height, mix(z0, z1, c.z * 0.5 + 0.5));
    NaveOut o;
    o.world = p; o.normal = normal;
    o.color = n.color;
    o.lit = f.time >= n.start && f.time < n.end ? 1 : 0;
    o.kind = lead ? 2 : 1;
    bool hidden = n.color.a <= 0 || (n.flags & Drum) || z1 < 0.3 || height < 0.01;
    o.position = hidden ? float4(2, 2, 2, 1) : naveProject(p * float3(1, mirror, 1), f);
    return o;
}
// Portal frames, one per bar: two piers and a beam.
vertex NaveOut naveRibVertex(uint vid [[vertex_id]], uint iid [[instance_id]], const device BeatLine *beats [[buffer(0)]],
                             constant Frame &f [[buffer(1)]], constant float &mirror [[buffer(2)]]) {
    BeatLine b = beats[iid / 3];
    int part = int(iid % 3);
    float3 normal, c = cubeCorner(vid, normal);
    float z = naveZ(b.time, f);
    float3 center = part == 2 ? float3(0, ROOF, z) : float3(part == 0 ? -HALL : HALL, ROOF * 0.5, z);
    float3 half_ = part == 2 ? float3(HALL + 0.32, 0.34, 0.30) : float3(0.32, ROOF * 0.5, 0.30);
    NaveOut o;
    o.world = center + c * half_; o.normal = normal; o.color = f.ink; o.lit = 0; o.kind = 0;
    o.position = b.bar < 0.5 || NAVE_RIBS < 0.01 ? float4(2, 2, 2, 1) : naveProject(o.world * float3(1, mirror, 1), f);
    return o;
}
vertex NaveOut naveShellVertex(uint vid [[vertex_id]], constant Frame &f [[buffer(1)]], constant int &surface [[buffer(3)]]) {
    constexpr float2 corners[6] = {float2(0, 0), float2(1, 0), float2(0, 1), float2(0, 1), float2(1, 0), float2(1, 1)};
    float2 q = corners[vid];
    float z = mix(0.2, 130.0, q.y);
    NaveOut o;
    float wall = HALL + 0.3;
    if (surface == 0) { o.world = float3(mix(-wall, wall, q.x), 0, z); o.normal = float3(0, 1, 0); }
    else { float side = surface == 1 ? -1.0 : 1.0; o.world = float3(side * wall, q.x * ROOF * 1.6, z); o.normal = float3(-side, 0, 0); }
    o.color = f.ground; o.lit = 0; o.kind = surface == 0 ? 3 : 4;
    o.position = naveProject(o.world, f);
    return o;
}

inline float3 naveSky(constant Frame &f, float height, float2 uv, texture2d<float> backdrop) {
    float day = 0.5 + f.s[Ambient];
    float3 low = f.ground.rgb, high = f.isLight > 0 ? mix(f.ground.rgb, float3(1), 0.35) : f.ground2.rgb * 0.75;
    return groundAt(f, uv, mix(low, high, saturate(height)), backdrop) * day;
}
fragment float4 naveFragment(NaveOut in [[stage_in]], constant Frame &f [[buffer(1)]], const device Lamp *lamps [[buffer(4)]], constant LampList &list [[buffer(5)]], texture2d<float> backdrop [[texture(20)]]) {
    float3 p = in.world, n = in.normal;
    float day = 0.5 + f.s[Ambient];
    float3 albedo = f.isLight > 0 ? f.ground2.rgb * 0.94 : f.ground.rgb * 1.15;
    if (in.kind == 0) albedo = mix(albedo, f.ink.rgb, (f.isLight > 0 ? 0.10 : 0.05) * NAVE_RIBS);
    // Light falls from above; corners where wall meets floor hold shade.
    float sky = 0.62 + 0.38 * n.y + 0.16 * n.x;
    float corner = 1 - 0.30 * exp(-min(p.y * 0.8, 8.0)) * (abs(n.y) < 0.5 ? 1.0 : 0.0) - 0.24 * exp(-(HALL + 0.3 - abs(p.x)) * 0.9) * (n.y > 0.5 ? 1.0 : 0.0);
    float3 c = albedo * day * sky * corner;

    float3 glow = 0;
    for (int i = 0; i < list.count; i++) {
        Lamp l = lamps[i];
        float3 q = float3(l.a.x, clamp(p.y, 0.0, l.a.y), clamp(p.z, l.a.z, l.a.w));
        float3 d = q - p;
        float r2 = dot(d, d);
        float facing = 0.35 + 0.65 * saturate(dot(n, d / sqrt(r2 + 0.01)));
        glow += l.color.rgb * l.color.a * facing * l.a.y / (r2 + 0.55);
    }
    glow = glow / (1 + luma(glow) * 0.5);

    if (in.kind == 1 || in.kind == 2) {
        float along = smoothstep(NOW + 0.02, NOW - 0.02, p.z) * in.lit;
        float3 waiting = mix(f.ground.rgb, in.color.rgb, in.color.a * (in.kind == 2 ? 0.8 : 1.0)) * day * (0.86 + 0.14 * n.y);
        float3 bright = in.color.rgb * (f.isLight > 0 ? 1.0 : 1.25);
        // Glass carries light along itself, so the fin glows ahead of the part being played.
        float carry = in.lit * exp(-max(0.0, p.z - NOW) * 0.22);
        if (in.kind == 1 && f.isLive == 0) along *= smoothstep(NOW - TAIL * 1.15, NOW - 0.2, p.z);
        c = mix(waiting + waiting * glow * 0.6, bright, max(along, p.z > NOW ? carry * 0.92 : 0.0));
    } else {
        c += (f.isLight > 0 ? c * glow * 1.1 : (albedo * 1.4 + 0.025) * glow * 1.3);
    }
    float haze = 1 - exp(-max(0.0, p.z - 2.0) * (0.004 + NAVE_HAZE * 0.052));
    c = mix(c, naveSky(f, 0.12, in.position.xy / f.size, backdrop), haze);
    float alpha = 1;
    if (in.kind == 3) {
        float3 v = normalize(naveEye(f) - p);
        alpha = 1 - NAVE_POLISH * mix(0.16, 0.85, pow(1 - saturate(v.y), 4.0));
    }
    return float4(c * alpha, alpha);
}
fragment float4 naveSkyFragment(FullscreenOut in [[stage_in]], constant Frame &f [[buffer(1)]], texture2d<float> backdrop [[texture(20)]]) {
    return float4(naveSky(f, 0.12 + (0.45 - in.uv.y) * 1.1, in.uv, backdrop), 1);
}
vertex DotOut naveDotVertex(uint vid [[vertex_id]], constant Frame &f [[buffer(1)]], device float2 *spot [[buffer(9)]]) {
    float3 p = float3(mix(naveX(f.dotFrom, f), naveX(f.dotTo, f), f.dotPhase), 2.3, NOW - 0.05);
    float4 clip = naveProject(p, f);
    float2 screen = (clip.xy / clip.w * float2(0.5, -0.5) + 0.5) * f.size;
    screen.y -= dotRadius(f) * 0.9 + dotLift(f) * f.size.y * 0.17;
    DotOut o = placeDot(spot, vid, screen, dotShape(f), f, f.size);
    o.position.z = 0;
    return o;
}
