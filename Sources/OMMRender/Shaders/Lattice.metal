// Harmony as a map. Fifths run across, thirds run up, so every major or minor chord is a triangle.
#define LAT_ZOOM f.p[0]
#define LAT_WEIGHT f.p[2]
#define LAT_PATH f.p[3]
#define LAT_NAMES f.p[4]

struct LatticeInfo { float2 camera, dotFrom, dotTo; int pathCount, triadCount; float2 triad[4]; float triadAge, pad; };
struct PathPoint { float2 at; float time, pad; };

inline float latticeUnit(constant Frame &f) { return f.size.y * 0.185 * LAT_ZOOM; }
inline float2 latticeScreen(float2 p, constant Frame &f, constant LatticeInfo &info) {
    return f.size * float2(0.5, 0.5) + (p - info.camera) * float2(1, -1) * latticeUnit(f);
}
inline float2 latticeNode(int fifths, int thirds) { return float2(float(fifths) + 0.5 * float(thirds), 0.8660 * float(thirds)); }

fragment float4 latticeBackdrop(FullscreenOut in [[stage_in]], constant Frame &f [[buffer(1)]], constant LatticeInfo &info [[buffer(4)]],
                                texture2d<float> cascade [[texture(0)]], texture2d<float> wall [[texture(1)]], texture2d<float> backdrop [[texture(20)]]) {
    float2 px = in.uv * f.size;
    float3 color = wallColor(f, px, irradianceAt(cascade, px, f), wall, backdrop);
    float2 p = (px - f.size * 0.5) / latticeUnit(f) * float2(1, -1) + info.camera;
    // Hairlines along the three axes, broken around each node.
    float b = p.y / 0.8660, a = p.x - 0.5 * b;
    float unit = latticeUnit(f);
    float d1 = abs(b - round(b)) * 0.8660, d2 = abs(a - round(a)) * 0.8660, d3 = abs(a + b - round(a + b)) * 0.8660;
    float line = max(fill(d1 * unit - 0.35 * f.scale), max(fill(d2 * unit - 0.35 * f.scale), fill(d3 * unit - 0.35 * f.scale)));
    float thirds = round(b), fifths = round(p.x - 0.5 * thirds);
    float node = distance(p, float2(fifths + 0.5 * thirds, 0.8660 * thirds));
    line *= smoothstep(0.17, 0.21, node);
    float reach = exp(-pow(length((px - f.size * 0.5) / f.size.y) * 1.5, 4.0));
    line *= (f.isLight > 0 ? 0.34 : 0.18) * reach;
    color = mix(color, f.ink.rgb, line);

    if (info.triadCount >= 3) {
        float2 t0 = info.triad[0], t1 = info.triad[1], t2 = info.triad[2];
        float2 e0 = t1 - t0, e1 = t2 - t1, e2 = t0 - t2;
        float s = sign(e0.x * e2.y - e0.y * e2.x);
        float2 v0 = p - t0, v1 = p - t1, v2 = p - t2;
        float2 q0 = v0 - e0 * saturate(dot(v0, e0) / dot(e0, e0)), q1 = v1 - e1 * saturate(dot(v1, e1) / dot(e1, e1)), q2 = v2 - e2 * saturate(dot(v2, e2) / dot(e2, e2));
        float2 m = min(min(float2(dot(q0, q0), s * (v0.x * e0.y - v0.y * e0.x)), float2(dot(q1, q1), s * (v1.x * e1.y - v1.y * e1.x))), float2(dot(q2, q2), s * (v2.x * e2.y - v2.y * e2.x)));
        float d = -sqrt(m.x) * sign(m.y);
        // The chord spreads from its centre to its corners.
        float open = 1 - exp(-info.triadAge * 9);
        float a = fill((d + 0.55 * (1 - open)) * unit);
        color = mix(color, mix(f.ground.rgb, f.ink.rgb, f.isLight > 0 ? 0.90 : 0.86), a * 0.13 * open);
        line = max(line, a * 0.13 * open);
    }
    return float4(color, f.transparent > 0 ? line : 1);
}

struct NodeOut { float4 position [[position]]; float2 local; float radius, level; float4 color; float2 uv; float fade; int pc [[flat]]; };
inline NodeOut placeNode(uint vid, uint iid, constant Frame &f, float2 extent, const device Key *keys, constant LatticeInfo &info) {
    constexpr int columns = 15, rows = 11;
    int row = int(iid) / columns - rows / 2;
    int col = int(iid) % columns - columns / 2;
    int thirds = int(round(info.camera.y / 0.8660)) + row;
    int fifths = int(round(info.camera.x - 0.5 * float(thirds))) + col;
    int pc = ((fifths * 7 + thirds * 4) % 12 + 12) % 12;
    float level = 0; float4 color = f.ink;
    for (int p = pc; p < 128; p += 12) if (keys[p].level > level) { level = keys[p].level; color = keys[p].color; }
    float2 at = latticeNode(fifths, thirds);
    float2 center = latticeScreen(at, f, info);
    // Repeats of a note far from the harmony stay quiet.
    float near = exp(-pow(distance(at, info.camera) * 0.62, 2.0));
    NodeOut o;
    o.level = level * smoothstep(0.30, 0.62, near);
    o.radius = latticeUnit(f) * (0.024 + 0.115 * o.level) * LAT_WEIGHT;
    float reach = latticeUnit(f) * 0.17;
    float2 q = quadCorner(vid) * reach;
    o.position = toClip(center + q, extent);
    o.local = q; o.color = color; o.pc = pc;
    o.uv = float2(quadCorner(vid).x, quadCorner(vid).y) * 0.5 + 0.5;
    o.fade = exp(-pow(length((center - f.size * 0.5) / f.size.y) * 1.5, 4.0));
    return o;
}
vertex NodeOut latticeNodeVertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant Frame &f [[buffer(1)]], constant float2 &extent [[buffer(2)]],
                                 const device Key *keys [[buffer(3)]], constant LatticeInfo &info [[buffer(4)]]) {
    return placeNode(vid, iid, f, extent, keys, info);
}
fragment float4 latticeNodeFragment(NodeOut in [[stage_in]], constant Frame &f [[buffer(1)]], texture2d<float> names [[texture(2)]]) {
    float disc = fill(length(in.local) - in.radius);
    float on = saturate(in.level * 3);
    float3 c = mix(mix(f.ground.rgb, f.ink.rgb, 0.42), in.color.rgb, on);
    float a = disc * in.fade;
    float glyph = names.sample(linearClamp, float2((float(in.pc) + in.uv.x) / 12.0, in.uv.y), level(0)).r * LAT_NAMES;
    // The name sits where the hairlines break; a sounding disc takes its place.
    float text = glyph * in.fade * (1 - on) * 0.62;
    a *= max(on, 1 - LAT_NAMES);
    return float4(c * a + f.ink.rgb * text * (1 - a), a + text * (1 - a));
}
fragment LightOut latticeNodeLight(NodeOut in [[stage_in]], constant Frame &f [[buffer(1)]]) {
    if (length(in.local) > in.radius || in.level < 0.03) discard_fragment();
    return emitter(noteLight(f, in.color.rgb, distance(in.color.rgb, f.accent.rgb) < 0.02 ? Lead : 0, in.level * 3.0 * in.fade), 0.6);
}

struct PathOut { float4 position [[position]]; float side, width, alpha; };
vertex PathOut latticePathVertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant Frame &f [[buffer(1)]], constant float2 &extent [[buffer(2)]],
                                 constant LatticeInfo &info [[buffer(4)]], const device PathPoint *path [[buffer(5)]]) {
    int last = info.pathCount - 1;
    int i = int(iid);
    float2 p0 = path[max(0, i - 1)].at, p1 = path[i].at, p2 = path[min(last, i + 1)].at, p3 = path[min(last, i + 2)].at;
    float age = f.time - path[min(last, i + 1)].time;
    float reveal = i + 1 == last ? 1 - exp(-max(0.0, age) * 7) : 1;
    float u = float(vid / 2) / 20.0 * reveal, side = (vid & 1) ? 1.0 : -1.0;
    float2 m1 = (p2 - p0) * 0.35, m2 = (p3 - p1) * 0.35;
    float u2 = u * u, u3 = u2 * u;
    float2 p = (2 * u3 - 3 * u2 + 1) * p1 + (u3 - 2 * u2 + u) * m1 + (-2 * u3 + 3 * u2) * p2 + (u3 - u2) * m2;
    float2 d = (6 * u2 - 6 * u) * p1 + (3 * u2 - 4 * u + 1) * m1 + (-6 * u2 + 6 * u) * p2 + (3 * u2 - 2 * u) * m2;
    d = normalize(d * float2(1, -1) + 1e-4);
    float w = 0.8 * f.scale * LAT_WEIGHT;
    PathOut o;
    o.position = toClip(latticeScreen(p, f, info) + float2(-d.y, d.x) * side * (w + 1.2 * f.scale), extent);
    o.side = side * (w + 1.2 * f.scale); o.width = w;
    o.alpha = LAT_PATH * 0.75 * pow(float(i + 1) / float(max(1, last)), 1.6);
    return o;
}
fragment float4 latticePathFragment(PathOut in [[stage_in]], constant Frame &f [[buffer(1)]]) {
    float a = fill(abs(in.side) - in.width) * in.alpha;
    return float4(f.ink.rgb * a, a);
}
vertex DotOut latticeDotVertex(uint vid [[vertex_id]], constant Frame &f [[buffer(1)]], constant float2 &extent [[buffer(2)]], constant LatticeInfo &info [[buffer(4)]], device float2 *spot [[buffer(9)]]) {
    float2 p = latticeScreen(mix(info.dotFrom, info.dotTo, f.dotPhase), f, info);
    p.y -= dotLift(f) * f.size.y * 0.09;
    return placeDot(spot, vid, p, dotShape(f), f, extent);
}
