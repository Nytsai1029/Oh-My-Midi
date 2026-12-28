import Foundation

/// A parsed SoundFont 2 file. Sample data stays on disk; `Sampler` decides what to keep in memory.
public final class SoundFont: @unchecked Sendable {
    public struct Problem: LocalizedError {
        let text: String
        public var errorDescription: String? { text }
    }

    /// One sample as one region of keys and velocities plays it, with every generator already combined.
    struct Region {
        var keys: ClosedRange<UInt8> = 0...127, velocities: ClosedRange<UInt8> = 0...127
        var start = 0, end = 0, loopStart = 0, loopEnd = 0   // frames from the start of the sample pool
        var rate: Float = 44_100
        var loops = false, loopsUntilRelease = false
        var rootKey: Float = 60, keyScale: Float = 100, cents: Float = 0
        var fixedKey: Int?, fixedVelocity: Int?
        var pan: Float = 0, attenuation: Float = 0            // -0.5...0.5, and decibels
        var cutoff: Float = 13_500, resonance: Float = 0      // cents, decibels
        var volume = Envelope(), modulation = Envelope()
        var envelopeToPitch: Float = 0, envelopeToCutoff: Float = 0
        var vibratoToPitch: Float = 0, vibratoDelay: Float = 0, vibratoRate: Float = 8.176
        var lfoToPitch: Float = 0, lfoToCutoff: Float = 0, lfoToVolume: Float = 0, lfoDelay: Float = 0, lfoRate: Float = 8.176
        var exclusiveClass = 0
    }
    /// Seconds; sustain in decibels below full for volume, or as a share lost for modulation.
    struct Envelope {
        var delay: Float = 0, attack: Float = 0, hold: Float = 0, decay: Float = 0, sustain: Float = 0, release: Float = 0
        var keyToHold: Float = 0, keyToDecay: Float = 0
    }
    public struct Preset {
        public let name: String
        public let bank: Int, program: Int
        let regions: [Region]
    }

    public let presets: [Preset]
    let file: Int32
    /// Byte position and length in frames of the 16-bit sample pool.
    let poolOffset: Int, poolFrames: Int

    deinit { close(file) }

    public init(url: URL) throws {
        file = open(url.path, O_RDONLY)
        guard file >= 0 else { throw Problem(text: "The SoundFont cannot be opened.") }
        var chunks: [String: Range<Int>] = [:]
        let descriptor = file
        func read(_ range: Range<Int>) -> [UInt8] {
            var bytes = [UInt8](repeating: 0, count: range.count)
            var done = 0
            while done < bytes.count {
                let n = bytes.withUnsafeMutableBytes { pread(descriptor, $0.baseAddress! + done, range.count - done, off_t(range.lowerBound + done)) }
                if n <= 0 { break }
                done += n
            }
            return bytes
        }
        let size = Int(lseek(file, 0, SEEK_END))
        let head = read(0..<12)
        guard size > 12, String(decoding: head[0..<4], as: UTF8.self) == "RIFF", String(decoding: head[8..<12], as: UTF8.self) == "sfbk" else {
            throw Problem(text: "This is not a SoundFont.")
        }
        func walk(_ from: Int, _ to: Int) {
            var at = from
            while at + 8 <= to {
                let b = read(at..<at + 8), id = String(decoding: b[0..<4], as: UTF8.self)
                let length = Int(b[4]) | Int(b[5]) << 8 | Int(b[6]) << 16 | Int(b[7]) << 24
                if id == "LIST" { walk(at + 12, min(to, at + 8 + length)) } else { chunks[id] = at + 8..<min(size, at + 8 + length) }
                at += 8 + length + (length & 1)
            }
        }
        walk(12, size)
        guard let pool = chunks["smpl"], ["phdr", "pbag", "pgen", "inst", "ibag", "igen", "shdr"].allSatisfy({ chunks[$0] != nil }) else {
            throw Problem(text: "The SoundFont is incomplete.")
        }
        poolOffset = pool.lowerBound
        poolFrames = pool.count / 2

        struct Table {
            let bytes: [UInt8], stride: Int
            var count: Int { bytes.count / stride }
            func u16(_ row: Int, _ at: Int) -> Int { let i = row * stride + at; return Int(bytes[i]) | Int(bytes[i + 1]) << 8 }
            func u32(_ row: Int, _ at: Int) -> Int { u16(row, at) | u16(row, at + 2) << 16 }
        }
        func table(_ id: String, _ stride: Int) -> Table { Table(bytes: read(chunks[id]!), stride: stride) }
        let phdr = table("phdr", 38), pbag = table("pbag", 4), pgen = table("pgen", 4)
        let inst = table("inst", 22), ibag = table("ibag", 4), igen = table("igen", 4), shdr = table("shdr", 46)

        /// Generators of each zone from one header row to the next, with a leading global zone folded into the others.
        func zones(_ bags: Table, _ gens: Table, _ from: Int, _ to: Int, link: Int) -> [[Int: Int]] {
            var global: [Int: Int] = [:], result: [[Int: Int]] = []
            guard from < to, to < bags.count else { return [] }
            for bag in from..<to {
                var zone: [Int: Int] = [:]
                for g in bags.u16(bag, 0)..<max(bags.u16(bag, 0), min(gens.count, bags.u16(bag + 1, 0))) { zone[gens.u16(g, 0)] = gens.u16(g, 2) }
                if zone[link] == nil {
                    if bag == from { global = zone }
                    continue
                }
                result.append(global.merging(zone) { $1 })
            }
            return result
        }
        func signed(_ v: Int) -> Float { Float(Int16(truncatingIfNeeded: v)) }
        func span(_ v: Int?) -> ClosedRange<UInt8> {
            guard let v else { return 0...127 }
            let low = UInt8(min(127, v & 0xFF)), high = UInt8(min(127, v >> 8))
            return low...max(low, high)
        }
        func overlap(_ a: ClosedRange<UInt8>, _ b: ClosedRange<UInt8>) -> ClosedRange<UInt8>? {
            let low = max(a.lowerBound, b.lowerBound), high = min(a.upperBound, b.upperBound)
            return low <= high ? low...high : nil
        }

        let poolFrames = self.poolFrames
        func region(_ p: [Int: Int], _ z: [Int: Int]) -> Region? {
            guard let keys = overlap(span(p[43]), span(z[43])), let velocities = overlap(span(p[44]), span(z[44])), let sample = z[53], sample < shdr.count - 1 else { return nil }
            func sum(_ g: Int, _ standard: Float, _ range: ClosedRange<Float>) -> Float {
                min(range.upperBound, max(range.lowerBound, (z[g].map(signed) ?? standard) + (p[g].map(signed) ?? 0)))
            }
            func seconds(_ g: Int, _ top: Float = 8000) -> Float { let v = sum(g, -12_000, -12_000...top); return v <= -12_000 ? 0 : pow(2, v / 1200) }
            func offset(_ fine: Int, _ coarse: Int) -> Int { Int(z[fine].map(signed) ?? 0) + 32_768 * Int(z[coarse].map(signed) ?? 0) }
            var r = Region()
            r.keys = keys; r.velocities = velocities
            r.start = shdr.u32(sample, 20) + offset(0, 4)
            r.end = shdr.u32(sample, 24) + offset(1, 12)
            r.loopStart = shdr.u32(sample, 28) + offset(2, 45)
            r.loopEnd = shdr.u32(sample, 32) + offset(3, 50)
            guard r.start >= 0, r.end <= poolFrames, r.end - r.start > 8 else { return nil }
            let mode = (z[54] ?? 0) & 3
            r.loops = (mode == 1 || mode == 3) && r.loopStart >= r.start && r.loopEnd <= r.end && r.loopEnd - r.loopStart > 1
            r.loopsUntilRelease = mode == 3
            r.rate = Float(max(400, shdr.u32(sample, 36)))
            let pitch = Int(shdr.bytes[sample * 46 + 40])
            let override = z[58].map { Int(signed($0)) } ?? -1
            r.rootKey = Float(override >= 0 ? override : pitch <= 127 ? pitch : 60)
            r.cents = Float(Int8(bitPattern: shdr.bytes[sample * 46 + 41])) + sum(51, 0, -120...120) * 100 + sum(52, 0, -99...99)
            r.keyScale = sum(56, 100, 0...1200)
            if let k = z[46].map(signed), k >= 0 { r.fixedKey = Int(k) }
            if let v = z[47].map(signed), v >= 0 { r.fixedVelocity = Int(v) }
            r.pan = sum(17, 0, -500...500) / 1000
            r.attenuation = sum(48, 0, 0...1440) / 10
            r.cutoff = sum(8, 13_500, 1500...13_500)
            r.resonance = sum(9, 0, 0...960) / 10
            r.volume = Envelope(delay: seconds(33, 5000), attack: seconds(34), hold: seconds(35, 5000), decay: seconds(36), sustain: sum(37, 0, 0...1440) / 10, release: seconds(38), keyToHold: sum(39, 0, -1200...1200), keyToDecay: sum(40, 0, -1200...1200))
            r.modulation = Envelope(delay: seconds(25, 5000), attack: seconds(26), hold: seconds(27, 5000), decay: seconds(28), sustain: sum(29, 0, 0...1000) / 1000, release: seconds(30), keyToHold: sum(31, 0, -1200...1200), keyToDecay: sum(32, 0, -1200...1200))
            r.envelopeToPitch = sum(7, 0, -12_000...12_000); r.envelopeToCutoff = sum(11, 0, -12_000...12_000)
            r.vibratoToPitch = sum(6, 0, -12_000...12_000); r.vibratoDelay = seconds(23, 5000); r.vibratoRate = 8.176 * pow(2, sum(24, 0, -16_000...4500) / 1200)
            r.lfoToPitch = sum(5, 0, -12_000...12_000); r.lfoToCutoff = sum(10, 0, -12_000...12_000); r.lfoToVolume = sum(13, 0, -960...960) / 10
            r.lfoDelay = seconds(21, 5000); r.lfoRate = 8.176 * pow(2, sum(22, 0, -16_000...4500) / 1200)
            r.exclusiveClass = z[57] ?? 0
            return r
        }

        let instruments = (0..<max(0, inst.count - 1)).map { zones(ibag, igen, inst.u16($0, 20), inst.u16($0 + 1, 20), link: 53) }
        var presets: [Preset] = []
        for row in 0..<max(0, phdr.count - 1) {
            var regions: [Region] = []
            for zone in zones(pbag, pgen, phdr.u16(row, 24), phdr.u16(row + 1, 24), link: 41) {
                guard let instrument = zone[41], instrument < instruments.count else { continue }
                regions += instruments[instrument].compactMap { region(zone, $0) }
            }
            guard !regions.isEmpty else { continue }
            let name = String(decoding: phdr.bytes[(row * 38)..<(row * 38 + 20)].prefix { $0 != 0 }, as: UTF8.self)
            presets.append(Preset(name: name, bank: phdr.u16(row, 22), program: phdr.u16(row, 20), regions: regions))
        }
        guard !presets.isEmpty else { throw Problem(text: "The SoundFont has no instruments.") }
        self.presets = presets
    }
}
