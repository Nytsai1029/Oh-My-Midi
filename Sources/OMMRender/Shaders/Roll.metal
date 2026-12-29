#define ROLL_DIRECTION f.p[0]
#define ROLL_SECONDS f.p[1]
#define ROLL_KEYBOARD f.p[2]
#define ROLL_ROUND f.p[3]
#define ROLL_WIDTH f.p[4]
#define ROLL_MATERIAL f.p[5]
#define ROLL_SPARKS f.p[6]
#define ROLL_GRID f.p[7]

// Roll space is (across, along): across follows pitch, along follows time and ends at the strike line.
struct RollLayout {
    bool sideways, rising;
    float across, along, unit, keys, strike, pps;
};
inline RollLayout rollLayout(constant Frame &f) {
    RollLayout l;
    l.sideways = ROLL_DIRECTION > 1.5;
    l.rising = ROLL_DIRECTION > 0.5 && !l.sideways;
    l.across = l.sideways ? f.size.y : f.size.x;
    l.along = l.sideways ? f.size.x : f.size.y;
    l.unit = l.across / (f.highUnit - f.lowUnit);
    // Tall pictures have narrow keys, so let those run longer to keep the keyboard's weight.
    l.keys = min(l.along * 0.19, l.unit * mix(5.0, 8.0, saturate(l.along / l.across - 0.8))) * ROLL_KEYBOARD;
    l.strike = l.along - l.keys;
    l.pps = l.strike / ROLL_SECONDS;
    return l;
}
inline float2 rollToScreen(float2 q, RollLayout l) { return l.sideways ? float2(l.along - q.y, l.across - q.x) : q; }
inline float2 screenToRoll(float2 px, RollLayout l) { return l.sideways ? float2(l.across - px.y, l.along - px.x) : px; }
inline float rollAcross(float pitch, constant Frame &f, RollLayout l) { return (keyUnit(pitch) - f.lowUnit) * l.unit; }

// MARK: Notes

struct RollNote {
    float4 position [[position]];
    float2 local, half_, roll;
    float4 color;
    float velocity, sounding, strike;
    int flags [[flat]];
};
// Rank keeps the melody above sounding notes, and those above waiting ones, wherever tracks share a pitch.
inline int rollRank(Note n, constant Frame &f) { return (n.flags & Lead) ? 2 : (n.start <= f.time && f.time < n.end) ? 1 : 0; }
inline RollNote placeRollNote(uint vid, Note n, constant Frame &f, RollLayout l, float2 extent, float margin) {
    float halfWidth = l.unit * (isBlack(int(n.pitch) % 12) ? 0.29 : 0.44) * ROLL_WIDTH;
    float a, b;
    if (l.rising) {
        a = l.strike - (f.time - n.start) * l.pps;
        b = l.strike - (f.time - min(n.end, f.time)) * l.pps;
    } else {
        a = l.strike - (n.end - f.time) * l.pps;
        b = l.strike - (n.start - f.time) * l.pps;
    }
    a += min(2.0 * f.scale, (b - a) * 0.2);
    b = max(b, a + 2 * f.scale);
    float2 half_ = float2(halfWidth, (b - a) * 0.5);
    float2 center = float2(rollAcross(n.pitch, f, l), (a + b) * 0.5);
    float2 q = quadCorner(vid) * (half_ + margin);

    RollNote o;
    bool hidden = n.color.a <= 0 || (n.flags & Drum) || (l.rising ? n.start > f.time : a > l.strike) || b < -margin;
    o.position = hidden ? float4(2, 2, 0, 1) : toClip(rollToScreen(center + q, l), extent);
    o.local = q; o.half_ = half_; o.roll = center + q;
    o.color = n.color; o.velocity = n.velocity; o.strike = l.strike; o.flags = n.flags;
    float since = f.time - n.start;
    o.sounding = f.time < n.end ? smoothstep(0.0, 0.03, since) : 0;
    if (l.rising) o.sounding = max(o.sounding, exp(-max(0.0, f.time - n.end) * 0.8) * step(n.end, f.time));
    return o;
}
vertex RollNote rollNoteVertex(uint vid [[vertex_id]], uint iid [[instance_id]], const device Note *notes [[buffer(0)]],
                               constant Frame &f [[buffer(1)]], constant float2 &extent [[buffer(2)]], constant int &rank [[buffer(5)]]) {
    RollNote o = placeRollNote(vid, notes[iid], f, rollLayout(f), extent, 1.5 * f.scale);
    if (rank >= 0 && rollRank(notes[iid], f) != rank) o.position = float4(2, 2, 0, 1);
    return o;
}
inline float rollShape(RollNote in, constant Frame &f) {
    float r = min(in.half_.x * mix(0.35, 1.0, ROLL_ROUND), 16.0 * f.scale * ROLL_ROUND);
    return max(sdRoundBox(in.local, in.half_, r), in.roll.y - in.strike);
}

fragment LightOut rollNoteLight(RollNote in [[stage_in]], constant Frame &f [[buffer(1)]]) {
    if (rollShape(in, f) > 0.5 * f.scale) discard_fragment();
    if (in.sounding > 0.02) {
        float near = exp(-(in.strike - in.roll.y) / (200.0 * f.scale));
        return emitter(noteLight(f, in.color.rgb, in.flags, in.sounding * (0.4 + in.velocity) * (0.8 + 4.5 * near)), 0.9);
    }
    float body = f.isLight > 0 ? 0.35 : 1.0;
    return glass(in.color.rgb, (0.03 + 0.12 * in.color.a) * body);
}

vertex RollNote rollShadowVertex(uint vid [[vertex_id]], uint iid [[instance_id]], const device Note *notes [[buffer(0)]],
                                 constant Frame &f [[buffer(1)]], constant float2 &extent [[buffer(2)]]) {
    RollLayout l = rollLayout(f);
    RollNote o = placeRollNote(vid, notes[iid], f, l, extent, 14 * f.scale);
    if (o.position.x < 1.9 || o.position.y < 1.9) o.position = toClip(rollToScreen(o.roll, l) + float2(1.5, 3) * f.scale, extent);
    return o;
}
fragment float4 rollShadowFragment(RollNote in [[stage_in]], constant Frame &f [[buffer(1)]]) {
    float d = sdRoundBox(in.local, in.half_, 6 * f.scale) / f.scale;
    float a = (f.isLight > 0 ? 0.10 : 0.26) * exp(-max(0.0, d + 3) * 0.24) * step(in.roll.y, in.strike) * smoothstep(14.0, 8.0, d);
    return float4(f.ground.rgb * 0.15 * a, a);
}

fragment float4 rollNoteFragment(RollNote in [[stage_in]], constant Frame &f [[buffer(1)]], texture2d<float> cascade [[texture(0)]]) {
    float d = rollShape(in, f);
    float cover = fill(d);
    if (cover <= 0) discard_fragment();
    float s = f.scale;
    RollLayout l = rollLayout(f);
    float3 e = diffuse(irradianceAt(cascade, rollToScreen(in.roll, l), f), float2(0));
    float3 full = in.color.rgb;
    float day = 0.5 + f.s[Ambient];
    float weight = mix(0.72, 1.0, in.velocity);

    // Waiting notes sit between ground and their own colour; sounding ones reach it.
    float3 waiting = mix(f.ground.rgb, full, in.color.a * weight) * day;
    waiting += (f.isLight > 0 ? waiting * 0.4 : waiting * 1.1 + full * 0.05) * e;
    float alpha = 1;
    int material = int(ROLL_MATERIAL + 0.5);
    if (material == 1) {
        float lead = l.rising ? in.local.y + in.half_.y : in.half_.y - in.local.y;
        float pool = exp(-lead / (120.0 * s));
        alpha = mix(0.42, 0.92, pool);
        waiting = mix(waiting, full * (0.35 + e), 0.25 * pool);
    } else if (material == 2) {
        float line = fill(abs(in.local.x) - 1.1 * s);
        alpha = max(line, 0.10);
        waiting = mix(waiting, full * day, 0.5 * line);
    }

    float3 ringing = full;
    if (f.isLight <= 0) {
        float near = exp(-(in.strike - in.roll.y) / (170.0 * s));
        ringing = full * (0.86 + 0.55 * near * (0.5 + 0.5 * in.velocity) * f.s[Glow]);
    }
    float on = in.sounding;
    float3 body = mix(waiting, ringing, on);
    float a = mix(alpha, 1.0, on) * cover;
    return float4(body * a, a);
}

// MARK: Wall and keyboard

fragment float4 rollBackdrop(FullscreenOut in [[stage_in]], constant Frame &f [[buffer(1)]], const device Key *keys [[buffer(3)]],
                             texture2d<float> cascade [[texture(0)]], texture2d<float> wall [[texture(1)]], texture2d<float> backdrop [[texture(20)]]) {
    float2 px = in.uv * f.size;
    RollLayout l = rollLayout(f);
    float2 q = screenToRoll(px, l);
    float s = f.scale;
    float unit = f.lowUnit + q.x / l.unit;
    Irradiance light = irradianceAt(cascade, px, f);
    float3 e = diffuse(light, float2(0));
    float day = 0.5 + f.s[Ambient];

    if (q.y < l.strike) {
        float3 color = wallColor(f, px, light, wall, backdrop);
        float oct = fmod(unit, 7.0);
        float line = fill(min(oct, 7 - oct) * l.unit - 0.35 * s) * ROLL_GRID;
        color = mix(color, mix(color, f.ink.rgb, 0.10), line);
        return float4(color, f.transparent > 0 ? 0.10 * line : 1);
    }

    float v = (q.y - l.strike) / s, depth = l.keys / s, u = l.unit / s;
    constexpr int whites[7] = {0, 2, 4, 5, 7, 9, 11};
    int octave = int(floor(unit / 7.0));
    int white = octave * 12 + whites[clamp(int(floor(unit - float(octave) * 7.0)), 0, 6)];
    int black = -1; float bx = 0;
    for (int d = -1; d <= 1; d += 2) {
        int p = white + d;
        if (p < 0 || p > 127 || !isBlack(p % 12)) continue;
        float dx = (unit - keyUnit(float(p))) * u;
        if (black < 0 || abs(dx) < abs(bx)) { black = p; bx = dx; }
    }

    float3 ivory = f.isLight > 0 ? mix(f.ground.rgb, float3(1), 0.55) * day : mix(f.ground.rgb, f.ink.rgb, 0.17) * day;
    float3 ebony = f.isLight > 0 ? f.ink.rgb * day : f.ground2.rgb * 0.42 * day;
    float3 gapColor = mix(ivory, ebony, f.isLight > 0 ? 0.42 : 0.8);

    Key wk = keys[clamp(white, 0, 127)];
    float press = wk.held * smoothstep(0.0, 0.03, wk.age);
    float fx = fract(unit) * u;
    float gap = min(3.0, u * 0.10);
    float key = sdRoundBox(float2(fx - u * 0.5, v - depth * 0.5 + 12), float2(u * 0.5 - 0.5, depth * 0.5 + 12 - 3.0 + press * 2.0), gap + 1.0);
    float3 color = ivory * (1 + e * (f.isLight > 0 ? 0.5 : 2.4));
    color = mix(color, mix(color, f.ink.rgb * day, f.isLight > 0 ? 0.16 : 0.22), press);
    color = mix(gapColor * (1 + e), color, fill(key * s));

    if (black >= 0) {
        Key bk = keys[black];
        float down = bk.held * smoothstep(0.0, 0.03, bk.age);
        float2 bh = float2(u * 0.29, depth * 0.31 + 8);
        float2 bp = float2(bx, v - depth * 0.31 + 8);
        float body = sdRoundBox(bp, bh, min(3.0, u * 0.10));
        float cast = sdRoundBox(bp - float2(1.0, 2.5 - down), bh, 4.0);
        color *= 1 - (f.isLight > 0 ? 0.16 : 0.35) * smoothstep(5.0, 0.0, cast);
        float3 bc = ebony + ebony * e * 1.5 + e * 0.012;
        bc = mix(bc, mix(bc, f.isLight > 0 ? f.ground.rgb * day : f.ink.rgb * day, 0.16), down);
        color = mix(color, bc, fill(body * s));
    }
    // Shade where the wall meets the keys.
    color *= 1 - (f.isLight > 0 ? 0.14 : 0.45) * exp(-v / 5.0);
    return float4(color, 1);
}

// MARK: Bar lines

struct RollLine { float4 position [[position]]; float strength; };
vertex RollLine rollBeatVertex(uint vid [[vertex_id]], uint iid [[instance_id]], const device BeatLine *beats [[buffer(0)]],
                               constant Frame &f [[buffer(1)]], constant float2 &extent [[buffer(2)]]) {
    RollLayout l = rollLayout(f);
    BeatLine b = beats[iid];
    float y = l.rising ? l.strike - (f.time - b.time) * l.pps : l.strike - (b.time - f.time) * l.pps;
    float2 q = quadCorner(vid);
    bool hidden = b.bar < 0.5 || y > l.strike - 1 || (l.rising && b.time > f.time);
    float2 p = float2(l.across * (q.x * 0.5 + 0.5), y + q.y * 0.5 * max(1.0, f.scale));
    return { hidden ? float4(2, 2, 0, 1) : toClip(rollToScreen(p, l), extent), 0.11f * ROLL_GRID };
}
fragment float4 rollBeatFragment(RollLine in [[stage_in]], constant Frame &f [[buffer(1)]]) {
    return float4(f.ink.rgb, 1) * in.strength;
}

// MARK: Sparks. Closed-form motion, so any moment can be drawn without history.

struct RollSpark { float4 position [[position]]; float2 local; float4 color; };
vertex RollSpark rollSparkVertex(uint vid [[vertex_id]], uint iid [[instance_id]], const device Note *notes [[buffer(0)]],
                                 constant Frame &f [[buffer(1)]], constant float2 &extent [[buffer(2)]], constant int &perNote [[buffer(3)]]) {
    Note n = notes[iid / uint(perNote)];
    int k = int(iid % uint(perNote));
    RollLayout l = rollLayout(f);
    float3 h = hash31(float(k) * 1.37 + n.start * 91.7 + n.pitch * 3.1), g = hash31(float(k) * 2.11 + n.start * 47.3 + n.pitch * 5.9);
    float age = f.time - n.start - h.x * 0.04;
    float life = (0.35 + 0.8 * g.x) * (0.6 + 0.6 * n.velocity);
    if (age < 0 || age > life || !(n.flags & Lead)) return { float4(2, 2, 0, 1), float2(0), float4(0) };
    float t = age / life;
    float speed = (90 + 260 * g.y * n.velocity) * f.scale;
    float2 p = float2(rollAcross(n.pitch, f, l), l.strike);
    p.x += (h.y - 0.5) * speed * 0.9 * age;
    p.y -= speed * age * (0.6 + 0.4 * g.z) - 420 * f.scale * age * age;
    if (p.y > l.strike) return { float4(2, 2, 0, 1), float2(0), float4(0) };
    float r = (0.8 + 1.4 * h.z) * f.scale * (1 - t);
    float2 q = quadCorner(vid) * (r + f.scale);
    return { toClip(rollToScreen(p + q, l), extent), q / max(r, 0.01), float4(n.color.rgb, 1) };
}
fragment float4 rollSparkFragment(RollSpark in [[stage_in]]) {
    return in.color * smoothstep(1.2, 0.8, length(in.local));
}

// MARK: Dot. It lands on the keys like a fingertip.

inline float2 rollDotCenter(constant Frame &f, RollLayout l) {
    float r = dotRadius(f);
    float a = isBlack(int(f.dotFrom) % 12) ? 0.40 : 0.78, b = isBlack(int(f.dotTo) % 12) ? 0.40 : 0.78;
    float rest = l.keys > 1 ? l.strike + l.keys * mix(a, b, f.dotPhase) : l.strike - r;
    float x = mix(rollAcross(f.dotFrom, f, l), rollAcross(f.dotTo, f, l), f.dotPhase);
    return float2(x, rest - dotLift(f) * l.strike * 0.24);
}
vertex DotOut rollDotVertex(uint vid [[vertex_id]], constant Frame &f [[buffer(1)]], constant float2 &extent [[buffer(2)]], device float2 *spot [[buffer(9)]]) {
    RollLayout l = rollLayout(f);
    float2 shape = dotShape(f);
    return placeDot(spot, vid, rollToScreen(rollDotCenter(f, l), l), l.sideways ? shape.yx : shape, f, extent);
}
struct RollDotShadow { float4 position [[position]]; float2 local; float strength; };
vertex RollDotShadow rollDotShadowVertex(uint vid [[vertex_id]], constant Frame &f [[buffer(1)]], constant float2 &extent [[buffer(2)]]) {
    RollLayout l = rollLayout(f);
    float r = dotRadius(f), lift = dotLift(f);
    float2 c = rollDotCenter(f, l);
    c.y += lift * l.strike * 0.24 + r * 0.35;
    float size = r * (1.5 + lift * 1.6);
    float2 q = quadCorner(vid);
    bool hidden = l.keys < 1 || f.dotShow <= 0.001 || f.s[Dot] < 0.01;
    return { hidden ? float4(2, 2, 0, 1) : toClip(rollToScreen(c + q * float2(size, size * 0.7), l), extent), q, 0.30f / (1 + lift * 5) * f.dotShow };
}
fragment float4 rollDotShadowFragment(RollDotShadow in [[stage_in]]) {
    return float4(0, 0, 0, in.strength * smoothstep(1.0, 0.15, length(in.local)));
}
