import Foundation
import simd

/// The three pedals on their own, for a small picture of them beside the music.
public enum Pedals {
    /// Pictures from all the way up to all the way down.
    public static let steps = 8
    static let gap: Float = 0.078
    private static let box = (front: Float(0.253), back: Float(0.300), low: Float(-0.657), high: Float(-0.611))

    static func mesh(down: Float) -> Mesh {
        var m = Mesh()
        m.append([V3(-9, -9, -0.735), V3(9, -9, -0.735), V3(9, 9, -0.735), V3(-9, 9, -0.735)], [V3](repeating: V3(0, 0, 1), count: 4), [0, 1, 2, 0, 2, 3], .floor)
        m.box(V3(-0.140, box.front, box.low), V3(0.140, box.back, box.high), round: 0.006, steps: 6, .lacquer, part: 42)
        for x in [-gap, 0, gap] {
            m.box(V3(x - 0.0165, box.front - 0.0004, box.low + 0.004), V3(x + 0.0165, box.front + 0.004, box.high - 0.009), round: 0.0030, .slot)
            let half: Float = 0.0205, tip: Float = 0.108, pivot = V3(x, 0.400, -0.632), angle = 0.070 * down - 0.012
            let turn = (cos(angle), sin(angle))
            m.relief(V2(x - 0.026, tip - 0.004), V2(x + 0.026, box.front + 0.012), step: 0.0006, skirt: 0.0060, .brass, part: 60, place: { p in
                let y = p.y - pivot.y, z = p.z - pivot.z
                return V3(p.x, pivot.y + y * turn.0 - z * turn.1, pivot.z + y * turn.1 + z * turn.0)
            }) { p in
                // A broad, round toe that narrows to a slender neck.
                let q = V2(abs(p.x - x), p.y - tip - half), wide = mix(half, 0.0105, smoothstep(0.020, 0.078, q.y))
                let d = q.y < 0 ? length(q) - half : q.x - wide
                // Domed towards its edge, arched, and bent down where the foot rests.
                let along = smoothstep(box.front, tip, p.y), arch = sin(.pi * along), edge = min(1, max(0, 1 + d / 0.0095))
                return V2(d, -0.632 + 0.0040 * arch * arch - 0.0060 * along * along - 0.0048 * (1 - (1 - edge * edge).squareRoot()))
            }
        }
        return m
    }

    /// From the player's side, a little above.
    static func view(aspect: Float) -> View {
        let aim = V3(0, 0.203, -0.640), tilt: Float = 34 * .pi / 180, distance: Float = 1.5, wide: Float = 0.146
        let back = V3(0, -cos(tilt), sin(tilt)), up = V3(0, sin(tilt), cos(tilt))
        return View(eye: aim + back * distance, right: V3(1, 0, 0), up: up, forward: -back, spread: V2(wide, wide / aspect) / distance, lens: 0.0012, focus: distance)
    }
}

extension Studio {
    /// The pedals at one depth, from 0 to 1, and how much of each pixel they cover.
    public func pedals(down: Float, width: Int, height: Int, samples: Int) throws -> (picture: Plane, cover: [UInt8]) {
        let view = Pedals.view(aspect: Float(width) / Float(height)), tracer = try load("pedals \(down)", [Pedals.mesh(down: down)]), exposure = Tracer.Exposure(tracer, view, width: width, height: height)
        _ = exposure.add(samples, budget: 800_000)
        return (sum(clean(exposure.read())), tracer.coverMap(view, width: width, height: height))
    }
}
