// Every track is a stream of thin lines that crosses the picture. A note that is struck lights up, gives way,
// and carries a marker until it is let go.

#define STREAM_SECONDS f.p[0]
#define STREAM_PLAYHEAD f.p[1]
#define STREAM_SPREAD f.p[2]
#define STREAM_WEIGHT f.p[3]
#define STREAM_LINE int(f.p[4] + 0.5)     // solid, fading, outline, brush
#define STREAM_ROUND f.p[5]
#define STREAM_DEPTH f.p[6]
#define STREAM_GUIDE f.p[7]
#define STREAM_BARS f.p[8]
#define STREAM_MARKER int(f.p[9] + 0.5)   // diamond, circle, heart, none
#define STREAM_SIZE f.p[10]
#define STREAM_RIPPLE int(f.p[11] + 0.5)  // ring, flare, sparks, none
#define STREAM_MOVE int(f.p[12] + 0.5)    // sink, pluck, none
#define STREAM_AMOUNT f.p[13]

// Notes that are played live lie behind the playhead, so it moves over to leave them room.
inline float streamHead(constant Frame &f) { return f.size.x * (f.isLive > 0 ? max(STREAM_PLAYHEAD, 0.8) : STREAM_PLAYHEAD); }
inline float streamUnit(constant Frame &f) { return min(f.size.x, f.size.y); }
// Pixels per second. An upright picture shows less time rather than shorter notes.
inline float streamSpeed(constant Frame &f) { return max(f.size.x, f.size.y) / STREAM_SECONDS; }
inline float streamY(float pitch, float far, constant Frame &f) {
    float range = max(24.0, f.highPitch - f.lowPitch + 1);
    return f.size.y * (0.5 + ((f.highPitch + f.lowPitch) * 0.5 - pitch) / range * STREAM_SPREAD * far);
}

/// How a note stands at this moment.
struct Struck {
    float far;          // 1 for the melody's track; tracks behind it are smaller and slower, and still cross the playhead on time
    float y, height;
    float age, since;   // seconds since it was struck and since it was let go, below 0 before
    float lit;
    float bend;         // how far a plucked line stands out at the playhead
};
inline Struck streamStruck(Note n, constant Frame &f, constant float *planes) {
    Struck s;
    s.far = 1 - 0.30 * STREAM_DEPTH * planes[n.track & 255];
    s.age = f.time - n.start; s.since = f.time - n.end;
    float row = f.size.y * STREAM_SPREAD / max(24.0, f.highPitch - f.lowPitch + 1);
    s.height = max(max(f.scale, 1.8), min(streamUnit(f) * 0.0088, row * 0.8) * STREAM_WEIGHT * s.far);
    s.y = streamY(n.pitch, s.far, f);
    float rise = max(s.since, 0.0) * 5.5, back = (1 + rise) * exp(-rise);
    s.lit = s.age < 0 ? 0 : smoothstep(0.0, 0.03, s.age) * (s.since > 0 ? exp(-s.since * 6) : 1.0);
    s.bend = 0;
    float reach = streamUnit(f) * STREAM_AMOUNT * (0.45 + 0.75 * n.velocity) * s.far;
    if (s.age > 0 && STREAM_MOVE == 0) s.y += reach * 0.016 * (1 - exp(-s.age * 13) * cos(s.age * 17)) * back;
    if (s.age > 0 && STREAM_MOVE == 1) s.bend = reach * 0.020 * exp(-s.age * 2.4) * sin(s.age * 52) * (s.since > 0 ? exp(-s.since * 9) : 1.0);
    return s;
}
// A colour darker than the ground goes nearly all the way, or it would come out grey.
inline float3 streamLit(float3 color, constant Frame &f) {
    return f.isLight > 0 ? color * 0.82 : mix(color, f.ink.rgb, luma(color) < luma(f.ground.rgb) ? 0.92 : 0.66);
}

struct StreamLine { float4 position [[position]]; float2 local; float2 size [[flat]]; float4 color; float lit [[flat]], bend [[flat]], pluck [[flat]], seed [[flat]]; };
vertex StreamLine streamLineVertex(uint vid [[vertex_id]], uint iid [[instance_id]], const device Note *notes [[buffer(0)]],
                                   constant Frame &f [[buffer(1)]], constant int2 &wants [[buffer(5)]], constant float *planes [[buffer(6)]]) {
    Note n = notes[iid];
    Struck s = streamStruck(n, f, planes);
    float speed = streamSpeed(f) * s.far, head = streamHead(f);
    float x0 = head + (n.start - f.time) * speed, x1 = head + (shownEnd(n, f) - f.time) * speed;
    x1 = max(x0 + max(s.height, 2 * f.scale), x1 - 1.5 * f.scale);    // a repeated note stays apart from the last one
    float2 half_ = float2(x1 - x0, s.height) * 0.5, center = float2(x0 + half_.x, s.y);
    float2 q = quadCorner(vid) * (half_ + float2(1.5 * f.scale, 1.5 * f.scale + abs(s.bend) + s.height * 0.4));
    StreamLine o;
    bool front = (n.flags & Lead) || (f.trackCount > 1 && planes[n.track & 255] == 0);
    bool hidden = n.color.a <= 0 || (n.flags & Drum) || (s.lit > 0.004) != (wants.x > 0) || (wants.y < 2 && front != (wants.y > 0)) || x1 < 0 || x0 > f.size.x;
    o.position = hidden ? float4(2, 2, 0, 1) : toClip(center + q, f.size);
    o.local = q; o.size = half_;
    // Presence is that of the piano roll's waiting notes, which let the wall show through.
    float a = saturate(n.color.a * 1.6 + 0.12) * (1 - 0.40 * STREAM_DEPTH * planes[n.track & 255]) * (f.isLight > 0 ? mix(0.74, 1.0, s.lit) : 1.0);
    float at = (center.x + q.x) / f.size.x;
    a *= mix(1.0, smoothstep(-0.02, 0.16, at) * smoothstep(1.02, 0.84, at), STREAM_DEPTH * 0.8);
    o.color = float4(mix(n.color.rgb, streamLit(n.color.rgb, f), s.lit), mix(a, 1.0, s.lit * 0.8));
    o.lit = s.lit; o.bend = s.bend; o.pluck = clamp(head - center.x, -half_.x * 0.96, half_.x * 0.96);
    o.seed = hash11(n.start * 7.31 + n.pitch) * 900;
    return o;
}
fragment float4 streamLineFragment(StreamLine in [[stage_in]], constant Frame &f [[buffer(1)]]) {
    float2 p = in.local, size = in.size;
    // A plucked string leans out most where it is held, and not at all at its ends.
    float k = p.x < in.pluck ? (p.x + size.x) / (in.pluck + size.x) : (size.x - p.x) / (size.x - in.pluck);
    p.y -= in.bend * sin(saturate(k) * PI * 0.5);
    float along = saturate(p.x / (2 * size.x) + 0.5), a = 1;
    float d = sdRoundBox(p, size, size.y * STREAM_ROUND);
    if (STREAM_LINE == 3) {
        // Bristles run dry towards the end of the stroke and lift off one by one.
        float h = size.y, x = p.x + size.x, hair = p.y / h * 2.4 + in.seed, uneven = 0.22 * vnoise(float2(x / (h * 9) + in.seed, 3)) + 0.16 * vnoise(float2(x / (h * 1.7), in.seed));
        float start = min(h * 0.9, size.x * 0.16) * vnoise(float2(hair, 5)), stop = min(h * 7, size.x * 0.42) * vnoise(float2(hair * 1.6, 9));
        d = max(abs(p.y) - h * (1.12 - uneven), max(start - x, x - 2 * size.x + stop));
        float dry = vnoise(float2(x / (h * 16), hair * 1.5)) - 0.62 * smoothstep(0.25, 1.0, along);
        a = mix(0.28, 1.0, smoothstep(-0.12, 0.16, dry));
    }
    if (STREAM_LINE == 1) a = mix(1.0, 0.12, along * along * (3 - 2 * along));
    float shape = fill(d);
    if (STREAM_LINE == 2) { float w = max(1.1 * f.scale, size.y * 0.30); shape *= mix(1 - fill(d + w), 1.0, in.lit * 0.55); }
    a *= shape * in.color.a;
    return float4(in.color.rgb * a, a);
}

// MARK: What a struck note sends out

struct StreamRipple { float4 position [[position]]; float2 local; float4 color [[flat]]; float age [[flat]], radius [[flat]], seed [[flat]]; };
constant float RIPPLE_SECONDS = 0.7;
vertex StreamRipple streamRippleVertex(uint vid [[vertex_id]], uint iid [[instance_id]], const device Note *notes [[buffer(0)]],
                                       constant Frame &f [[buffer(1)]], constant float *planes [[buffer(6)]]) {
    Note n = notes[iid];
    float far = 1 - 0.30 * STREAM_DEPTH * planes[n.track & 255], age = f.time - n.start;
    float radius = streamUnit(f) * 0.050 * (0.35 + 0.85 * n.velocity) * far * sqrt(STREAM_SIZE);
    StreamRipple o;
    o.local = quadCorner(vid) * (radius * 1.25 + 3 * f.scale);
    bool hidden = n.color.a <= 0 || (n.flags & Drum) || age < 0 || age > RIPPLE_SECONDS;
    // It stays where the note was struck, while the note itself gives way.
    o.position = hidden ? float4(2, 2, 0, 1) : toClip(float2(streamHead(f), streamY(n.pitch, far, f)) + o.local, f.size);
    // The melody's rings lead.
    o.color = float4(n.color.rgb, (n.flags & Lead ? 1.0 : 0.55) * (1 - 0.40 * STREAM_DEPTH * planes[n.track & 255]));
    o.age = age; o.radius = radius; o.seed = hash11(n.start * 3.17 + n.pitch);
    return o;
}
fragment float4 streamRippleFragment(StreamRipple in [[stage_in]], constant Frame &f [[buffer(1)]]) {
    float left = saturate(1 - in.age / RIPPLE_SECONDS), open = 1 - exp(-in.age * 6), d = length(in.local);
    float3 color = mix(in.color.rgb, f.ink.rgb, 0.55);
    float a = 0;
    if (STREAM_RIPPLE == 0) a = fill(abs(d - in.radius * open) - mix(0.35, 0.95, left) * f.scale) * left * left * 0.85;
    if (STREAM_RIPPLE == 1) { float r = d / (in.radius * mix(0.5, 1.1, open)); a = exp(-r * r * 3.2) * left * left * left * 0.8; color = mix(in.color.rgb, streamLit(in.color.rgb, f), 0.35); }
    if (STREAM_RIPPLE == 2) {
        for (int i = 0; i < 10; i++) {
            float2 r = hash21(in.seed * 97 + float(i) * 1.7), dir = float2(cos((float(i) + r.x) * TAU / 10), sin((float(i) + r.x) * TAU / 10));
            float tip = in.radius * mix(0.65, 1.15, r.y) * open, tail = tip - in.radius * 0.30 * left * mix(0.5, 1.0, r.y);
            float t = clamp(dot(in.local, dir), tail, tip);
            a = max(a, fill(length(in.local - dir * t) - 0.75 * f.scale * mix(0.6, 1.3, left)));
        }
        a *= left * left * smoothstep(0.0, 0.05, in.age);
        color = streamLit(in.color.rgb, f);
    }
    a *= in.color.a;
    return float4(color * a, a);
}

// MARK: Markers

struct StreamMarker { float4 position [[position]]; float2 local; float4 color [[flat]]; float radius [[flat]]; };
vertex StreamMarker streamMarkerVertex(uint vid [[vertex_id]], uint iid [[instance_id]], const device Note *notes [[buffer(0)]],
                                       constant Frame &f [[buffer(1)]], constant float *planes [[buffer(6)]]) {
    Note n = notes[iid];
    Struck s = streamStruck(n, f, planes);
    float pop = s.age < 0 ? 0 : 1 - exp(-s.age * 17) * cos(s.age * 20);
    float radius = streamUnit(f) * 0.0185 * STREAM_SIZE * (0.55 + 0.6 * n.velocity) * s.far * pop * mix(0.80, 1.0, exp(-s.age * 2.2));
    if (s.since > 0) { float k = saturate(1 - s.since / 0.30); radius *= k * k * (3 - 2 * k); }
    StreamMarker o;
    o.local = quadCorner(vid) * (radius * 1.2 + 2 * f.scale);
    bool hidden = n.color.a <= 0 || (n.flags & Drum) || radius < 0.3 * f.scale;
    o.position = hidden ? float4(2, 2, 0, 1) : toClip(float2(streamHead(f), s.y + s.bend) + o.local, f.size);
    o.color = float4(n.color.rgb * (f.isLight > 0 ? 0.9 : 1.18), 1 - 0.25 * STREAM_DEPTH * planes[n.track & 255]);
    o.radius = radius;
    return o;
}
inline float sdHeart(float2 p) {
    p.x = abs(p.x);
    if (p.x + p.y > 1) return length(p - float2(0.25, 0.75)) - 0.35355;
    float2 a = p - float2(0, 1), b = p - 0.5 * max(p.x + p.y, 0.0);
    return sqrt(min(dot(a, a), dot(b, b))) * sign(p.x - p.y);
}
fragment float4 streamMarkerFragment(StreamMarker in [[stage_in]], constant Frame &f [[buffer(1)]]) {
    float2 p = in.local; float r = in.radius, d;
    if (STREAM_MARKER == 1) d = length(p) - r * 0.82;
    else if (STREAM_MARKER == 2) d = sdHeart(float2(p.x, -p.y) / (r * 1.75) + float2(0, 0.53)) * r * 1.75;
    else d = (abs(p.x) + abs(p.y) - r) * 0.70711;
    float a = fill(d) * in.color.a;
    return float4(in.color.rgb * a, a);
}

// MARK: Behind and before the notes

fragment float4 streamBackdrop(FullscreenOut in [[stage_in]], constant Frame &f [[buffer(1)]], texture2d<float> backdrop [[texture(20)]]) {
    if (f.transparent > 0) return 0;
    return float4(groundAt(f, in.uv, mix(f.ground2.rgb, f.ground.rgb, smoothstep(0.0, 1.0, in.uv.y)), backdrop), 1);
}

struct StreamGuide { float4 position [[position]]; float strength [[flat]]; };
vertex StreamGuide streamGuideVertex(uint vid [[vertex_id]], uint iid [[instance_id]], const device BeatLine *beats [[buffer(0)]], constant Frame &f [[buffer(1)]]) {
    BeatLine b = beats[iid];
    bool isHead = b.bar > 1.5;
    float x = isHead ? streamHead(f) : streamHead(f) + (b.time - f.time) * streamSpeed(f), width = max(1.0, round(f.scale));
    float2 q = quadCorner(vid);
    StreamGuide o;
    o.position = b.bar < 0.5 ? float4(2, 2, 0, 1) : toClip(float2(round(x) + (q.x * 0.5 + 0.5) * width, f.size.y * (q.y * 0.5 + 0.5)), f.size);
    o.strength = isHead ? 0.45 * STREAM_GUIDE : 0.13 * STREAM_BARS;
    return o;
}
fragment float4 streamGuideFragment(StreamGuide in [[stage_in]], constant Frame &f [[buffer(1)]]) { return float4(f.ink.rgb, 1) * in.strength; }

vertex DotOut streamDotVertex(uint vid [[vertex_id]], constant Frame &f [[buffer(1)]], constant float2 &extent [[buffer(2)]], device float2 *spot [[buffer(9)]]) {
    float y = mix(streamY(f.dotFrom, 1, f), streamY(f.dotTo, 1, f), f.dotPhase);
    return placeDot(spot, vid, float2(streamHead(f), y - dotRadius(f) - dotLift(f) * f.size.y * 0.08), dotShape(f), f, extent);
}
