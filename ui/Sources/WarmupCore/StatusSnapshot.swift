import Foundation

// F0b C1 (D56, D64): the app saves its last verified status round as `status-snapshot.json` in its
// private folder, and `warmctl status` prints it with its age. Only one renderer exists:
// `StatusCLI.render`, fed from the snapshot or from a live read.

/// One verified status round, as the app saved it.
public struct SavedStatus: Codable, Sendable, Equatable {
    public static let schemaVersion = 1
    public static let fileName = "status-snapshot.json"

    public let schemaVersion: Int
    /// The engine installation the round was read from (the binding's).
    public let installationId: String
    /// When the app read the status, epoch milliseconds.
    public let readAt: Int
    /// The engine's own version from the status reply envelope.
    public let engineVersion: String?
    /// The status observation time from the reply envelope, epoch milliseconds.
    public let observedAt: Int
    public let status: EngineStatus
    public let projection: ScheduleProjection
    /// The app's last successful history read; absent when it failed, as in the CLI.
    public let history: HistoryReport?

    public init(
        installationId: String, readAt: Int, engineVersion: String?, observedAt: Int, status: EngineStatus,
        projection: ScheduleProjection, history: HistoryReport?
    ) {
        self.schemaVersion = Self.schemaVersion
        self.installationId = installationId
        self.readAt = readAt
        self.engineVersion = engineVersion
        self.observedAt = observedAt
        self.status = status
        self.projection = projection
        self.history = history
    }

    /// How far ahead of the Mac's clock a reading may be before it is not believed.
    static let clockTolerance = 300

    /// True when this file can be trusted at `now`: this version of the file, times that are not in the
    /// future, and a schedule that belongs to the status. Its age never matters (D64).
    public func isUsable(now: Date) -> Bool {
        let latest = Int(now.timeIntervalSince1970) + Self.clockTolerance
        return self.schemaVersion == Self.schemaVersion && self.readAt / 1000 <= latest
            && self.observedAt / 1000 <= latest
            && StatusCLI.paired(projection: self.projection, status: self.status, observedAt: self.observedAt)
    }

    /// What `StatusCLI.render` takes.
    public var snapshot: StatusCLI.Snapshot {
        StatusCLI.Snapshot(
            status: self.status, observedAt: self.observedAt, projection: self.projection, history: self.history)
    }
}

/// The snapshot file: 0600 in the app's 0700 folder, written to a new file and swapped in.
public typealias StatusSnapshotStore = PrivateJSONStore<SavedStatus?>

extension PrivateJSONStore where Value == SavedStatus? {
    public static var maxBytes: Int { 4 << 20 }
    public init(directory: URL) {
        self.init(directory: directory, name: SavedStatus.fileName, limit: Self.maxBytes) { nil }
    }
}

/// Decides whether one app refresh round may be saved. Every condition must hold for the same round;
/// any other round leaves the previous file and its `readAt` untouched.
public enum StatusSnapshotGate {
    /// The facts of one round, as the app holds them.
    public struct Round: Sendable {
        public let binding: EngineBinding
        public let envelope: Envelope
        public let status: EngineStatus
        /// The projection offered for this round (`projection(readThisRound:...)`), nil when none.
        public let projection: ScheduleProjection?
        /// The rows of the app's last history read, nil when that read failed or never ran.
        public let historyRows: [HistoryEntry]?
        public let historyTruncated: Bool
        public let readAt: Date

        public init(
            binding: EngineBinding, envelope: Envelope, status: EngineStatus, projection: ScheduleProjection?,
            historyRows: [HistoryEntry]?, historyTruncated: Bool, readAt: Date
        ) {
            self.binding = binding
            self.envelope = envelope
            self.status = status
            self.projection = projection
            self.historyRows = historyRows
            self.historyTruncated = historyTruncated
            self.readAt = readAt
        }
    }

    /// The snapshot to save, or nil: the status reply was `ready`, it matches the binding, and the
    /// projection read in the same round is paired with it (same schedule and zone, the observation's
    /// own day).
    public static func snapshot(for round: Round) -> SavedStatus? {
        guard round.envelope.outcome == "ready",
            BindingVerifier.compare(round.binding, envelope: round.envelope, status: round.status) == nil,
            let installation = round.envelope.installationId,
            let projection = round.projection,
            let observedAt = HeartbeatCheck.milliseconds(iso8601: round.envelope.observedAt),
            StatusCLI.paired(projection: projection, status: round.status, observedAt: observedAt)
        else { return nil }
        let history = round.historyRows.map { HistoryReport(rows: $0, truncated: round.historyTruncated) }
        return SavedStatus(
            installationId: installation, readAt: Int((round.readAt.timeIntervalSince1970 * 1000).rounded()),
            engineVersion: round.envelope.engineVersion, observedAt: observedAt, status: round.status,
            projection: projection, history: history)
    }

    /// The projection a round may offer the gate (D82). One read in this round wins; a read tried in
    /// this round that failed offers none; when no read was due, the last good one is offered unless it
    /// is marked stale. `snapshot(for:)` still requires it to pair with this status (same schedule, zone
    /// and day), so an old schedule never goes in.
    public static func projection(
        readThisRound: ScheduleProjection?, attempted: Bool, lastGood: ScheduleProjection?, lastGoodStale: Bool
    ) -> ScheduleProjection? {
        if attempted { return readThisRound }
        return lastGoodStale ? nil : lastGood
    }

    /// Saves the round when the gate allows it. True only when a new file was written.
    @discardableResult
    public static func save(_ round: Round, to store: StatusSnapshotStore) -> Bool {
        guard let saved = Self.snapshot(for: round) else { return false }
        return store.save(saved)
    }
}

/// Where `warmctl status` reads live from. The real one starts the engine (`status`,
/// `schedule inspect`, `history`) through the binding; tests use a fake that records each call.
public protocol LiveStatusReader: Sendable {
    func read() async -> StatusCLI.Snapshot?
}

/// `StatusCLI.read` through the stored binding.
public struct EngineStatusReader: LiveStatusReader {
    public let binding: EngineBinding
    public let home: String

    public init(binding: EngineBinding, home: String) {
        self.binding = binding
        self.home = home
    }

    public func read() async -> StatusCLI.Snapshot? {
        await StatusCLI.read(client: EngineClient(binding: self.binding, home: self.home))
    }
}
