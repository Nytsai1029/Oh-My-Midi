import Accelerate
import Foundation

public enum ChordQuality: Int, Sendable, CaseIterable {
    case major, minor, dominant7, major7, minor7, halfDiminished, diminished, augmented, sus4, sus2, diminished7, power

    public var suffix: String {
        switch self {
        case .major: ""
        case .minor: "m"
        case .dominant7: "7"
        case .major7: "maj7"
        case .minor7: "m7"
        case .halfDiminished: "m7♭5"
        case .diminished: "dim"
        case .augmented: "aug"
        case .sus4: "sus4"
        case .sus2: "sus2"
        case .diminished7: "dim7"
        case .power: "5"
        }
    }

    var intervals: [Int] {
        switch self {
        case .major: [0, 4, 7]
        case .minor: [0, 3, 7]
        case .dominant7: [0, 4, 7, 10]
        case .major7: [0, 4, 7, 11]
        case .minor7: [0, 3, 7, 10]
        case .halfDiminished: [0, 3, 6, 10]
        case .diminished: [0, 3, 6]
        case .augmented: [0, 4, 8]
        case .sus4: [0, 5, 7]
        case .sus2: [0, 2, 7]
        case .diminished7: [0, 3, 6, 9]
        case .power: [0, 7]
        }
    }

    /// Subtracted from the match so that rarer qualities need clearer evidence.
    var penalty: Double {
        switch self {
        case .major, .minor: 0
        case .dominant7, .minor7, .major7: 0.035
        case .sus4, .sus2: 0.07
        case .halfDiminished, .diminished, .diminished7: 0.06
        case .augmented: 0.1
        case .power: 0.14
        }
    }

    var roughness: Double {
        switch self {
        case .major, .power: 0
        case .minor: 0.12
        case .sus2, .sus4: 0.22
        case .major7, .minor7: 0.25
        case .dominant7: 0.45
        case .augmented: 0.65
        case .halfDiminished: 0.6
        case .diminished, .diminished7: 0.8
        }
    }
}

public struct Chord: Hashable, Sendable {
    public var start: Double
    public var end: Double
    public var root: Int
    public var bass: Int
    public var quality: ChordQuality

    /// How far each interval lies from the root on the line of fifths.
    private static let fifths = [0, -5, 2, -3, 4, -1, -6, 1, 8, -9, -2, 5]

    public func name(in key: Key) -> String {
        var place = key.fifths(of: root)
        let triad = quality.intervals.prefix(3).map { Self.fifths[$0] }, low = triad.min()!, high = triad.max()!
        // Borrowed roots are flat, unless that would put the third or fifth out of reach: C♯m in C major, not D♭m.
        if place < -1, place - key.fifths <= -2, place + low < key.fifths - 7 { place += 12 }
        // No chord with double flats, and C♭ or E♯ only where the rest of the chord is no stranger: Bm and Fm, but E♯dim.
        else if place + low < (place <= -7 ? -7 : -8) { place += 12 }
        else if place + high > (place == 11 ? 11 : 13) { place -= 12 }
        let base = PitchName.name(fifths: place) + quality.suffix, step = (bass - root + 12) % 12
        guard step != 0 else { return base }
        return base + "/" + PitchName.name(fifths: quality.intervals.contains(step) ? place + Self.fifths[step] : key.fifths(of: bass))
    }
    public var pitchClasses: [Int] { quality.intervals.map { ($0 + root) % 12 } }
}

public struct Key: Hashable, Sendable {
    public var tonic: Int
    public var isMinor: Bool
    public init(tonic: Int, isMinor: Bool) { self.tonic = tonic; self.isMinor = isMinor }
    /// Place of the tonic on the line of fifths, where C is 0, G is 1 and F is −1. From D♭ to F♯ major, and from E♭ to G♯ minor.
    var fifths: Int {
        let place = tonic * 7 % 12
        return place > (isMinor ? 8 : 6) ? place - 12 : place
    }
    /// The usual spelling of a note in this key, from the lowered second to the raised fourth.
    public func fifths(of pitchClass: Int) -> Int {
        let step = ((pitchClass * 7 - fifths) % 12 + 12) % 12
        return fifths + (step > 6 ? step - 12 : step)
    }
    public func name(of pitchClass: Int) -> String { PitchName.name(fifths: fifths(of: pitchClass)) }
    /// Natural and raised sevenths both belong to minor.
    var scale: Set<Int> { Set((isMinor ? [0, 2, 3, 5, 7, 8, 10, 11] : [0, 2, 4, 5, 7, 9, 11]).map { ($0 + tonic) % 12 }) }
    public var name: String { name(of: tonic) + (isMinor ? " minor" : " major") }
}

public enum Signal: String, CaseIterable, Codable, Sendable, Identifiable {
    case loudness, bass, mids, treble, attack, density, height, tension, beat, bar

    public var id: String { rawValue }
    public var name: String {
        switch self {
        case .loudness: "Loudness"
        case .bass: "Bass"
        case .mids: "Middle"
        case .treble: "Treble"
        case .attack: "Attack"
        case .density: "Density"
        case .height: "Height"
        case .tension: "Tension"
        case .beat: "Beat"
        case .bar: "Bar"
        }
    }
    public var index: Int { Signal.allCases.firstIndex(of: self)! }
}

/// One value in 0...1 for every signal at a moment in time.
public struct SignalFrame: Sendable {
    public var values = [Float](repeating: 0, count: Signal.allCases.count)
    public init() {}
    public subscript(_ signal: Signal) -> Float {
        get { values[signal.index] }
        set { values[signal.index] = newValue }
    }
}

public struct SongAnalysis: Sendable {
    public static let rate = 60.0
    public static let empty = SongAnalysis()

    public private(set) var key = Key(tonic: 0, isMinor: false)
    public private(set) var chords: [Chord] = []
    private var curves: [Signal: [Float]] = [:]

    private init() {}

    public init(notes: [Note], tempo: TempoMap, duration: Double, drumTracks: Set<Int>, pedal: [TimeSpan] = []) {
        let melodic = notes.filter { !drumTracks.contains($0.track) }
        key = Self.findKey(melodic)
        chords = Self.findChords(Self.ringing(melodic, under: pedal), key: key, tempo: tempo, duration: duration)
        curves = Self.makeCurves(notes, chords: chords, key: key, duration: duration)
    }

    public func chord(at time: Double) -> Chord? {
        guard let first = chords.first, time >= first.start else { return nil }
        let chord = chords[lastIndex(chords.count) { chords[$0].start <= time }]
        return time < chord.end ? chord : nil
    }

    public func value(_ signal: Signal, at time: Double) -> Float {
        guard let curve = curves[signal], !curve.isEmpty, time >= 0 else { return 0 }
        let x = time * Self.rate
        let i = Int(x)
        guard i < curve.count - 1 else { return i < curve.count ? curve[i] : 0 }
        let f = Float(x - Double(i))
        return curve[i] * (1 - f) + curve[i + 1] * f
    }

    public func frame(at time: Double, tempo: TempoMap) -> SignalFrame {
        var frame = SignalFrame()
        for signal in Signal.allCases where signal != .beat && signal != .bar { frame[signal] = value(signal, at: time) }
        if time >= 0 {
            let position = tempo.position(at: time)
            frame[.beat] = Float(exp(-position.beatPhase * 4))
            frame[.bar] = Float(exp(-position.barPhase * 5))
        }
        return frame
    }

    /// Names the chord made by a set of sounding pitches, or nil when there are fewer than three different notes.
    public static func chord(of pitches: [Int], at time: Double) -> Chord? {
        let classes = Set(pitches.map { $0 % 12 })
        guard classes.count >= 3, let lowest = pitches.min() else { return nil }
        var best: (score: Double, chord: Chord)?
        for root in 0..<12 {
            for quality in ChordQuality.allCases where quality != .power {
                let tones = Set(quality.intervals.map { ($0 + root) % 12 })
                let shared = Double(tones.intersection(classes).count)
                var score = shared / (Double(tones.count) * Double(classes.count)).squareRoot() - quality.penalty
                if lowest % 12 == root { score += 0.05 }
                if score > best?.score ?? 0.8 {
                    best = (score, Chord(start: time, end: .infinity, root: root, bass: tones.contains(lowest % 12) ? lowest % 12 : root, quality: quality))
                }
            }
        }
        return best?.chord
    }

    // MARK: Key

    private static let majorProfile = [6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88]
    private static let minorProfile = [6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17]

    private static func findKey(_ notes: [Note]) -> Key {
        var histogram = [Double](repeating: 0, count: 12)
        for note in notes { histogram[note.pitchClass] += min(note.duration, 2) * Double(note.velocity) }
        var best = Key(tonic: 0, isMinor: false), bestScore = -Double.infinity
        for tonic in 0..<12 {
            for (isMinor, profile) in [(false, majorProfile), (true, minorProfile)] {
                let score = correlation(histogram.indices.map { histogram[($0 + tonic) % 12] }, profile)
                if score > bestScore { bestScore = score; best = Key(tonic: tonic, isMinor: isMinor) }
            }
        }
        return best
    }

    private static func correlation(_ a: [Double], _ b: [Double]) -> Double {
        let ma = a.reduce(0, +) / Double(a.count), mb = b.reduce(0, +) / Double(b.count)
        var ab = 0.0, aa = 0.0, bb = 0.0
        for i in a.indices {
            ab += (a[i] - ma) * (b[i] - mb)
            aa += (a[i] - ma) * (a[i] - ma)
            bb += (b[i] - mb) * (b[i] - mb)
        }
        return aa > 0 && bb > 0 ? ab / (aa * bb).squareRoot() : 0
    }

    // MARK: Chords

    /// Extends notes released while the pedal is down to the moment it lifts.
    private static func ringing(_ notes: [Note], under pedal: [TimeSpan]) -> [Note] {
        guard !pedal.isEmpty else { return notes }
        return notes.map { note in
            let span = pedal[lastIndex(pedal.count) { pedal[$0].start <= note.end }]
            guard span.start <= note.end, span.end > note.end else { return note }
            var note = note
            note.end = min(span.end, note.start + 6)
            return note
        }
    }

    private static let maxChordWindows = 24_000

    /// Viterbi over beat-sized windows: template match per window, with a cost for changing chord.
    private static func findChords(_ notes: [Note], key: Key, tempo: TempoMap, duration: Double) -> [Chord] {
        guard !notes.isEmpty else { return [] }
        // Corrupt files can claim beats of a few milliseconds; windows that short carry no harmony.
        var edges: [Double] = []
        for beat in tempo.beats(until: duration) where beat.time - (edges.last ?? -1) >= 0.2 { edges.append(beat.time) }
        edges.append(duration)
        guard edges.count > 1, edges.count <= maxChordWindows else { return [] }

        let states: [(root: Int, quality: ChordQuality)] = (0..<12).flatMap { root in ChordQuality.allCases.map { (root, $0) } }
        let templates = states.map { state in Set(state.quality.intervals.map { ($0 + state.root) % 12 }).sorted() }
        let sizes = templates.map { Double($0.count).squareRoot() }
        let scale = (0..<12).map(key.scale.contains)

        var profiles = [[Double]](repeating: [Double](repeating: 0, count: 12), count: edges.count - 1)
        var basses = [(pitch: Int, weight: Double)](repeating: (200, 0), count: edges.count - 1)
        var window = 0
        for note in notes {
            while window + 1 < profiles.count, edges[window + 1] <= note.start { window += 1 }
            var w = window
            while w < profiles.count, edges[w] < note.end {
                let overlap = min(note.end, edges[w + 1]) - max(note.start, edges[w])
                let span = max(0.001, edges[w + 1] - edges[w])
                if overlap > 0 {
                    let weight = min(1, overlap / span) * (0.4 + Double(note.velocity) / 127)
                    profiles[w][note.pitchClass] += weight
                    if overlap / span > 0.15, Int(note.pitch) < basses[w].pitch { basses[w] = (Int(note.pitch), weight) }
                }
                w += 1
            }
        }

        let changeCost = 0.16
        var score = [Double](repeating: 0, count: states.count)
        var back = [[Int16]]()
        back.reserveCapacity(profiles.count)
        for (w, profile) in profiles.enumerated() {
            let total = profile.reduce(0, +)
            let norm = profile.map { $0 * $0 }.reduce(0, +).squareRoot()
            let bestPrevious = score.indices.max { score[$0] < score[$1] }!
            var nextScore = [Double](repeating: 0, count: states.count)
            var pointers = [Int16](repeating: 0, count: states.count)
            for s in states.indices {
                var match = 0.0
                if total > 0 {
                    var shared = 0.0
                    for tone in templates[s] {
                        shared += profile[tone]
                        // The key settles what nobody plays, such as the third over a bare bass note.
                        if profile[tone] == 0, !scale[tone] { match -= 0.012 }
                    }
                    match += shared / (norm * sizes[s]) - states[s].quality.penalty
                    if basses[w].pitch % 12 == states[s].root, basses[w].pitch < 200 {
                        match += states[s].quality.roughness > 0.5 ? 0.02 : 0.09
                    }
                }
                let stay = score[s], jump = score[bestPrevious] - changeCost
                nextScore[s] = match + max(stay, jump)
                pointers[s] = Int16(stay >= jump ? s : bestPrevious)
            }
            score = nextScore
            back.append(pointers)
        }

        var path = [Int](repeating: 0, count: profiles.count)
        var state = score.indices.max { score[$0] < score[$1] }!
        for w in stride(from: profiles.count - 1, through: 0, by: -1) {
            path[w] = state
            state = Int(back[w][state])
        }

        var chords: [Chord] = []
        for w in path.indices where profiles[w].contains(where: { $0 > 0 }) {
            let (root, quality) = states[path[w]]
            if let last = chords.last, last.root == root, last.quality == quality, edges[w] - last.end < 1.5 {
                chords[chords.count - 1].end = edges[w + 1]
            } else {
                let bass = basses[w].pitch < 200 && templates[path[w]].contains(basses[w].pitch % 12) ? basses[w].pitch % 12 : root
                chords.append(Chord(start: edges[w], end: edges[w + 1], root: root, bass: bass, quality: quality))
            }
        }
        return chords
    }

    // MARK: Curves

    private static let maxCurveSeconds = 3 * 3600.0

    private static func makeCurves(_ notes: [Note], chords: [Chord], key: Key, duration: Double) -> [Signal: [Float]] {
        let count = Int(min(duration + 3, maxCurveSeconds) * rate) + 2
        let silence = [Float](repeating: 0, count: count)
        var loudness = silence, attack = silence, density = silence, bass = silence, mids = silence, treble = silence
        var heightSum = silence, heightWeight = silence

        for note in notes {
            let i = Int(note.start * rate)
            guard i < count else { continue }
            let v = Float(note.velocity) / 127
            let hold = Float(min(1, 0.5 + note.duration * 0.4))
            loudness[i] += v * v * hold
            attack[i] += v * v
            density[i] += 1
            let isDrum = note.channel == 9
            if isDrum ? note.pitch <= 36 : note.pitch < 48 { bass[i] += v * hold }
            else if isDrum ? note.pitch >= 42 : note.pitch >= 72 { treble[i] += v * hold }
            else { mids[i] += v * hold }
            if !isDrum {
                heightSum[i] += v * Float(note.pitch)
                heightWeight[i] += v
            }
        }

        let decays: [(Signal, [Float], Float)] = [(.loudness, loudness, 0.9), (.bass, bass, 0.45), (.mids, mids, 0.4), (.treble, treble, 0.3), (.attack, attack, 0.14), (.density, density, 1.2)]
        var shaped = [[Float]](repeating: [], count: decays.count)
        shaped.withUnsafeMutableBufferPointer { shaped in
            let base = shaped.baseAddress!
            inParallel(decays.count, run: 1) { range in
                for index in range { base[index] = envelope(decays[index].1, decay: decays[index].2, rise: decays[index].0 == .attack ? 0 : 0.03) }
            }
        }
        var curves = Dictionary(uniqueKeysWithValues: zip(decays.map(\.0), shaped))

        var height = [Float](repeating: 0.5, count: count)
        var sum: Float = 0, weight: Float = 0
        let keep = exp(-1 / (0.6 * Float(rate)))
        for i in 0..<count {
            sum = sum * keep + heightSum[i]
            weight = weight * keep + heightWeight[i]
            height[i] = weight > 0.001 ? min(1, max(0, (sum / weight - 28) / 68)) : (i > 0 ? height[i - 1] : 0.5)
        }
        curves[.height] = height

        var tension = [Float](repeating: 0, count: count)
        for chord in chords {
            let target = Float(chordTension(chord, key: key))
            let from = max(0, Int(chord.start * rate)), to = min(count, Int(chord.end * rate))
            if from < to { for i in from..<to { tension[i] = target } }
        }
        var smooth: Float = 0
        for i in 0..<count {
            smooth += (tension[i] - smooth) * 0.045
            tension[i] = smooth
        }
        curves[.tension] = tension
        return curves
    }

    static func chordTension(_ chord: Chord, key: Key) -> Double {
        let relativeTonic = key.isMinor ? key.tonic + 3 : key.tonic
        let chordRoot = chord.quality == .minor || chord.quality == .minor7 ? chord.root + 3 : chord.root
        let steps = ((chordRoot - relativeTonic) * 7 % 12 + 12) % 12
        let distance = Double(min(steps, 12 - steps)) / 6
        return min(1, distance * 0.65 + chord.quality.roughness * 0.55)
    }

    /// Leaky sum of impulses, scaled so the piece's own 98th percentile sits near 0.9.
    private static func envelope(_ impulses: [Float], decay: Float, rise: Float) -> [Float] {
        let keep = exp(-1 / (decay * Float(rate)))
        let follow: Float = rise > 0 ? 1 - exp(-1 / (rise * Float(rate))) : 1
        var level: Float = 0, shown: Float = 0
        var out = impulses.map { impulse -> Float in
            level = level * keep + impulse
            shown = level > shown ? shown + (level - shown) * follow : level
            return shown
        }
        var active = out.filter { $0 > 0.01 }
        vDSP.sort(&active, sortOrder: .ascending)
        guard !active.isEmpty else { return out }
        let reference = max(0.05, active[min(active.count - 1, Int(Double(active.count) * 0.98))])
        for i in out.indices { out[i] = min(1, pow(out[i] / reference, 0.8) * 0.9) }
        return out
    }
}
