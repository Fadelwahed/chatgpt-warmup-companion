import Foundation

/// "What's new" at the top of Help (app 0.7.14): the newest versions and what changed in each. The words
/// are in the String Catalog, so nothing is downloaded or saved.
public enum WhatsNew {
    public struct Release: Equatable, Sendable {
        public let version: String
        public let lines: [String]

        public var heading: String { "What's new in \(self.version)" }
        public var body: String { self.lines.map { "• \($0)" }.joined(separator: "\n") }
    }

    /// The catalog keys for each version, newest first. At a new version, add it on top and drop the last one
    /// when there would be more than three; a test checks this list against the app's version.
    static let keys: [(version: String, lines: [String])] = [
        ("0.7.14", ["whatsnew.0.7.14.help"]),
        ("0.7.13", ["whatsnew.0.7.13.command", "whatsnew.0.7.13.install"]),
    ]

    public static let releases: [Release] = Self.releases(text: Self.catalogText)

    /// A line whose words are missing is left out, and so is a version with no line left: Help never
    /// shows a key.
    static func releases(text: (String) -> String?) -> [Release] {
        Self.keys.compactMap { version, keys in
            let lines = keys.compactMap(text)
            return lines.isEmpty ? nil : Release(version: version, lines: lines)
        }
    }

    static func catalogText(_ key: String) -> String? {
        guard let value = CatalogText.bundle?.localizedString(forKey: key, value: nil, table: nil) else { return nil }
        return value == key ? nil : value
    }
}
