import Foundation
import simd

/// Colour in linear Display P3, the renderer's working space.
public struct LinearColor: Hashable, Sendable {
    public var rgb: SIMD3<Float>
    public init(_ rgb: SIMD3<Float>) { self.rgb = rgb }

    public init(hex: String) {
        let digits = hex.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        let value = UInt32(digits, radix: 16) ?? 0
        self.init(srgb: SIMD3(Float(value >> 16 & 255), Float(value >> 8 & 255), Float(value & 255)) / 255)
    }

    public init(srgb: SIMD3<Float>) {
        let c = SIMD3<Float>(Self.decode(srgb.x), Self.decode(srgb.y), Self.decode(srgb.z))
        rgb = SIMD3(simd_dot(c, SIMD3(0.8225, 0.1774, 0)), simd_dot(c, SIMD3(0.0332, 0.9669, 0)), simd_dot(c, SIMD3(0.0171, 0.0724, 0.9108)))
    }

    /// Encoded sRGB, clipped to gamut.
    public var srgb: SIMD3<Float> {
        let c = SIMD3(simd_dot(rgb, SIMD3(1.2249, -0.2249, 0)), simd_dot(rgb, SIMD3(-0.0420, 1.0420, 0)), simd_dot(rgb, SIMD3(-0.0197, -0.0786, 1.0983)))
        return SIMD3(Self.encode(c.x), Self.encode(c.y), Self.encode(c.z))
    }

    public var hex: String {
        let c = srgb * 255
        return String(format: "%02X%02X%02X", Int(c.x.rounded()), Int(c.y.rounded()), Int(c.z.rounded()))
    }

    public var luminance: Float { simd_dot(rgb, SIMD3(0.2290, 0.6917, 0.0793)) }

    static func decode(_ v: Float) -> Float { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
    static func encode(_ v: Float) -> Float {
        let v = min(1, max(0, v))
        return v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055
    }
}

/// OKLCH: lightness, chroma and hue (in turns), perceptually even enough to generate palettes from.
public struct LCH: Hashable, Sendable {
    public var l: Float, c: Float, h: Float
    public init(l: Float, c: Float, h: Float) { self.l = l; self.c = c; self.h = h }

    public init(_ color: LinearColor) {
        let s = color.srgb
        let r = LinearColor.decode(s.x), g = LinearColor.decode(s.y), b = LinearColor.decode(s.z)
        let lms = SIMD3<Float>(cbrt(0.4122 * r + 0.5363 * g + 0.0514 * b), cbrt(0.2119 * r + 0.6807 * g + 0.1074 * b), cbrt(0.0883 * r + 0.2817 * g + 0.6300 * b))
        l = 0.2105 * lms.x + 0.7936 * lms.y - 0.0041 * lms.z
        let a = 1.9780 * lms.x - 2.4286 * lms.y + 0.4506 * lms.z
        let bb = 0.0259 * lms.x + 0.7828 * lms.y - 0.8087 * lms.z
        c = (a * a + bb * bb).squareRoot()
        let turn = atan2(bb, a) / (2 * .pi)
        h = turn < 0 ? turn + 1 : turn
    }

    /// Reduces chroma until the colour fits sRGB.
    public var color: LinearColor {
        var chroma = c
        for _ in 0..<24 {
            let rgb = linear(chroma)
            if rgb.min() >= -0.002, rgb.max() <= 1.002 { break }
            chroma *= 0.92
        }
        let rgb = simd_clamp(linear(chroma), SIMD3(repeating: 0), SIMD3(repeating: 1))
        return LinearColor(srgb: SIMD3(LinearColor.encode(rgb.x), LinearColor.encode(rgb.y), LinearColor.encode(rgb.z)))
    }

    private func linear(_ chroma: Float) -> SIMD3<Float> {
        let a = chroma * cos(h * 2 * .pi), b = chroma * sin(h * 2 * .pi)
        let x = l + 0.3963 * a + 0.2158 * b, y = l - 0.1056 * a - 0.0639 * b, z = l - 0.0895 * a - 1.2915 * b
        let c = SIMD3(x * x * x, y * y * y, z * z * z)
        return SIMD3(4.0767 * c.x - 3.3077 * c.y + 0.2310 * c.z, -1.2684 * c.x + 2.6098 * c.y - 0.3413 * c.z, -0.0042 * c.x - 0.7034 * c.y + 1.7076 * c.z)
    }
}
