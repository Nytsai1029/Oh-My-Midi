// How far each block of light texels is from the nearest one that holds matter, in light texels, along the farther axis.
// First along the rows, then across them. Rays use it to step over space that is known to be empty.
constant int CLEAR_BLOCK = 8, CLEAR_LEVEL = 3;
kernel void lumenRows(texture2d<float, access::write> out [[texture(0)]], texture2d<float> emission [[texture(1)]], uint2 gid [[thread_position_in_grid]]) {
    int width = int(out.get_width()), best = width;
    for (int x = 0; x < width; x++) if (emission.read(uint2(x, gid.y), CLEAR_LEVEL).a > 0) best = min(best, abs(x - int(gid.x)));
    out.write(float4(best), gid);
}
kernel void lumenClear(texture2d<float, access::write> out [[texture(0)]], texture2d<float> rows [[texture(1)]], uint2 gid [[thread_position_in_grid]]) {
    int height = int(out.get_height()), best = 1 << 12;
    for (int y = 0; y < height; y++) best = min(best, max(int(rows.read(uint2(gid.x, y)).r), abs(y - int(gid.y))));
    out.write(float4((best - 1) * CLEAR_BLOCK), gid);
}

// Radiance cascades: cascade n has 4^(n+1) directions on a probe grid spaced 2^(n+1) light texels apart.
struct CascadeInfo { int index, count; float base, reach, thickness; int tinted; };  // thickness: how much matter one texel stands for

kernel void lumenCascade(texture2d<float, access::write> out [[texture(0)]],
                         texture2d<float> upper [[texture(1)]],
                         texture2d<float> emission [[texture(2)]],
                         texture2d<float> tint [[texture(3)]],
                         texture2d<float> clear [[texture(4)]],
                         constant CascadeInfo &c [[buffer(0)]],
                         uint2 gid [[thread_position_in_grid]]) {
    int side = 2 << c.index;
    int2 lightSize = int2(emission.get_width(), emission.get_height());
    int2 probes = lightSize >> (c.index + 1);
    int2 tile = int2(gid) / probes;
    int2 probe = int2(gid) % probes;
    if (tile.x >= side || tile.y >= side) return;
    int direction = tile.y * side + tile.x;
    float angle = (float(direction) + 0.5) * TAU / float(side * side);
    float2 dir = float2(cos(angle), sin(angle));
    float2 origin = (float2(probe) + 0.5) * float(2 << c.index);

    float span = pow(4.0, float(c.index));
    float start = c.base * (span - 1) / 3.0;
    float length = c.base * span;
    constexpr int stepTable[5] = {2, 5, 7, 10, 12};
    int steps = stepTable[c.index];
    float ds = length / float(steps);
    float lod = max(0.0, log2(ds) - 0.6);

    // What a sample can touch around its centre, and what empty space lets through in one step.
    float touch = 1.5 * exp2(ceil(lod)), gap = exp(-c.reach * ds * c.thickness);
    int empty = 0;

    float3 radiance = 0, through = 1;
    float2 inv = 1 / float2(lightSize);
    for (int i = 0; i < steps; i++) {
        float2 p = origin + dir * (start + (float(i) + 0.5) * ds);
        if (any(p < 0) || any(p > float2(lightSize))) break;
        if (empty == 0) empty = int(max(0.0, (clear.read(uint2(p) / CLEAR_BLOCK).r - touch) / ds + 1));
        if (empty > 0) {
            empty--;
            through *= gap;
            if (through.r < 0.004) break;
            continue;
        }
        float4 e = emission.sample(linearClamp, p * inv, level(lod));
        float3 x = c.tinted ? tint.sample(linearClamp, p * inv, level(lod)).rgb : 0;
        float a = 1 - exp(-e.a * ds * c.thickness);
        if (e.a > 1e-4) radiance += through * (e.rgb / e.a) * a;
        through *= exp(-(e.a + x + c.reach) * ds * c.thickness);
        if (max(through.r, max(through.g, through.b)) < 0.004) break;
    }

    if (c.index + 1 < c.count) {
        int upSide = side * 2;
        float2 upProbes = float2(lightSize >> (c.index + 2));
        float2 q = clamp(origin / float(4 << c.index), 0.5, upProbes - 0.5);
        float2 invUp = 1 / float2(upper.get_width(), upper.get_height());
        float3 sum = 0;
        for (int k = 0; k < 4; k++) {
            int d = direction * 4 + k;
            float2 corner = float2(d % upSide, d / upSide) * upProbes;
            sum += upper.sample(linearClamp, (corner + q) * invUp, level(0)).rgb;
        }
        radiance += through * sum * 0.25;
    }
    out.write(float4(radiance, 1), gid);
}

// Tileable wall relief. Output: height gradient in rg, albedo variation in b.
inline float tileNoise(float2 p, float period, float seed) {
    float2 i = floor(p), f = fract(p);
    f = f * f * f * (f * (f * 6 - 15) + 10);
    #define H(o) hash12(fmod(i + o + period * 8, period) + seed)
    return mix(mix(H(float2(0, 0)), H(float2(1, 0)), f.x), mix(H(float2(0, 1)), H(float2(1, 1)), f.x), f.y);
    #undef H
}
inline float wallHeight(float2 uv, int kind) {
    float h = 0;
    if (kind == 1) { // plaster
        float amp = 0.5, freq = 6;
        for (int i = 0; i < 6; i++) { h += amp * tileNoise(uv * freq, freq, float(i) * 7.1); amp *= 0.52; freq *= 2; }
        float ridge = 1 - abs(tileNoise(uv * 9, 9, 91) * 2 - 1);
        h += ridge * ridge * 0.12;
    } else if (kind == 2) { // linen
        float2 w = uv * 240;
        float wobble = tileNoise(uv * 12, 12, 3) * 0.9;
        float warp = sin((w.x + wobble) * TAU) * 0.5 + 0.5, weft = sin((w.y + wobble) * TAU) * 0.5 + 0.5;
        float over = fmod(floor(w.x) + floor(w.y), 2.0);
        h = mix(warp, weft, over) * 0.020 * (0.6 + 0.8 * tileNoise(uv * float2(240, 6), 240, 5)) + tileNoise(uv * 5, 5, 8) * 0.12;
    } else if (kind == 3) { // brushed metal
        h = tileNoise(float2(uv.x * 4, uv.y * 420), 420, 2) * 0.05 + tileNoise(float2(uv.x * 9, uv.y * 200), 200, 6) * 0.05;
    } else if (kind == 4) { // cold-press paper
        float amp = 0.5, freq = 40;
        for (int i = 0; i < 4; i++) { h += amp * tileNoise(uv * freq, freq, float(i) * 3.7); amp *= 0.6; freq *= 2; }
        h = h * 0.22 + tileNoise(uv * 8, 8, 1) * 0.08;
    }
    return h;
}
kernel void bakeWall(texture2d<float, access::write> out [[texture(0)]], constant int &kind [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    float size = float(out.get_width());
    float2 uv = (float2(gid) + 0.5) / size;
    float e = 1 / size;
    float h = wallHeight(uv, kind);
    float2 slope = float2(wallHeight(uv + float2(e, 0), kind) - h, wallHeight(uv + float2(0, e), kind) - h) * size * 0.02;
    out.write(float4(saturate(slope * 0.5 + 0.5), saturate(0.5 + (h - 0.5) * 0.8 + (kind >= 2 ? 0.4 : 0.0)), 1), gid);
}
