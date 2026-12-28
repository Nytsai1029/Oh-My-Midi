kernel void bloomDown(texture2d<float, access::write> out [[texture(0)]], texture2d<float> in [[texture(1)]],
                      constant float4 &info [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    float2 uv = (float2(gid) + 0.5) / float2(out.get_width(), out.get_height());
    float2 t = 1 / float2(in.get_width(), in.get_height());
    #define S(x, y) in.sample(linearClamp, uv + float2(x, y) * t, level(0))
    float4 c = S(0, 0) * 0.125;
    c += (S(-2, -2) + S(2, -2) + S(-2, 2) + S(2, 2)) * 0.03125;
    c += (S(0, -2) + S(0, 2) + S(-2, 0) + S(2, 0)) * 0.0625;
    c += (S(-1, -1) + S(1, -1) + S(-1, 1) + S(1, 1)) * 0.125;
    #undef S
    if (info.x > 0) { // first level: keep highlights only, and cap fireflies
        float m = max(c.r, max(c.g, c.b));
        c.rgb *= smoothstep(info.y, info.y + 0.9, m) * min(1.0, 14.0 / max(m, 1e-3));
    }
    out.write(c, gid);
}
kernel void bloomUp(texture2d<float, access::write> out [[texture(0)]], texture2d<float> small [[texture(1)]], texture2d<float> same [[texture(2)]],
                    constant float4 &info [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    float2 uv = (float2(gid) + 0.5) / float2(out.get_width(), out.get_height());
    float2 t = 1 / float2(small.get_width(), small.get_height());
    #define S(x, y) small.sample(linearClamp, uv + float2(x, y) * t, level(0))
    float4 c = S(0, 0) * 0.25 + (S(1, 0) + S(-1, 0) + S(0, 1) + S(0, -1)) * 0.125 + (S(1, 1) + S(-1, 1) + S(1, -1) + S(-1, -1)) * 0.0625;
    #undef S
    out.write(c * info.x + same.read(gid) * info.y, gid);
}

struct FinalInfo { float mode, iris; float2 from; };  // iris: 0...1 radius of a scene opening from a point

inline float3 shoulder(float3 c, float limit) {
    float m = max(c.r, max(c.g, c.b));
    float knee = 0.8 * min(limit, 1.0) + 0.2 * max(0.0, limit - 1.0);
    if (m > knee) {
        float room = limit - knee;
        float mapped = knee + room * (1 - exp(-(m - knee) / room));
        float over = saturate((m - limit) / (limit * 7.0));
        c = mix(c * (mapped / m), float3(mapped), over * 0.85);
    }
    return c;
}
inline float3 p3ToSRGB(float3 c) {
    return float3(dot(c, float3(1.2249, -0.2249, 0.0)), dot(c, float3(-0.0420, 1.0420, 0.0)), dot(c, float3(-0.0197, -0.0786, 1.0983)));
}
inline float3 encodeSRGB(float3 c) {
    c = saturate(c);
    return select(1.055 * pow(c, 1 / 2.4) - 0.055, c * 12.92, c < 0.0031308);
}

// mode 0: extended linear P3 for the screen. mode 1: encoded sRGB for files.
fragment float4 finalFragment(FullscreenOut in [[stage_in]], constant Frame &f [[buffer(0)]], constant FinalInfo &info [[buffer(1)]],
                              texture2d<float> scene [[texture(0)]], texture2d<float> bloom [[texture(1)]], texture2d<float> words [[texture(2)]],
                              texture2d<float> previous [[texture(3)]], texture2d<float> veil [[texture(4)]]) {
    float2 uv = in.uv, c = uv - 0.5;
    float aspect = f.size.x / f.size.y;
    float r2 = dot(c * float2(min(aspect, 1.4), 1), c * float2(min(aspect, 1.4), 1));

    float4 base = scene.sample(linearClamp, uv, level(0));
    float fringe = f.s[Fringe] * 0.012 * (1 + f.sig[Attack] * 0.6);
    if (fringe > 0.0001) {
        float2 off = c * r2 * fringe * 6;
        base.r = scene.sample(linearClamp, uv + off, level(0)).r;
        base.b = scene.sample(linearClamp, uv - off, level(0)).b;
    }
    float3 halo = bloom.sample(linearClamp, uv, level(0)).rgb * f.s[Bloom];
    if (info.iris < 1) {
        float2 reach = max(info.from, 1 - info.from) * f.size;
        float inside = fill(length((uv - info.from) * f.size) - length(reach) * info.iris);
        base = mix(previous.sample(linearClamp, uv, level(0)), base, inside);
        halo *= inside;
    }
    if (f.titleShade > 0) {
        // Notes come out from under the title instead of running through it.
        float k = smoothstep(f.titleBar + 14, f.titleBar - 20, uv.y * f.size.y / f.scale) * f.titleShade;
        base.rgb = mix(base.rgb, f.ground2.rgb * (0.5 + f.s[Ambient]), k);
    }
    // Whatever is behind letters recedes into the ground, so text stays readable over notes.
    float3 color = mix(base.rgb + halo, f.ground.rgb, veil.sample(linearClamp, uv, level(0)).r);

    color *= exp2(f.s[Exposure]);
    color *= float3(1 + 0.22 * f.s[Temperature], 1, 1 - 0.32 * f.s[Temperature]);
    float l = luma(color);
    color = max(0.0, mix(float3(l), color, 1 + f.s[Saturation]));
    if (f.s[Contrast] != 0) color = 0.18 * pow(max(color, 1e-5) / 0.18, float3(1 + f.s[Contrast] * 0.45));
    color *= 1 - f.s[Vignette] * smoothstep(0.08, 0.62, r2);

    color = mix(color, float3(0.055, 0.052, 0.050) + color * 0.80, f.s[Fade]);
    // At full strength these leave a 16:9 picture the shape of a cinema screen, 2.39:1.
    if (f.s[Cinema] > 0) color *= smoothstep(-0.75, 0.75, (min(uv.y, 1 - uv.y) - 0.128 * f.s[Cinema]) * f.size.y);

    float4 w = words.sample(linearClamp, uv, level(0));
    color = color * (1 - w.a) + w.rgb;
    float alpha = f.transparent > 0 ? saturate(max(max(base.a, w.a), max(color.r, max(color.g, color.b)))) : 1;

    float2 cell = floor(uv * f.size / max(1.0, f.scale * 0.75));
    float grain = hash12(cell + fract(f.wall * 7.13) * 511.0) + hash12(cell + 91.7 + fract(f.wall * 5.37) * 377.0) - 1;
    color += grain * f.s[Grain] * 0.13 * sqrt(max(luma(color), 0.0) + 0.0004) * alpha;

    color = shoulder(max(color, 0.0), max(1.0, f.headroom));
    if (info.mode < 0.5) return float4(color, alpha);
    color = encodeSRGB(p3ToSRGB(color));
    color += (hash12(uv * f.size + 3.1) - 0.5) / 255.0;
    return float4(saturate(color) * (f.transparent > 0 ? alpha : 1.0), alpha);
}

struct WordInfo { float4 rect; float4 color; float opacity; float blur; float reach; float pad; };
struct WordOut { float4 position [[position]]; float2 uv; float4 color; float level; };
vertex WordOut wordVertex(uint id [[vertex_id]], constant WordInfo &w [[buffer(0)]], constant Frame &f [[buffer(1)]]) {
    float2 q = float2(id & 1, id >> 1);
    return { toClip(w.rect.xy + q * w.rect.zw, f.size), q, w.color * w.opacity, w.blur * w.reach };
}
// A cubic B-spline over one of the smaller versions of the text, which hides the squares it is made of.
static float softened(texture2d<float> text, float2 uv, uint lod) {
    float2 size = float2(text.get_width(lod), text.get_height(lod)), x = uv * size - 0.5, f = fract(x), i = x - f;
    float2 a = (1 - f) * (1 - f) * (1 - f) / 6, b = (4 + f * f * (3 * f - 6)) / 6, d = f * f * f / 6, c = 1 - a - b - d;
    float2 low = (i - 0.5 + b / (a + b)) / size, high = (i + 1.5 + d / (c + d)) / size;
    float2 near = a + b, far = c + d;
    auto at = [&](float u, float v) { return text.sample(linearZero, float2(u, v), level(lod)).r; };
    return near.y * (near.x * at(low.x, low.y) + far.x * at(high.x, low.y)) + far.y * (near.x * at(low.x, high.y) + far.x * at(high.x, high.y));
}
fragment float4 wordFragment(WordOut in [[stage_in]], texture2d<float> text [[texture(0)]]) {
    float sharp = text.sample(linearZero, in.uv, level(in.level)).r;
    if (in.level <= 0) return in.color * sharp;
    uint most = text.get_num_mip_levels() - 1, lod = min(uint(in.level), most);
    float soft = mix(softened(text, in.uv, lod), softened(text, in.uv, min(lod + 1, most)), fract(in.level));
    return in.color * mix(sharp, soft, saturate(in.level));
}
