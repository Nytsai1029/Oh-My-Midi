// The concert grand. Every surface was path traced beforehand (see docs/GRAND.md); this file relights and plays it.

struct GrandInfo {
    float2 origin, dx, dy;          // picture position at the screen's corner, and its change per screen pixel
    float2 toX, toY, shift;         // and back: screen = toX * uv.x + toY * uv.y + shift
    float2 picture;                 // size of the pictures in pixels
    float isFolded, fade;           // 1 if the floor goes on beyond the picture; share of full light while it opens
    float4 light;                   // softbox, lamps, room, warmth
    float4 play;                    // swing, string light, key light, tint of the room by the notes
    float4 code;                    // log range, gain, back and front edge of the keys in metres
    float4 bars;                    // look-ahead, width, roundness, rising
    float4 path;                    // direction the notes come from (back, up), how far away they start, 1 if they fade in there
    float4 eye, right, up, forward; // the camera; w of right and up is half the picture's width and height at one metre
};
struct GrandKey { float4 color; float press, lift, swing, light; };
struct GrandString { float2 from, to; float2 radii, depths; float length_, wound; int note; float unused; };

constexpr sampler pictureSampler(filter::linear, mip_filter::linear, address::clamp_to_edge);

inline float3 decode(float3 c, constant GrandInfo &g) { return (exp2(c * g.code.x) - 1) / g.code.y; }
inline float3 decodeChange(float3 c, constant GrandInfo &g) { c = c * 2 - 1; c *= smoothstep(0.004, 0.012, abs(c)); return sign(c) * decode(abs(c), g); }
inline float2 toPicture(float2 px, constant GrandInfo &g) { return g.origin + g.dx * px.x + g.dy * px.y; }
inline float2 toScreen(float2 uv, constant GrandInfo &g) { return g.toX * uv.x + g.toY * uv.y + g.shift; }

// Screen position of a point on the instrument, and its distance along the line of sight.
inline float3 seen(float3 p, constant GrandInfo &g) {
    float3 d = p - g.eye.xyz;
    float z = max(dot(d, g.forward.xyz), 0.02);
    return float3(toScreen(float2(0.5 + 0.5 * dot(d, g.right.xyz) / z / g.right.w, 0.5 - 0.5 * dot(d, g.up.xyz) / z / g.up.w), g), z);
}
// Pixels per metre at a distance.
inline float perMetre(float z, constant GrandInfo &g) { return length(g.toX) / (2 * g.right.w * z); }
// Where the line of sight through a picture position meets the level of the key tops.
inline float2 onKeys(float2 uv, constant GrandInfo &g) {
    float3 d = g.forward.xyz + g.right.xyz * g.right.w * (uv.x * 2 - 1) - g.up.xyz * g.up.w * (uv.y * 2 - 1);
    return g.eye.xy - d.xy * g.eye.z / min(d.z, -1e-3);
}

// Beyond the picture there is more floor, made by folding the bare strip along its edge back and forth.
inline float foldInto(float x, float strip) { return strip - abs(fmod(x, 2 * strip) - strip); }
inline float2 onFloor(float2 uv) {
    if (uv.x > 1) uv.x = 1 - foldInto(uv.x - 1, 0.048);
    if (uv.y < 0) uv.y = foldInto(-uv.y, 0.115);
    if (uv.y > 1) uv.y = 1 - foldInto(uv.y - 1, 0.115);
    return uv;
}

struct GrandLight { float3 mixed; float ratio; float3 room; };
inline GrandLight stillLight(float2 uv, constant GrandInfo &g, texture2d<float> a, texture2d<float> b, texture2d<float> c) {
    float3 x = decode(a.sample(pictureSampler, uv).rgb, g), y = decode(b.sample(pictureSampler, uv).rgb, g), z = decode(c.sample(pictureSampler, uv).rgb, g);
    float3 mixed = x * g.light.x + y * g.light.y + z * g.light.z;
    return { mixed, min(luma(mixed) / max(luma(x + y + z), 1e-4), 4.0), z };
}
inline float3 balance(float3 c, constant GrandInfo &g) { return c * float3(1 + 0.22 * g.light.w, 1, 1 - 0.30 * g.light.w); }

constant float FLOOR = -0.735; // metres below the key tops, as in Grand.swift
// The light that `grandDevelop` turns into about this colour.
inline float3 beforeFilm(float3 c) {
    c = min(c, 0.96);
    float3 a = 2.51 - 2.43 * c, b = 0.59 * c - 0.03;
    return (b + sqrt(b * b + 0.56 * a * c)) / (2 * a) / 0.66;
}

fragment float4 grandBackdrop(FullscreenOut in [[stage_in]], constant Frame &f [[buffer(1)]], constant GrandInfo &g [[buffer(4)]],
                              constant GrandKey *notes [[buffer(5)]],
                              texture2d<float> cascade [[texture(0)]], texture2d<float> light0 [[texture(1)]], texture2d<float> light1 [[texture(2)]],
                              texture2d<float> light2 [[texture(3)]], texture2d<float> albedo [[texture(4)]],
                              texture2d<uint> near [[texture(5)]], texture2d<uint> keys [[texture(6)]], array<texture2d<float>, 4> down [[texture(8)]], texture2d<uint> pressed [[texture(12)]],
                              texture2d<float> cover [[texture(13)]], texture2d<float> backdrop [[texture(20)]]) {
    float2 px = in.uv * f.size, uv = toPicture(px, g);
    if (g.isFolded > 0) uv = onFloor(uv);
    GrandLight still = stillLight(uv, g, light0, light1, light2);
    float3 color = still.mixed;

    uint4 nearest = near.read(uint2(clamp(uv, 0.0, 0.9999) * float2(near.get_width(), near.get_height())));
    float3 change = 0;
    float lit = 0;
    for (int state = 0; state < 4; state++) {
        GrandKey k = notes[nearest[state] & 127];
        if (nearest[state] < 128) lit += k.light;
        float amount = nearest[state] > 127 ? k.lift : k.press;
        if (amount > 0.002) change += decodeChange(down[state].sample(pictureSampler, uv).rgb, g) * amount;
    }
    color = max(color + change * still.ratio, color * 0.08);
    color = balance(color, g);

    float3 surface = albedo.sample(pictureSampler, uv).rgb;
    surface *= surface;
    float3 e = diffuse(irradianceAt(cascade, px, f), float2(0));
    // Soft light falls into the casting the way the room's light does, so its shading serves for both.
    float shape = clamp(luma(still.room) / max(luma(surface) * 0.27, 0.004), 0.12, 2.8);
    color += (surface * 1.7 + 0.012) * shape * e * g.play.w;

    // Coloured light on the keys being held. Four taps soften the edge of the map. The key at a point is always one of its four nearest.
    float3 tint = 0;
    float held = 0;
    for (int i = 0; i < 4 && lit > 0.002; i++) {
        float2 q = uv * g.picture + float2(i & 1, i >> 1) - 0.5;
        uint2 at = uint2(clamp(q, float2(0), g.picture - 1));
        // A key that goes down leaves its place to the side of the next one, so each position has a map of its own.
        uint id = keys.read(at).r;
        if (id > 0 && id <= 88) {
            GrandKey k = notes[id];
            float light = k.light * (1 - k.press) * 0.25;
            tint += k.color.rgb * light; held += light;
        }
        uint4 low = pressed.read(at);
        for (int state = 0; state < 4; state++) {
            GrandKey k = notes[low[state] <= 88 ? low[state] : 0];
            float light = k.light * k.press * 0.25;
            tint += k.color.rgb * light; held += light;
        }
    }
    if (max(tint.r, max(tint.g, tint.b)) > 0) {
        float reach = saturate((g.code.z - onKeys(uv, g).y) / (g.code.z - g.code.w) * 1.6);
        float3 colored = color * tint / max(held, 0.01) * 1.5 + tint * (surface * 0.55 + 0.06) * (0.55 + 0.75 * reach);
        color = mix(color, colored, saturate(g.play.z * saturate(held * 1.7))) + tint * surface * max(0.0, g.play.z - 1);
    }
    if (f.backdrop.x <= 0 && f.transparent <= 0) return float4(color, 1);

    float piano = cover.sample(linearClamp, uv).r;
    if (f.transparent > 0) return float4(color * piano, piano);
    // A picture in place of the floor takes the shade the piano casts, so the piano stands on it. Farther away it would only sink into the dark of the room.
    float2 at = toPicture(px, g) * 2 - 1;
    float3 sight = g.forward.xyz + g.right.xyz * g.right.w * at.x - g.up.xyz * g.up.w * at.y;
    float2 spot = sight.z < -1e-3 ? g.eye.xy + sight.xy * (FLOOR - g.eye.z) / sight.z : float2(1e3);
    float away = length(max(abs(spot - float2(0, 1.05)) - float2(0.75, 1.65), 0.0));
    // Taken from smaller versions, which know the shadow but not the planks.
    float3 room = decode(light2.sample(pictureSampler, uv, level(3)).rgb, g), wood = albedo.sample(pictureSampler, uv, level(3)).rgb;
    float shade = clamp(luma(room) / max(luma(wood * wood) * 0.27, 0.004), 0.0, 1.15);
    shade = mix(shade, 1, smoothstep(0.2, 1.3, away)) * min(dot(g.light.xyz, float3(1.0 / 3)), 1.2);
    float3 ground = groundAt(f, in.uv, f.ground.rgb, backdrop);
    return float4(mix(beforeFilm(ground * shade) + ground * e * g.play.w, color, piano), 1);
}

// MARK: Strings

struct GrandWire {
    float4 position [[position]];
    float2 local;               // along 0...1, and pixels across
    float2 axis, normal;        // picture position of the string's centre line, and one pixel across it
    float4 color;
    float radius, swing, light, strike, wound;
    float2 depths [[flat]];
};
inline GrandWire placeWire(uint vid, GrandString s, GrandKey k, constant GrandInfo &g, float2 extent, float margin, float floor_) {
    float2 a = toScreen(s.from, g), b = toScreen(s.to, g), d = b - a;
    float l = max(length(d), 1.0);
    d /= l;
    float2 n = float2(-d.y, d.x);
    float t = float(vid >> 1), side = float(vid & 1) * 2 - 1;
    float2 radii = max(s.radii * length(g.toX), floor_);
    // A string swings further the longer it is.
    float swing = k.swing * g.play.x * 0.0036 * pow(s.length_ / 2.0, 0.9);
    float2 reach = swing * float2(perMetre(s.depths.x, g), perMetre(s.depths.y, g));
    float w = max(radii.x + reach.x, radii.y + reach.y) + margin;
    GrandWire o;
    bool idle = k.swing < 0.004 && k.light < 0.004;
    o.position = idle ? float4(2, 2, 0, 1) : toClip(a + d * l * t + n * side * w, extent);
    o.local = float2(t, side * w);
    o.axis = mix(s.from, s.to, t);
    o.normal = g.dx * n.x + g.dy * n.y;
    o.color = k.color; o.radius = t > 0 ? radii.y : radii.x; o.swing = t > 0 ? reach.y : reach.x; o.light = k.light; o.strike = k.swing; o.wound = s.wound;
    o.depths = s.depths;
    return o;
}
vertex GrandWire grandWireVertex(uint vid [[vertex_id]], uint iid [[instance_id]], const device GrandString *strings [[buffer(0)]], constant Frame &f [[buffer(1)]],
                                 constant float2 &extent [[buffer(2)]], constant GrandInfo &g [[buffer(4)]], constant GrandKey *notes [[buffer(5)]], constant float &margin [[buffer(6)]]) {
    return placeWire(vid, strings[iid], notes[strings[iid].note], g, extent, margin, 0.35);
}
// Shape of the swing along the string: the fundamental, with some second and third partial. The far half of a string looks shorter than the near one.
inline float swingShape(GrandWire in) {
    float strike = in.strike, t = in.local.x * in.depths.x / mix(in.depths.y, in.depths.x, in.local.x);
    return abs(sin(M_PI_F * t)) * 0.86 + 0.22 * strike * abs(sin(2 * M_PI_F * t)) + 0.10 * strike * abs(sin(3 * M_PI_F * t));
}
inline float covered(float d, float r) { return saturate(r - abs(d) + 0.5) * min(1.0, 2 * r); }
// Share of the exposure for which a string swinging by `reach` covers a point.
inline float smeared(float d, float r, float reach) {
    if (reach < 0.05) return covered(d, r);
    float w = max(r, 0.5);
    float c = (asin(clamp((d + w) / reach, -1.0, 1.0)) - asin(clamp((d - w) / reach, -1.0, 1.0))) / M_PI_F * min(1.0, 2 * r);
    return mix(covered(d, r), c, smoothstep(0.05, 0.6, reach));
}
// 1 where nothing lies over a string. Bass strings lie over the tenor ones.
inline float openness(float2 uv, float wound, constant GrandInfo &g, texture2d<uint> keys) {
    float open = 0;
    for (int i = 0; i < 4; i++) {
        uint id = keys.read(uint2(clamp(uv * g.picture + float2(i & 1, i >> 1) - 0.5, float2(0), g.picture - 1))).r;
        open += id == 255 || id == 253 || (id == 254 && wound < 0.5) ? 0.0 : 0.25;
    }
    return open;
}
fragment float4 grandWireFragment(GrandWire in [[stage_in]], constant Frame &f [[buffer(1)]], constant GrandInfo &g [[buffer(4)]],
                                  texture2d<float> light0 [[texture(1)]], texture2d<float> light1 [[texture(2)]], texture2d<float> light2 [[texture(3)]], texture2d<uint> keys [[texture(6)]], texture2d<float> bare [[texture(7)]]) {
    float reach = in.swing * swingShape(in), d = in.local.y;
    float change = smeared(d, in.radius, reach) - covered(d, in.radius);
    float2 here = in.axis + in.normal * d;
    GrandLight behind = stillLight(here, g, light0, light1, light2);
    float3 wire = stillLight(in.axis, g, light0, light1, light2).mixed, empty = decode(bare.sample(pictureSampler, here).rgb, g) * behind.ratio;
    return float4(balance((wire - empty) * change, g) * openness(here, in.wound, g, keys), 0);
}
// Light carried by a sounding string.
fragment float4 grandGlowFragment(GrandWire in [[stage_in]], constant Frame &f [[buffer(1)]], constant GrandInfo &g [[buffer(4)]], texture2d<uint> keys [[texture(6)]]) {
    float2 uv = in.axis + in.normal * in.local.y;
    float open = openness(uv, in.wound, g, keys);
    // Bright metal above a glowing string still catches a little of it. The case and the lid do not.
    if (keys.read(uint2(clamp(uv * g.picture, float2(0), g.picture - 1))).r != 253) open = mix(0.05, 1.0, open);
    float reach = in.swing * swingShape(in), d = abs(in.local.y), s = f.scale;
    float core = smeared(d, max(in.radius, 0.6), reach), halo = 0.10 * exp(-max(0.0, d - reach) / (2.6 * s)) + 0.03 * exp(-d / (9 * s));
    float ends = smoothstep(0.0, 0.015, in.local.x) * smoothstep(1.0, 0.985, in.local.x);
    return float4(in.color.rgb * in.light * g.play.y * (core * 2.4 + halo) * ends * open, 0);
}
vertex GrandWire grandWireLightVertex(uint vid [[vertex_id]], uint iid [[instance_id]], const device GrandString *strings [[buffer(0)]], constant Frame &f [[buffer(1)]],
                                      constant float2 &extent [[buffer(2)]], constant GrandInfo &g [[buffer(4)]], constant GrandKey *notes [[buffer(5)]]) {
    GrandWire o = placeWire(vid, strings[iid], notes[strings[iid].note], g, extent, 0, f.size.y / 500);
    if (o.light < 0.01 || g.play.y <= 0) o.position = float4(2, 2, 0, 1);
    return o;
}
fragment LightOut grandWireLight(GrandWire in [[stage_in]], constant Frame &f [[buffer(1)]], constant GrandInfo &g [[buffer(4)]]) {
    return emitter(in.color.rgb * in.light * g.play.y * f.s[Glow] * 0.9, 0.35);
}

// MARK: Notes on their way to the keys: bars of light held just above the instrument

// `local`, `half_` and `ahead` are in metres on the plane the notes travel in.
struct GrandBar { float4 position [[position]]; float2 local, half_; float4 color; float ahead, sounding, velocity, scale; };
inline float3 onPath(float x, float ahead, constant GrandInfo &g) { return float3(x, g.code.z + g.path.x * ahead, 0.012 + g.path.y * ahead); }
inline GrandBar placeBar(uint vid, Note n, constant float4 *places, constant GrandInfo &g, float2 extent, constant Frame &f, float margin) {
    float4 place = places[clamp(int(n.pitch), 0, 127)];     // x of the key, half its width, 1 if black or -1 if there is no such key
    float far = g.path.z, speed = far / g.bars.x, a = (n.start - f.time) * speed, b = (n.end - f.time) * speed;
    if (g.bars.w > 0) { a = (f.time - min(n.end, f.time)) * speed; b = (f.time - n.start) * speed; }
    float pixel = 1 / perMetre(seen(onPath(place.x, clamp(a, 0.0, far), g), g).z, g), low = max(a, 0.0), gap = min(2.0 * f.scale * pixel, (b - a) * 0.2);
    b = max(b - gap, a + 2 * f.scale * pixel);
    bool hidden = n.color.a <= 0 || (n.flags & Drum) || place.z < 0 || b <= 0 || a > far * 1.1 || (g.bars.w > 0 && n.start > f.time);
    b = min(b, far * 1.3 + low);
    float2 half_ = float2(place.y * g.bars.y, (b - low) * 0.5), q = quadCorner(vid) * (half_ + margin * pixel);
    float3 at = seen(onPath(place.x + q.x, (low + b) * 0.5 + q.y, g), g);
    GrandBar o;
    float4 clip = toClip(at.xy, extent);
    // The distance as w keeps the bar's shape right as it recedes.
    o.position = hidden ? float4(2, 2, 0, 1) : float4(clip.xy * at.z, 0, at.z);
    o.local = q; o.half_ = half_; o.color = n.color; o.velocity = n.velocity;
    o.ahead = low + half_.y + q.y;
    o.sounding = f.time < n.end ? smoothstep(0.0, 0.03, f.time - n.start) : 0;
    o.scale = perMetre(at.z, g);
    return o;
}
vertex GrandBar grandBarVertex(uint vid [[vertex_id]], uint iid [[instance_id]], const device Note *notes [[buffer(0)]], constant Frame &f [[buffer(1)]],
                               constant float2 &extent [[buffer(2)]], constant GrandInfo &g [[buffer(4)]], constant float4 *places [[buffer(6)]], constant int &rank [[buffer(7)]]) {
    Note n = notes[iid];
    GrandBar o = placeBar(vid, n, places, g, extent, f, 1.5 * f.scale);
    int own = (n.flags & Lead) ? 2 : (n.start <= f.time && f.time < n.end) ? 1 : 0;
    if (rank >= 0 && own != rank) o.position = float4(2, 2, 0, 1);
    return o;
}
inline float barShape(GrandBar in, constant GrandInfo &g) {
    float d = sdRoundBox(in.local, in.half_, min(in.half_.x, in.half_.y) * mix(0.18, 1.0, g.bars.z));
    // Into pixels, also where the bar is seen at a slant.
    return d / max(length(float2(dfdx(d), dfdy(d))), 1e-7);
}
inline float arriving(float ahead, constant GrandInfo &g) { return g.path.w > 0 ? smoothstep(g.path.z, g.path.z * 0.72, ahead) : 1; }
fragment float4 grandBarFragment(GrandBar in [[stage_in]], constant Frame &f [[buffer(1)]], constant GrandInfo &g [[buffer(4)]]) {
    float cover = fill(barShape(in, g)) * smoothstep(-0.5, 0.5, in.ahead * in.scale) * arriving(in.ahead, g);
    if (cover <= 0) discard_fragment();
    // A clear rod lit from inside: brighter along the middle, with a thin reflection of the softbox.
    float t = in.local.x / in.half_.x;
    float round_ = sqrt(saturate(1 - t * t)), end = saturate((in.half_.y - abs(in.local.y)) / max(in.half_.x, 1e-5));
    float gloss = smoothstep(0.20, 0.06, abs(t + 0.46)) * 0.30 + smoothstep(0.10, 0.03, abs(t - 0.62)) * 0.08;
    // Glass is deepest in colour at its edges; the light inside sits in the middle.
    float3 deep = in.color.rgb * in.color.rgb / max(0.08, max(in.color.r, max(in.color.g, in.color.b)));
    float3 rest = mix(deep * 0.34, in.color.rgb * 0.62, round_ * round_) * (0.65 + 0.5 * in.velocity);
    float3 ring = mix(in.color.rgb * 1.0, in.color.rgb * 1.9 + 0.10, pow(round_, 3.0)) * (0.75 + 0.45 * in.velocity);
    float3 c = mix(rest, ring, in.sounding) + gloss * mix(0.45, 1.0, end) * (0.25 + 0.75 * g.light.x) * (1 - 0.6 * in.sounding);
    float a = cover * mix(mix(0.94, 0.72, round_), 0.98, in.sounding);
    return float4(c * a, a);
}
fragment LightOut grandBarLight(GrandBar in [[stage_in]], constant Frame &f [[buffer(1)]], constant GrandInfo &g [[buffer(4)]]) {
    if (barShape(in, g) > 0.5 * f.scale || in.ahead < 0) discard_fragment();
    float near = exp(-in.ahead * in.scale / (160 * f.scale));
    return emitter(in.color.rgb * arriving(in.ahead, g) * f.s[Glow] * mix(0.22, (0.5 + in.velocity) * (0.9 + 3.0 * near), in.sounding), 0.55);
}
vertex GrandBar grandShadowVertex(uint vid [[vertex_id]], uint iid [[instance_id]], const device Note *notes [[buffer(0)]], constant Frame &f [[buffer(1)]],
                                  constant float2 &extent [[buffer(2)]], constant GrandInfo &g [[buffer(4)]], constant float4 *places [[buffer(6)]]) {
    return placeBar(vid, notes[iid], places, g, extent, f, 16 * f.scale);
}
fragment float4 grandShadowFragment(GrandBar in [[stage_in]], constant Frame &f [[buffer(1)]], constant GrandInfo &g [[buffer(4)]]) {
    float pixel = f.scale / in.scale, d = sdRoundBox(in.local - float2(2.5, -3) * pixel, in.half_, in.half_.x * 0.5) / pixel;
    float a = 0.55 * exp(-max(0.0, d + 2) * 0.20) * smoothstep(13.0, 6.0, d) * smoothstep(0.0, 6 * pixel, in.ahead) * arriving(in.ahead, g);
    return float4(0, 0, 0, a);
}

// MARK: Melody ball

vertex DotOut grandDotVertex(uint vid [[vertex_id]], constant Frame &f [[buffer(1)]], constant float2 &extent [[buffer(2)]], constant GrandInfo &g [[buffer(4)]],
                             constant float4 *places [[buffer(6)]], device float2 *spot [[buffer(9)]]) {
    float4 a = places[clamp(int(f.dotFrom), 0, 127)], b = places[clamp(int(f.dotTo), 0, 127)];
    // It lands on the open part of a white key, or on the middle of a black one.
    float3 from = float3(a.x, g.code.z - (a.z > 0 ? 0.028 : 0.065), a.z > 0 ? 0.012 : 0), to = float3(b.x, g.code.z - (b.z > 0 ? 0.028 : 0.065), b.z > 0 ? 0.012 : 0);
    float3 at = mix(from, to, f.dotPhase) + float3(0, g.path.x, g.path.y) * dotLift(f) * 0.20;
    return placeDot(spot, vid, seen(at, g).xy, dotShape(f), f, extent);
}

// MARK: Film

// A soft toe, a long shoulder, and highlights that lose colour as they clip.
inline float3 filmCurve(float3 x) { return (x * (2.51 * x + 0.03)) / (x * (2.43 * x + 0.59) + 0.14); }
fragment float4 grandDevelop(FullscreenOut in [[stage_in]], constant Frame &f [[buffer(1)]], constant GrandInfo &g [[buffer(4)]], texture2d<float> scene [[texture(0)]]) {
    float3 c = max(scene.read(uint2(in.position.xy)).rgb, 0.0) * 0.66;
    float m = max(c.r, max(c.g, max(c.b, 1e-5)));
    float3 film = saturate(mix(c * (filmCurve(float3(m)).x / m), filmCurve(c), 0.65));
    // Screens that go beyond white let glints do so too.
    film *= 1 + min(f.headroom - 1, 1.6) * smoothstep(1.2, 6.0, m);
    return float4(film * g.fade, f.transparent > 0 ? scene.read(uint2(in.position.xy)).a : 1);
}

kernel void grandPack(texture2d<float, access::read> in [[texture(1)]], texture2d<float, access::write> out [[texture(0)]], uint2 gid [[thread_position_in_grid]]) {
    out.write(float4(in.read(gid).rgb, 1), gid);
}
