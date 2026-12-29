// Bright bevelled notes on black over a glossy keyboard, in the tradition of the renderers made for very dense MIDI files.

#define ZENITH_SECONDS f.p[0]
#define ZENITH_KEYBOARD f.p[1]
#define ZENITH_BORDER f.p[2]
#define ZENITH_SHADE f.p[3]
#define ZENITH_EQUAL (f.p[4] > 0.5)
#define ZENITH_FLASH f.p[6]

struct ZenithLayout { float unit, keys, strike, pps; };
inline ZenithLayout zenithLayout(constant Frame &f) {
    ZenithLayout l;
    l.unit = f.size.x / (f.highUnit - f.lowUnit);
    l.keys = min(f.size.y * 0.21, l.unit * mix(5.6, 8.0, saturate(f.size.y / f.size.x - 0.8))) * ZENITH_KEYBOARD;
    l.strike = f.size.y - l.keys;
    l.pps = l.strike / ZENITH_SECONDS;
    return l;
}
// Left edge and width of a pitch's lane. Equal lanes divide the octave in twelve; real ones follow the keys.
inline float2 zenithLane(float pitch, constant Frame &f, ZenithLayout l) {
    int p = int(pitch + 0.5);
    if (ZENITH_EQUAL) {
        float w = l.unit * 7.0 / 12.0;
        return float2((float(p) / 12.0 * 7.0 - f.lowUnit) * l.unit, w);
    }
    float half_ = isBlack(p % 12) ? 0.29 : 0.5;
    return float2((keyUnit(pitch) - half_ - f.lowUnit) * l.unit, half_ * 2 * l.unit);
}

struct ZenithNote { float4 position [[position]]; float2 local, size; float3 color; float sounding [[flat]]; };
vertex ZenithNote zenithNoteVertex(uint vid [[vertex_id]], uint iid [[instance_id]], const device Note *notes [[buffer(0)]],
                                   constant Frame &f [[buffer(1)]], constant int &black [[buffer(5)]]) {
    Note n = notes[iid];
    ZenithLayout l = zenithLayout(f);
    float2 lane = zenithLane(n.pitch, f, l);
    float top, bottom;
    if (f.isLive > 0) {
        top = l.strike - (f.time - n.start) * l.pps;
        bottom = l.strike - (f.time - min(n.end, f.time)) * l.pps;
    } else {
        top = l.strike - (n.end - f.time) * l.pps;
        bottom = l.strike - (n.start - f.time) * l.pps;
    }
    // Whole pixels keep thousands of thin borders steady while they move sideways into place.
    float x0 = round(lane.x), x1 = max(x0 + 1, round(lane.x + lane.y));
    bottom = max(bottom, top + 1);
    float2 q = float2(vid & 1, vid >> 1), a = float2(x0, top), b = float2(x1, bottom);
    ZenithNote o;
    bool hidden = n.color.a <= 0 || (n.flags & Drum) || isBlack(int(n.pitch) % 12) != (black > 0) || top > l.strike || bottom < 0;
    float2 p = mix(a, b, q);
    p.y = min(p.y, l.strike);
    o.position = hidden ? float4(2, 2, 0, 1) : toClip(p, f.size);
    o.local = p - a; o.size = b - a;
    o.color = n.color.rgb;
    o.sounding = f.time >= n.start && f.time < n.end ? 1 : 0;
    return o;
}
fragment float4 zenithNoteFragment(ZenithNote in [[stage_in]], constant Frame &f [[buffer(1)]]) {
    float border = max(1.0, ZENITH_BORDER * f.scale * 1.1);
    float2 edge = min(in.local, in.size - in.local);
    // Very short notes keep some of their colour.
    float by = min(border, in.size.y * 0.25), bx = min(border, in.size.x * 0.25);
    float inside = ZENITH_BORDER > 0.01 ? saturate(edge.x - bx + 0.5) * saturate(edge.y - by + 0.5) : 1;
    float t = in.local.x / in.size.x;
    float3 lit = mix(in.color, in.color * mix(1.20, 0.30, t) + 0.10 * (1 - t) * (1 - t), ZENITH_SHADE);
    float3 rim = in.color * mix(0.20, 0.07, ZENITH_SHADE);
    float3 c = mix(rim, lit, inside);
    c = mix(c, c * 1.18 + float3(luma(c)) * 0.42 + 0.02, in.sounding * ZENITH_FLASH * inside);
    return float4(c, 1);
}

fragment float4 zenithBackdrop(FullscreenOut in [[stage_in]], constant Frame &f [[buffer(1)]], const device Key *keys [[buffer(3)]], texture2d<float> backdrop [[texture(20)]]) {
    ZenithLayout l = zenithLayout(f);
    float2 px = in.uv * f.size;
    float s = f.scale;
    if (px.y < l.strike && f.transparent > 0) return 0;
    if (px.y < l.strike) return float4(groundAt(f, in.uv, mix(f.ground2.rgb, f.ground.rgb, in.uv.y), backdrop), 1);

    // A rail in the accent colour, then the keys.
    float rail = max(2 * s, l.keys * 0.035), v = px.y - l.strike - rail, depth = l.keys - rail;
    if (v < 0) {
        float t = (px.y - l.strike) / rail;
        return float4(f.accent.rgb * mix(0.75, 0.22, t), 1);
    }
    constexpr int whites[7] = {0, 2, 4, 5, 7, 9, 11};
    float unit = f.lowUnit + px.x / l.unit;
    int octave = int(floor(unit / 7.0)), white = octave * 12 + whites[clamp(int(floor(unit - float(octave) * 7.0)), 0, 6)];
    Key wk = keys[clamp(white, 0, 127)];
    float down = wk.held * smoothstep(0.0, 0.02, wk.age), y = v / depth, fx = fract(unit);

    // White key: a soft slope towards the player, a lip at the front that a pressed key hides.
    float lip = mix(0.075, 0.028, down), front = 1 - lip;
    float3 body = mix(float3(0.52), float3(0.90), smoothstep(0.0, 0.75, y));
    float3 colored = mix(wk.color.rgb * 0.42, wk.color.rgb * 1.10 + 0.05, smoothstep(0.0, 0.9, y));
    body = mix(body, colored, down);
    if (y > front) body = mix(float3(0.42, 0.42, 0.44), wk.color.rgb * 0.34, down) * mix(1.0, 0.72, (y - front) / lip);
    else if (y > front - 0.012) body = mix(body, float3(1), 0.55 * (1 - down));
    float gap = min(fx, 1 - fx) * l.unit;
    body *= mix(0.10, 1.0, saturate(gap - 0.35 * s + 0.5));
    body *= 1 - 0.16 * smoothstep(0.10, 0.0, 1 - fx);
    float3 color = body;

    // Black keys.
    for (int d = -1; d <= 1; d += 2) {
        int p = white + d;
        if (p < 0 || p > 127 || !isBlack(p % 12)) continue;
        Key bk = keys[p];
        float press = bk.held * smoothstep(0.0, 0.02, bk.age);
        float x = (unit - keyUnit(float(p))) * l.unit, half_ = l.unit * 0.29, height = depth * 0.63;
        // Shadow on the white keys, shorter while the key is down.
        float cast = sdRoundBox(float2(x - 2.5 * s * (1 - 0.6 * press), v - height * 0.5), float2(half_, height * 0.5 + 2 * s * (1 - press)), 2 * s);
        color *= 1 - 0.45 * smoothstep(3.0 * s, -1.0 * s, cast);
        float d2 = sdRoundBox(float2(x, v - height * 0.5 + 4 * s), float2(half_, height * 0.5 + 4 * s), 1.5 * s);
        if (d2 > 0.5) continue;
        float t = v / height, side = abs(x) / half_, foot = mix(0.115, 0.05, press);
        float3 dark = float3(0.022), top = mix(float3(0.050), float3(0.105), smoothstep(0.0, 1.0, t));
        float3 tone = mix(bk.color.rgb * 0.40, bk.color.rgb * 1.05, smoothstep(0.0, 0.95, t));
        top = mix(top, tone, press); dark = mix(dark, bk.color.rgb * 0.24, press);
        float ridge = smoothstep(0.66, 0.74, side);                      // bevelled sides
        float3 bc = mix(top, dark, ridge);
        if (t > 1 - foot) bc = mix(float3(0.16), bk.color.rgb * 0.55 + 0.05, press) * mix(1.0, 0.35, (t - 1 + foot) / foot) * (1 - 0.6 * ridge);
        else bc += (1 - ridge) * 0.07 * smoothstep(0.045, 0.0, abs(t - (1 - foot) + 0.02)) * (1 - press);
        color = mix(color, bc, fill(d2));
    }
    return float4(color, 1);
}

struct ZenithLine { float4 position [[position]]; };
vertex ZenithLine zenithBarVertex(uint vid [[vertex_id]], uint iid [[instance_id]], const device BeatLine *beats [[buffer(0)]], constant Frame &f [[buffer(1)]]) {
    ZenithLayout l = zenithLayout(f);
    float y = round(l.strike - (beats[iid].time - f.time) * l.pps);
    float2 q = quadCorner(vid);
    bool hidden = beats[iid].bar < 0.5 || y > l.strike - 1;
    return { hidden ? float4(2, 2, 0, 1) : toClip(float2(f.size.x * (q.x * 0.5 + 0.5), y + q.y * 0.5 * max(1.0, f.scale)), f.size) };
}
fragment float4 zenithBarFragment(ZenithLine in [[stage_in]], constant Frame &f [[buffer(1)]]) { return float4(f.ink.rgb, 1) * 0.13 * f.p[7]; }

vertex DotOut zenithDotVertex(uint vid [[vertex_id]], constant Frame &f [[buffer(1)]], constant float2 &extent [[buffer(2)]], device float2 *spot [[buffer(9)]]) {
    ZenithLayout l = zenithLayout(f);
    float a = (keyUnit(f.dotFrom) - f.lowUnit) * l.unit, b = (keyUnit(f.dotTo) - f.lowUnit) * l.unit;
    return placeDot(spot, vid, float2(mix(a, b, f.dotPhase), l.strike - dotRadius(f) - dotLift(f) * l.strike * 0.22), dotShape(f), f, extent);
}
