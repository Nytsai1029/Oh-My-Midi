fragment float4 labFragment(FullscreenOut in [[stage_in]], constant Frame &f [[buffer(1)]], const device Key *keys [[buffer(3)]]) {
    float2 p = (in.uv - 0.5) * float2(f.size.x / f.size.y, 1);
    return float4(max(paint(in.uv, p, f, keys), 0.0), f.transparent > 0 ? 0 : 1);
}
