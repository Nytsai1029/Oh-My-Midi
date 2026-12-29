import Foundation
import Metal
import OMMCore
import simd

// Layouts mirror the structs in Common.metal.

struct GPUFrame {
    var size = SIMD2<Float>()
    var lightExtent = SIMD2<Float>()
    var time: Float = 0, wall: Float = 0, dt: Float = 0, scale: Float = 1
    var ground = SIMD4<Float>(), ground2 = SIMD4<Float>(), ink = SIMD4<Float>(), accent = SIMD4<Float>()
    var palette: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>)
        = (.zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero)
    var signals: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>) = (.zero, .zero, .zero)
    var beatPhase: Float = 0, barPhase: Float = 0, bpm: Float = 120, duration: Float = 0
    var p: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>) = (.zero, .zero, .zero, .zero)
    var s: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>) = (.zero, .zero, .zero, .zero)
    var headroom: Float = 1, playing: Float = 0, seed: Float = 0, transparent: Float = 0
    var bar: Int32 = 0, beat: Int32 = 0, paletteCount: Int32 = 0, trackCount: Int32 = 0
    var lowUnit: Float = 0, highUnit: Float = 1, lowPitch: Float = 0, highPitch: Float = 127
    var chordRoot: Int32 = -1, chordQuality: Int32 = 0, chordAge: Float = 0, keyTonic: Float = 0
    var dot = DotState()
    var isLight: Float = 0
    var dotFromTime: Float = 0, dotToTime: Float = 0
    var titleBar: Float = 0, titleShade: Float = 0
    var isLive: Float = 0, backdrop = SIMD4<Float>()
}

/// The dot that follows the melody. `phase` runs 0...1 through each hop; `hop` is its height, 1 for a long leap.
struct DotState {
    var from: Float = 60, to: Float = 60, phase: Float = 0, hop: Float = 0
    var rest: Float = 100, show: Float = 0, velocity: Float = 0
}

public struct GPUNote {
    var start: Float, end: Float, pitch: Float, velocity: Float
    var color: SIMD4<Float>
    var track: Int32, voice: Int32, next: Int32, flags: Int32
}

struct GPUKey {
    var level: Float = 0, age: Float = 1000, held: Float = 0, velocity: Float = 0
    var color = SIMD4<Float>()
}

struct GPUBeat { var time: Float, bar: Float }

func write(_ values: [Float], to destination: UnsafeMutableRawPointer, capacity: Int) {
    let count = min(values.count, capacity)
    values.withUnsafeBytes { destination.copyMemory(from: $0.baseAddress!, byteCount: count * 4) }
}

public func keyUnit(_ pitch: Int) -> Float {
    let centers: [Float] = [0.5, 0.94, 1.5, 2.06, 2.5, 3.5, 3.91, 4.5, 5.0, 5.5, 6.09, 6.5]
    return Float(pitch / 12) * 7 + centers[pitch % 12]
}
