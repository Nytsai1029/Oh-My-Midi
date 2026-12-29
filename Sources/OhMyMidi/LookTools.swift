import AppKit
import OMMCore
import OMMRender

extension Palette {
    /// Ground, ink and accent taken from a picture: its commonest quiet colour, a readable contrast, and its boldest hue.
    static func from(image url: URL) -> Palette? {
        guard let source = NSImage(contentsOf: url)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let size = 64
        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        guard let context = CGContext(data: &pixels, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .medium
        context.draw(source, in: CGRect(x: 0, y: 0, width: size, height: size))

        struct Bin { var l: Float = 0, a: Float = 0, b: Float = 0, count: Float = 0 }
        var bins: [Int: Bin] = [:]
        for index in stride(from: 0, to: pixels.count, by: 4) where pixels[index + 3] > 200 {
            let color = LCH(LinearColor(srgb: SIMD3(Float(pixels[index]), Float(pixels[index + 1]), Float(pixels[index + 2])) / 255))
            let hue = color.c < 0.035 ? 99 : Int(color.h * 16)
            let key = Int(color.l * 8) * 100 + hue
            bins[key, default: Bin()].l += color.l
            bins[key]!.a += color.c * cos(color.h * 2 * .pi)
            bins[key]!.b += color.c * sin(color.h * 2 * .pi)
            bins[key]!.count += 1
        }
        let colors = bins.values.map { bin -> (LCH, Float) in
            let a = bin.a / bin.count, b = bin.b / bin.count
            let turn = atan2(b, a) / (2 * .pi)
            return (LCH(l: bin.l / bin.count, c: (a * a + b * b).squareRoot(), h: turn < 0 ? turn + 1 : turn), bin.count)
        }.sorted { $0.1 > $1.1 }
        guard let common = colors.first?.0 else { return nil }

        // Mid greys make a poor ground, so push it to one side and keep only a hint of its colour.
        let isLight = common.l > 0.55
        let ground = LCH(l: isLight ? max(0.88, common.l) : min(0.30, common.l), c: min(common.c, isLight ? 0.03 : 0.06), h: common.h)
        let ink = LCH(l: isLight ? 0.27 : 0.92, c: 0.015, h: common.h)
        let vivid = colors.filter { $0.0.c > 0.05 }.max { $0.0.c * pow($0.1, 0.25) < $1.0.c * pow($1.1, 0.25) }?.0 ?? ink
        var accent = LCH(l: isLight ? min(0.62, max(0.45, vivid.l)) : min(0.85, max(0.70, vivid.l)), c: max(vivid.c, 0.02), h: vivid.h)
        // Pictures are often soft; deepen or lift the accent until it reads.
        while contrast(accent.color.hex, ground.color.hex) < 3.2, accent.l > 0.25, accent.l < 0.95 { accent.l += isLight ? -0.02 : 0.02 }
        let others = colors.filter { $0.0.c > 0.03 }.prefix(5).map { LCH(l: isLight ? min(0.7, $0.0.l) : max(0.6, $0.0.l), c: $0.0.c, h: $0.0.h).color.hex }
        var second = ground
        second.l -= 0.02
        return Palette(url.deletingPathExtension().lastPathComponent, ground: ground.color.hex, ground2: second.color.hex, ink: ink.color.hex,
                       accent: accent.color.hex, colors: [accent.color.hex] + others)
    }

    /// A new palette that still obeys the rules: one accent, neutral ink, readable contrast.
    static func random(dark: Bool = false) -> Palette {
        for _ in 0..<60 {
            let hue = Float.random(in: 0..<1), light = !dark && Bool.random()
            let tinted = Float.random(in: 0...1) < 0.35
            let ground = light ? LCH(l: .random(in: 0.86...0.95), c: tinted ? 0.035 : 0.012, h: hue)
                : LCH(l: .random(in: 0.20...0.34), c: tinted ? 0.045 : 0.010, h: hue)
            var second = ground
            second.l -= 0.025
            let accentHue = (hue + [0, 0.42, 0.5, 0.58, 0.33].randomElement()! + .random(in: -0.04...0.04)).truncatingRemainder(dividingBy: 1)
            let accent = LCH(l: light ? .random(in: 0.46...0.62) : .random(in: 0.74...0.86), c: .random(in: 0.12...0.2), h: accentHue)
            let ink = LCH(l: light ? 0.27 : 0.92, c: 0.015, h: hue)
            let others = (0..<4).map { LCH(l: accent.l + Float($0 % 2) * 0.08, c: 0.07, h: accentHue + Float($0 + 1) * 0.17).color.hex }
            let palette = Palette("Found", ground: ground.color.hex, ground2: second.color.hex, ink: ink.color.hex, accent: accent.color.hex,
                                  colors: [accent.color.hex] + others)
            if contrast(palette.ink, palette.ground) >= 4.5, contrast(palette.accent, palette.ground) >= 3 { return palette }
        }
        return LookLibrary.palettes[0]
    }
}

extension Look {
    static func surprise(mode: Mode) -> Look {
        let scenes: [SceneKind] = mode == .roll ? SceneKind.rolls : SceneKind.stage.filter { $0 != .lab }
        let scene = scenes.randomElement()!
        // Dark notes would be lost over the real piano, and rolls live on the colours of their tracks.
        var look = Look("Found", scene, .random(dark: scene.isReal), scene.isRoll && Float.random(in: 0...1) < 0.65 ? .track : .lead)
        for spec in Schema.scene(scene) {
            if spec.isChoice {
                if Float.random(in: 0...1) < 0.3, spec.key != "range" { look.set(spec, Float(Int.random(in: 0..<spec.options.count))) }
            } else {
                // Stay near the tuned default; extremes are for people, not dice.
                let span = (spec.range.upperBound - spec.range.lowerBound) * 0.16
                look.set(spec, spec.standard + .random(in: -span...span))
            }
        }
        let moving = Schema.scene(scene).filter { !$0.isChoice && !["seconds", "bars", "turn", "speed", "keyboard", "range"].contains($0.key) }
        if let target = moving.randomElement() {
            look.patches = [Patch(signal: [.loudness, .bass, .tension, .density].randomElement()!, target: look.storageKey(target), amount: .random(in: 0.15...0.35))]
        }
        return look
    }
}
