import Foundation
import simd

/// Where the camera stands and what it takes in.
public struct View: Hashable, Sendable {
    public var eye: SIMD3<Float>
    /// The picture's axes, and the direction of sight.
    public var right: SIMD3<Float>, up: SIMD3<Float>, forward: SIMD3<Float>
    /// Half the width and height of the picture at a distance of one metre.
    public var spread: SIMD2<Float>
    var lens: Float, focus: Float

    public var aspect: Float { spread.x / spread.y }

    /// Straight down on the whole instrument, keyboard on the left as the pianist faces right.
    public static let overhead = down(center: V2(0, 1.335), distance: 6.4, span: 3.26, level: 0.15, right: V2(0, 1), lens: 0.011, focusLift: 0)
    /// Straight down on the keyboard, with the pins, dampers and strings beyond.
    public static let keyboard = down(center: V2(0, 0.405), distance: 3.4, span: 1.60, level: 0, right: V2(1, 0), lens: 0.007, focusLift: -0.06)

    private static func down(center: V2, distance: Float, span: Float, level: Float, right: V2, lens: Float, focusLift: Float) -> View {
        let half = span / 2 / (distance - level)
        return View(eye: V3(center, distance), right: V3(right, 0), up: V3(-right.y, right.x, 0), forward: V3(0, 0, -1), spread: V2(half, half / 1.5),
                    lens: lens, focus: distance - Plan.stringZ - focusLift)
    }

    /// A camera on a sphere round a point. A turn of 0 looks from the player's side and 90 from the treble side; a tilt of 90 looks straight down.
    public static func around(_ aim: SIMD3<Float>, turn: Float, tilt: Float, distance: Float, aspect: Float) -> View {
        let a = turn * .pi / 180, b = tilt * .pi / 180
        let back = V3(sin(a) * cos(b), -cos(a) * cos(b), sin(b)), right = V3(cos(a), sin(a), 0)
        // Tall pictures keep more height, wide ones more width, about the same area.
        let half: Float = 0.33 / max(1, aspect / 1.5).squareRoot(), h = aspect >= 1 ? half : half / aspect.squareRoot()
        var eye = aim + back * distance
        eye.z = max(eye.z, -0.55)
        let forward = normalize(aim - eye)
        return View(eye: eye, right: right, up: normalize(cross(right, forward)), forward: forward, spread: V2(h * aspect, h), lens: 0.0016 * distance, focus: distance)
    }

    /// Where a point lands in the picture, 0...1 from the top left, and how far it is along the line of sight.
    public func project(_ p: SIMD3<Float>) -> (uv: SIMD2<Float>, depth: Float) {
        let d = p - eye, z = dot(d, forward)
        return (V2(0.5 + 0.5 * dot(d, right) / z / spread.x, 0.5 - 0.5 * dot(d, up) / z / spread.y), z)
    }

    func camera(width: Int, height: Int) -> Camera {
        var c = Camera()
        c.origin = SIMD4(eye, 0); c.forward = SIMD4(forward, 0)
        c.right = SIMD4(right * spread.x, 0); c.up = SIMD4(up * spread.y, 0)
        c.lens = lens; c.focus = focus
        c.width = UInt32(width); c.height = UInt32(height)
        return c
    }

    /// Pixels that may show a box, or nil when it is out of sight.
    func region(_ lo: V3, _ hi: V3, width: Int, height: Int) -> Tracer.Region? {
        var a = V2(repeating: .greatestFiniteMagnitude), b = -a
        for k in 0..<8 {
            let q = project(V3(k & 1 == 0 ? lo.x : hi.x, k & 2 == 0 ? lo.y : hi.y, k & 4 == 0 ? lo.z : hi.z))
            // A corner behind the camera has no place in the picture, so take everything.
            guard q.depth > 0.03 else { return (0, 0, width, height) }
            a = simd_min(a, q.uv); b = simd_max(b, q.uv)
        }
        let x0 = max(0, Int(a.x * Float(width)) - 24), x1 = min(width, Int(b.x * Float(width)) + 24)
        let y0 = max(0, Int(a.y * Float(height)) - 24), y1 = min(height, Int(b.y * Float(height)) + 24)
        return x1 > x0 + 8 && y1 > y0 + 8 ? (x0, y0, x1 - x0, y1 - y0) : nil
    }
}
