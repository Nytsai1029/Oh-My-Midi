import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import simd

// Renders the concert grand. Usage: GrandBake still --view overhead --size 1500x1000 --samples 64 --out picture.png [--region x,y,w,h] [--mix 1,1,1]

func option(_ name: String) -> String? {
    let a = CommandLine.arguments
    guard let i = a.firstIndex(of: "--" + name), i + 1 < a.count else { return nil }
    return a[i + 1]
}
func numbers(_ text: String, _ separator: Character) -> [Double] { text.split(separator: separator).compactMap { Double($0) } }

/// A camera's response: a soft toe, a long shoulder, and highlights that lose colour as they clip.
func develop(_ c: V3) -> V3 {
    let m = max(c.x, max(c.y, c.z), 1e-6)
    func curve(_ x: Float) -> Float { (x * (2.51 * x + 0.03)) / (x * (2.43 * x + 0.59) + 0.14) }
    let each = V3(curve(c.x), curve(c.y), curve(c.z)), whole = c * (curve(m) / m)
    return simd_clamp(each * 0.65 + whole * 0.35, V3(repeating: 0), V3(repeating: 1))
}

func writePNG(_ plane: Plane, exposure: Float, to path: String) {
    var bytes = [UInt8](repeating: 255, count: plane.width * plane.height * 4)
    for k in 0..<(plane.width * plane.height) {
        let c = develop(V3(plane.values[k * 3], plane.values[k * 3 + 1], plane.values[k * 3 + 2]) * exposure)
        for i in 0..<3 { bytes[k * 4 + i] = UInt8(min(255, max(0, (c[i] <= 0.0031308 ? c[i] * 12.92 : 1.055 * pow(c[i], 1 / 2.4) - 0.055) * 255 + 0.5))) }
    }
    let image = CGImage(width: plane.width, height: plane.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: plane.width * 4,
                        space: CGColorSpace(name: CGColorSpace.displayP3)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                        provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    let destination = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, image, nil)
    CGImageDestinationFinalize(destination)
}

let clock = ContinuousClock()
func timed<T>(_ label: String, _ work: () throws -> T) rethrows -> T {
    let start = clock.now
    let result = try work()
    print(label, (clock.now - start).formatted(.units(allowed: [.seconds], fractionalPart: .show(length: 2))))
    return result
}

switch CommandLine.arguments.dropFirst().first {
case "still":
    let view = View.all.first { $0.name == option("view") } ?? .overhead
    let size = numbers(option("size") ?? "1500x1000", "x").map { Int($0) }
    let region = option("region").map { numbers($0, ",").map { Int($0) } }.map { (x: $0[0], y: $0[1], width: $0[2], height: $0[3]) }
    let tracer = try timed("shader") { try Tracer() }
    let pressed = Set((option("press") ?? "").split(separator: ",").compactMap { Int($0) })
    let still = timed("model") { Grand.still() }, moving = Grand.moving(Pose(pressed: pressed, pedal: CommandLine.arguments.contains("--pedal"), hasStrings: !CommandLine.arguments.contains("--bare")))
    print("triangles", still.indices.count / 3, moving.indices.count / 3)
    timed("tree") { tracer.load([still, moving]) }
    let planes = timed("light") { tracer.render(view, width: size[0], height: size[1], region: region, samples: Int(option("samples") ?? "64")!) }
    let weights = numbers(option("mix") ?? "1,1,1", ",").map { Float($0) }
    var sum = planes[0]
    for k in sum.values.indices { sum.values[k] = planes[0].values[k] * weights[0] + planes[1].values[k] * weights[1] + planes[2].values[k] * weights[2] }
    writePNG(sum, exposure: Float(option("exposure") ?? "1")!, to: option("out") ?? "grand.png")
case "bake":
    let size = numbers(option("size") ?? "3840x2560", "x").map { Int($0) }
    let out = URL(fileURLWithPath: option("out") ?? "Sources/OMMRender/Grand")
    for view in View.all where option("view") == nil || option("view") == view.name {
        try timed(view.name) {
            try Bake(view: view, width: size[0], height: size[1], samples: Int(option("samples") ?? "768")!, folder: out.appending(path: view.name),
                     denoiser: option("denoiser").map { URL(fileURLWithPath: $0) }).run()
        }
    }
default:
    print("GrandBake bake [--view overhead|keys] [--size WxH] [--samples N] [--denoiser PATH] [--out DIR]")
    print("GrandBake still --view overhead|keys --size WxH --samples N --out FILE")
}
