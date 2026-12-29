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
                              texture2d<float> previous [[texture(3)]], texture2d<float> veil [[texture(4)]], texture2d<float> backdrop [[texture(20)]]) {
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
        base.rgb = mix(base.rgb, groundAt(f, uv, f.ground2.rgb, backdrop) * (0.5 + f.s[Ambient]), k);
    }
    // Whatever is behind letters recedes into the ground, so text stays readable over notes.
    float behind = veil.sample(linearClamp, uv, level(0)).r;
    float3 color = mix(base.rgb + halo, f.transparent > 0 ? float3(0) : f.ground.rgb, behind);
    // Without a background, colour and coverage go separate ways until the end, or soft edges would come out dark.
    // Light that falls on nothing covers as much as it shows on black, and less in light looks, where it is only a tint.
    // Its faintest reaches are left out: they would veil whatever the film is laid over, up to the edges.
    float alpha = 1;
    if (f.transparent > 0) {
        float cover = base.a * (1 - behind), most = saturate(max(color.r, max(color.g, color.b))), light = max(0.0, most - cover);
        color /= max(max(cover, most), 1e-5);
        // Films are laid over others in encoded colours, where a half covered pixel needs another share to look as it does here.
        float3 full = encodeSRGB(color), none = encodeSRGB(f.ground.rgb), part = encodeSRGB(mix(f.ground.rgb, color, cover)), span = abs(full - none);
        int k = span.r > span.g ? (span.r > span.b ? 0 : 2) : (span.g > span.b ? 1 : 2);
        if (span[k] > 0.02) cover = saturate((part[k] - none[k]) / (full[k] - none[k]));
        alpha = cover + (1 - cover) * (f.isLight > 0 ? light * 0.35 : encodeSRGB(float3(light)).r) * smoothstep(0.0, 0.07, light);
    }

    color *= exp2(f.s[Exposure]);
    color *= float3(1 + 0.22 * f.s[Temperature], 1, 1 - 0.32 * f.s[Temperature]);
    float l = luma(color);
    color = max(0.0, mix(float3(l), color, 1 + f.s[Saturation]));
    if (f.s[Contrast] != 0) color = 0.18 * pow(max(color, 1e-5) / 0.18, float3(1 + f.s[Contrast] * 0.45));
    color *= 1 - f.s[Vignette] * smoothstep(0.08, 0.62, r2);

    color = mix(color, float3(0.055, 0.052, 0.050) + color * 0.80, f.s[Fade]);
    // At full strength these leave a 16:9 picture the shape of a cinema screen, 2.39:1.
    if (f.s[Cinema] > 0) {
        float shown = smoothstep(-0.75, 0.75, (min(uv.y, 1 - uv.y) - 0.128 * f.s[Cinema]) * f.size.y);
        if (f.transparent > 0) alpha *= shown; else color *= shown;
    }

    float4 w = words.sample(linearClamp, uv, level(0));
    color = color * alpha * (1 - w.a) + w.rgb;
    alpha = w.a + alpha * (1 - w.a);
    color /= max(alpha, 1e-5);

    float2 cell = floor(uv * f.size / max(1.0, f.scale * 0.75));
    float grain = hash12(cell + fract(f.wall * 7.13) * 511.0) + hash12(cell + 91.7 + fract(f.wall * 5.37) * 377.0) - 1;
    color += grain * f.s[Grain] * 0.13 * sqrt(max(luma(color), 0.0) + 0.0004);

    color = shoulder(max(color, 0.0), max(1.0, f.headroom));
    if (info.mode < 0.5) return float4(color * alpha, alpha);
    color = encodeSRGB(p3ToSRGB(color));
    color += (hash12(uv * f.size + 3.1) - 0.5) / 255.0;
    return float4(saturate(color) * alpha, alpha);
}

struct WordInfo { float4 rect; float4 color; float opacity; float blur; float reach; float pad; };
struct WordOut { float4 position [[position]]; float2 uv; float4 color; float level; };
vertex WordOut wordVertex(uint id [[vertex_id]], constant WordInfo &w [[buffer(0)]], constant Frame &f [[buffer(1)]]) {
    float2 q = float2(id & 1, id >> 1);
    return { toClip(w.rect.xy + q * w.rect.zw, f.size), q, w.color * w.opacity, w.blur * w.reach };
}
fragment float4 wordFragment(WordOut in [[stage_in]], texture2d<float> text [[texture(0)]]) {
    float sharp = text.sample(linearZero, in.uv, level(in.level)).r;
    if (in.level <= 0) return in.color * sharp;
    uint most = text.get_num_mip_levels() - 1, lod = min(uint(in.level), most);
    float soft = mix(softened(text, linearZero, in.uv, lod).r, softened(text, linearZero, in.uv, min(lod + 1, most)).r, fract(in.level));
    return in.color * mix(sharp, soft, saturate(in.level));
}

// MARK: Pedals: soft, sostenuto and sustain, side by side

struct PedalInfo { float4 rect, color, depths; float opacity, isSymbol, isVeil, pad; };
struct PedalOut { float4 position [[position]]; float2 uv; };
vertex PedalOut pedalVertex(uint id [[vertex_id]], constant PedalInfo &p [[buffer(0)]], constant Frame &f [[buffer(1)]]) {
    float2 q = float2(id & 1, id >> 1);
    return { toClip(p.rect.xy + q * p.rect.zw, f.size), q };
}
fragment float4 pedalFragment(PedalOut in [[stage_in]], constant PedalInfo &p [[buffer(0)]], texture2d_array<float> photo [[texture(0)]]) {
    if (p.isSymbol <= 0) {
        // Every pedal takes its part from the slice of its own depth. The change from one to the next falls into the gap between them.
        float k = clamp((in.uv.x - 0.5) / 0.277 + 1, 0.0, 1.999);
        int left = int(k);
        float depth = saturate(mix(p.depths[left], p.depths[left + 1], smoothstep(0.42, 0.58, k - left))) * (photo.get_array_size() - 1);
        uint slice = uint(depth);
        float4 up = photo.sample(linearZero, in.uv, slice), down = photo.sample(linearZero, in.uv, min(slice + 1, photo.get_array_size() - 1));
        return mix(up, down, depth - slice) * p.opacity;
    }
    // Lengths are shares of the symbol's height.
    float2 q = (in.uv - 0.5) * p.rect.zw / p.rect.w;
    float px = p.rect.w, line = max(0.034, 1.4 / px);
    float rail = sdRoundBox(q - float2(0, -0.37), float2(0.70, line * 0.5), line * 0.5), nearest = rail, shown = fill(rail * px) * 0.6;
    for (int i = 0; i < 3; i++) {
        float down = saturate(p.depths[i]);
        float2 t = float2(q.x - (i - 1) * 0.46, q.y - 0.10 * down);
        // The outline of the real ones, from under the rail to a round toe.
        float d = t.y > 0.20 ? length(float2(t.x, t.y - 0.20)) - 0.14 : abs(t.x) - mix(0.062, 0.14, smoothstep(-0.27, 0.10, t.y));
        d = max(d, -0.37 - q.y);
        nearest = min(nearest, d);
        shown = max(shown, max(fill((abs(d + line * 0.5) - line * 0.5) * px) * mix(0.6, 1.0, down), fill(d * px) * down));
    }
    if (p.isVeil > 0) return float4(smoothstep(0.17, -0.02, nearest) * 0.75 * p.opacity);
    return p.color * shown * p.opacity;
}
