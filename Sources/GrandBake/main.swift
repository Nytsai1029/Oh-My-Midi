import CoreGraphics
import Foundation
import ImageIO
import OMMGrand
import UniformTypeIdentifiers
import simd

// Renders the concert grand. Run without arguments for help.

func option(_ name: String) -> String? {
    let a = CommandLine.arguments
    guard let i = a.firstIndex(of: "--" + name), i + 1 < a.count else { return nil }
    return a[i + 1]
}
func numbers(_ text: String, _ separator: Character) -> [Double] { text.split(separator: separator).compactMap { Double($0) } }

/// The same curve as `grandDevelop` in Grand.metal.
func develop(_ c: SIMD3<Float>) -> SIMD3<Float> {
    let m = max(c.x, max(c.y, c.z), 1e-6)
    func curve(_ x: Float) -> Float { (x * (2.51 * x + 0.03)) / (x * (2.43 * x + 0.59) + 0.14) }
    let each = SIMD3(curve(c.x), curve(c.y), curve(c.z)), whole = c * (curve(m) / m)
    return simd_clamp(each * 0.65 + whole * 0.35, SIMD3(repeating: 0), SIMD3(repeating: 1))
}

func writePNG(_ plane: Plane, exposure: Float, to path: String) {
    var bytes = [UInt8](repeating: 255, count: plane.width * plane.height * 4)
    for k in 0..<(plane.width * plane.height) {
        let c = display(SIMD3(plane.values[k * 3], plane.values[k * 3 + 1], plane.values[k * 3 + 2]) * exposure)
        for i in 0..<3 { bytes[k * 4 + i] = UInt8(c[i] * 255 + 0.5) }
    }
    write(bytes, plane.width, plane.height, .noneSkipLast, .png, to: path)
}
/// Developed and encoded for a display, from 0 to 1.
func display(_ light: SIMD3<Float>) -> SIMD3<Float> {
    let c = develop(light)
    func encoded(_ x: Float) -> Float { x <= 0.0031308 ? x * 12.92 : 1.055 * pow(x, 1 / 2.4) - 0.055 }
    return SIMD3(encoded(c.x), encoded(c.y), encoded(c.z))
}
func write(_ bytes: [UInt8], _ width: Int, _ height: Int, _ alpha: CGImageAlphaInfo, _ type: UTType, to path: String) {
    let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                        space: CGColorSpace(name: CGColorSpace.displayP3)!, bitmapInfo: CGBitmapInfo(rawValue: alpha.rawValue),
                        provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    let destination = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, type.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
    CGImageDestinationFinalize(destination)
}

let clock = ContinuousClock()
func timed<T>(_ label: String, _ work: () throws -> T) rethrows -> T {
    let start = clock.now
    let result = try work()
    print(label, (clock.now - start).formatted(.units(allowed: [.seconds], fractionalPart: .show(length: 2))))
    return result
}

let assets = URL(fileURLWithPath: option("assets") ?? "Sources/OMMRender/Grand")
let studio = Studio(shader: assets.appending(path: "Trace.metal"), denoiser: option("denoiser").map { URL(fileURLWithPath: $0) })
studio.hasLid = option("lid") == "1"
if option("denoiser") != nil, !studio.hasDenoiser { print("The denoiser could not be loaded; pictures will keep some grain.") }
let views: [(name: String, view: View)] = [("overhead", .overhead), ("keys", .keyboard)]

switch CommandLine.arguments.dropFirst().first {
case "still":
    let size = numbers(option("size") ?? "1500x1000", "x").map { Int($0) }
    var view = views.first { $0.name == option("view") }?.view ?? .overhead
    if let around = option("around") { // turn,tilt,distance,x,y,z
        let v = numbers(around, ",").map { Float($0) }
        view = .around(SIMD3(v[3], v[4], v[5]), turn: v[0], tilt: v[1], distance: v[2], aspect: Float(size[0]) / Float(size[1]))
    }
    let region = option("region").map { numbers($0, ",").map { Int($0) } }.map { (x: $0[0], y: $0[1], width: $0[2], height: $0[3]) }
    let pressed = Set((option("press") ?? "").split(separator: ",").compactMap { Int($0) }), mix = numbers(option("mix") ?? "1,1,1", ",").map { Float($0) }
    let picture = try timed("still") {
        try studio.proof(view, width: size[0], height: size[1], region: region, samples: Int(option("samples") ?? "64")!, pressed: pressed, mix: SIMD3(mix[0], mix[1], mix[2]))
    }
    writePNG(picture, exposure: Float(option("exposure") ?? "0.66")!, to: option("out") ?? "grand.png")
case "bake":
    let size = numbers(option("size") ?? "3840x2560", "x").map { Int($0) }, samples = Int(option("samples") ?? "384")!
    for (name, view) in views where option("view") == nil || option("view") == name {
        let folder = (option("out").map { URL(fileURLWithPath: $0) } ?? assets).appending(path: name)
        try timed(name) {
            if samples == 0 { try studio.maps(view, width: size[0], height: size[1]).writeMaps(to: folder) }
            else { try studio.develop(view, width: size[0], height: size[1], samples: samples)?.write(to: folder) }
        }
    }
case "pedals":
    // One under the other, from up to down, with the floor left out.
    let size = numbers(option("size") ?? "960x528", "x").map { Int($0) }, samples = Int(option("samples") ?? "256")!, steps = Pedals.steps
    var bytes = [UInt8](repeating: 0, count: size[0] * size[1] * steps * 4)
    for step in 0..<steps {
        let (picture, cover) = try studio.pedals(down: Float(step) / Float(steps - 1), width: size[0], height: size[1], samples: samples)
        for k in 0..<(size[0] * size[1]) {
            let c = display(SIMD3(picture.values[k * 3], picture.values[k * 3 + 1], picture.values[k * 3 + 2]) * Float(option("exposure") ?? "0.75")!), at = (step * size[0] * size[1] + k) * 4
            for i in 0..<3 { bytes[at + i] = UInt8(c[i] * Float(cover[k]) + 0.5) }
            bytes[at + 3] = cover[k]
        }
    }
    write(bytes, size[0], size[1] * steps, .premultipliedLast, .heic, to: option("out") ?? assets.appending(path: "pedals.heic").path)
default:
    print("""
    GrandBake still [--view overhead|keys | --around TURN,TILT,DISTANCE,X,Y,Z] [--lid 1] [--size WxH] [--samples N] [--region X,Y,W,H] [--press NOTES] [--mix A,B,C] [--exposure E] [--out FILE]
    GrandBake bake [--view overhead|keys] [--size WxH] [--samples N] [--out DIR]     0 samples rewrites only the maps
    GrandBake pedals [--size WxH] [--samples N] [--exposure E] [--out FILE]     the three pedals at every depth, one under the other
    All take --denoiser DIR, a folder with the libraries of Open Image Denoise, and --assets DIR.
    """)
}
