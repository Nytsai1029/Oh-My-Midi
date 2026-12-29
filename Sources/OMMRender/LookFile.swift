import Foundation

extension Look {
    private static let pictureKey = "picture"

    /// The look for someone else, with its picture inside.
    public func packed() throws -> Data {
        guard var entry = try JSONSerialization.jsonObject(with: JSONEncoder().encode(self)) as? [String: Any] else { throw CocoaError(.fileWriteUnknown) }
        if let url = backdrop.flatMap({ Backdrops.shared.url($0.file) }), let picture = try? Data(contentsOf: url) { entry[Self.pictureKey] = picture.base64EncodedString() }
        return try JSONSerialization.data(withJSONObject: entry, options: [.prettyPrinted, .sortedKeys])
    }

    /// Unpacks the picture, too. Without a usable one the look goes on without.
    public init(packed data: Data) throws {
        self = try JSONDecoder().decode(Look.self, from: data)
        guard backdrop != nil else { return }
        let entry = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        if let picture = (entry?[Self.pictureKey] as? String).flatMap({ Data(base64Encoded: $0) }), let file = try? Backdrops.shared.add(picture) { backdrop?.file = file }
        else if Backdrops.shared.url(backdrop!.file).map({ FileManager.default.fileExists(atPath: $0.path) }) != true { backdrop = nil }
    }
}

/// The looks someone saved, as they lie in one file.
public struct LookFile {
    public var looks: [Look] = []
    /// Entries this version cannot read, perhaps because a newer one wrote them. They go back into the file as they were.
    private var unread: [Any] = []

    public init() {}

    public init(_ data: Data) throws {
        guard let entries = try JSONSerialization.jsonObject(with: data) as? [Any] else { throw CocoaError(.fileReadCorruptFile) }
        for entry in entries {
            if let data = try? JSONSerialization.data(withJSONObject: entry, options: .fragmentsAllowed), let look = try? JSONDecoder().decode(Look.self, from: data) { looks.append(look) }
            else { unread.append(entry) }
        }
    }

    public func data() throws -> Data {
        let own = try JSONSerialization.jsonObject(with: JSONEncoder().encode(looks)) as? [Any] ?? []
        return try JSONSerialization.data(withJSONObject: own + unread, options: [.prettyPrinted, .sortedKeys])
    }
}
