import Foundation
import os

/// The app's unified logging: one subsystem, one logger per area, one signposter.
///
/// Every dynamic value goes through `Log.redact` (account names, enrollment IDs, router account IDs,
/// paths under the home folder) and is logged `.private`. Only counts, durations and codes on the
/// fixed allow-list below are logged `.public`; any other engine string becomes `other`. The engine's
/// `reason` is free text and is treated as hostile. Tokens, sign-in content and message text never
/// reach a logger.
public enum Log {
    public static let subsystem = "local.warmup.menu"

    public static let engine = Logger(subsystem: subsystem, category: "engine")
    public static let read = Logger(subsystem: subsystem, category: "read")
    public static let schedule = Logger(subsystem: subsystem, category: "schedule")
    public static let alerts = Logger(subsystem: subsystem, category: "alerts")
    public static let ui = Logger(subsystem: subsystem, category: "ui")
    public static let process = Logger(subsystem: subsystem, category: "process")

    /// Intervals around engine reads, child programs and page builds; shown in Instruments' Points of
    /// Interest.
    public static let signposter = OSSignposter(subsystem: subsystem, category: .pointsOfInterest)

    /// The app's pages, as named in signposts.
    public enum Page: String, CaseIterable, Sendable {
        case overview = "Overview"
        case schedule = "Schedule"
        case accounts = "Accounts"
        case settings = "Settings"
    }

    // MARK: Redaction

    /// Replaces each given account name, enrollment ID and router account ID, any `enr_` enrollment
    /// ID, and any path under `home` with a fixed placeholder. Longer values are replaced first, so a
    /// name that contains another is never half replaced.
    public static func redact(
        _ text: String, accounts: [String] = [], enrollments: [String] = [], routerAccounts: [String] = [],
        home: String? = EngineEnvironment.currentUserHome()
    ) -> String {
        let known =
            accounts.map { ($0, "<account>") } + enrollments.map { ($0, "<enrollment>") }
            + routerAccounts.map { ($0, "<router-account>") }
        var result = text
        for (value, placeholder) in known.filter({ !$0.0.isEmpty }).sorted(by: { $0.0.count > $1.0.count }) {
            result = result.replacingOccurrences(of: value, with: placeholder)
        }
        result = result.replacing(#/enr_[A-Za-z0-9_-]+/#, with: "<enrollment>")
        if let home, home.hasPrefix("/"), home.count > 1 {
            let escaped = NSRegularExpression.escapedPattern(for: home)
            // The home folder itself (not a sibling such as `/Users/someoneelse`), then an optional path
            // that stops before trailing punctuation.
            let end = #"(?=/|$|[\s"'(),;:!?]|\.(?:$|\s))"#
            let path = #"(?:/[^\s"'(),;]*[^\s"'(),;.:!?])?"#
            if let pattern = try? Regex(escaped + end + path) {
                result = result.replacing(pattern, with: "<home-path>")
            }
        }
        return result
    }

    // MARK: Public values

    /// Engine command names, from `EngineCommand.engineName`.
    static let commands: Set<String> = ["status", "list", "history", "timing", "run", "enroll", "schedule"]

    /// Outcome and reason codes the app already names: the outcomes the reply validator accepts, the
    /// slot summary's reasons and ledger causes, and the reasons the app branches on.
    static let publicCodes: Set<String> = Set(ReplyValidator.exitOutcomes.values.joined())
        .union(SlotDiagnostic.reasons).union(SlotDiagnostic.causes)
        .union(["slot_overlap_risk", "already_enrolled"])

    /// An allow-listed code as itself; any other value as the fixed word `other`.
    public static func code(_ value: String) -> String {
        Self.publicCodes.contains(value) ? value : "other"
    }

    /// The case of a client issue, without its associated text.
    static func issueCode(_ issue: ClientIssue) -> String {
        switch issue {
        case .invalidCommand: "invalid_command"
        case .featureUnavailable: "feature_unavailable"
        case .environmentUnavailable: "environment_unavailable"
        case .launchFailed: "launch_failed"
        case .timedOut: "timed_out"
        case .outputTooLarge: "output_too_large"
        case .malformedOutput: "malformed_output"
        case .protocolMismatch: "protocol_mismatch"
        case .commandMismatch: "command_mismatch"
        case .exitOutcomeMismatch: "exit_outcome_mismatch"
        case .installationMismatch: "installation_mismatch"
        case .mutationInFlight: "mutation_in_flight"
        case .mutationOutcomeUnknown: "mutation_outcome_unknown"
        case .engineNotReady: "engine_not_ready"
        case .reconcileRequired: "reconcile_required"
        case .bindingChanged: "binding_changed"
        }
    }

    static func milliseconds(_ duration: Duration) -> Int {
        Int(duration.components.seconds) * 1_000 + Int(duration.components.attoseconds / 1_000_000_000_000_000)
    }

    /// The one line logged for an engine read, also the end field of its signpost. It holds only the
    /// command name, allow-listed codes, an issue's case and the duration.
    public static func engineFields(
        command: String, outcome: String?, reason: String?, issue: ClientIssue?, elapsed: Duration
    ) -> String {
        let name = Self.commands.contains(command) ? command : "other"
        var parts = ["command=\(name)"]
        if let issue { parts.append("issue=\(Self.issueCode(issue))") }
        if let outcome { parts.append("outcome=\(Self.code(outcome))") }
        if let reason { parts.append("reason=\(Self.code(reason))") }
        parts.append("ms=\(Self.milliseconds(elapsed))")
        return parts.joined(separator: " ")
    }

    /// The one line logged for a child program, also the end field of its signpost: exit status and
    /// flags only, never its arguments, paths or output. Nil means it could not be started.
    public static func processFields(_ output: ProcessOutput?, elapsed: Duration) -> String {
        let ms = "ms=\(Self.milliseconds(elapsed))"
        guard let output else { return "launch=failed \(ms)" }
        let overflow = output.stdoutOverflow || output.stderrOverflow
        return
            "exit=\(output.exitCode) timedOut=\(output.timedOut) overflow=\(overflow) signal=\(output.terminatedBySignal) \(ms)"
    }

    /// A routine read (outcome ready or idle) logs at `.debug`, which is not stored unless the log is
    /// streamed; any other outcome at `.info`; a failed read at `.error`.
    public static func engineLevel(outcome: String?, issue: ClientIssue?) -> OSLogType {
        if issue != nil { return .error }
        return outcome == "ready" || outcome == "idle" ? .debug : .info
    }

    /// A child that exited 0 with nothing unusual logs at `.debug`; a non-zero exit or overflow at
    /// `.info`; a timeout, signal or failed launch at `.error`.
    public static func processLevel(_ output: ProcessOutput?) -> OSLogType {
        guard let output, !output.timedOut, !output.terminatedBySignal else { return .error }
        let unusual = output.exitCode != 0 || output.stdoutOverflow || output.stderrOverflow
        return unusual ? .info : .debug
    }

    /// Builds a page's root view inside a signpost interval named after the page.
    @MainActor
    public static func building<T>(_ page: Page, _ build: () -> T) -> T {
        let id = Self.signposter.makeSignpostID()
        let state = Self.signposter.beginInterval("page.build", id: id, "\(page.rawValue, privacy: .public)")
        defer { Self.signposter.endInterval("page.build", state) }
        return build()
    }
}

/// Debug builds only: a main-thread heartbeat. A reply that takes longer than half a second is logged
/// as a fault with its length, plus a signpost event, so Instruments shows where the stall happened.
/// It does not name the stalled function; that needs a sample. Nothing is logged while all is well.
public final class MainThreadWatchdog: Sendable {
    public static let threshold: Duration = .milliseconds(500)
    static let interval: DispatchTimeInterval = .milliseconds(250)
    private let queue = DispatchQueue(label: "local.warmup.watchdog", qos: .utility)

    public init() {}

    public static func isStall(_ waited: Duration) -> Bool { waited > Self.threshold }

    public func start() { self.queue.async { self.ping() } }

    private func ping() {
        let sent = ContinuousClock.now
        DispatchQueue.main.async {
            let waited = ContinuousClock.now - sent
            self.queue.async {
                if Self.isStall(waited) {
                    let milliseconds = Log.milliseconds(waited)
                    Log.ui.fault("Main thread did not answer for \(milliseconds, privacy: .public) ms")
                    Log.signposter.emitEvent("main.stall", "\(milliseconds, privacy: .public) ms")
                }
                self.queue.asyncAfter(deadline: .now() + Self.interval) { self.ping() }
            }
        }
    }
}
