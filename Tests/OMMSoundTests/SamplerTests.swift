import Foundation
@testable import OMMSound
import Testing

/// Builds small SoundFonts with known contents.
private struct FontMaker {
    var samples: [(data: [Int16], rate: UInt32, key: UInt8, loop: Range<Int>?)] = []
    /// Generators of each region of the only instrument.
    var regions: [[(UInt16, Int16)]] = []
    var bank: UInt16 = 0, program: UInt16 = 0

    static func range(_ low: Int, _ high: Int) -> Int16 { Int16(bitPattern: UInt16(low | high << 8)) }

    func write() throws -> URL {
        func le<T: FixedWidthInteger>(_ v: T) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }
        func chunk(_ id: String, _ body: Data) -> Data { Data(id.utf8) + le(UInt32(body.count)) + body + (body.count % 2 == 1 ? Data([0]) : Data()) }
        func list(_ id: String, _ body: Data) -> Data { chunk("LIST", Data(id.utf8) + body) }
        func name(_ s: String) -> Data { Data(s.utf8) + Data(repeating: 0, count: 20 - s.utf8.count) }
        var pool = Data(), shdr = Data()
        for s in samples {
            let start = pool.count / 2
            for v in s.data { pool += le(v) }
            pool += Data(repeating: 0, count: 92)
            shdr += name("s") + le(UInt32(start)) + le(UInt32(start + s.data.count)) + le(UInt32(start + (s.loop?.lowerBound ?? 0))) + le(UInt32(start + (s.loop?.upperBound ?? s.data.count)))
            shdr += le(s.rate) + Data([s.key, 0]) + le(UInt16(0)) + le(UInt16(1))
        }
        shdr += name("EOS") + Data(repeating: 0, count: 26)
        var igen = Data(), ibag = Data(), count = 0
        for r in regions {
            ibag += le(UInt16(count)) + le(UInt16(0))
            for g in r { igen += le(g.0) + le(g.1); count += 1 }
        }
        ibag += le(UInt16(count)) + le(UInt16(0))
        igen += Data(repeating: 0, count: 4)
        let phdr = name("P") + le(program) + le(bank) + le(UInt16(0)) + Data(repeating: 0, count: 12) + name("EOP") + le(UInt16(0)) + le(UInt16(0)) + le(UInt16(1)) + Data(repeating: 0, count: 12)
        let inst = name("I") + le(UInt16(0)) + name("EOI") + le(UInt16(regions.count))
        let pdta = chunk("phdr", phdr) + chunk("pbag", le(UInt16(0)) + le(UInt16(0)) + le(UInt16(1)) + le(UInt16(0))) + chunk("pmod", Data(repeating: 0, count: 10))
            + chunk("pgen", le(UInt16(41)) + le(Int16(0)) + Data(repeating: 0, count: 4)) + chunk("inst", inst) + chunk("ibag", ibag) + chunk("imod", Data(repeating: 0, count: 10)) + chunk("igen", igen) + chunk("shdr", shdr)
        let body = Data("sfbk".utf8) + list("INFO", chunk("ifil", le(UInt16(2)) + le(UInt16(1)))) + list("sdta", chunk("smpl", pool)) + list("pdta", pdta)
        let url = FileManager.default.temporaryDirectory.appending(path: "test-\(UUID().uuidString).sf2")
        try (Data("RIFF".utf8) + le(UInt32(body.count)) + body).write(to: url)
        return url
    }

    static func sine(_ frequency: Double, seconds: Double, rate: Double = 44_100, level: Double = 0.5) -> [Int16] {
        (0..<Int(seconds * rate)).map { Int16(sin(2 * .pi * frequency * Double($0) / rate) * level * 32_767) }
    }
}

private func play(_ sampler: Sampler, seconds: Double, pace: Bool = false, _ messages: [(Double, UInt8, UInt8, UInt8)]) -> (left: [Float], right: [Float]) {
    let total = Int(seconds * Sampler.sampleRate), size = 512
    var left = [Float](repeating: 0, count: total + size), right = left
    var next = 0, frame = 0
    while frame < total {
        while next < messages.count, messages[next].0 * Sampler.sampleRate < Double(frame + size) {
            let m = messages[next]
            sampler.send(m.1, m.2, m.3, delay: m.0 - Double(frame) / Sampler.sampleRate)
            next += 1
        }
        left.withUnsafeMutableBufferPointer { l in right.withUnsafeMutableBufferPointer { r in sampler.render(size, l.baseAddress! + frame, r.baseAddress! + frame) } }
        frame += size
        if pace { usleep(1500) }
    }
    return (left, right)
}
private func level(_ x: [Float], _ from: Double, _ to: Double) -> Float {
    let part = x[Int(from * Sampler.sampleRate)..<Int(to * Sampler.sampleRate)]
    return (part.reduce(0) { $0 + $1 * $1 } / Float(part.count)).squareRoot()
}
private func frequency(_ x: [Float], _ from: Double, _ to: Double) -> Double {
    let part = Array(x[Int(from * Sampler.sampleRate)..<Int(to * Sampler.sampleRate)])
    var crossings: [Double] = []
    for i in 1..<part.count where part[i - 1] <= 0 && part[i] > 0 { crossings.append(Double(i) - Double(part[i] / (part[i] - part[i - 1]))) }
    guard crossings.count > 2 else { return 0 }
    return Double(crossings.count - 1) / (crossings.last! - crossings[0]) * Sampler.sampleRate
}

@Suite struct SamplerTests {
    private func font(_ change: (inout FontMaker) -> Void = { _ in }) throws -> SoundFont {
        var maker = FontMaker()
        maker.samples = [(FontMaker.sine(440, seconds: 3), 44_100, 69, nil)]
        maker.regions = [[(38, -2400), (53, 0)]]
        change(&maker)
        let url = try maker.write()
        defer { try? FileManager.default.removeItem(at: url) }
        return try SoundFont(url: url)
    }

    @Test(arguments: [(UInt8(69), 440.0), (81, 880), (57, 220), (70, 466.1638), (62, 293.6648)]) func playsInTune(key: UInt8, expected: Double) throws {
        let sound = play(try Sampler(font()), seconds: 0.8, [(0, 0x90, key, 100)])
        #expect(abs(1200 * log2(frequency(sound.left, 0.1, 0.7) / expected)) < 1)
    }

    @Test func loudnessGoesWithTheSquareOfVelocity() throws {
        let loud = level(play(try Sampler(font()), seconds: 0.4, [(0, 0x90, 69, 127)]).left, 0.1, 0.3)
        let half = level(play(try Sampler(font()), seconds: 0.4, [(0, 0x90, 69, 64)]).left, 0.1, 0.3)
        #expect(abs(half / loud - pow(64.0 / 127, 2)) < 0.01)
    }

    @Test func releasesAndHoldsWithThePedal() throws {
        let short = play(try Sampler(font()), seconds: 1.5, [(0, 0x90, 69, 100), (0.4, 0x80, 69, 0)]).left
        #expect(level(short, 0.2, 0.4) > 0.09 && level(short, 0.8, 1.0) < 0.0005)
        let held = play(try Sampler(font()), seconds: 2, [(0, 0x90, 69, 100), (0.1, 0xB0, 64, 127), (0.4, 0x80, 69, 0), (1.2, 0xB0, 64, 0)]).left
        #expect(level(held, 0.8, 1.1) > 0.09 && level(held, 1.7, 1.9) < 0.0005)
    }

    /// It keeps the keys that are down when it goes down, and none struck later.
    @Test func sostenutoKeepsOnlyWhatIsHeld() throws {
        let kept = play(try Sampler(font()), seconds: 2, [(0, 0x90, 69, 100), (0.1, 0xB0, 66, 127), (0.4, 0x80, 69, 0), (1.2, 0xB0, 66, 0)]).left
        #expect(level(kept, 0.8, 1.1) > 0.09 && level(kept, 1.7, 1.9) < 0.0005)
        let later = play(try Sampler(font()), seconds: 1.5, [(0, 0xB0, 66, 127), (0.1, 0x90, 69, 100), (0.4, 0x80, 69, 0)]).left
        #expect(level(later, 0.2, 0.4) > 0.09 && level(later, 0.8, 1.0) < 0.0005)
        // The sustain pedal takes over what sostenuto lets go.
        let both = play(try Sampler(font()), seconds: 2, [(0, 0x90, 69, 100), (0.1, 0xB0, 66, 127), (0.2, 0xB0, 64, 127), (0.4, 0x80, 69, 0), (0.6, 0xB0, 66, 0), (1.2, 0xB0, 64, 0)]).left
        #expect(level(both, 0.8, 1.1) > 0.09 && level(both, 1.7, 1.9) < 0.0005)
    }

    @Test func choosesRegionsByKeyAndVelocity() throws {
        let sampler = try Sampler(font { maker in
            maker.samples = [(FontMaker.sine(440, seconds: 2), 44_100, 69, nil), (FontMaker.sine(1000, seconds: 2), 44_100, 69, nil)]
            maker.regions = [[(44, FontMaker.range(0, 79)), (53, 0)], [(44, FontMaker.range(80, 127)), (17, 500), (53, 1)]]
        })
        let sound = play(sampler, seconds: 1.6, [(0, 0x90, 69, 50), (0.7, 0x80, 69, 0), (0.8, 0x90, 69, 100)])
        #expect(abs(frequency(sound.left, 0.1, 0.6) - 440) < 1)
        #expect(abs(frequency(sound.right, 1.0, 1.5) - 1000) < 1)
        #expect(level(sound.left, 1.0, 1.5) < 0.001)
    }

    @Test func loopsForAsLongAsTheKeyIsHeld() throws {
        let sampler = try Sampler(font { maker in
            maker.samples = [(FontMaker.sine(441, seconds: 0.2), 44_100, 69, 2000..<2000 + 4 * 100)]
            maker.regions = [[(54, 1), (38, -2400), (53, 0)]]
        })
        let sound = play(sampler, seconds: 3.2, [(0, 0x90, 69, 100), (2.6, 0x80, 69, 0)]).left
        #expect(abs(frequency(sound, 1.5, 2.5) - 441) < 0.5)
        #expect(level(sound, 3.0, 3.2) < 0.0005)
    }

    /// Streaming must not change a single sample, however the reader thread is scheduled.
    @Test func streamsWhatItWouldHaveHeldInMemory() throws {
        func make(_ limit: Int) throws -> Sampler { try Sampler(font { $0.samples = [((0..<44_100 * 6).map { Int16(truncatingIfNeeded: ($0 &* 7919) % 20_011 - 10_000) }, 44_100, 69, nil)] }, wholeLimit: limit) }
        let messages: [(Double, UInt8, UInt8, UInt8)] = [(0, 0x90, 69, 100), (0.3, 0x90, 72, 80), (1, 0x90, 60, 90)]
        let whole = try make(Sampler.wholeLimit), streamed = try make(0)
        let a = play(whole, seconds: 5, messages), b = play(streamed, seconds: 5, pace: true, messages)
        #expect(streamed.missedFrames == 0)
        #expect(a.left == b.left && a.right == b.right)
        #expect(level(b.left, 4.5, 5) > 0.01)
    }

    /// More notes than there are voices: the newest must still sound, and none may stay behind.
    @Test func survivesMoreNotesThanVoices() throws {
        let sampler = try Sampler(font { $0.regions = [[(38, -6000), (53, 0)], [(38, -6000), (53, 0)]] })
        var messages: [(Double, UInt8, UInt8, UInt8)] = [(0, 0xB0, 64, 127)]
        for n in 0..<1200 { messages.append((Double(n) * 0.002, 0x90 | UInt8(n % 8), UInt8(30 + n % 80), 60)) }
        messages.append((2.6, 0x9F, 69, 127))
        messages += (0..<16).map { (2.9, 0xB0 | UInt8($0), 64, 0) } + (0..<16).map { (2.9, 0xB0 | UInt8($0), 123, 0) }
        let sound = play(sampler, seconds: 4, messages).left
        #expect(level(sound, 2.7, 2.85) > 0.05)
        #expect(level(sound, 3.8, 4.0) < 0.0005)
        #expect(sampler.activeVoices == 0)
    }

    @Test func forgetsQueuedNotesWhenSilenced() throws {
        let sampler = try Sampler(font())
        sampler.send(0x90, 69, 100, delay: 0.2)
        sampler.silence()
        #expect(level(play(sampler, seconds: 0.6, []).left, 0, 0.6) == 0)
        #expect(level(play(sampler, seconds: 0.6, [(0.1, 0x90, 69, 100)]).left, 0.2, 0.5) > 0.09)
    }

    @Test(arguments: [5, 5.25, 6.0.nextDown, 1e6.nextDown]) func staysInsideItsTable(position: Double) {
        let place = Sampler.place(position)
        #expect((0..<512).contains(place.index) && (0...1).contains(place.t))
        #expect(abs(Double(place.whole) + Double(Float(place.index) + place.t) / 512 - position) < 1e-4)
    }

    @Test func refusesOtherFiles() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "not-a-font-\(UUID().uuidString).sf2")
        try Data("hello, this is not a font at all".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(throws: (any Error).self) { try SoundFont(url: url) }
    }
}
