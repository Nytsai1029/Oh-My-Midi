import Foundation
import OMMCore
import OMMGrand
@testable import OMMRender
import Testing

@Suite struct LanguageTests {
    private static let english = Language.texts("en")
    private static let sources: String = {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appending(path: "Sources")
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)!.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        return files.compactMap { try? String(contentsOf: $0, encoding: .utf8) }.joined(separator: "\n")
    }()

    private func has(_ key: String, _ context: String? = nil) -> Bool {
        Self.english[context.map { "\($0):\(key)" } ?? key] != nil || Self.english[key] != nil || Self.english[key.replacing(#/ \d+$/#, with: "")] != nil
    }

    @Test(arguments: Language.all.map(\.code)) func isComplete(code: String) {
        let texts = Language.texts(code)
        #expect(Set(texts.keys) == Set(Self.english.keys))
        for (key, text) in texts {
            #expect(!text.isEmpty)
            #expect(text.components(separatedBy: "%@").count == key.components(separatedBy: "%@").count, "\(key)")
        }
    }

    @Test func coversEveryTextInTheCode() {
        for match in Self.sources.matches(of: #/\btr\((?:\w+ \? )?"((?:[^"\\]|\\.)+)"(?: : "((?:[^"\\]|\\.)+)")?(?:, in: "(\w+)")?/#) {
            #expect(has(String(match.1), match.3.map(String.init)), "\(match.1)")
            if let other = match.2 { #expect(has(String(other), match.3.map(String.init)), "\(other)") }
        }
        for match in Self.sources.matches(of: #/Problem\(text: "([^"]+)"/#) { #expect(has(String(match.1)), "\(match.1)") }
    }

    @Test func coversEveryNameInTheLibraries() {
        for kind in SceneKind.allCases {
            #expect(has(kind.name, "scene"))
            for spec in Schema.all(for: kind) {
                #expect(has(spec.name, kind.rawValue), "\(spec.name)")
                for option in spec.options { #expect(has(option, kind.rawValue), "\(option)") }
            }
        }
        for name in ColorMapping.allCases.map(\.name) + Mood.allCases.map(\.name) + WordItem.Face.allCases.map({ $0.rawValue.capitalized }) { #expect(has(name), "\(name)") }
        for name in LookLibrary.builtIn.map(\.name) + LookLibrary.palettes.map(\.name) { #expect(has(name, "look"), "\(name)") }
        for name in PianoCamera.places.map(\.name) { #expect(has(name, "camera"), "\(name)") }
        for name in Signal.allCases.map(\.name) { #expect(has(name, "signal"), "\(name)") }
        for name in GeneralMIDI.names { #expect(has(name, "instrument"), "\(name)") }
    }

    @Test func changesAtOnce() {
        let language = Language.shared
        defer { language.choose(nil) }
        language.choose("ja")
        #expect(language.choice == "ja" && tr("Save") == "保存")
        #expect(tr("Bar %@", "7") == "7小節目")
        // The same word in two places, numbered names, and names of the user's own.
        #expect(tr("Bass", in: "signal") == "低音" && tr("Bass") == "ベース")
        #expect(trName("Daylight 2", in: "look") == "日ざし 2" && trName("My look 2", in: "look") == "My look 2")
        language.choose("en")
        #expect(tr("Save") == "Save" && tr("Bar %@", "7") == "Bar 7")
        language.choose(nil)
        #expect(language.choice == nil)
    }

    /// Texts no one shows any more should not be left for translators.
    @Test func hasNoLeftovers() {
        // Moods and typefaces take their names from their cases.
        let words = Set(Self.sources.matches(of: #/\w+/#).map { $0.0.capitalized })
        for key in Self.english.keys {
            let plain = key.contains(#/:\S/#) ? String(key.split(separator: ":", maxSplits: 1)[1]) : key
            #expect(words.contains(plain) || Self.sources.contains("\"\(plain)\"") || Self.sources.contains("\"\(plain) "), "\(key)")
        }
    }
}
