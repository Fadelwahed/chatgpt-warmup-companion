import Foundation

// F0b A (CLI 0): what `warmctl status`, `doctor`, `version` and `reads` print. WarmupCLI parses the
// arguments and hands the side effects in (pmset read, signature, files); every decision and text is
// here. Only the answer goes to standard output; diagnostics to standard error. No network, no
// question, no Keychain, no sign-in.

/// What one command prints and its exit code (CLI-SPEC).
public struct CommandOutput: Sendable, Equatable {
    public var stdout: String
    public var stderr: String?
    public var code: Int32

    public init(stdout: String, stderr: String? = nil, code: Int32) {
        self.stdout = stdout
        self.stderr = stderr
        self.code = code
    }

    public static let success: Int32 = 0
    public static let failure: Int32 = 1
    public static let usage: Int32 = 64
    public static let unavailable: Int32 = 69
}

/// The global flags.
public struct OutputOptions: Sendable, Equatable {
    public var json: Bool
    public var pretty: Bool
    public var redact: Bool

    public init(json: Bool = false, pretty: Bool = false, redact: Bool = false) {
        self.json = json
        self.pretty = pretty
        self.redact = redact
    }
}

/// Every location the app reads and keeps, under one home folder. The command takes the home from
/// `HOME` (so a temporary home in tests and proofs is honoured), else the account's own home.
public struct CommandLocations: Sendable, Equatable {
    public let home: String
    /// True when `home` is the account's own home: the settings are then read from the app's domain
    /// by name; otherwise from the plist file under `home`.
    public let isAccountHome: Bool
    /// The account's own home, kept so a run under another home can leave it alone (PATH entries).
    public let accountHome: String?

    public init(home: String, isAccountHome: Bool, accountHome: String? = nil) {
        self.home = home
        self.isAccountHome = isAccountHome
        self.accountHome = accountHome
    }

    /// A `HOME` that is set but empty or relative gives nil (exit 69): a run meant to be kept apart must
    /// never fall back to the account's real home.
    public static func resolve(environment: [String: String], accountHome: String?) -> CommandLocations? {
        if let given = environment["HOME"], !given.hasPrefix("/") { return nil }
        guard let raw = environment["HOME"] ?? accountHome, raw.hasPrefix("/") else { return nil }
        let home = raw.count > 1 && raw.hasSuffix("/") ? String(raw.dropLast()) : raw
        return CommandLocations(home: home, isAccountHome: home == accountHome, accountHome: accountHome)
    }

    /// The folders searched for tools: `PATH`, then the usual install folders. Under another home, a
    /// `PATH` entry inside the account's own home is left out, so nothing there is looked at.
    public func toolSearchPath(path: String?) -> [String] {
        let fromPath = (path ?? "").split(separator: ":").map(String.init).filter { entry in
            guard !self.isAccountHome, let own = self.accountHome, own != "/" else { return true }
            return entry != own && !entry.hasPrefix(own + "/")
        }
        let extra = ["/opt/homebrew/bin", "/usr/local/bin", self.home + "/.local/bin"]
        var seen = Set<String>()
        return (fromPath + extra).filter { $0.hasPrefix("/") && seen.insert($0).inserted }
    }

    public var appFolder: URL {
        URL(fileURLWithPath: self.home, isDirectory: true)
            .appendingPathComponent("Library/Application Support/\(AppSettings.suiteName)", isDirectory: true)
    }

    public var settingsFile: String { self.home + "/Library/Preferences/\(AppSettings.suiteName).plist" }

    /// The app's own files, by name, with what each holds.
    public static let appFiles: [(name: String, holds: String)] = [
        ("engine-binding.json", "the engine connection"),
        (SavedStatus.fileName, "the last status the app read"),
        ("account-names.json", "account nicknames"),
        ("reviewed-sends.json", "sends marked reviewed"),
        ("usage-log.json", "usage seen at send time (60 days)"),
        ("sleep-journal.json", "when the Mac slept and woke (14 days)"),
        ("pending-alerts.json", "notifications not yet shown"),
    ]

    public var bindingStore: BindingStore { BindingStore(directory: self.appFolder) }
    public var snapshotStore: StatusSnapshotStore { StatusSnapshotStore(directory: self.appFolder) }
    public var namesStore: AccountNamesStore { AccountNamesStore(directory: self.appFolder) }
    public var reviewedStore: ReviewedSendsStore { ReviewedSendsStore(directory: self.appFolder) }
}

/// The two app settings the command honours, read at print time.
public struct CommandSettings: Sendable, Equatable {
    public var hideAccountNames: Bool
    public var acknowledgedSlot: String?

    public init(hideAccountNames: Bool = false, acknowledgedSlot: String? = nil) {
        self.hideAccountNames = hideAccountNames
        self.acknowledgedSlot = acknowledgedSlot
    }

    /// From the app's settings domain (`UserDefaults(suiteName: "local.warmup.menu")`) for the account's
    /// own home; from the plist under another home, so a temporary home never reads the real settings.
    public static func load(_ locations: CommandLocations) -> CommandSettings {
        guard locations.isAccountHome else { return Self.load(plist: locations.settingsFile) }
        guard let defaults = UserDefaults(suiteName: AppSettings.suiteName) else { return CommandSettings() }
        return CommandSettings(
            hideAccountNames: defaults.bool(forKey: AppSettings.hideAccountNamesKey),
            acknowledgedSlot: defaults.string(forKey: AppSettings.acknowledgedSlotKey))
    }

    /// `UserDefaults` does not read a suite by file path, so another home's plist is read directly.
    static let plistLimit = 1 << 20

    static func load(plist path: String) -> CommandSettings {
        guard let data = FileManager.default.contents(atPath: path), data.count <= Self.plistLimit,
            let values = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return CommandSettings() }
        return CommandSettings(
            hideAccountNames: values[AppSettings.hideAccountNamesKey] as? Bool ?? false,
            acknowledgedSlot: values[AppSettings.acknowledgedSlotKey] as? String)
    }
}

/// Hides private words in what a command prints, when `--redact` is given or the app's "Hide account names"
/// switch is on. The outputs are built from the app's own words, checked values ("Account 1", "live", a
/// version) and paths. Only paths and the certificate's name can be private, so those fields are hidden
/// (`path`) before the text is put together, and no other value changes: a nickname that happens to be
/// "live" never rewrites a status. `apply` is a last net under both.
public struct Redactor: Sendable, Equatable {
    let active: Bool
    let home: String
    let replacements: [(String, String)]

    public static func == (lhs: Redactor, rhs: Redactor) -> Bool {
        lhs.active == rhs.active && lhs.home == rhs.home
            && lhs.replacements.map(\.0) == rhs.replacements.map(\.0)
            && lhs.replacements.map(\.1) == rhs.replacements.map(\.1)
    }

    /// `order` is the accounts in status order; `names` their nicknames.
    public init(order: [String], names: AccountNames, home: String = "", active: Bool) {
        self.active = active
        self.home = home
        guard active else {
            self.replacements = []
            return
        }
        var pairs: [(String, String)] = []
        for (index, account) in order.enumerated() {
            let label = "Account \(index + 1)"
            pairs.append((account, label))
            if let nickname = names.nickname(for: account) { pairs.append((nickname, label)) }
        }
        for (account, nickname) in names.names where !order.contains(account) {
            pairs.append((account, "Account"))
            pairs.append((nickname, "Account"))
        }
        // Longest first, so a name that contains another is replaced whole.
        self.replacements = pairs.filter { !$0.0.isEmpty }.sorted { $0.0.count > $1.0.count }
    }

    static let hiddenFolder = "(folder hidden)"
    static let hiddenEmail = "(email hidden)"
    static let hiddenAccount = "(account hidden)"

    /// The only folders shown by name. Anything else inside them is hidden: "/usr/local/Client/bin" says as
    /// much about a person as "Client" in the home folder does.
    static let knownFolders: Set<String> = [
        "/usr/bin", "/bin", "/usr/sbin", "/sbin", "/usr/local/bin", "/usr/local/sbin", "/opt/homebrew/bin",
        "/opt/homebrew/sbin", "/opt/local/bin", "/opt/local/sbin",
    ]
    /// Shown as "/usr/local/…" for an unknown folder inside; the longest one first.
    static let knownRoots = ["/opt/homebrew", "/usr/local", "/opt/local", "/Library", "/System", "/usr", "/opt"]
    /// The programs a command names inside a known folder.
    static let knownTools: Set<String> = ["node", "codex", "claude"]
    /// Homebrew's own folder for Node: "/opt/homebrew/opt/node@22/bin", "…/Cellar/node@22/22.21.1/bin".
    static let nodeFolder = try! NSRegularExpression(
        pattern: #"^/(?:opt/homebrew|usr/local)/(?:opt|Cellar)/node(?:@[0-9]+)?(?:/[0-9]+(?:[._][0-9]+)*)?/bin$"#)

    /// The same, under the home folder: Warm-up's own files and the usual folder for commands.
    static let knownHomePaths: Set<String> = {
        let folder = "/Library/Application Support/\(AppSettings.suiteName)"
        return Set(
            [folder, "/Library/Preferences/\(AppSettings.suiteName).plist", "/.local/bin"]
                + CommandLocations.appFiles.map { folder + "/" + $0.name }
                + Self.knownTools.map { "/.local/bin/" + $0 })
    }()

    static func isKnownFolder(_ path: String) -> Bool {
        Self.knownFolders.contains(path)
            || Self.nodeFolder.firstMatch(in: path, range: NSRange(path.startIndex..., in: path)) != nil
    }

    /// One path as it may be shown: whole only when every part of it is known, else its known start and "…".
    public func path(_ path: String) -> String {
        guard self.active else { return path }
        if path.split(separator: "/").contains("..") { return Self.hiddenFolder }
        if !self.home.isEmpty, self.home != "/", path == self.home || path.hasPrefix(self.home + "/") {
            let rest = String(path.dropFirst(self.home.count))
            return Self.knownHomePaths.contains(rest) ? "$HOME" + rest : "$HOME/…"
        }
        let parts = path as NSString
        if Self.isKnownFolder(path) { return path }
        if Self.knownTools.contains(parts.lastPathComponent), Self.isKnownFolder(parts.deletingLastPathComponent) {
            return path
        }
        return Self.knownRoots.first { path.hasPrefix($0 + "/") }.map { $0 + "/…" } ?? Self.hiddenFolder
    }

    /// Shapes that are private wherever they appear, and that none of the app's own words has.
    static let privateShapes: [(pattern: NSRegularExpression, shown: String)] = [
        (try! NSRegularExpression(pattern: #"[\p{L}\p{N}._%+'-]+@(?:[\p{L}\p{N}-]+\.)+\p{L}{2,}"#), Self.hiddenEmail),
        (try! NSRegularExpression(pattern: #"/(?:Users|Volumes)/[^\s"',;:)]+"#), Self.hiddenFolder),
        (try! NSRegularExpression(pattern: #"(?<![\p{L}\p{N}_])enr_[A-Za-z0-9_-]+"#), Self.hiddenAccount),
    ]

    static func hideShapes(_ text: String) -> String {
        Self.privateShapes.reduce(text) { result, shape in
            shape.pattern.stringByReplacingMatches(
                in: result, range: NSRange(result.startIndex..., in: result),
                withTemplate: NSRegularExpression.escapedTemplate(for: shape.shown))
        }
    }

    /// For a message in free text, never for a reply: names, then the private shapes. Names replace whole
    /// words only, so a short nickname ("A", "ok") never changes part of another word.
    public func apply(_ text: String) -> String {
        guard self.active else { return text }
        let named = self.replacements.reduce(text) { result, pair in
            let name = NSRegularExpression.escapedPattern(for: pair.0)
            let pattern = "(?<![\\p{L}\\p{N}_])" + name + "(?![\\p{L}\\p{N}_])"
            guard let regex = try? NSRegularExpression(pattern: pattern) else { return result }
            return regex.stringByReplacingMatches(
                in: result, range: NSRange(result.startIndex..., in: result),
                withTemplate: NSRegularExpression.escapedTemplate(for: pair.1))
        }
        return Self.hideShapes(named)
    }

    /// The last net. A reply loses only the private shapes; the message beside it loses names too.
    public func apply(_ output: CommandOutput) -> CommandOutput {
        guard self.active else { return output }
        return CommandOutput(
            stdout: Self.hideShapes(output.stdout), stderr: output.stderr.map(self.apply), code: output.code)
    }
}

/// Everything a command needs, read once before it runs.
public struct CommandContext: Sendable {
    public let locations: CommandLocations
    public let settings: CommandSettings
    public let binding: Result<EngineBinding, BindingIssue>
    public let saved: SavedStatus?
    public let names: AccountNames
    public let reviewed: ReviewedSends
    public let now: Date
    /// The Mac's own zone, for "as of" lines and ISO times.
    public let zone: TimeZone
    public let app: AppInfo
    /// Folders searched for tools (`PATH` and the usual install folders). Nothing found is run.
    public let searchPath: [String]

    public init(
        locations: CommandLocations, settings: CommandSettings, binding: Result<EngineBinding, BindingIssue>,
        saved: SavedStatus?, names: AccountNames = AccountNames(), reviewed: ReviewedSends = ReviewedSends(),
        now: Date, zone: TimeZone, app: AppInfo, searchPath: [String]
    ) {
        self.locations = locations
        self.settings = settings
        self.binding = binding
        // One check for every command: a saved status that cannot be trusted counts as none.
        self.saved = saved.flatMap { $0.isUsable(now: now) ? $0 : nil }
        self.names = names
        self.reviewed = reviewed
        self.now = now
        self.zone = zone
        self.app = app
        self.searchPath = searchPath
    }

    /// Reads the binding, snapshot, nicknames, reviewed sends and settings under `locations`.
    public static func load(
        locations: CommandLocations, now: Date = Date(), zone: TimeZone = .current, app: AppInfo,
        environment: [String: String]
    ) -> CommandContext {
        let binding: Result<EngineBinding, BindingIssue>
        do { binding = .success(try locations.bindingStore.load()) } catch { binding = .failure(error) }
        let search = locations.toolSearchPath(path: environment["PATH"])
        return CommandContext(
            locations: locations, settings: CommandSettings.load(locations), binding: binding,
            saved: locations.snapshotStore.load(), names: locations.namesStore.load(),
            reviewed: locations.reviewedStore.load(), now: now, zone: zone, app: app, searchPath: search)
    }

    /// Names are hidden with `--redact` or the app's switch. `live` is the status just read, when one was:
    /// its accounts can differ from the saved ones.
    public func redactor(_ options: OutputOptions, live: EngineStatus? = nil) -> Redactor {
        Redactor(
            order: (live ?? self.saved?.status)?.accounts.map(\.enrollmentId) ?? [], names: self.names,
            home: self.locations.home, active: options.redact || self.settings.hideAccountNames)
    }

    public func iso(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = self.zone
        return formatter.string(from: date)
    }

    public func iso(milliseconds: Int) -> String { self.iso(Date(timeIntervalSince1970: Double(milliseconds) / 1000)) }
}

/// The app this copy of the command sits in, when it does.
public struct AppInfo: Sendable, Equatable {
    public let version: String?
    public let build: String?
    public let bundlePath: String?
    /// True when the command sits in an app folder whose Info.plist is missing, unreadable or not Warm-up's.
    public let damaged: Bool

    public init(version: String?, build: String?, bundlePath: String?, damaged: Bool = false) {
        self.version = version
        self.build = build
        self.bundlePath = bundlePath
        self.damaged = damaged
    }

    public static let outside = AppInfo(version: nil, build: nil, bundlePath: nil)

    /// The daily app and the one for Instruments, as `package_app.sh` names them. No other name counts.
    static let identifiers: Set<String> = [AppSettings.suiteName, AppSettings.suiteName + ".profiling"]

    /// The app around an executable given by its real path. The place alone decides whether there is one, so
    /// an app that lost its Info.plist is damaged, never "outside".
    public static func around(executable: URL) -> AppInfo {
        let folder = executable.deletingLastPathComponent()
        guard folder.path.hasSuffix("/Contents/Helpers") else { return .outside }
        let contents = folder.deletingLastPathComponent()
        let bundle = contents.deletingLastPathComponent().path
        guard let data = FileManager.default.contents(atPath: contents.appendingPathComponent("Info.plist").path),
            let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
            let identifier = info["CFBundleIdentifier"] as? String, Self.identifiers.contains(identifier)
        else { return AppInfo(version: nil, build: nil, bundlePath: bundle, damaged: true) }
        return AppInfo(
            version: info["CFBundleShortVersionString"] as? String, build: info["CFBundleVersion"] as? String,
            bundlePath: bundle)
    }
}

/// Shared JSON encoding: one object with `schemaVersion: 1`, sorted keys, compact unless `--pretty`.
enum CommandJSON {
    static let schemaVersion = 1

    static func encode<Value: Encodable>(_ value: Value, pretty: Bool) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting =
            pretty ? [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes] : [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(value) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }
}

// MARK: - status

public enum StatusCommand {
    /// Where the printed state came from.
    public enum Source: String, Codable, Sendable { case snapshot, live }

    public struct JSONReply: Codable, Sendable, Equatable {
        public let schemaVersion: Int
        public let source: Source
        /// When the state was read, ISO 8601 with the zone.
        public let readAt: String
        public let ageSeconds: Int
        public let status: StatusCLI.Report
    }

    public static let readNowLine = "read now"
    /// Said in the help of plain `status`, because reading live starts the engine (D64).
    public static let savedHelp =
        "Prints the app's saved status whatever its age. When there is no saved status it can use, it reads live "
        + "once, as --fresh does, and says \"read now\". Exit 0 means a state was printed, not that all is clear; "
        + "69 means it could not be read."
    public static let freshHelp =
        "Read live now. This starts the engine read-only (status, schedule inspect and history): it looks at "
        + "the background job with launchctl print and checks router compatibility. It sends nothing."

    /// "as of 10:42" today (in the Mac's zone), "as of 4 Dec 18:20" on another day, with the year when it
    /// is not this year.
    public static func ageLine(readAt: Date, now: Date, zone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = zone
        let sameYear = calendar.component(.year, from: readAt) == calendar.component(.year, from: now)
        formatter.dateFormat =
            calendar.isDate(readAt, inSameDayAs: now) ? "HH:mm" : sameYear ? "d MMM HH:mm" : "d MMM yyyy HH:mm"
        return "as of " + formatter.string(from: readAt)
    }

    /// Prints the saved snapshot whatever its age, for the binding's installation. Reads live (and
    /// says "read now") only with `fresh`, or when no snapshot can be used: missing, unreadable, not
    /// trusted (`SavedStatus.isUsable`) or of another installation (D64). 0 when a state was printed, 69
    /// when it could not be read (D41).
    public static func run(
        _ context: CommandContext, reader: LiveStatusReader?, fresh: Bool, options: OutputOptions
    ) async -> CommandOutput {
        guard case let .success(binding) = context.binding else {
            return CommandOutput(stdout: "", stderr: StatusCLI.unreadableMessage, code: CommandOutput.unavailable)
        }
        if !fresh, let saved = context.saved, saved.installationId == binding.installationId {
            let readAt = Date(timeIntervalSince1970: Double(saved.readAt) / 1000)
            let output = Self.print(
                saved.snapshot, source: .snapshot, readAt: readAt, context: context, options: options)
            return context.redactor(options).apply(output)
        }
        let snapshot = await reader?.read()
        let output = Self.print(snapshot, source: .live, readAt: context.now, context: context, options: options)
        return context.redactor(options, live: snapshot?.status).apply(output)
    }

    /// One renderer (`StatusCLI.render`), rendered as of `readAt`, under the age line.
    static func print(
        _ snapshot: StatusCLI.Snapshot?, source: Source, readAt: Date, context: CommandContext,
        options: OutputOptions
    ) -> CommandOutput {
        let rendered = StatusCLI.render(
            snapshot, json: options.json, now: readAt, acknowledgedSlot: context.settings.acknowledgedSlot,
            reviewed: context.reviewed)
        guard rendered.code != StatusCLI.exitUnreadable else {
            return CommandOutput(
                stdout: "", stderr: rendered.stderr ?? StatusCLI.unreadableMessage, code: CommandOutput.unavailable)
        }
        let age = max(0, Int(context.now.timeIntervalSince(readAt).rounded(.down)))
        if options.json {
            guard let report = try? JSONDecoder().decode(StatusCLI.Report.self, from: rendered.stdout) else {
                return CommandOutput(stdout: "", stderr: StatusCLI.uncheckedMessage, code: CommandOutput.unavailable)
            }
            let reply = JSONReply(
                schemaVersion: CommandJSON.schemaVersion, source: source, readAt: context.iso(readAt), ageSeconds: age,
                status: report)
            return CommandOutput(
                stdout: CommandJSON.encode(reply, pretty: options.pretty) + "\n", code: CommandOutput.success)
        }
        let first =
            source == .live ? Self.readNowLine : Self.ageLine(readAt: readAt, now: context.now, zone: context.zone)
        return CommandOutput(
            stdout: first + "\n" + String(decoding: rendered.stdout, as: UTF8.self), code: CommandOutput.success)
    }
}

// MARK: - tools

/// A tool the command looks for. Found means an executable file in the search path; nothing is run.
public struct FoundTool: Codable, Sendable, Equatable {
    public let name: String
    public let path: String?

    public static func find(_ name: String, in search: [String]) -> FoundTool {
        let path = search.map { $0 + "/" + name }.first { path in
            var isFolder: ObjCBool = false
            // An executable folder is not a program.
            return FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) && !isFolder.boolValue
                && FileManager.default.isExecutableFile(atPath: path)
        }
        return FoundTool(name: name, path: path)
    }
}

// MARK: - version

public enum VersionCommand {
    /// The command's own version; `package_app.sh` stamps the same number on the app (a test checks it).
    public static let version = "0.7.14"

    public struct JSONReply: Codable, Sendable, Equatable {
        public let schemaVersion: Int
        public let command: String
        public let commandVersion: String
        public let appVersion: String?
        public let appBuild: String?
        public let engineVersion: String?
        public let engineBuild: String?
        public let tools: [FoundTool]
    }

    public static func run(_ context: CommandContext, options: OutputOptions) -> CommandOutput {
        let binding = try? context.binding.get()
        // The engine version comes only from a status reply of the bound installation.
        let saved = context.saved.flatMap { $0.installationId == binding?.installationId ? $0 : nil }
        let engineVersion = saved?.engineVersion
        let tools = [
            FoundTool(name: "node", path: binding?.nodePath),
            FoundTool.find("codex", in: context.searchPath), FoundTool.find("claude", in: context.searchPath),
        ].map { FoundTool(name: $0.name, path: $0.path.map(context.redactor(options).path)) }
        if options.json {
            let reply = JSONReply(
                schemaVersion: CommandJSON.schemaVersion, command: CommandName.binary, commandVersion: Self.version,
                appVersion: context.app.version, appBuild: context.app.build, engineVersion: engineVersion,
                engineBuild: binding?.engineBuild, tools: tools)
            return context.redactor(options).apply(
                CommandOutput(
                    stdout: CommandJSON.encode(reply, pretty: options.pretty) + "\n", code: CommandOutput.success))
        }
        var lines = ["\(CommandName.binary) \(Self.version)"]
        if let version = context.app.version {
            lines.append("app: \(version)" + (context.app.build.map { " (build \($0))" } ?? ""))
        } else {
            lines.append(
                context.app.bundlePath == nil ? "app: not inside Warm-up.app" : "app: version could not be read")
        }
        lines.append("engine: " + (engineVersion ?? StatusCLI.unknownText))
        if let build = binding?.engineBuild { lines.append("engine build: \(build)") }
        for tool in tools {
            // Node is the path the engine connection names, not a search.
            let label = tool.name == "node" ? "node (engine connection)" : tool.name
            lines.append("\(label): \(tool.path ?? "not found")")
        }
        return context.redactor(options).apply(
            CommandOutput(stdout: lines.joined(separator: "\n") + "\n", code: CommandOutput.success))
    }
}

// MARK: - reads

public enum ReadsCommand {
    public struct Location: Codable, Sendable, Equatable {
        public let path: String
        public let what: String
        public let kept: Bool
    }

    public struct Program: Codable, Sendable, Equatable {
        public let command: String
        public let what: String
    }

    public struct JSONReply: Codable, Sendable, Equatable {
        public let schemaVersion: Int
        public let locations: [Location]
        public let programs: [Program]
    }

    public static func locations(_ context: CommandContext) -> [Location] {
        let folder = context.locations.appFolder.path
        var rows = [Location(path: folder, what: "Warm-up's private folder (folder 700, files 600)", kept: true)]
        rows += CommandLocations.appFiles.map { Location(path: folder + "/" + $0.name, what: $0.holds, kept: true) }
        rows.append(
            Location(
                path: context.locations.settingsFile, what: "the app's settings (\(AppSettings.suiteName))", kept: true)
        )
        if case let .success(binding) = context.binding {
            rows.append(Location(path: binding.nodePath, what: "Node, which runs the engine (read only)", kept: false))
            rows.append(Location(path: binding.scriptDirectory, what: "the engine's files (read only)", kept: false))
        }
        // `version` and `doctor` look for codex and claude here: only whether the file exists.
        rows += context.searchPath.map {
            Location(path: $0, what: "searched for codex and claude (looked up, not opened)", kept: false)
        }
        return rows
    }

    public static let programs: [Program] = [
        Program(command: "/usr/bin/pmset -g sched", what: "booked wakes, read only (the app and doctor)"),
        Program(
            command: "the engine: status, schedule inspect, history",
            what: "read only (the app, and status when it reads live)"),
    ]

    public static func run(_ context: CommandContext, options: OutputOptions) -> CommandOutput {
        let redactor = context.redactor(options)
        let rows = Self.locations(context).map {
            Location(path: redactor.path($0.path), what: $0.what, kept: $0.kept)
        }
        if options.json {
            let reply = JSONReply(schemaVersion: CommandJSON.schemaVersion, locations: rows, programs: Self.programs)
            return redactor.apply(
                CommandOutput(
                    stdout: CommandJSON.encode(reply, pretty: options.pretty) + "\n", code: CommandOutput.success))
        }
        var lines = ["Warm-up reads and keeps:"]
        lines += rows.map { "  \($0.path): \($0.what)" }
        lines.append("Programs it runs:")
        lines += Self.programs.map { "  \($0.command): \($0.what)" }
        return redactor.apply(
            CommandOutput(stdout: lines.joined(separator: "\n") + "\n", code: CommandOutput.success))
    }
}

// MARK: - doctor

public enum DoctorCommand {
    public struct Check: Codable, Sendable, Equatable {
        public let name: String
        /// True when nothing is wrong. A check that applies but could not be made is never ok.
        public let ok: Bool
        public let text: String
        public let fix: String?
        /// True when nothing was checked, so the text says why; absent otherwise.
        public let notChecked: Bool?

        init(name: String, ok: Bool, text: String, fix: String?, notChecked: Bool? = nil) {
            self.name = name
            self.ok = ok
            self.text = text
            self.fix = fix
            self.notChecked = notChecked
        }
    }

    public struct Wakes: Codable, Sendable, Equatable {
        /// False when `pmset` could not be read; nothing else is then known.
        public let read: Bool
        /// The latest day with a booked wake (yyyy-MM-dd, Mac local).
        public let lastBookedDay: String?
        /// Planned warm-ups with no wake booked before them, ISO 8601 with the zone.
        public let unbooked: [String]
    }

    public struct JSONReply: Codable, Sendable, Equatable {
        public let schemaVersion: Int
        public let ok: Bool
        public let checks: [Check]
        public let wakes: Wakes
    }

    public static let wakesUnreadable = "could not be read"
    public static let expectedSigner = "Warm-up Dev"

    /// The facts doctor checks that come from outside Core.
    public struct Probes: Sendable {
        /// `pmset -g sched` output; nil when the read failed or timed out.
        public let pmset: String?
        /// The signing certificate's name of the app this copy sits in; nil when unsigned or unreadable.
        public let signer: String?

        public init(pmset: String?, signer: String?) {
            self.pmset = pmset
            self.signer = signer
        }
    }

    public static func run(_ context: CommandContext, probes: Probes, options: OutputOptions) -> CommandOutput {
        let wakes = Self.wakes(context, pmset: probes.pmset)
        let redactor = context.redactor(options)
        let shown = redactor.path
        var checks =
            Self.engineChecks(context) + Self.toolChecks(context, shown: shown)
            + Self.folderChecks(context, shown: shown)
        checks.append(Self.wakeCheck(wakes, context: context))
        checks.append(Self.signatureCheck(context, signer: probes.signer, hidden: redactor.active))
        checks.append(Self.stringsCheck(CatalogText.catalogCheck()))
        let ok = checks.allSatisfy(\.ok)
        let code = ok ? CommandOutput.success : CommandOutput.failure
        let output: CommandOutput
        if options.json {
            let reply = JSONReply(schemaVersion: CommandJSON.schemaVersion, ok: ok, checks: checks, wakes: wakes)
            output = CommandOutput(stdout: CommandJSON.encode(reply, pretty: options.pretty) + "\n", code: code)
        } else {
            var lines: [String] = []
            for check in checks {
                lines.append("\(Self.mark(check)) \(check.name): \(check.text)")
                if let fix = check.fix, !check.ok { lines.append("    Fix: \(fix)") }
            }
            lines.append(Self.summary(checks))
            output = CommandOutput(stdout: lines.joined(separator: "\n") + "\n", code: code)
        }
        return redactor.apply(output)
    }

    static func mark(_ check: Check) -> String { check.notChecked == true ? "?" : check.ok ? "✓" : "!" }

    /// Never "no problems" alone when something was not checked.
    static func summary(_ checks: [Check]) -> String {
        let problems = checks.filter { !$0.ok && $0.notChecked != true }.count
        let open = checks.filter { $0.notChecked == true }.map(\.name)
        let found = problems == 0 ? "No problems found" : "Problems found: \(problems)"
        return found + (open.isEmpty ? "." : ". Not checked: \(open.joined(separator: ", ")).")
    }

    static let reconnectFix = "Open Warm-up › Settings › Advanced and reconnect the engine."

    static func engineChecks(_ context: CommandContext) -> [Check] {
        switch context.binding {
        case let .failure(issue):
            return [Check(name: "engine connection", ok: false, text: issue.description, fix: Self.reconnectFix)]
        case let .success(binding):
            var checks = [Check(name: "engine connection", ok: true, text: "found", fix: nil)]
            if let issue = BindingVerifier.checkFiles(nodePath: binding.nodePath, scriptPath: binding.scriptPath) {
                checks.append(
                    Check(name: "Node and the engine", ok: false, text: issue.description, fix: Self.reconnectFix))
            } else if let issue = BindingVerifier.verifyLaunch(binding) {
                checks.append(
                    Check(name: "Node and the engine", ok: false, text: issue.description, fix: Self.reconnectFix))
            } else {
                checks.append(Check(name: "Node and the engine", ok: true, text: "found and unchanged", fix: nil))
            }
            return checks
        }
    }

    /// `codex` and `claude` are reported, never required yet.
    static func toolChecks(_ context: CommandContext, shown: (String) -> String = { $0 }) -> [Check] {
        ["codex", "claude"].map { name in
            let tool = FoundTool.find(name, in: context.searchPath)
            return Check(name: name, ok: true, text: tool.path.map { "found at \(shown($0))" } ?? "not found", fix: nil)
        }
    }

    /// Warm-up's own folder must be 700 and each of its files 600, owned by this user, and not links.
    static func folderChecks(_ context: CommandContext, shown: (String) -> String = { $0 }) -> [Check] {
        let folder = context.locations.appFolder.path
        var info = stat()
        guard lstat(folder, &info) == 0 else {
            if let reason = Self.uncheckedReason(errno) {
                return [Check(name: "private folder", ok: false, text: reason, fix: nil, notChecked: true)]
            }
            return [Check(name: "private folder", ok: false, text: "missing: \(shown(folder))", fix: Self.reconnectFix)]
        }
        guard (info.st_mode & S_IFMT) == S_IFDIR, info.st_uid == getuid() else {
            return [Check(name: "private folder", ok: false, text: "not a folder of yours: \(shown(folder))", fix: nil)]
        }
        var checks: [Check] = []
        let mode = info.st_mode & 0o777
        checks.append(
            mode == 0o700
                ? Check(name: "private folder", ok: true, text: "700", fix: nil)
                : Check(
                    name: "private folder", ok: false, text: String(format: "%o, should be 700", mode),
                    fix: "chmod 700 \"\(shown(folder))\""))
        for file in CommandLocations.appFiles {
            let path = folder + "/" + file.name
            var fileInfo = stat()
            guard lstat(path, &fileInfo) == 0 else {
                // Not there is fine: the app makes each file when it needs it.
                if let reason = Self.uncheckedReason(errno) {
                    checks.append(Check(name: file.name, ok: false, text: reason, fix: nil, notChecked: true))
                }
                continue
            }
            let fileMode = fileInfo.st_mode & 0o777
            if (fileInfo.st_mode & S_IFMT) != S_IFREG || fileInfo.st_uid != getuid() {
                checks.append(Check(name: file.name, ok: false, text: "not a regular file of yours", fix: nil))
            } else if fileMode != 0o600 {
                checks.append(
                    Check(
                        name: file.name, ok: false, text: String(format: "%o, should be 600", fileMode),
                        fix: "chmod 600 \"\(shown(path))\""))
            }
        }
        return checks
    }

    /// Why a file could not be looked at; nil when it is simply not there.
    static func uncheckedReason(_ code: Int32) -> String? {
        code == ENOENT ? nil : "could not be checked: " + String(cString: strerror(code))
    }

    /// The saved status to judge wakes by: only one of the connected engine installation.
    static func wakeStatus(_ context: CommandContext) -> SavedStatus? {
        guard case let .success(binding) = context.binding else { return nil }
        return context.saved.flatMap { $0.installationId == binding.installationId ? $0 : nil }
    }

    static func slots(_ saved: SavedStatus, context: CommandContext) -> [WakeReadiness.Slot] {
        WakeReadiness.slots(
            next: saved.status.next, scheduleZone: saved.status.schedule.zone, projection: saved.projection,
            local: context.zone)
    }

    /// One `pmset` read judged by `WakeReadiness.plan` against the saved status's projection, in Mac
    /// local time, as the app does.
    static func wakes(_ context: CommandContext, pmset: String?) -> Wakes {
        guard let pmset else { return Wakes(read: false, lastBookedDay: nil, unbooked: []) }
        guard let saved = Self.wakeStatus(context) else {
            let plan = WakeReadiness.plan(pmset: pmset, slots: [])
            return Wakes(read: true, lastBookedDay: plan.lastBookedDay, unbooked: [])
        }
        let slots = Self.slots(saved, context: context)
        let plan = WakeReadiness.plan(pmset: pmset, slots: slots)
        var seen = Set<String>()
        let unbooked = slots.filter { plan.readiness($0.id) == .notScheduled }
            .compactMap { Self.instant(date: $0.date, time: $0.admission, zone: context.zone) }
            .filter { $0 > context.now && seen.insert(context.iso($0)).inserted }
            .sorted()
            .map { context.iso($0) }
        return Wakes(read: true, lastBookedDay: plan.lastBookedDay, unbooked: unbooked)
    }

    static func instant(date: String, time: String, zone: TimeZone) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = zone
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.date(from: "\(date) \(time)")
    }

    /// "Thu 24 Dec" from a yyyy-MM-dd day.
    static func dayText(_ day: String) -> String {
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.timeZone = TimeZone(identifier: "UTC")
        parser.dateFormat = "yyyy-MM-dd"
        guard let date = parser.date(from: day) else { return StatusCLI.unknownText }
        parser.dateFormat = "EEE d MMM"
        return parser.string(from: date)
    }

    /// "Sat 5 Dec 13:10" in the Mac's zone.
    static func momentText(_ iso: String, zone: TimeZone) -> String {
        guard let date = ISO8601DateFormatter().date(from: iso) else { return StatusCLI.unknownText }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = zone
        formatter.dateFormat = "EEE d MMM HH:mm"
        return formatter.string(from: date)
    }

    static let wakeFix =
        "Book wakes with scripts/schedule-wakes.sh from the Warm-up repository (it asks for your password)."

    static func wakeCheck(_ wakes: Wakes, context: CommandContext) -> Check {
        guard wakes.read else { return Check(name: "wakes", ok: false, text: Self.wakesUnreadable, fix: nil) }
        let booked = wakes.lastBookedDay.map { "booked through \(Self.dayText($0))" } ?? "none booked"
        guard let saved = Self.wakeStatus(context) else {
            return Check(
                name: "wakes", ok: false,
                text: booked + "; not checked: no saved status to check the warm-ups against", fix: Self.refreshFix,
                notChecked: true)
        }
        let readAt = Date(timeIntervalSince1970: Double(saved.readAt) / 1000)
        let old = context.now.timeIntervalSince(readAt) > 86_400
        let age =
            old ? "; saved status " + StatusCommand.ageLine(readAt: readAt, now: context.now, zone: context.zone) : ""
        guard wakes.unbooked.isEmpty else {
            let missing = wakes.unbooked.map { Self.momentText($0, zone: context.zone) }.joined(separator: ", ")
            return Check(
                name: "wakes", ok: false, text: booked + "; no wake booked before \(missing)" + age, fix: Self.wakeFix)
        }
        let upcoming = Self.slots(saved, context: context).contains { slot in
            Self.instant(date: slot.date, time: slot.admission, zone: context.zone).map { $0 > context.now } ?? false
        }
        if upcoming { return Check(name: "wakes", ok: true, text: booked + age, fix: nil) }
        // A recent status that says scheduling is paused is an answer: no warm-up needs a wake.
        if !old, !saved.status.scheduleEnabled {
            return Check(name: "wakes", ok: true, text: booked + "; none needed, scheduling is paused", fix: nil)
        }
        return Check(
            name: "wakes", ok: false, text: booked + "; not checked: the saved status has no coming warm-up" + age,
            fix: Self.refreshFix, notChecked: true)
    }

    static let refreshFix = "Open Warm-up so it reads the status again, then run this once more."

    /// The String Catalog check string (D80): its English value proves the catalog was found.
    static func stringsCheck(_ value: String) -> Check {
        guard value != CatalogText.checkKey else {
            return Check(
                name: "strings", ok: false, text: "the string catalog was not found",
                fix: "Install a build made by Scripts/package_app.sh.")
        }
        return Check(name: "strings", ok: true, text: value, fix: nil)
    }

    static func signatureCheck(_ context: CommandContext, signer: String?, hidden: Bool = false) -> Check {
        guard context.app.bundlePath != nil else {
            return Check(
                name: "signature", ok: true, text: "not checked: this copy is not inside Warm-up.app", fix: nil,
                notChecked: true)
        }
        guard !context.app.damaged else {
            return Check(
                name: "signature", ok: false, text: "this app is damaged: its Info.plist is missing or not Warm-up's",
                fix: "Install a build made by Scripts/package_app.sh.")
        }
        guard let signer else {
            return Check(
                name: "signature", ok: false, text: "unsigned, changed since it was signed, or unreadable",
                fix: "Install a build made by Scripts/package_app.sh.")
        }
        guard signer == Self.expectedSigner else {
            let name = hidden ? "another certificate" : signer
            return Check(
                name: "signature", ok: false, text: "signed by \(name), not \(Self.expectedSigner)",
                fix: "Install a build made by Scripts/package_app.sh.")
        }
        return Check(name: "signature", ok: true, text: "signed by \(signer)", fix: nil)
    }
}
