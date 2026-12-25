import Foundation

/// The command line tool's name, in one place (D41). Help text, printed examples, the install button and
/// the packaged helper all use it. `Package.swift` writes the same name as a literal (a test checks it).
public enum CommandName {
    public static let binary = "warmctl"
}

/// The app's own settings domain and the keys the command also reads. The command is a separate
/// program whose standard settings are its own, so it reads the app's domain by name.
public enum AppSettings {
    public static let suiteName = "local.warmup.menu"
    /// The "Hide account names" switch (Settings › Privacy).
    public static let hideAccountNamesKey = "hideAccountNames"
    /// The problem slot already opened in the app.
    public static let acknowledgedSlotKey = GlanceBuilder.acknowledgedSlotKey
}

/// New strings live in the String Catalog (`Resources/Localizable.xcstrings`, English only), which the
/// app and the command both load (F0b F, D80). SwiftPM's `Bundle.module` looks only beside the main
/// bundle, and a helper in `Warm-up.app/Contents/Helpers` is its own main bundle, so it would stop the
/// program there. Core finds the bundle itself and never stops: a missed lookup shows the key.
public enum CatalogText {
    public static let bundleName = "WarmupMenu_WarmupCore.bundle"
    public static let checkKey = "catalog.check"

    private final class Finder {}

    /// Where the bundle may be, in order: the app's resources, Core's own bundle (tests), beside the
    /// program (a plain build), and the enclosing app's resources for the helper.
    static func candidates(main: Bundle = .main) -> [URL] {
        var urls = [main.resourceURL, Bundle(for: Finder.self).resourceURL, main.bundleURL].compactMap { $0 }
        if let executable = main.executableURL?.resolvingSymlinksInPath() {
            urls.append(contentsOf: Self.helperCandidates(executable: executable))
        }
        return urls.map { $0.appendingPathComponent(Self.bundleName, isDirectory: true) }
    }

    /// `X.app/Contents/Helpers/warmctl` looks in `X.app/Contents/Resources`.
    static func helperCandidates(executable: URL) -> [URL] {
        let folder = executable.deletingLastPathComponent()
        guard folder.path.hasSuffix("/Contents/Helpers") else { return [] }
        return [folder.deletingLastPathComponent().appendingPathComponent("Resources", isDirectory: true)]
    }

    public static let bundle: Bundle? = Self.candidates().lazy.compactMap { Bundle(url: $0) }.first

    /// A check string whose English value differs from its key, so a missed lookup shows the key.
    public static func catalogCheck() -> String {
        guard let bundle = Self.bundle else { return Self.checkKey }
        return String(localized: "catalog.check", bundle: bundle)
    }
}
