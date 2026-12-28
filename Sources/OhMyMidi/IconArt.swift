import AppKit
import OMMRender

/// The app icon: a close crop of the keyboard, with the dot landing on D.
enum IconArt {
    static func draw(size: Int) -> CGImage {
        let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let unit = CGFloat(size) / 1024
        context.scaleBy(x: unit, y: unit)
        let palette = LookLibrary.palettes[0]
        func color(_ hex: String, _ alpha: CGFloat = 1) -> CGColor {
            let c = LinearColor(hex: hex).srgb
            return CGColor(srgbRed: CGFloat(c.x), green: CGFloat(c.y), blue: CGFloat(c.z), alpha: alpha)
        }
        let plate = CGRect(x: 100, y: 100, width: 824, height: 824)
        let shape = CGPath(roundedRect: plate, cornerWidth: 186, cornerHeight: 186, transform: nil)

        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -10 * unit), blur: 24 * unit, color: CGColor(gray: 0, alpha: 0.26))
        context.addPath(shape)
        context.setFillColor(color(palette.ground))
        context.fillPath()
        context.restoreGState()
        context.addPath(shape)
        context.clip()

        // White-key seams under the two black keys, so the crop reads as C, D, E.
        context.setFillColor(color(palette.ink, 0.16))
        for x in [356.0, 668.0] { context.fill(CGRect(x: x - 3, y: 100, width: 6, height: 824)) }
        context.setFillColor(color(palette.ink))
        for x in [356.0, 668.0] {
            context.addPath(CGPath(roundedRect: CGRect(x: x - 92, y: 470, width: 184, height: 600), cornerWidth: 26, cornerHeight: 26, transform: nil))
        }
        context.fillPath()
        context.setFillColor(color(palette.accent))
        context.fillEllipse(in: CGRect(x: 512 - 92, y: 208, width: 184, height: 184))
        return context.makeImage()!
    }

    static func writeIconset(to folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for points in [16, 32, 128, 256, 512] {
            try StillRenderer.writePNG(draw(size: points), to: folder.appending(path: "icon_\(points)x\(points).png"))
            try StillRenderer.writePNG(draw(size: points * 2), to: folder.appending(path: "icon_\(points)x\(points)@2x.png"))
        }
    }
}
