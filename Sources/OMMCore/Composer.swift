import Foundation

public struct SeededRandom: RandomNumberGenerator, Sendable {
    private var state: UInt64
    public init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }
    public mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    public mutating func unit() -> Double { Double(next() >> 11) / Double(1 << 53) }
}

public enum Mood: String, CaseIterable, Sendable, Identifiable {
    case voyage, nocturne, procession, carousel
    public var id: String { rawValue }
    public var name: String { rawValue.capitalized }
}

public enum Composer {
    // MARK: Repertoire

    public static func preludeInC() -> Song {
        let bars: [[Int]] = [
            [60, 64, 67, 72, 76], [60, 62, 69, 74, 77], [59, 62, 67, 74, 77], [60, 64, 67, 72, 76], [60, 64, 69, 76, 81],
            [60, 62, 66, 69, 74], [59, 62, 67, 74, 79], [59, 60, 64, 67, 72], [57, 60, 64, 67, 72], [50, 57, 62, 66, 72],
            [55, 59, 62, 67, 71], [55, 58, 64, 67, 73], [53, 57, 62, 69, 74], [53, 56, 62, 65, 71], [52, 55, 60, 67, 72],
            [52, 53, 57, 60, 65], [50, 53, 57, 60, 65], [43, 50, 55, 59, 65], [48, 52, 55, 60, 64], [48, 55, 58, 60, 64],
            [41, 53, 57, 60, 64], [42, 48, 57, 60, 63], [44, 53, 59, 60, 62], [43, 53, 55, 59, 62], [43, 52, 55, 60, 64],
            [43, 50, 55, 60, 65], [43, 50, 55, 59, 65], [43, 51, 57, 60, 66], [43, 52, 55, 60, 67], [43, 50, 55, 60, 65],
            [43, 50, 55, 59, 65], [36, 48, 55, 58, 64],
        ]
        let shape: [Double] = [
            0.5, 0.52, 0.56, 0.5, 0.62, 0.58, 0.64, 0.55, 0.5, 0.56, 0.52, 0.62, 0.55, 0.6, 0.5, 0.48, 0.46, 0.5,
            0.46, 0.52, 0.56, 0.66, 0.72, 0.68, 0.66, 0.7, 0.72, 0.8, 0.86, 0.8, 0.74, 0.62,
        ]
        var score = Score(bpm: 66)
        let piano = score.track("Piano", program: 0)
        for (bar, notes) in bars.enumerated() {
            let level = 38 + shape[bar] * 62
            for half in 0..<2 {
                let at = Double(bar) * 4 + Double(half) * 2
                score.add(piano, notes[0], at, 1.95, level + 6)
                score.add(piano, notes[1], at + 0.25, 1.7, level - 4)
                for (step, voice) in [2, 3, 4, 2, 3, 4].enumerated() {
                    score.add(piano, notes[voice], at + 0.5 + Double(step) * 0.25, 0.27, level + (voice == 4 ? 8 : -3))
                }
            }
            score.pedal(piano, Double(bar) * 4 + 0.05, Double(bar) * 4 + 3.95)
        }
        let runs: [([Int], [Int])] = [
            ([36, 48], [53, 57, 60, 65, 60, 57, 60, 57, 53, 57, 53, 50, 53, 50]),
            ([36, 47], [67, 71, 74, 77, 74, 71, 74, 71, 67, 71, 62, 65, 64, 62]),
        ]
        for (index, run) in runs.enumerated() {
            let at = Double(32 + index) * 4
            score.add(piano, run.0[0], at, 3.9, 60)
            score.add(piano, run.0[1], at + 0.25, 3.6, 52)
            for (step, pitch) in run.1.enumerated() {
                score.add(piano, pitch, at + 0.5 + Double(step) * 0.25, 0.3, 66 - Double(step) * 1.4)
            }
            score.pedal(piano, at + 0.05, at + 3.95)
        }
        for (step, pitch) in [36, 48, 64, 67, 72].enumerated() { score.add(piano, pitch, 136 + Double(step) * 0.09, 5.5, 52) }
        score.pedal(piano, 136, 141)
        score.tempo(at: 128, bpm: 60)
        score.tempo(at: 132, bpm: 52)
        score.tempo(at: 135, bpm: 40)
        return score.song(title: "Prelude in C major, BWV 846", composer: "J. S. Bach")
    }

    public static func canonInD() -> Song {
        let ground = [50, 45, 47, 42, 43, 38, 43, 45]
        // Each variation spans eight ground notes at two beats apiece. Entries are (pitch, beats).
        func even(_ pitches: [Int], _ length: Double) -> [(Int, Double)] { pitches.map { ($0, length) } }
        let variations: [[(Int, Double)]] = [
            even([78, 76, 74, 73, 71, 69, 71, 73], 2),
            even([74, 73, 71, 69, 67, 66, 67, 64], 2),
            even([62, 66, 69, 67, 66, 62, 66, 64, 62, 59, 62, 69, 67, 71, 69, 67], 1),
            even([66, 62, 64, 73, 74, 78, 81, 69, 71, 67, 69, 66, 62, 74, 74, 73], 1),
            even([74, 73, 74, 62, 61, 69, 64, 66, 62, 74, 73, 71, 73, 78, 81, 83,
                  79, 78, 76, 79, 78, 76, 74, 73, 71, 69, 67, 66, 64, 67, 66, 64], 0.5),
            even([62, 64, 66, 67, 69, 64, 69, 67, 66, 71, 69, 67, 69, 67, 66, 64,
                  62, 59, 71, 73, 74, 73, 71, 69, 67, 66, 64, 71, 69, 71, 69, 67], 0.5),
            [(81, 0.5), (78, 0.25), (79, 0.25), (81, 0.5), (78, 0.25), (79, 0.25), (81, 0.25), (69, 0.25), (71, 0.25), (73, 0.25), (74, 0.25), (76, 0.25), (78, 0.25), (79, 0.25),
             (78, 0.5), (74, 0.25), (76, 0.25), (78, 0.5), (66, 0.25), (67, 0.25), (69, 0.25), (71, 0.25), (69, 0.25), (67, 0.25), (69, 0.25), (66, 0.25), (67, 0.25), (69, 0.25),
             (67, 0.5), (71, 0.25), (69, 0.25), (67, 0.5), (66, 0.25), (64, 0.25), (66, 0.25), (64, 0.25), (62, 0.25), (64, 0.25), (66, 0.25), (67, 0.25), (69, 0.25), (71, 0.25),
             (67, 0.5), (71, 0.25), (69, 0.25), (71, 0.5), (73, 0.25), (74, 0.25), (69, 0.25), (71, 0.25), (73, 0.25), (74, 0.25), (76, 0.25), (78, 0.25), (79, 0.25), (81, 0.25)]
                .map { ($0.0, $0.1 * 1) },
            even([78, 66, 67, 66, 64, 76, 78, 76, 74, 66, 62, 71, 69, 57, 55, 57, 59, 71, 73, 71, 69, 57, 55, 57, 59, 71, 69, 71, 73, 61, 59, 61], 0.5),
            even([74, 73, 74, 71, 69, 78, 76, 78, 79, 78, 79, 76, 78, 81, 79, 81], 1),
            [(78, 2), (76, 2), (74, 2), (73, 2), (71, 2), (69, 2), (71, 2), (73, 2)],
        ]
        var score = Score(bpm: 58, seed: 4)
        let violins = [score.track("Violin I", program: 40), score.track("Violin II", program: 40), score.track("Violin III", program: 40)]
        let cello = score.track("Cello", program: 42)
        let harpsichord = score.track("Harpsichord", program: 6)

        let cycles = variations.count + 3
        for cycle in 0..<cycles {
            for (step, pitch) in ground.enumerated() {
                let at = Double(cycle * 8 + step) * 1
                score.add(cello, pitch, at, 0.97, 62)
                if cycle > 0 {
                    let third = [66, 64, 62, 61, 59, 57, 59, 61][step]
                    for (k, tone) in [third - 12 + 4, third, third + 5].enumerated() where cycle % 2 == 0 || k != 0 {
                        let scale = [0, 2, 4, 6, 7, 9, 11, 13]
                        let degree = scale.min { abs(($0 + 62 - tone) % 12) < abs(($1 + 62 - tone) % 12) }!
                        let snapped = tone + ((degree + 62 - tone) % 12 > 1 ? 0 : (degree + 62 - tone) % 12)
                        score.add(harpsichord, snapped, at + Double(k) * 0.02, 0.85, 40)
                    }
                }
            }
        }
        for (voice, track) in violins.enumerated() {
            for (index, variation) in variations.enumerated() {
                var at = Double(index + 1 + voice) * 8
                let total = variation.reduce(0) { $0 + $1.1 }
                let fit = 8 / total
                let level = 58 + Double(index) * 4.2
                for (pitch, length) in variation {
                    guard at < Double(cycles * 8) else { break }
                    score.add(track, pitch, at, length * fit * 0.96, min(104, level + (score.random.unit() - 0.5) * 8))
                    at += length * fit
                }
            }
        }
        let close = Double(cycles * 8)
        for (track, pitch) in [(violins[0], 78), (violins[1], 74), (violins[2], 69), (cello, 38), (harpsichord, 62)] {
            score.add(track, pitch, close, 4, 70)
        }
        score.tempo(at: close - 4, bpm: 50)
        return score.song(title: "Canon in D", composer: "J. Pachelbel, arranged")
    }

    // MARK: Generated pieces

    public static func compose(seed: UInt64, mood: Mood? = nil) -> Song {
        var random = SeededRandom(seed: seed)
        let mood = mood ?? Mood.allCases.randomElement(using: &random)!
        var writer = Writer(seed: seed, mood: mood)
        return writer.write()
    }

    private struct Writer {
        let mood: Mood
        var random: SeededRandom
        var score: Score
        let tonic: Int
        let scale: [Int]
        let progressions: [[Int]]
        let beatsPerBar: Double

        init(seed: UInt64, mood: Mood) {
            self.mood = mood
            random = SeededRandom(seed: seed &* 31 &+ 7)
            let dorian = [0, 2, 3, 5, 7, 9, 10], aeolian = [0, 2, 3, 5, 7, 8, 10], ionian = [0, 2, 4, 5, 7, 9, 11], lydian = [0, 2, 4, 6, 7, 9, 11]
            switch mood {
            case .voyage:
                tonic = [50, 52, 53, 57].randomElement(using: &random)!
                scale = [dorian, aeolian].randomElement(using: &random)!
                progressions = [[0, 5, 2, 6], [0, 2, 6, 3], [0, 6, 5, 6]]
                beatsPerBar = 4
                score = Score(bpm: Double([104, 108, 112].randomElement(using: &random)!), seed: seed)
            case .nocturne:
                tonic = [49, 51, 54, 56].randomElement(using: &random)!
                scale = [ionian, lydian].randomElement(using: &random)!
                progressions = [[0, 5, 3, 4], [0, 2, 3, 4], [5, 3, 0, 4]]
                beatsPerBar = 4
                score = Score(bpm: Double([62, 66, 70].randomElement(using: &random)!), seed: seed)
            case .procession:
                tonic = [48, 50, 55].randomElement(using: &random)!
                scale = aeolian
                progressions = [[0, 5, 2, 6], [0, 3, 5, 4], [5, 6, 0, 0]]
                beatsPerBar = 4
                score = Score(bpm: Double([76, 80, 84].randomElement(using: &random)!), seed: seed)
            case .carousel:
                tonic = [53, 55, 57, 58].randomElement(using: &random)!
                scale = ionian
                progressions = [[0, 5, 1, 4], [0, 3, 1, 4], [0, 2, 3, 4]]
                beatsPerBar = 3
                score = Score(bpm: Double([132, 138, 144].randomElement(using: &random)!), numerator: 3, seed: seed)
            }
        }

        func pitch(_ degree: Int, octave: Int = 0) -> Int {
            let wrapped = (degree % 7 + 7) % 7
            let shift = Int((Double(degree) / 7).rounded(.down))
            return tonic + scale[wrapped] + 12 * (shift + octave)
        }

        mutating func write() -> Song {
            let main = progressions[Int(random.next() % UInt64(progressions.count))]
            let other = progressions.filter { $0 != main }.randomElement(using: &random)!
            // (progression, bars, intensity, layers)
            let plan: [(chords: [Int], bars: Int, level: Double, layers: Set<String>)] = [
                (main, 4, 0.30, ["arp"]),
                (main, 4, 0.40, ["arp", "pad"]),
                (main, 8, 0.55, ["arp", "pad", "bass", "melody"]),
                (other, 8, 0.72, ["arp", "pad", "bass", "melody", "drums", "counter"]),
                (main, 4, 0.42, ["pad", "melody", "sparkle"]),
                (main, 8, 0.95, ["arp", "pad", "bass", "melody", "drums", "counter", "sparkle"]),
                (main, 4, 0.45, ["arp", "pad", "bass"]),
                (main, 2, 0.25, ["arp"]),
            ]
            let programs: (arp: UInt8, pad: UInt8, bass: UInt8, melody: UInt8, counter: UInt8, sparkle: UInt8) = switch mood {
            case .voyage: (4, 89, 38, 80, 48, 9)
            case .nocturne: (0, 48, 43, 0, 42, 10)
            case .procession: (46, 48, 43, 68, 60, 9)
            case .carousel: (10, 49, 32, 73, 71, 9)
            }
            let arp = score.track("Arpeggio", program: programs.arp)
            let pad = score.track("Harmony", program: programs.pad)
            let bass = score.track("Bass", program: programs.bass)
            let melody = score.track("Melody", program: programs.melody)
            let counter = score.track("Countermelody", program: programs.counter)
            let sparkle = score.track("Bells", program: programs.sparkle)
            let drums = score.track("Percussion", program: 0, channel: 9)

            let motif = makeMotif()
            let pattern = arpPattern()
            var bar = 0
            var voicing = [0, 2, 4].map { pitch($0) }
            for (sectionIndex, section) in plan.enumerated() {
                for local in 0..<section.bars {
                    let degree = section.chords[local % section.chords.count]
                    let at = Double(bar) * beatsPerBar
                    let swell = section.level + 0.08 * sin(Double(local) / Double(section.bars) * .pi)
                    if section.layers.contains("arp") { writeArp(arp, degree, at, swell, pattern) }
                    if section.layers.contains("pad") {
                        voicing = lead(from: voicing, to: [degree, degree + 2, degree + 4, degree + 6])
                        for p in voicing { score.add(pad, p, at, beatsPerBar * 0.98, 34 + swell * 42) }
                    }
                    if section.layers.contains("bass") { writeBass(bass, degree, at, swell) }
                    if section.layers.contains("melody") {
                        writeMelody(melody, motif, local, degree, at, swell, octave: mood == .nocturne ? 2 : 1)
                    }
                    if section.layers.contains("counter") {
                        let tone = [degree + 4, degree + 2].randomElement(using: &random)!
                        score.add(counter, pitch(tone, octave: 0), at, beatsPerBar * 0.62, 44 + swell * 36)
                        score.add(counter, pitch(tone + (local % 2 == 0 ? 1 : -1)), at + beatsPerBar * 0.62, beatsPerBar * 0.36, 42 + swell * 34)
                    }
                    if section.layers.contains("sparkle"), local % 2 == 0 || section.level > 0.9 {
                        for (k, step) in [0, 2, 4, 7].shuffled(using: &random).prefix(3).enumerated() {
                            score.add(sparkle, pitch(degree + step, octave: 3), at + Double(k) * 0.5 + (local % 2 == 0 ? 0 : 1), 0.8, 40 + swell * 30)
                        }
                    }
                    if section.layers.contains("drums") {
                        writeDrums(drums, at, swell, fill: local == section.bars - 1)
                    }
                    if mood == .nocturne { score.pedal(arp, at + 0.05, at + beatsPerBar - 0.05) }
                    bar += 1
                }
                _ = sectionIndex
            }
            let end = Double(bar) * beatsPerBar
            for (k, step) in [0, 4, 7, 9, 11, 14].enumerated() {
                score.add(arp, pitch(step, octave: -1), end + Double(k) * 0.12, 5, 46 - Double(k) * 2)
            }
            score.add(bass, pitch(0, octave: -1), end, 5, 44)
            score.tempo(at: end - beatsPerBar, bpm: score.bpm * 0.82)
            return score.song(title: title(), composer: "Composed by Oh My Midi")
        }

        mutating func title() -> String {
            let first = ["Paper", "Harbor", "Slow", "Amber", "Second", "Winter", "Distant", "Glass", "Lantern", "Quiet", "Northern", "Borrowed", "Salt", "Velvet"]
            let second = ["Weather", "Lights", "Orbit", "Garden", "Signal", "Tides", "Windows", "Comet", "Letters", "Meridian", "Staircase", "Festival", "Engine", "Morning"]
            return "\(first.randomElement(using: &random)!) \(second.randomElement(using: &random)!)"
        }

        /// Two bars of rhythm with melodic steps relative to the chord. Reused through the piece so the tune is recognisable.
        mutating func makeMotif() -> [(beat: Double, length: Double, step: Int)] {
            let rhythms: [[Double]] = beatsPerBar == 3
                ? [[1, 1, 1, 2, 1], [2, 1, 1.5, 0.5, 1], [1.5, 0.5, 1, 3]]
                : [[1.5, 0.5, 1, 1, 3, 1], [1, 1, 1.5, 0.5, 2, 1, 1], [2, 0.5, 0.5, 1, 1.5, 2.5], [0.5, 0.5, 1, 2, 1, 1, 2]]
            let rhythm = rhythms.randomElement(using: &random)!
            var step = [2, 4, 7].randomElement(using: &random)!
            var beat = 0.0
            var direction = random.unit() < 0.5 ? 1 : -1
            return rhythm.map { length in
                defer {
                    beat += length
                    if random.unit() < 0.35 { direction = -direction }
                    step += direction * (random.unit() < 0.75 ? 1 : 2)
                    if step > 9 { step = 8; direction = -1 }
                    if step < 0 { step = 1; direction = 1 }
                }
                return (beat, length, step)
            }
        }

        mutating func arpPattern() -> [Int] {
            let sixteen = [[0, 4, 7, 9, 11, 9, 7, 4, 0, 4, 7, 9, 14, 11, 9, 7], [0, 7, 4, 9, 7, 11, 9, 14, 11, 9, 7, 11, 9, 7, 4, 7]]
            let eight = [[0, 4, 7, 9, 11, 9, 7, 4], [0, 4, 9, 7, 11, 7, 9, 4]]
            switch mood {
            case .voyage: return sixteen.randomElement(using: &random)!
            case .nocturne, .procession: return eight.randomElement(using: &random)!
            case .carousel: return [0, 4, 7, 9, 7, 4]
            }
        }

        mutating func writeArp(_ track: Int, _ degree: Int, _ at: Double, _ level: Double, _ pattern: [Int]) {
            let step = beatsPerBar / Double(pattern.count)
            for (i, offset) in pattern.enumerated() {
                let accent = i == 0 ? 12.0 : i % 4 == 0 ? 6 : 0
                score.add(track, pitch(degree + offset, octave: mood == .nocturne ? -1 : 0), at + Double(i) * step, step * (mood == .nocturne ? 1.6 : 0.92),
                          34 + level * 40 + accent + (random.unit() - 0.5) * 8)
            }
        }

        mutating func writeBass(_ track: Int, _ degree: Int, _ at: Double, _ level: Double) {
            let root = pitch(degree, octave: -1)
            let low = root > 48 ? root - 12 : root
            switch mood {
            case .voyage:
                for (beat, length) in [(0.0, 0.7), (0.75, 0.45), (1.5, 0.45), (2.5, 0.45), (3.0, 0.7)] {
                    score.add(track, beat == 2.5 ? low + 12 : low, at + beat, length, 58 + level * 44)
                }
            case .carousel:
                score.add(track, low, at, 0.9, 60 + level * 30)
            case .procession, .nocturne:
                score.add(track, low, at, beatsPerBar * 0.95, 48 + level * 40)
            }
        }

        mutating func writeMelody(_ track: Int, _ motif: [(beat: Double, length: Double, step: Int)], _ local: Int, _ degree: Int, _ at: Double, _ level: Double, octave: Int) {
            let second = local % 2 == 1
            for (index, note) in motif.enumerated() {
                guard (note.beat >= beatsPerBar) == second else { continue }
                let beat = second ? note.beat - beatsPerBar : note.beat
                var step = degree + note.step
                let strong = beat.truncatingRemainder(dividingBy: 2) == 0
                if strong { step = degree + ([0, 2, 4, 7, 9].min { abs($0 - note.step) < abs($1 - note.step) } ?? 0) }
                if local % 8 >= 6, index == motif.count - 1 { step = degree + 7 }
                while step > 11 { step -= 7 }
                let length = min(note.length, beatsPerBar - beat + 0.5)
                score.add(track, pitch(step, octave: octave), at + beat, length * 0.95, 62 + level * 46 + (strong ? 6 : 0))
                if level > 0.9, strong, mood != .carousel {
                    score.add(track, pitch(step - 2, octave: octave), at + beat, length * 0.95, 50 + level * 34)
                }
            }
        }

        mutating func writeDrums(_ track: Int, _ at: Double, _ level: Double, fill: Bool) {
            func hit(_ pitch: Int, _ beat: Double, _ velocity: Double) { score.add(track, pitch, at + beat, 0.12, velocity) }
            switch mood {
            case .voyage:
                for beat in stride(from: 0.0, to: 4, by: 1) { hit(36, beat, 74 + level * 34) }
                for beat in [1.0, 3.0] { hit(39, beat, 50 + level * 36) }
                for step in 0..<8 { hit(step % 4 == 2 ? 46 : 42, Double(step) * 0.5 + 0.25, 34 + level * 26 + random.unit() * 10) }
            case .procession:
                hit(41, 0, 70 + level * 40); hit(41, 2.5, 50 + level * 30); hit(43, 3, 56 + level * 34)
            case .carousel:
                hit(42, 1, 40 + level * 20); hit(42, 2, 40 + level * 20)
            case .nocturne:
                hit(51, 0, 28 + level * 16); hit(51, 2, 24 + level * 14)
            }
            if fill, mood != .nocturne {
                for k in 0..<4 { hit([48, 47, 45, 41][k], beatsPerBar - 1 + Double(k) * 0.25, 60 + level * 30 + Double(k) * 5) }
            }
        }

        /// Moves every voice to the nearest chord tone.
        func lead(from voicing: [Int], to degrees: [Int]) -> [Int] {
            let classes = degrees.prefix(3).map { pitch($0) % 12 }
            var remaining = Array(classes)
            var result: [Int] = []
            for voice in voicing {
                guard let best = remaining.min(by: { distance(voice, $0) < distance(voice, $1) }) else { break }
                remaining.removeAll { $0 == best }
                var target = voice + ((best - voice % 12 + 18) % 12) - 6
                if target < tonic - 5 { target += 12 }
                if target > tonic + 19 { target -= 12 }
                result.append(target)
            }
            return result
        }

        private func distance(_ pitch: Int, _ pitchClass: Int) -> Int {
            let d = abs(pitch % 12 - pitchClass)
            return min(d, 12 - d)
        }
    }
}

/// Beat-based note collector used by the built-in pieces.
struct Score {
    let bpm: Double
    var random: SeededRandom
    private let numerator: Int
    private var tempoEvents: [(tick: Int, microseconds: Int)] = []
    private var notes: [(track: Int, pitch: Int, beat: Double, length: Double, velocity: Double)] = []
    private var pedals: [(track: Int, down: Double, up: Double)] = []
    private var tracks: [Track] = []
    private let tpq = 960

    init(bpm: Double, numerator: Int = 4, seed: UInt64 = 1) {
        self.bpm = bpm
        self.numerator = numerator
        random = SeededRandom(seed: seed)
        tempo(at: 0, bpm: bpm)
    }

    mutating func tempo(at beat: Double, bpm: Double) {
        tempoEvents.append((Int(beat * Double(tpq)), Int(60_000_000 / bpm)))
    }

    mutating func track(_ name: String, program: UInt8, channel: UInt8? = nil) -> Int {
        let id = tracks.count
        let assigned = channel ?? UInt8(id >= 9 ? id + 1 : id)
        tracks.append(Track(id: id, name: name, channel: assigned, program: program))
        return id
    }

    mutating func add(_ track: Int, _ pitch: Int, _ beat: Double, _ length: Double, _ velocity: Double) {
        notes.append((track, min(127, max(0, pitch)), beat, length, velocity))
    }

    mutating func pedal(_ track: Int, _ down: Double, _ up: Double) { pedals.append((track, down, up)) }

    mutating func song(title: String, composer: String) -> Song {
        let map = TempoMap(ticksPerQuarter: tpq, tempoEvents: tempoEvents, meterEvents: [(0, numerator, 4)])
        func seconds(_ beat: Double) -> Double { map.seconds(atTick: Int((beat * Double(tpq)).rounded())) }
        // A short lead-in lets the first notes be seen approaching.
        let used = Set(notes.map(\.track))
        let built = notes.map { note -> Note in
            let jitter = note.beat == 0 ? 0 : (random.unit() - 0.5) * 0.012
            let start = max(0, seconds(note.beat) + jitter)
            return Note(id: 0, pitch: UInt8(note.pitch), velocity: UInt8(min(127, max(1, note.velocity))), channel: tracks[note.track].channel,
                        track: note.track, start: start, end: max(start + 0.05, seconds(note.beat + note.length)))
        }
        var events = tracks.map { ControlEvent(time: 0, status: 0xC0 | $0.channel, data1: $0.program, data2: 0, track: $0.id) }
        for pedal in pedals {
            let channel = tracks[pedal.track].channel
            events.append(ControlEvent(time: seconds(pedal.down), status: 0xB0 | channel, data1: 64, data2: 127, track: pedal.track))
            events.append(ControlEvent(time: seconds(pedal.up), status: 0xB0 | channel, data1: 64, data2: 0, track: pedal.track))
        }
        return Song(title: title, composer: composer, notes: built, tracks: tracks.filter { used.contains($0.id) }, tempo: map, events: events)
    }
}
