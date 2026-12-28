import Accelerate
import Foundation

/// Finds where a recording begins within a piece by comparing the moments at which notes are struck.
public enum Alignment {
    /// Steps per second of the curves that are compared.
    public static let rate = 100.0
    /// How far apart the beginnings may be, in seconds.
    public static let reach = 90.0
    /// Likeness above which a recording is taken to be of the piece. Of 66 real ones the least alike reached 0.39, and with the wrong piece none got past 0.07.
    public static let match = 0.25

    /// How strongly the sound rises at each step. `samples` is one channel.
    public static func onsets(in samples: [Float], sampleRate: Double) -> [Float] {
        let hop = sampleRate / rate, count = Int(Double(samples.count) / hop)
        guard count > 2 else { return [] }
        // The attack of a note is bright, so slow movement is taken out first.
        var bright = [Float](repeating: 0, count: samples.count)
        for i in 1..<samples.count { bright[i] = samples[i] - 0.95 * samples[i - 1] }
        var level = [Float](repeating: 0, count: count)
        for k in 0..<count {
            let from = Int(Double(k) * hop), to = min(samples.count, Int(Double(k + 1) * hop))
            var energy: Float = 0
            bright.withUnsafeBufferPointer { vDSP_measqv($0.baseAddress! + from, 1, &energy, vDSP_Length(to - from)) }
            level[k] = log10(energy + 1e-7)
        }
        return (0..<count).map { k in max(0, level[k] - max(level[max(0, k - 1)], level[max(0, k - 2)])) }
    }

    /// The same curve for a piece, from its notes.
    static func onsets(of notes: [Note], duration: Double) -> [Float] {
        var curve = [Float](repeating: 0, count: Int(duration * rate) + 2)
        for note in notes where note.start >= 0 && note.start < duration {
            let at = note.start * rate, k = Int(at), share = Float(at - Double(k)), weight = Float(note.velocity) / 127
            curve[k] += weight * (1 - share)
            curve[k + 1] += weight * share
        }
        return curve.map { $0.squareRoot() }
    }

    /// Seconds until the sound has died away, or nil when it never does.
    public static func silence(in samples: [Float], sampleRate: Double) -> Double? {
        let step = Int(sampleRate / 20)
        var quiet = 0
        for k in 0..<samples.count / step {
            var power: Float = 0
            samples.withUnsafeBufferPointer { vDSP_measqv($0.baseAddress! + k * step, 1, &power, vDSP_Length(step)) }
            // 55 dB below full scale, and for more than half a second.
            quiet = power < 3.2e-6 ? quiet + 1 : 0
            if quiet == 12 { return Double(k - 11) / 20 }
        }
        return nil
    }

    /// Seconds into the piece at which the recording begins, or nil when the two do not match.
    public static func start(of recording: [Float], in notes: [Note], duration: Double) -> (seconds: Double, likeness: Double)? {
        let limit = Int(600 * rate), lags = Int(reach * rate)
        var sound = Array(recording.prefix(limit)), score = Array(onsets(of: notes, duration: duration).prefix(limit + lags))
        guard sound.count > 300, score.count > 300 else { return nil }
        func center(_ curve: inout [Float]) {
            var mean: Float = 0, power: Float = 0
            vDSP_meanv(curve, 1, &mean, vDSP_Length(curve.count))
            curve = curve.map { min($0, mean * 12) - mean }
            vDSP_measqv(curve, 1, &power, vDSP_Length(curve.count))
            let scale = 1 / max(1e-9, power.squareRoot())
            for i in curve.indices { curve[i] *= scale }
        }
        center(&sound); center(&score)
        // sums[k] compares the recording with the piece `k - lags` steps later.
        let padded = [Float](repeating: 0, count: lags) + score + [Float](repeating: 0, count: max(0, sound.count + lags - score.count) + 1)
        var sums = [Float](repeating: 0, count: 2 * lags + 1)
        vDSP_conv(padded, 1, sound, 1, &sums, 1, vDSP_Length(sums.count), vDSP_Length(sound.count))
        let best = sums.indices.max { sums[$0] < sums[$1] }!
        guard best > 0, best < sums.count - 1 else { return nil }
        // How alike the two are where both have something: 1 would be the same curve.
        let from = max(0, best - lags), to = min(score.count, best - lags + sound.count)
        guard to - from > 300 else { return nil }
        // A parabola through the top finds the place between two steps.
        let a = sums[best - 1], b = sums[best], c = sums[best + 1], shift = (a - c) / (2 * (a - 2 * b + c))
        return ((Double(best - lags) + Double(shift)) / rate, Double(b) / Double(to - from))
    }
}
