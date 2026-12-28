import Foundation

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
