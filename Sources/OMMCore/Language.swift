import Foundation
import Observation

/// The language of the interface. English texts are the keys; every other language is a `.strings` file in `Languages`.
/// Views that call `tr` follow a change at once.
@Observable public final class Language: @unchecked Sendable {
    public static let shared = Language()

    /// Languages the app speaks, each under its own name.
    public static let all: [(code: String, name: String)] = [
        ("en", "English"), ("zh-Hans", "简体中文"), ("zh-Hant", "繁體中文"), ("ja", "日本語"), ("ko", "한국어"), ("es", "Español"), ("fr", "Français"), ("de", "Deutsch"),
    ]

    public private(set) var code = "en"
    /// The language picked in the app, or nil while it follows the Mac.
    public private(set) var choice: String?

    /// Read from the export's thread as well as from views.
    @ObservationIgnored private var table: [String: String] = [:]
    @ObservationIgnored private let lock = NSLock()
    /// Texts asked for that the current language lacks. For checking.
    @ObservationIgnored public private(set) var missing: Set<String> = []

    private init() {
        // macOS keeps a per-app choice here, whether it was made in the app or in System Settings.
        let own = UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName)?["AppleLanguages"] as? [String]
        choice = own.flatMap { Self.best($0) }
        use(Self.best(Locale.preferredLanguages) ?? "en")
    }

    private static func best(_ preferences: [String]) -> String? { Bundle.preferredLocalizations(from: all.map(\.code), forPreferences: preferences).first }

    /// Picks a language for this app only, or goes back to the Mac's own with nil.
    public func choose(_ code: String?) {
        choice = code
        if let code { UserDefaults.standard.set([code], forKey: "AppleLanguages") } else { UserDefaults.standard.removeObject(forKey: "AppleLanguages") }
        let system = UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)?["AppleLanguages"] as? [String]
        use(code ?? system.flatMap { Self.best($0) } ?? "en")
    }

    /// Shows a language without remembering it.
    public func use(_ code: String) {
        let new = Self.texts(code)
        lock.lock(); table = new; missing = []; lock.unlock()
        self.code = code
    }

    /// Every text of a language, by its English original.
    public static func texts(_ code: String) -> [String: String] {
        NSDictionary(contentsOf: folder.appending(path: "\(code).lproj/Localizable.strings")) as? [String: String] ?? [:]
    }

    private static let folder: URL = {
        // The packaged app keeps them where macOS looks for an app's languages.
        if let packaged = Bundle.main.resourceURL, FileManager.default.fileExists(atPath: packaged.appending(path: "en.lproj/Localizable.strings").path) { return packaged }
        return Bundle.module.resourceURL!.appending(path: "Languages")
    }()

    fileprivate func text(_ key: String, _ context: String?, isOwn: Bool) -> String {
        guard code != "en" else { return key }
        lock.lock(); defer { lock.unlock() }
        if let context, let text = table["\(context):\(key)"] { return text }
        if let text = table[key] { return text }
        // "Daylight 2", "Slap Bass 1"
        if let space = key.lastIndex(of: " "), Int(key[key.index(after: space)...]) != nil, let text = table[String(key[..<space])] { return text + key[space...] }
        if isOwn { missing.insert(key) }
        return key
    }
}

/// A text of the interface in the current language. `context` tells apart English words that mean several things. `%@` in the text takes `values` in turn.
public func tr(_ key: String, in context: String? = nil, _ values: String...) -> String {
    let text = Language.shared.text(key, context, isOwn: true)
    return values.isEmpty ? text : String(format: text, arguments: values)
}

/// The same for names that may be the app's or the user's, such as tracks and looks. Unknown ones stay as they are.
public func trName(_ name: String, in context: String? = nil) -> String { Language.shared.text(name, context, isOwn: false) }

extension Song {
    /// Titles and credits of the pieces that come with the app follow its language. All others are left alone.
    private static let own: Set = ["Prelude in C major, BWV 846", "Canon in D", "J. Pachelbel, arranged", "Composed by Oh My Midi"]
    public var shownTitle: String { Self.own.contains(title) ? tr(title) : title }
    public var shownComposer: String { Self.own.contains(composer) ? tr(composer) : composer }
}
