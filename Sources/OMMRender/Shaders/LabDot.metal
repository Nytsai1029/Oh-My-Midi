vertex DotOut labDotVertex(uint vid [[vertex_id]], constant Frame &f [[buffer(1)]], constant float2 &extent [[buffer(2)]], device float2 *spot [[buffer(9)]]) {
    float t = (mix(f.dotFrom, f.dotTo, f.dotPhase) - f.lowPitch) / max(1.0, f.highPitch - f.lowPitch);
    return placeDot(spot, vid, f.size * float2(0.1 + 0.8 * t, 0.88) - float2(0, dotLift(f) * f.size.y * 0.12), dotShape(f), f, extent);
}
