import Foundation
import Testing

@testable import WarmupCLI
@testable import WarmupCore

// F0b (app 0.7.13): the `warmctl` command (A), the status snapshot (C1), the install button's core (C),
// the hygiene guards (D3, D4), the String Catalog lookup (F) and the timed core functions (D1). The live
// engine is never read: live reads go through a fake reader.

enum F0b {
    static let ui = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()
    static let examples = ui.appendingPathComponent("Tests/WarmupCoreTests/CLIExamples", isDirectory: true)
    static let fixtures = ui.appendingPathComponent("Tests/WarmupCoreTests/Fixtures", isDirectory: true)

    static let zone = TimeZone(identifier: "Asia/Gaza")!
    /// 06:00 on 12 Nov in Asia/Gaza: the fixture's status observation.
    static let observed = 1_794_456_000_000
    static let installation = "install_ui_fixture_01"
    static let build = "sha256:" + String(repeating: "0", count: 64)
    static let nickname = "Fadel Personal"

    static let binding = EngineBinding(
        nodePath: "/opt/homebrew/opt/node@22/bin/node", scriptPath: "<repo>/warmup.mjs", engineBuild: build,
        installationId: installation, capabilityVersion: 1)

    /// status-enabled with the engine build the binding expects.
    static func status(edit: ((inout [String: Any]) -> Void)? = nil) throws -> EngineStatus {
        try #require(ReplyValidator.payload(EngineStatus.self, from: try Self.statusOutput(edit: edit)))
    }

    static func statusOutput(edit: ((inout [String: Any]) -> Void)? = nil) throws -> ProcessOutput {
        try Fixture.output("status-enabled") {
            $0["engineBuild"] = Self.build
            edit?(&$0)
        }
    }

    static func envelope(edit: ((inout [String: Any]) -> Void)? = nil) throws -> Envelope {
        try ReplyValidator.envelope(
            from: try Self.statusOutput(edit: edit), command: .status, expectedInstallation: nil
        )
        .get()
    }

    static func projection(edit: ((inout [String: Any]) -> Void)? = nil) throws -> ScheduleProjection {
        try #require(
            ReplyValidator.payload(ScheduleProjection.self, from: try Fixture.output("projection-default", edit: edit)))
    }

    static func history() throws -> HistoryReport {
        try #require(ReplyValidator.payload(HistoryReport.self, from: try Fixture.output("history")))
    }

    static func saved(readAt: Int = observed, installation: String = installation) throws -> SavedStatus {
        SavedStatus(
            installationId: installation, readAt: readAt, engineVersion: "1.3.0", observedAt: Self.observed,
            status: try Self.status(), projection: try Self.projection(), history: nil)
    }

    static func context(
        saved: SavedStatus?, now: Int = observed, settings: CommandSettings = CommandSettings(),
        binding: Result<EngineBinding, BindingIssue> = .success(binding), names: AccountNames = AccountNames(),
        home: String = "/Users/example", app: AppInfo = .outside
    ) -> CommandContext {
        CommandContext(
            locations: CommandLocations(home: home, isAccountHome: false), settings: settings, binding: binding,
            saved: saved, names: names, now: Date(timeIntervalSince1970: Double(now) / 1000), zone: Self.zone, app: app,
            searchPath: [])
    }

    static func temporaryFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("warmup-f0b-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return url
    }

    /// Compares one command's JSON with its saved example. On a mismatch the actual output is written
    /// beside the temporary folder for review, never over the example.
    static func matchesExample(_ name: String, _ raw: String) throws -> Bool {
        // The headline names the schedule zone only when the Mac's own zone differs (CI runs in UTC).
        let actual = raw.replacingOccurrences(of: " (Asia/Gaza)", with: "")
        let expected = try String(contentsOf: Self.examples.appendingPathComponent("\(name).json"), encoding: .utf8)
        if expected == actual { return true }
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("warmup-cli-examples")
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        try? actual.write(to: out.appendingPathComponent("\(name).json"), atomically: true, encoding: .utf8)
        return false
    }

    static let isoWithZone = try! NSRegularExpression(
        pattern: #"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(Z|[+-]\d{2}:\d{2})$"#)

    static func isISO(_ text: String) -> Bool {
        Self.isoWithZone.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }
}

/// Records each live read; answers with a fixed snapshot (nil means the read failed).
final class FakeReader: LiveStatusReader, @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    let answer: StatusCLI.Snapshot?

    init(answer: StatusCLI.Snapshot?) { self.answer = answer }

    var calls: Int { self.lock.withLock { self.count } }

    func read() async -> StatusCLI.Snapshot? {
        self.lock.withLock { self.count += 1 }
        return self.answer
    }
}

// MARK: - C1: the snapshot

@Suite struct StatusSnapshotFile {
    @Test func savedStatusRoundTrips() throws {
        let original = SavedStatus(
            installationId: F0b.installation, readAt: F0b.observed, engineVersion: "1.3.0", observedAt: F0b.observed,
            status: try F0b.status(), projection: try F0b.projection(), history: try F0b.history())
        let data = try JSONEncoder().encode(original)
        #expect(try JSONDecoder().decode(SavedStatus.self, from: data) == original)
        // The large sample, read from disk, saved and read back.
        let large = try JSONDecoder().decode(
            SavedStatus.self, from: try Data(contentsOf: F0b.fixtures.appendingPathComponent("perf-large.json")))
        #expect(large.status.accounts.count == 4)
        #expect(large.status.accounts.allSatisfy { $0.usage?.secondary != nil })
        #expect(try JSONDecoder().decode(SavedStatus.self, from: try JSONEncoder().encode(large)) == large)
    }

    func round(
        envelope: Envelope? = nil, status: EngineStatus? = nil, projection: ScheduleProjection??,
        binding: EngineBinding = F0b.binding
    ) throws -> StatusSnapshotGate.Round {
        StatusSnapshotGate.Round(
            binding: binding, envelope: try envelope ?? F0b.envelope(), status: try status ?? F0b.status(),
            projection: try projection ?? F0b.projection(), historyRows: nil, historyTruncated: false,
            readAt: Date(timeIntervalSince1970: Double(F0b.observed) / 1000))
    }

    /// A store holding an older snapshot, and its bytes.
    func store() throws -> (StatusSnapshotStore, Data) {
        let folder = try F0b.temporaryFolder()
        let store = StatusSnapshotStore(directory: folder)
        #expect(store.save(try F0b.saved(readAt: F0b.observed - 3_600_000)))
        return (store, try Data(contentsOf: store.file))
    }

    @Test func aGoodRoundIsSaved() throws {
        let (store, before) = try self.store()
        #expect(StatusSnapshotGate.save(try self.round(projection: .none), to: store))
        let after = try Data(contentsOf: store.file)
        #expect(after != before)
        let saved = try #require(store.load())
        #expect(saved.readAt == F0b.observed)
        #expect(saved.installationId == F0b.installation)
        var info = stat()
        #expect(stat(store.file.path, &info) == 0 && (info.st_mode & 0o777) == 0o600)
    }

    @Test func aBindingMismatchWritesNothing() throws {
        let (store, before) = try self.store()
        let other = EngineBinding(
            nodePath: F0b.binding.nodePath, scriptPath: F0b.binding.scriptPath, engineBuild: "sha256:other",
            installationId: F0b.installation, capabilityVersion: 1)
        #expect(!StatusSnapshotGate.save(try self.round(projection: .none, binding: other), to: store))
        #expect(try Data(contentsOf: store.file) == before)
    }

    @Test func aFailedInspectAfterAScheduleEditWritesNothing() throws {
        let (store, before) = try self.store()
        // The schedule was edited (revision 8) and inspect failed in that round: no projection.
        let edited = try F0b.status { $0["scheduleRevision"] = 8 }
        #expect(!StatusSnapshotGate.save(try self.round(status: edited, projection: .some(nil)), to: store))
        // The last good projection, of the old revision, is not paired either.
        #expect(!StatusSnapshotGate.save(try self.round(status: edited, projection: .none), to: store))
        #expect(try Data(contentsOf: store.file) == before)
    }

    @Test func aRoundAcrossMidnightWithYesterdaysProjectionWritesNothing() throws {
        let (store, before) = try self.store()
        // Observed at 00:00:30 on 13 Nov in Asia/Gaza; the projection is of 12 Nov.
        let envelope = try F0b.envelope { $0["observedAt"] = "2026-11-12T22:00:30.000Z" }
        #expect(!StatusSnapshotGate.save(try self.round(envelope: envelope, projection: .none), to: store))
        #expect(try Data(contentsOf: store.file) == before)
    }

    @Test func aNotReadyReplyWritesNothing() throws {
        let (store, before) = try self.store()
        // "idle" is a valid reply with exit 0 that is not "ready".
        let envelope = try F0b.envelope { $0["outcome"] = "idle" }
        #expect(StatusSnapshotGate.snapshot(for: try self.round(envelope: envelope, projection: .none)) == nil)
        #expect(try Data(contentsOf: store.file) == before)
    }
}

// MARK: - D82: the last good schedule when no read was due

@Suite struct SnapshotProjectionChoice {
    @Test func aReadThisRoundWins() throws {
        let fresh = try F0b.projection()
        let old = try F0b.projection { $0["scheduleRevision"] = 99 }
        #expect(
            StatusSnapshotGate.projection(readThisRound: fresh, attempted: true, lastGood: old, lastGoodStale: false)
                == fresh)
    }

    @Test func aFailedReadThisRoundOffersNone() throws {
        let old = try F0b.projection()
        #expect(
            StatusSnapshotGate.projection(readThisRound: nil, attempted: true, lastGood: old, lastGoodStale: true)
                == nil)
    }

    @Test func noReadDueOffersTheLastGoodOneUnlessStale() throws {
        let old = try F0b.projection()
        #expect(
            StatusSnapshotGate.projection(readThisRound: nil, attempted: false, lastGood: old, lastGoodStale: false)
                == old)
        #expect(
            StatusSnapshotGate.projection(readThisRound: nil, attempted: false, lastGood: old, lastGoodStale: true)
                == nil)
    }

    @Test func anEarlierScheduleThatStillMatchesIsSaved() throws {
        let earlier = StatusSnapshotGate.projection(
            readThisRound: nil, attempted: false, lastGood: try F0b.projection(), lastGoodStale: false)
        let round = StatusSnapshotGate.Round(
            binding: F0b.binding, envelope: try F0b.envelope(), status: try F0b.status(), projection: earlier,
            historyRows: nil, historyTruncated: false, readAt: Date(timeIntervalSince1970: 1_794_456_000))
        #expect(StatusSnapshotGate.snapshot(for: round) != nil)
    }

    @Test func anEarlierScheduleFromYesterdayIsNotSaved() throws {
        // Observed just after midnight on 13 Nov; the last good projection is of 12 Nov.
        let envelope = try F0b.envelope { $0["observedAt"] = "2026-11-12T22:00:30.000Z" }
        let earlier = StatusSnapshotGate.projection(
            readThisRound: nil, attempted: false, lastGood: try F0b.projection(), lastGoodStale: false)
        let round = StatusSnapshotGate.Round(
            binding: F0b.binding, envelope: envelope, status: try F0b.status(), projection: earlier,
            historyRows: nil, historyTruncated: false, readAt: Date(timeIntervalSince1970: 1_794_456_000))
        #expect(StatusSnapshotGate.snapshot(for: round) == nil)
    }
}

// MARK: - C1: what `status` prints, with a fake reader

@Suite struct WarmctlStatus {
    @Test func aTwoHourOldSnapshotPrintsWithItsAgeAndNoRead() async throws {
        let reader = FakeReader(answer: nil)
        let context = F0b.context(saved: try F0b.saved(), now: F0b.observed + 7_200_000)
        let output = await StatusCommand.run(context, reader: reader, fresh: false, options: OutputOptions())
        #expect(reader.calls == 0)
        #expect(output.code == 0)
        let lines = output.stdout.split(separator: "\n").map(String.init)
        #expect(lines.first == "as of 06:00")
        #expect(lines.dropFirst().first?.hasPrefix("All good · next 08:00") == true)
        let json = await StatusCommand.run(context, reader: reader, fresh: false, options: OutputOptions(json: true))
        let reply = try JSONDecoder().decode(StatusCommand.JSONReply.self, from: Data(json.stdout.utf8))
        #expect(reply.ageSeconds == 7200)
        #expect(reply.source == .snapshot)
        #expect(reply.readAt == "2026-11-12T06:00:00+02:00")
        #expect(reader.calls == 0)
    }

    @Test func aSnapshotFromAnotherDayNamesTheDay() {
        let readAt = Date(timeIntervalSince1970: Double(F0b.observed) / 1000)
        let line = StatusCommand.ageLine(readAt: readAt, now: readAt.addingTimeInterval(86_400), zone: F0b.zone)
        #expect(line == "as of 12 Nov 06:00")
    }

    func live() throws -> StatusCLI.Snapshot { try F0b.saved().snapshot }

    @Test func aMissingSnapshotReadsLiveOnce() async throws {
        let reader = FakeReader(answer: try self.live())
        let output = await StatusCommand.run(
            F0b.context(saved: nil), reader: reader, fresh: false, options: OutputOptions())
        #expect(reader.calls == 1)
        #expect(output.code == 0)
        #expect(output.stdout.hasPrefix(StatusCommand.readNowLine + "\n"))
    }

    @Test func aCorruptSnapshotReadsLiveOnce() async throws {
        let home = try F0b.temporaryFolder()
        let locations = CommandLocations(home: home.path, isAccountHome: false)
        try FileManager.default.createDirectory(
            at: locations.appFolder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let file = locations.appFolder.appendingPathComponent(SavedStatus.fileName)
        #expect(
            FileManager.default.createFile(
                atPath: file.path, contents: Data("{not json".utf8), attributes: [.posixPermissions: 0o600]))
        #expect(locations.snapshotStore.load() == nil)
        try locations.bindingStore.save(F0b.binding)
        let loaded = CommandContext.load(locations: locations, app: .outside, environment: [:])
        #expect(loaded.saved == nil)
        let reader = FakeReader(answer: try self.live())
        let output = await StatusCommand.run(loaded, reader: reader, fresh: false, options: OutputOptions())
        #expect(reader.calls == 1)
        #expect(output.stdout.hasPrefix(StatusCommand.readNowLine + "\n"))
    }

    @Test func aSnapshotOfAnotherInstallationReadsLiveOnce() async throws {
        let reader = FakeReader(answer: try self.live())
        let context = F0b.context(saved: try F0b.saved(installation: "install_other_02"))
        let output = await StatusCommand.run(context, reader: reader, fresh: false, options: OutputOptions())
        #expect(reader.calls == 1)
        #expect(output.stdout.hasPrefix(StatusCommand.readNowLine + "\n"))
    }

    /// A saved status is not believed when its time is in the future, its form is another version's, or its
    /// schedule is not the status's own. Each reads live once, as a missing one does. Age alone never does.
    @Test func aSavedStatusThatCannotBeTrustedReadsLiveOnce() async throws {
        func saved(
            schemaVersion: Int = SavedStatus.schemaVersion, readAt: Int = F0b.observed, observedAt: Int = F0b.observed,
            projection: ScheduleProjection? = nil
        ) throws -> SavedStatus {
            let saved = SavedStatus(
                installationId: F0b.installation, readAt: readAt, engineVersion: "1.3.0", observedAt: observedAt,
                status: try F0b.status(), projection: try projection ?? F0b.projection(), history: nil)
            var file = try #require(
                try JSONSerialization.jsonObject(with: try JSONEncoder().encode(saved)) as? [String: Any])
            file["schemaVersion"] = schemaVersion
            return try JSONDecoder().decode(SavedStatus.self, from: try JSONSerialization.data(withJSONObject: file))
        }
        let nextYear = F0b.observed + 365 * 86_400_000
        let otherRevision = try F0b.projection { $0["scheduleRevision"] = 99 }
        let cases: [(name: String, saved: SavedStatus, reads: Int)] = [
            ("good", try saved(), 0),
            ("a minute ahead of this clock", try saved(readAt: F0b.observed + 60_000), 0),
            ("exactly five minutes ahead", try saved(readAt: F0b.observed + 300_000), 0),
            ("just over five minutes ahead", try saved(readAt: F0b.observed + 301_000), 1),
            ("another version of the file", try saved(schemaVersion: SavedStatus.schemaVersion + 1), 1),
            ("read in the future", try saved(readAt: nextYear), 1),
            ("observed in the future", try saved(observedAt: nextYear), 1),
            ("a schedule of another revision", try saved(projection: otherRevision), 1),
        ]
        for item in cases {
            let reader = FakeReader(answer: try self.live())
            let output = await StatusCommand.run(
                F0b.context(saved: item.saved), reader: reader, fresh: false, options: OutputOptions())
            #expect(reader.calls == item.reads, "\(item.name)")
            #expect(output.stdout.hasPrefix(StatusCommand.readNowLine + "\n") == (item.reads == 1), "\(item.name)")
        }
        let old = FakeReader(answer: nil)
        let output = await StatusCommand.run(
            F0b.context(saved: try saved(), now: nextYear), reader: old, fresh: false, options: OutputOptions())
        #expect(old.calls == 0)
        #expect(output.stdout.hasPrefix("as of 12 Nov 2026 06:00\n"))
    }

    @Test func plainHelpSaysWhenItReadsLive() {
        #expect(StatusCommand.savedHelp.contains("no saved status it can use, it reads live once"))
    }

    @Test func aFailedLiveReadExits69() async throws {
        let reader = FakeReader(answer: nil)
        let output = await StatusCommand.run(
            F0b.context(saved: nil), reader: reader, fresh: false, options: OutputOptions())
        #expect(reader.calls == 1)
        #expect(output.code == 69)
        #expect(output.stdout.isEmpty)
        #expect(output.stderr == StatusCLI.unreadableMessage)
    }

    @Test func freshReadsLiveEvenWithAFreshSnapshot() async throws {
        let reader = FakeReader(answer: try self.live())
        let context = F0b.context(saved: try F0b.saved(), now: F0b.observed + 1_000)
        let output = await StatusCommand.run(context, reader: reader, fresh: true, options: OutputOptions())
        #expect(reader.calls == 1)
        #expect(output.stdout.hasPrefix(StatusCommand.readNowLine + "\n"))
    }

    @Test func noBindingExits69WithoutAnyRead() async throws {
        let reader = FakeReader(answer: try self.live())
        let output = await StatusCommand.run(
            F0b.context(saved: try F0b.saved(), binding: .failure(.missing)), reader: reader, fresh: false,
            options: OutputOptions())
        #expect(reader.calls == 0)
        #expect(output.code == 69)
    }

    @Test func freshHelpSaysItStartsTheEngine() {
        #expect(StatusCommand.freshHelp.contains("starts the engine"))
        #expect(StatusCommand.freshHelp.contains("launchctl print"))
        #expect(StatusCommand.freshHelp.contains("sends nothing"))
    }
}

// MARK: - C1: one headline in the app and the command

@Suite struct HeadlineAgreement {
    static let at1400 = StatusCommandLinePairing.at1400

    /// The command's headline (the line under the age line) for a snapshot read at 14:00.
    func commandHeadline(_ status: EngineStatus, history: HistoryReport?, acknowledged: String?) async throws -> String?
    {
        let snapshot = try StatusCommandLinePairing.afternoonSnapshot(status, history: history)
        let saved = SavedStatus(
            installationId: F0b.installation, readAt: Self.at1400, engineVersion: nil, observedAt: Self.at1400,
            status: snapshot.status, projection: try #require(snapshot.projection), history: history)
        let context = F0b.context(
            saved: saved, now: Self.at1400 + 60_000, settings: CommandSettings(acknowledgedSlot: acknowledged))
        let output = await StatusCommand.run(
            context, reader: FakeReader(answer: nil), fresh: false, options: OutputOptions())
        return output.stdout.split(separator: "\n").dropFirst().first.map(String.init)
    }

    func appHeadline(_ status: EngineStatus, history: [HistoryEntry], acknowledged: String?) throws -> (String, String)
    {
        let projection = try F0b.projection()
        let glance = GlanceBuilder.make(
            status: status, today: "2026-11-12", observedAt: Self.at1400, acknowledgedSlot: acknowledged,
            runs: RunTimes.make(status: status, projection: projection), history: history)
        return (glance.headlineWithNote, HeroText.headline(glance))
    }

    @Test func anEarlierFailedBatchTodayThenAGoodOne() async throws {
        let status = try StatusCommandLinePairing.afternoon { $0["engineBuild"] = F0b.build }
        let failed = ["enr_01", "enr_02"].map {
            HistoryEntry(
                enrollmentId: $0, status: "failed", reason: "provider_error", mode: "scheduled",
                slot: "2026-11-12T08:00", at: 1_794_463_205_000, dispatched: true, batchOutcome: "partial")
        }
        let (app, hero) = try self.appHeadline(status, history: failed, acknowledged: nil)
        let command = try await self.commandHeadline(
            status, history: HistoryReport(rows: failed, truncated: false), acknowledged: nil)
        #expect(command == app)
        #expect(command == hero)
        #expect(app.hasSuffix("· 1 not confirmed today"))
    }

    func problemStatus() throws -> EngineStatus {
        try StatusCommandLinePairing.afternoon {
            $0["engineBuild"] = F0b.build
            $0["lastSlotOutcome"] = [
                "slot": "2026-11-12T13:00", "zone": "Asia/Gaza", "outcome": "failed", "at": 1_794_481_205_000,
                "results": [
                    [
                        "enrollmentId": "enr_01", "outcome": "failed", "reason": "provider_error", "dispatched": true,
                        "at": 1_794_481_205_000,
                    ]
                ],
            ]
        }
    }

    @Test func anUnseenProblem() async throws {
        let status = try self.problemStatus()
        let (app, hero) = try self.appHeadline(status, history: [], acknowledged: nil)
        let command = try await self.commandHeadline(status, history: nil, acknowledged: nil)
        #expect(app.hasPrefix("Needs a look: "))
        #expect(command == app)
        #expect(command == hero)
    }

    @Test func theSameProblemAfterItWasOpened() async throws {
        let status = try self.problemStatus()
        let opened = "2026-11-12T13:00"
        let (app, hero) = try self.appHeadline(status, history: [], acknowledged: opened)
        let command = try await self.commandHeadline(status, history: nil, acknowledged: opened)
        #expect(!app.hasPrefix("Needs a look: "))
        #expect(command == app)
        #expect(command == hero)
    }
}

extension StatusCommandLinePairing {
    /// `afternoon()` with a further edit.
    static func afternoon(edit: @escaping (inout [String: Any]) -> Void) throws -> EngineStatus {
        try #require(
            ReplyValidator.payload(
                EngineStatus.self,
                from: try Fixture.output("status-enabled") {
                    $0["observedAt"] = "2026-11-12T12:00:00.000Z"
                    $0["lastSlotOutcome"] = [
                        "slot": "2026-11-12T13:00", "zone": "Asia/Gaza", "outcome": "success", "at": 1_794_481_205_000,
                    ]
                    $0["next"] = [
                        "slot": "2026-11-12T18:00", "admission": "18:00", "date": "2026-11-12", "at": 1_794_499_200_000,
                    ]
                    edit(&$0)
                }))
    }
}

// MARK: - A: saved JSON examples, wording, names

@Suite struct WarmctlExamples {
    /// One wake at 07:55, 12:55 and 17:55 on each projected day (Mac local, Asia/Gaza).
    static let bookedAll: String = {
        var lines = ["Scheduled power events:"]
        var index = 0
        for day in 12...18 {
            for time in ["07:55:00", "12:55:00", "17:55:00"] {
                lines.append(" [\(index)]  wake at 11/\(day)/2026 \(time) by 'warmup'")
                index += 1
            }
        }
        return lines.joined(separator: "\n")
    }()

    /// Only the 08:00 warm-ups have a wake.
    static let bookedMornings: String = {
        var lines = ["Scheduled power events:"]
        for day in 12...18 { lines.append(" [\(day)]  wake at 11/\(day)/2026 07:55:00 by 'warmup'") }
        return lines.joined(separator: "\n")
    }()

    static let now = F0b.observed + 7_200_000

    @Test func statusJSONMatchesItsExample() async throws {
        let context = F0b.context(saved: try F0b.saved(), now: Self.now)
        let output = await StatusCommand.run(
            context, reader: FakeReader(answer: nil), fresh: false, options: OutputOptions(json: true, pretty: true))
        #expect(try F0b.matchesExample("status", output.stdout))
        let reply = try JSONDecoder().decode(StatusCommand.JSONReply.self, from: Data(output.stdout.utf8))
        #expect(reply.schemaVersion == 1)
        #expect(F0b.isISO(reply.readAt))
        #expect(F0b.isISO(reply.status.checkedAt))
    }

    @Test func doctorJSONMatchesItsExampleWithABookedWake() throws {
        let context = F0b.context(saved: try F0b.saved(), now: F0b.observed)
        let output = DoctorCommand.run(
            context, probes: DoctorCommand.Probes(pmset: Self.bookedAll, signer: nil),
            options: OutputOptions(json: true, pretty: true))
        #expect(try F0b.matchesExample("doctor", output.stdout))
        let reply = try JSONDecoder().decode(DoctorCommand.JSONReply.self, from: Data(output.stdout.utf8))
        #expect(reply.wakes.read)
        #expect(reply.wakes.lastBookedDay == "2026-11-18")
        #expect(reply.wakes.unbooked.isEmpty)
    }

    @Test func versionJSONMatchesItsExample() throws {
        let app = AppInfo(version: "0.7.14", build: "31", bundlePath: "/Applications/Warm-up.app")
        let output = VersionCommand.run(
            F0b.context(saved: try F0b.saved(), app: app), options: OutputOptions(json: true, pretty: true))
        #expect(try F0b.matchesExample("version", output.stdout))
    }

    @Test func readsJSONMatchesItsExample() throws {
        let output = ReadsCommand.run(F0b.context(saved: nil), options: OutputOptions(json: true, pretty: true))
        #expect(try F0b.matchesExample("reads", output.stdout))
        let reply = try JSONDecoder().decode(ReadsCommand.JSONReply.self, from: Data(output.stdout.utf8))
        #expect(reply.locations.allSatisfy { $0.path.hasPrefix("/Users/example/") || !$0.kept })
    }

    @Test func readsListsTheFoldersSearchedForTools() {
        let base = F0b.context(saved: nil)
        let context = CommandContext(
            locations: base.locations, settings: base.settings, binding: base.binding, saved: nil,
            names: base.names, now: base.now, zone: base.zone, app: base.app,
            searchPath: ["/usr/bin", "/Users/example/.local/bin"])
        let rows = ReadsCommand.locations(context).filter { $0.what.hasPrefix("searched for codex and claude") }
        #expect(rows.map(\.path) == ["/usr/bin", "/Users/example/.local/bin"])
        #expect(rows.allSatisfy { !$0.kept })
    }

    @Test func compactJSONIsOneLine() throws {
        let output = ReadsCommand.run(F0b.context(saved: nil), options: OutputOptions(json: true))
        #expect(output.stdout.filter { $0 == "\n" }.count == 1)
        #expect(output.stdout.hasPrefix("{\"locations\""))
    }

    /// Every prose line of the text output passes the plain-wording check; time fields are checked as
    /// ISO 8601 with a zone instead (the wording check rejects every yyyy-MM-dd).
    @Test func textOutputUsesPlainWords() async throws {
        let saved = try F0b.saved()
        let context = F0b.context(saved: saved, now: Self.now)
        var texts: [String] = []
        texts.append(
            (await StatusCommand.run(context, reader: FakeReader(answer: nil), fresh: false, options: OutputOptions()))
                .stdout)
        texts.append(
            (await StatusCommand.run(
                F0b.context(saved: nil), reader: FakeReader(answer: saved.snapshot), fresh: false,
                options: OutputOptions()))
                .stdout)
        for pmset in [Self.bookedAll, Self.bookedMornings, nil] {
            texts.append(
                DoctorCommand.run(
                    context, probes: DoctorCommand.Probes(pmset: pmset, signer: "Other"), options: OutputOptions()
                )
                .stdout)
        }
        texts.append(VersionCommand.run(context, options: OutputOptions()).stdout)
        texts.append(ReadsCommand.run(context, options: OutputOptions()).stdout)
        texts.append(StatusCommand.freshHelp)
        let lines = texts.flatMap { $0.split(separator: "\n").map(String.init) }
        #expect(Fixes051.offending(lines) == [])
        // The time fields of the JSON replies.
        let doctor = DoctorCommand.run(
            F0b.context(saved: saved, now: F0b.observed),
            probes: DoctorCommand.Probes(pmset: Self.bookedMornings, signer: nil),
            options: OutputOptions(json: true))
        let reply = try JSONDecoder().decode(DoctorCommand.JSONReply.self, from: Data(doctor.stdout.utf8))
        #expect(!reply.wakes.unbooked.isEmpty)
        #expect(reply.wakes.unbooked.allSatisfy(F0b.isISO))
    }

    @Test func redactHidesEveryName() async throws {
        let names = AccountNames(names: ["enr_01": F0b.nickname])
        let redactor = Redactor(order: ["enr_01", "enr_02"], names: names, active: true)
        #expect(redactor.apply("\(F0b.nickname) and enr_02") == "Account 1 and Account 2")
        let context = F0b.context(saved: try F0b.saved(), names: names)
        for options in [OutputOptions(redact: true), OutputOptions(json: true, redact: true)] {
            for output in try await self.allOutputs(context, options) {
                #expect(!output.stdout.contains(F0b.nickname))
                #expect(!output.stdout.contains("enr_0"))
                #expect(!(output.stderr ?? "").contains(F0b.nickname))
            }
        }
    }

    @Test func shortNicknamesReplaceWholeWordsAndNeverChangeAReply() async throws {
        let names = AccountNames(names: ["enr_01": "ok", "enr_02": "A"])
        let redactor = Redactor(order: ["enr_01", "enr_02"], names: names, active: true)
        #expect(redactor.apply("ok, A and Account all") == "Account 1, Account 2 and Account all")
        // A reply is built from checked values, so a nickname never changes one of them.
        let reply1 = CommandOutput(stdout: #"{"ok" : true, "name" : "ok"}"#, stderr: "ok failed", code: 0)
        #expect(redactor.apply(reply1).stdout == reply1.stdout)
        #expect(redactor.apply(reply1).stderr == "Account 1 failed")
        let context = F0b.context(saved: try F0b.saved(), names: names)
        let json = DoctorCommand.run(
            context, probes: DoctorCommand.Probes(pmset: nil, signer: nil),
            options: OutputOptions(json: true, redact: true))
        let reply = try JSONDecoder().decode(DoctorCommand.JSONReply.self, from: Data(json.stdout.utf8))
        #expect(!reply.checks.isEmpty)
    }

    /// Nicknames that are also words, codes, versions and tools in the replies: hiding names changes no reply.
    @Test func aNicknameNeverChangesAValueInAReply() async throws {
        let words = [
            "live", "snapshot", "scheduled", "upcoming", "running", "node", "codex", "1.3.0", "All", "good", "Ready",
            "Account", "wakes", "read", "now", "1",
        ]
        for word in words {
            let names = AccountNames(names: ["enr_01": word])
            let reader = FakeReader(answer: try self.live())
            for json in [false, true] {
                for saved in [try F0b.saved(), nil] {
                    // Status and doctor's saved part print no path, so the whole output must stay the same.
                    let context = F0b.context(saved: saved, names: names)
                    let shown = await StatusCommand.run(
                        context, reader: reader, fresh: false, options: OutputOptions(json: json))
                    let hidden = await StatusCommand.run(
                        context, reader: reader, fresh: false, options: OutputOptions(json: json, redact: true))
                    #expect(shown == hidden, "\(word)")
                }
            }
            let options = OutputOptions(json: true, redact: true)
            let context = F0b.context(saved: try F0b.saved(), names: names)
            let status = await StatusCommand.run(context, reader: reader, fresh: true, options: options)
            #expect(
                try JSONDecoder().decode(StatusCommand.JSONReply.self, from: Data(status.stdout.utf8)).source == .live)
            let version = try JSONDecoder().decode(
                VersionCommand.JSONReply.self, from: Data(VersionCommand.run(context, options: options).stdout.utf8))
            #expect(version.tools.map(\.name) == ["node", "codex", "claude"])
            #expect(version.engineVersion == "1.3.0")
        }
    }

    func live() throws -> StatusCLI.Snapshot { try F0b.saved().snapshot }

    /// Below every folder that may be shown, a private one is hidden, in the text and in JSON.
    @Test func aPrivateFolderInsideAKnownOneIsHidden() throws {
        let home = "/Users/example"
        let known = Redactor.knownFolders.union(Redactor.knownRoots).union([
            home, home + "/.local/bin", home + "/Library", home + "/Library/Application Support/local.warmup.menu",
            "/opt/homebrew/opt/node@22/bin", "/opt/homebrew/opt", "/usr/local/Cellar", "/Applications", "/private/tmp",
        ])
        let redactor = Redactor(order: [], names: AccountNames(), home: home, active: true)
        for folder in known {
            for inside in ["/PrivateClient", "/PrivateClient/bin", "/PrivateClient/node", "/PrivateClient/codex"] {
                #expect(!redactor.path(folder + inside).contains("PrivateClient"), "\(folder)")
            }
            let context = CommandContext(
                locations: CommandLocations(home: home, isAccountHome: false), settings: CommandSettings(),
                binding: .success(
                    EngineBinding(
                        nodePath: folder + "/PrivateClient/node", scriptPath: folder + "/PrivateClient/warmup.mjs",
                        engineBuild: F0b.build, installationId: F0b.installation, capabilityVersion: 1)),
                saved: nil, now: Date(timeIntervalSince1970: Double(F0b.observed) / 1000), zone: F0b.zone,
                app: .outside, searchPath: [folder + "/PrivateClient/bin"])
            for json in [false, true] {
                let options = OutputOptions(json: json, redact: true)
                for output in [
                    ReadsCommand.run(context, options: options), VersionCommand.run(context, options: options),
                    DoctorCommand.run(
                        context, probes: DoctorCommand.Probes(pmset: nil, signer: nil), options: options),
                ] { #expect(!output.stdout.contains("PrivateClient"), "\(folder)") }
            }
        }
        // What a person needs to see stays.
        for path in [
            "/usr/bin", "/opt/homebrew/bin/codex", "/opt/homebrew/opt/node@22/bin/node",
            "/opt/homebrew/Cellar/node@22/22.21.1_2/bin/node",
        ] { #expect(redactor.path(path) == path) }
        #expect(redactor.path(home + "/.local/bin/claude") == "$HOME/.local/bin/claude")
        #expect(redactor.path("/usr/local/PrivateClient/bin") == "/usr/local/…")
        #expect(redactor.path("/Users/example2/bin") == Redactor.hiddenFolder)
    }

    @Test func theLastNetHidesPrivateShapesOnly() {
        let hide = Redactor.hideShapes
        #expect(hide("a person@private.example b") == "a (email hidden) b")
        #expect(hide("at /Volumes/Disk/PrivateClient/file, then") == "at (folder hidden), then")
        #expect(hide("enr_01 stopped") == "(account hidden) stopped")
        for kept in ["/opt/homebrew/opt/node@22/bin", "python@3.12", "$HOME/.local/bin", "$HOME/…"] {
            #expect(hide(kept) == kept)
        }
    }

    @Test func anotherCertificatesNameIsHidden() {
        let app = AppInfo(version: "0.7.13", build: "30", bundlePath: "/Applications/Warm-up.app")
        for json in [false, true] {
            let output = DoctorCommand.run(
                F0b.context(saved: nil, app: app),
                probes: DoctorCommand.Probes(pmset: nil, signer: "Developer: Private Person"),
                options: OutputOptions(json: json, redact: true))
            #expect(!output.stdout.contains("Private Person"))
            #expect(output.stdout.contains("signed by another certificate"))
        }
    }

    @Test func aFolderNamedLikeAToolIsNotATool() throws {
        let base = try F0b.temporaryFolder()
        try FileManager.default.createDirectory(
            at: base.appendingPathComponent("one/codex"), withIntermediateDirectories: true)
        #expect(FoundTool.find("codex", in: [base.path + "/one"]).path == nil)
        try FileManager.default.createDirectory(
            at: base.appendingPathComponent("two"), withIntermediateDirectories: true)
        let tool = base.appendingPathComponent("two/codex").path
        #expect(
            FileManager.default.createFile(
                atPath: tool, contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755]))
        #expect(FoundTool.find("codex", in: [base.path + "/one", base.path + "/two"]).path == tool)
    }

    /// Private words in every place a path or a name can come from: none may be printed, by any command, in
    /// either form, on either stream, from the saved status or a live read whose accounts are new.
    @Test func redactHidesPrivateFoldersNamesAndEmails() async throws {
        let home = "/Users/privateuser"
        let names = AccountNames(names: ["enr_01": "Secret \"Quoted\" Name", "enr_02": "person@private.example"])
        let binding = EngineBinding(
            nodePath: home + "/privatetools/node", scriptPath: "/Volumes/PrivateDisk/privateproject/warmup.mjs",
            engineBuild: F0b.build, installationId: F0b.installation, capabilityVersion: 1)
        func context(saved: SavedStatus?) -> CommandContext {
            CommandContext(
                locations: CommandLocations(home: home, isAccountHome: false), settings: CommandSettings(),
                binding: .success(binding), saved: saved, names: names,
                now: Date(timeIntervalSince1970: Double(F0b.observed) / 1000), zone: F0b.zone, app: .outside,
                searchPath: [
                    "/usr/bin", "/opt/homebrew/bin", home + "/.local/bin", home + "/privatefolder/bin",
                    "/private-company/bin", home + "/.local/bin/../../privatefolder",
                ])
        }
        let live = try F0b.saved().snapshot
        let words = ["private", "Secret", "Quoted", "enr_0"]
        for saved in [try F0b.saved(), nil] {
            for json in [false, true] {
                let options = OutputOptions(json: json, redact: true)
                var outputs = try await self.allOutputs(context(saved: saved), options)
                outputs.append(
                    await StatusCommand.run(
                        context(saved: saved), reader: FakeReader(answer: live), fresh: true, options: options))
                for output in outputs {
                    // "private folder" is the name of one of doctor's checks.
                    let shown = (output.stdout + (output.stderr ?? "")).replacingOccurrences(
                        of: "private folder", with: "")
                    for word in words { #expect(!shown.localizedCaseInsensitiveContains(word), "\(word): \(shown)") }
                    if json, !output.stdout.isEmpty {
                        #expect(throws: Never.self) { try JSONSerialization.jsonObject(with: Data(output.stdout.utf8)) }
                    }
                }
            }
        }
        let reads = ReadsCommand.run(context(saved: nil), options: OutputOptions(redact: true)).stdout
        #expect(reads.contains("$HOME/Library/Application Support/local.warmup.menu"))
        #expect(reads.contains("$HOME/.local/bin"))
        #expect(reads.contains("/opt/homebrew/bin"))
        // An account that only the live read knows is numbered too.
        let redactor = F0b.context(saved: nil).redactor(OutputOptions(redact: true), live: live.status)
        #expect(redactor.apply("enr_02") == "Account 2")
        // Without the option the real paths are printed.
        #expect(ReadsCommand.run(context(saved: nil), options: OutputOptions()).stdout.contains(home))
    }

    @Test func theAppsHideSwitchAppliesWithoutRedact() async throws {
        let names = AccountNames(names: ["enr_01": F0b.nickname])
        let context = F0b.context(
            saved: try F0b.saved(), settings: CommandSettings(hideAccountNames: true), names: names)
        #expect(context.redactor(OutputOptions()).apply(F0b.nickname) == "Account 1")
        for options in [OutputOptions(), OutputOptions(json: true)] {
            for output in try await self.allOutputs(context, options) {
                #expect(!output.stdout.contains(F0b.nickname))
                #expect(!(output.stderr ?? "").contains(F0b.nickname))
            }
        }
    }

    func allOutputs(_ context: CommandContext, _ options: OutputOptions) async throws -> [CommandOutput] {
        [
            await StatusCommand.run(context, reader: FakeReader(answer: nil), fresh: false, options: options),
            await StatusCommand.run(context, reader: FakeReader(answer: nil), fresh: true, options: options),
            DoctorCommand.run(context, probes: DoctorCommand.Probes(pmset: nil, signer: nil), options: options),
            VersionCommand.run(context, options: options), ReadsCommand.run(context, options: options),
        ]
    }

    @Test func versionPrintsEngineVersionAndBuildInTheirPlaces() throws {
        let output = VersionCommand.run(F0b.context(saved: try F0b.saved()), options: OutputOptions())
        let lines = output.stdout.split(separator: "\n").map(String.init)
        #expect(lines.contains("engine: 1.3.0"))
        #expect(lines.contains("engine build: \(F0b.build)"))
        #expect(!lines.contains("engine: \(F0b.build)"))
        // Another installation's snapshot gives no engine version.
        let other = VersionCommand.run(
            F0b.context(saved: try F0b.saved(installation: "install_other_02")), options: OutputOptions())
        #expect(other.stdout.contains("engine: unknown"))
    }
}

// MARK: - A: doctor's wake check

@Suite struct WarmctlDoctorWakes {
    func wakeLine(_ pmset: String?) throws -> String? {
        let output = DoctorCommand.run(
            F0b.context(saved: try F0b.saved()), probes: DoctorCommand.Probes(pmset: pmset, signer: nil),
            options: OutputOptions())
        return output.stdout.split(separator: "\n").map(String.init).first { $0.contains(" wakes: ") }
    }

    @Test func aBookedWakeShowsTheLastBookedDate() throws {
        #expect(try self.wakeLine(WarmctlExamples.bookedAll) == "✓ wakes: booked through Wed 18 Nov")
    }

    @Test func aPlannedWarmUpWithNoWakeBookedIsNamed() throws {
        let line = try #require(try self.wakeLine(WarmctlExamples.bookedMornings))
        #expect(
            line.hasPrefix(
                "! wakes: booked through Wed 18 Nov; no wake booked before Thu 12 Nov 13:00, Thu 12 Nov 18:00"))
        #expect(!line.contains("08:00"))
    }

    @Test func aFailedReadSaysCouldNotBeRead() throws {
        #expect(try self.wakeLine(nil) == "! wakes: could not be read")
        let line = try #require(try self.wakeLine(nil))
        #expect(!line.contains("none booked"))
    }

    func check(saved: SavedStatus?, now: Int = F0b.observed) -> DoctorCommand.Check {
        let context = F0b.context(saved: saved, now: now)
        return DoctorCommand.wakeCheck(
            DoctorCommand.wakes(context, pmset: WarmctlExamples.bookedMornings), context: context)
    }

    @Test func anotherInstallationsStatusIsNotUsedForWakes() throws {
        #expect(!self.check(saved: try F0b.saved()).ok)
        let other = self.check(saved: try F0b.saved(installation: "install_other_02"))
        #expect(other.text.hasSuffix("no saved status to check the warm-ups against"))
        #expect(!other.ok && other.notChecked == true)
    }

    @Test func aStatusWithNoComingWarmUpSaysSo() throws {
        let check = self.check(saved: try F0b.saved(), now: F0b.observed + 30 * 86_400_000)
        #expect(check.text.contains("not checked: the saved status has no coming warm-up"))
        #expect(check.text.hasSuffix("; saved status as of 12 Nov 06:00"))
        #expect(!check.ok && check.notChecked == true)
    }

    /// Neither branch may pass as a success: not in the text, not in JSON, not in the exit code.
    @Test func aWakeCheckThatWasNotMadeIsNeverASuccess() throws {
        let old = F0b.observed + 30 * 86_400_000
        for (saved, now) in [(nil, F0b.observed), (try F0b.saved(), old)] {
            let context = F0b.context(saved: saved, now: now)
            let probes = DoctorCommand.Probes(pmset: WarmctlExamples.bookedAll, signer: nil)
            let text = DoctorCommand.run(context, probes: probes, options: OutputOptions())
            #expect(text.code == 1)
            #expect(text.stdout.contains("? wakes: "))
            #expect(text.stdout.contains("Not checked: wakes, signature."))
            let json = DoctorCommand.run(context, probes: probes, options: OutputOptions(json: true))
            #expect(json.code == 1)
            let reply = try JSONDecoder().decode(DoctorCommand.JSONReply.self, from: Data(json.stdout.utf8))
            let wakes = try #require(reply.checks.first { $0.name == "wakes" })
            #expect(!reply.ok && !wakes.ok && wakes.notChecked == true)
        }
        let good = DoctorCommand.Check(name: "a", ok: true, text: "", fix: nil)
        let open = DoctorCommand.Check(name: "wakes", ok: false, text: "", fix: nil, notChecked: true)
        #expect(DoctorCommand.summary([good]) == "No problems found.")
        #expect(DoctorCommand.summary([good, open]) == "No problems found. Not checked: wakes.")
    }

    @Test func aPausedScheduleNeedsNoWakesWhileTheStatusIsRecent() throws {
        let paused = SavedStatus(
            installationId: F0b.installation, readAt: F0b.observed, engineVersion: "1.3.0", observedAt: F0b.observed,
            status: try F0b.status {
                $0["scheduleEnabled"] = false
                $0["next"] = NSNull()
            },
            projection: try F0b.projection { reply in
                reply["days"] = (reply["days"] as? [[String: Any]])?.map { day in
                    day.merging(["admissions": [Any]()]) { $1 }
                }
            }, history: nil)
        let recent = self.check(saved: paused)
        #expect(recent.ok && recent.notChecked == nil && recent.text.hasSuffix("scheduling is paused"))
        let old = self.check(saved: paused, now: F0b.observed + 2 * 86_400_000)
        #expect(!old.ok && old.notChecked == true)
    }

    @Test func aMissingWakeAlsoShowsTheAgeOfAnOldStatus() throws {
        let check = self.check(saved: try F0b.saved(), now: F0b.observed + 2 * 86_400_000)
        #expect(check.text.contains("no wake booked before"))
        #expect(check.text.hasSuffix("; saved status as of 12 Nov 06:00"))
    }

    @Test func anOldStatusShowsItsAgeInTheWakeCheck() throws {
        let context = F0b.context(saved: try F0b.saved(), now: F0b.observed + 2 * 86_400_000)
        let wakes = DoctorCommand.wakes(context, pmset: WarmctlExamples.bookedAll)
        let check = DoctorCommand.wakeCheck(wakes, context: context)
        #expect(check.text == "booked through Wed 18 Nov; saved status as of 12 Nov 06:00")
    }

    @Test func doctorExitsOneOnAProblemAndNeverReadsLive() throws {
        let output = DoctorCommand.run(
            F0b.context(saved: try F0b.saved()), probes: DoctorCommand.Probes(pmset: nil, signer: nil),
            options: OutputOptions())
        #expect(output.code == 1)
    }

    @Test func theSignatureIsCheckedOnlyInsideTheApp() throws {
        let app = AppInfo(version: "0.7.13", build: "30", bundlePath: "/Applications/Warm-up.app")
        #expect(DoctorCommand.signatureCheck(F0b.context(saved: nil, app: app), signer: "Warm-up Dev").ok)
        #expect(!DoctorCommand.signatureCheck(F0b.context(saved: nil, app: app), signer: "Someone").ok)
        #expect(!DoctorCommand.signatureCheck(F0b.context(saved: nil, app: app), signer: nil).ok)
        #expect(DoctorCommand.signatureCheck(F0b.context(saved: nil), signer: nil).ok)
    }

    @Test func folderPermissionsAreChecked() throws {
        let home = try F0b.temporaryFolder()
        let locations = CommandLocations(home: home.path, isAccountHome: false)
        try FileManager.default.createDirectory(
            at: locations.appFolder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        let file = locations.appFolder.appendingPathComponent("usage-log.json").path
        #expect(
            FileManager.default.createFile(
                atPath: file, contents: Data("{}".utf8), attributes: [.posixPermissions: 0o644]))
        let context = F0b.context(saved: nil, home: home.path)
        let checks = DoctorCommand.folderChecks(context)
        #expect(checks.contains { $0.name == "private folder" && !$0.ok && $0.fix?.hasPrefix("chmod 700") == true })
        #expect(checks.contains { $0.name == "usage-log.json" && !$0.ok && $0.fix?.hasPrefix("chmod 600") == true })
        chmod(locations.appFolder.path, 0o700)
        chmod(file, 0o600)
        let fixed = DoctorCommand.folderChecks(context)
        #expect(fixed.allSatisfy { $0.ok })
    }

    /// A file that is there but cannot be looked at is said, never skipped; one that is not there is fine.
    /// (Root may look anywhere, so there is nothing to refuse for it.)
    @Test(.enabled(if: getuid() != 0)) func aFileDoctorCannotLookAtIsNotPassedOver() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let folder = CommandLocations(home: home.path, isAccountHome: false).appFolder.path
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let context = F0b.context(saved: nil, home: home.path)
        chmod(folder, 0o700)
        #expect(DoctorCommand.folderChecks(context).map(\.name) == ["private folder"])
        chmod(folder, 0o600)
        let checks = DoctorCommand.folderChecks(context).dropFirst()
        #expect(checks.map(\.name) == CommandLocations.appFiles.map(\.name))
        #expect(checks.allSatisfy { !$0.ok && $0.notChecked == true && $0.text.hasPrefix("could not be checked: ") })
        chmod(folder, 0o700)
    }

    @Test func aFolderDoctorCannotLookAtIsNotCalledMissing() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let context = F0b.context(saved: nil, home: home.path)
        #expect(DoctorCommand.folderChecks(context).first?.text.hasPrefix("missing: ") == true)
        // A link to itself: the folder behind it cannot be reached.
        try FileManager.default.createSymbolicLink(
            atPath: home.path + "/Library", withDestinationPath: home.path + "/Library")
        let checks = DoctorCommand.folderChecks(context)
        #expect(checks.count == 1)
        #expect(checks.first?.ok == false && checks.first?.notChecked == true)
        #expect(checks.first?.text.hasPrefix("could not be checked: ") == true)
    }

    /// Inside an app folder the command is never "a copy outside": a damaged app fails the check.
    @Test func aDamagedAppIsNotTakenForACopyOutside() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let contents = root.appendingPathComponent("Warm-up.app/Contents")
        let helper = contents.appendingPathComponent("Helpers/warmctl")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let info = contents.appendingPathComponent("Info.plist")
        func plist(_ identifier: String) throws -> Data {
            try PropertyListSerialization.data(
                fromPropertyList: [
                    "CFBundleIdentifier": identifier, "CFBundleShortVersionString": "0.7.13", "CFBundleVersion": "30",
                ], format: .xml, options: 0)
        }
        func signature(_ app: AppInfo) throws -> DoctorCommand.Check {
            // Even with a good signer: what the app says about itself cannot be read.
            DoctorCommand.signatureCheck(F0b.context(saved: nil, app: app), signer: DoctorCommand.expectedSigner)
        }

        try plist("local.warmup.menu").write(to: info)
        let whole = AppInfo.around(executable: helper)
        #expect(whole.version == "0.7.13" && whole.build == "30" && !whole.damaged)
        #expect(whole.bundlePath?.hasSuffix("/Warm-up.app") == true)
        #expect(try signature(whole).ok)
        #expect(AppInfo.around(executable: root.appendingPathComponent("warmctl")) == .outside)
        #expect(try signature(.outside).ok)

        try plist("local.warmup.menu.profiling").write(to: info)
        #expect(!AppInfo.around(executable: helper).damaged)

        // A name that only starts like Warm-up's is another app.
        let others = try ["com.example.other", "local.warmup.menu.other", "local.warmup.menubar", "LOCAL.warmup.menu"]
            .map(plist)
        let nameless = try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleVersion": "30"], format: .xml, options: 0)
        for damage in [nil, Data("not a list".utf8), Data(), nameless] + others as [Data?] {
            try? FileManager.default.removeItem(at: info)
            try damage?.write(to: info)
            let app = AppInfo.around(executable: helper)
            #expect(app.damaged && app.bundlePath != nil && app.version == nil)
            let check = try signature(app)
            #expect(!check.ok && check.notChecked != true && check.fix != nil)
            let context = F0b.context(saved: nil, app: app)
            #expect(!VersionCommand.run(context, options: OutputOptions()).stdout.contains("not inside"))
            // The whole answer says it too, as text and as JSON.
            let probes = DoctorCommand.Probes(pmset: nil, signer: DoctorCommand.expectedSigner)
            let text = DoctorCommand.run(context, probes: probes, options: OutputOptions())
            #expect(text.code == CommandOutput.failure && text.stdout.contains("! signature: this app is damaged"))
            let json = DoctorCommand.run(context, probes: probes, options: OutputOptions(json: true))
            let reply = try JSONDecoder().decode(DoctorCommand.JSONReply.self, from: Data(json.stdout.utf8))
            #expect(json.code == CommandOutput.failure && !reply.ok)
            #expect(reply.checks.contains { $0.name == "signature" && !$0.ok })
        }
    }
}

// MARK: - A: the built command itself

/// The tests above call the functions; these start the program, as a person would in Terminal.
@Suite struct WarmctlProgram {
    private final class Finder {}

    /// The built `warmctl`, beside the test bundle.
    static func program() throws -> String {
        let bundle = Bundle(for: Finder.self)
        let folders = [bundle.bundleURL.deletingLastPathComponent(), bundle.bundleURL]
        let found = folders.map { $0.appendingPathComponent(CommandName.binary).path }
            .first { FileManager.default.isExecutableFile(atPath: $0) }
        return try #require(found, "warmctl is not beside the tests in \(folders.map(\.path))")
    }

    static func run(_ arguments: [String], home: URL) async throws -> ProcessOutput {
        try await ProcessRunner().run(
            executable: try Self.program(), arguments: arguments,
            environment: ["HOME": home.path, "PATH": "/usr/bin:/bin"],
            workingDirectory: "/", timeout: .seconds(20), terminateOnOverflow: true)
    }

    @Test func doctorAnswersInAnEmptyHome() async throws {
        let home = try F0b.temporaryFolder()
        defer { try? FileManager.default.removeItem(at: home) }
        let text = try await Self.run(["doctor"], home: home)
        let said = String(decoding: text.stdout + text.stderr, as: UTF8.self)
        #expect(text.exitCode == CommandOutput.failure && !text.terminatedBySignal, "\(text.exitCode): \(said)")
        #expect(said.contains("signature: not checked") && said.contains("Problems found"), "\(said)")

        let json = try await Self.run(["doctor", "--json"], home: home)
        #expect(json.exitCode == CommandOutput.failure && !json.terminatedBySignal)
        let reply = try JSONDecoder().decode(DoctorCommand.JSONReply.self, from: json.stdout)
        #expect(!reply.ok && reply.checks.contains { $0.name == "signature" })
        #expect(try FileManager.default.contentsOfDirectory(atPath: home.path).isEmpty)
    }
}

// MARK: - A: locations and settings

@Suite struct WarmctlLocations {
    @Test func homeComesFromHOMEElseTheAccount() {
        let temporary = CommandLocations.resolve(environment: ["HOME": "/tmp/x/"], accountHome: "/Users/me")
        #expect(temporary == CommandLocations(home: "/tmp/x", isAccountHome: false, accountHome: "/Users/me"))
        let own = CommandLocations.resolve(environment: [:], accountHome: "/Users/me")
        #expect(own == CommandLocations(home: "/Users/me", isAccountHome: true, accountHome: "/Users/me"))
        #expect(CommandLocations.resolve(environment: ["HOME": "relative"], accountHome: nil) == nil)
        #expect(own?.appFolder.path == "/Users/me/Library/Application Support/local.warmup.menu")
    }

    @Test func anEmptyOrRelativeHOMENeverFallsBackToTheAccount() {
        #expect(CommandLocations.resolve(environment: ["HOME": ""], accountHome: "/Users/me") == nil)
        #expect(CommandLocations.resolve(environment: ["HOME": "tmp/x"], accountHome: "/Users/me") == nil)
    }

    @Test func underAnotherHomePATHEntriesInTheAccountHomeAreLeftOut() {
        let path = "/Users/me/.local/bin:/usr/bin:/Users/me:/Users/meow/bin"
        let other = CommandLocations(home: "/tmp/x", isAccountHome: false, accountHome: "/Users/me")
        #expect(
            other.toolSearchPath(path: path) == [
                "/usr/bin", "/Users/meow/bin", "/opt/homebrew/bin", "/usr/local/bin", "/tmp/x/.local/bin",
            ])
        let own = CommandLocations(home: "/Users/me", isAccountHome: true, accountHome: "/Users/me")
        #expect(own.toolSearchPath(path: path).first == "/Users/me/.local/bin")
    }

    @Test func settingsUnderAnotherHomeComeFromItsPlist() throws {
        let home = try F0b.temporaryFolder()
        let preferences = home.appendingPathComponent("Library/Preferences", isDirectory: true)
        try FileManager.default.createDirectory(at: preferences, withIntermediateDirectories: true)
        let plist: [String: Any] = [
            AppSettings.hideAccountNamesKey: true, AppSettings.acknowledgedSlotKey: "2026-11-12T13:00",
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
        try data.write(to: preferences.appendingPathComponent("local.warmup.menu.plist"))
        let settings = CommandSettings.load(CommandLocations(home: home.path, isAccountHome: false))
        #expect(settings == CommandSettings(hideAccountNames: true, acknowledgedSlot: "2026-11-12T13:00"))
    }

    @Test func theAppAndTheCommandShareTheKeys() {
        #expect(AppSettings.hideAccountNamesKey == "hideAccountNames")
        #expect(AppSettings.acknowledgedSlotKey == GlanceBuilder.acknowledgedSlotKey)
        #expect(AppSettings.suiteName == "local.warmup.menu")
    }
}

// MARK: - A: one name everywhere

@Suite struct WarmctlName {
    static func read(_ path: String) throws -> String {
        try String(contentsOf: F0b.ui.appendingPathComponent(path), encoding: .utf8)
    }

    @Test func manifestHelpAndPackagedHelperAgree() throws {
        #expect(CommandName.binary == "warmctl")
        let manifest = try Self.read("Package.swift")
        #expect(manifest.contains(".executable(name: \"\(CommandName.binary)\", targets: [\"WarmupCLI\"])"))
        let help = Warmctl.helpMessage()
        #expect(help.contains("USAGE: \(CommandName.binary) "))
        #expect(help.contains("\(CommandName.binary) status"))
        let script = try Self.read("Scripts/package_app.sh")
        #expect(script.contains("HELPER=\(CommandName.binary)\n"))
        #expect(script.contains("Contents/Helpers/$HELPER"))
        #expect(CommandInstall.helperPath(appBundle: "/A.app") == "/A.app/Contents/Helpers/\(CommandName.binary)")
    }

    @Test func commandAndAppVersionAgree() throws {
        let script = try Self.read("Scripts/package_app.sh")
        #expect(script.contains("VERSION=\(VersionCommand.version)\n"))
    }
}

// MARK: - C: the install button's core

@Suite struct CommandInstallTests {
    /// A fake app with its helper and main executable, plus empty bin folders.
    func setup() throws -> (base: URL, helper: String, menu: String, home: String) {
        let base = try F0b.temporaryFolder()
        let app = base.appendingPathComponent("Warm-up.app", isDirectory: true)
        let helpers = app.appendingPathComponent("Contents/Helpers", isDirectory: true)
        let macos = app.appendingPathComponent("Contents/MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: helpers, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: macos, withIntermediateDirectories: true)
        let helper = CommandInstall.helperPath(appBundle: app.path)
        let menu = macos.appendingPathComponent("WarmupMenu").path
        for path in [helper, menu] {
            #expect(
                FileManager.default.createFile(
                    atPath: path, contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755]))
        }
        let home = base.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        for name in ["brew", "local"] {
            try FileManager.default.createDirectory(
                at: base.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        return (base, helper, menu, home.path)
    }

    @Test func installsInTheFirstWritableFolder() throws {
        let (base, helper, _, home) = try self.setup()
        let brew = base.appendingPathComponent("brew").path
        let local = base.appendingPathComponent("local").path
        let outcome = CommandInstall.install(helper: helper, home: home, folders: [brew, local])
        #expect(outcome == .installed(link: brew + "/warmctl", pathLine: nil))
        #expect(CommandInstall.entry(at: brew + "/warmctl", helper: helper) == .ours)
        // A second press reports it; Remove removes exactly that link.
        #expect(
            CommandInstall.install(helper: helper, home: home, folders: [brew, local])
                == .alreadyInstalled(link: brew + "/warmctl"))
        #expect(CommandInstall.remove(link: brew + "/warmctl", helper: helper) == .removed(link: brew + "/warmctl"))
        #expect(CommandInstall.entry(at: brew + "/warmctl", helper: helper) == .none)
        #expect(FileManager.default.fileExists(atPath: helper))
    }

    /// Settings shows Remove for what is on disk, not for what was pressed since it opened.
    @Test func removeIsOfferedForALinkMadeEarlier() throws {
        let (base, helper, menu, home) = try self.setup()
        let brew = base.appendingPathComponent("brew").path
        let local = base.appendingPathComponent("local").path
        func offered() -> String? { CommandInstall.installedLink(helper: helper, home: home, folders: [brew, local]) }
        #expect(offered() == nil)
        #expect(symlink(helper, local + "/warmctl") == 0)
        #expect(offered() == local + "/warmctl")
        // Replaced by another program's link: no longer ours to remove.
        unlink(local + "/warmctl")
        #expect(symlink(menu, local + "/warmctl") == 0)
        #expect(offered() == nil)
        let pane = try WarmctlName.read("Sources/WarmupMenu/Panes/SettingsPane.swift")
        #expect(pane.contains(".onAppear { self.refresh() }"))
        #expect(pane.contains("self.installedLink = CommandInstall.installedLink("))
    }

    /// Another program puts its own file, or its own link, in the place between the check and the removal.
    @Test func removeNeverDeletesWhatTookTheLinksPlace() throws {
        let (base, helper, menu, _) = try self.setup()
        let brew = base.appendingPathComponent("brew").path
        let link = brew + "/warmctl"
        let swaps: [() -> Void] = [
            { _ = FileManager.default.createFile(atPath: link, contents: Data("theirs".utf8)) },
            { _ = symlink(menu, link) },
        ]
        for swap in swaps {
            #expect(symlink(helper, link) == 0)
            let outcome = CommandInstall.remove(link: link, helper: helper) {
                unlink(link)
                swap()
            }
            guard case .refused = outcome else {
                Issue.record("removed what took the link's place")
                return
            }
            #expect(try FileManager.default.contentsOfDirectory(atPath: brew) == ["warmctl"])
            #expect(CommandInstall.entry(at: link, helper: helper) != .ours)
            unlink(link)
        }
        // The link is gone by itself: nothing is left behind.
        #expect(symlink(helper, link) == 0)
        guard case .refused = CommandInstall.remove(link: link, helper: helper, afterCheck: { unlink(link) }) else {
            Issue.record("removed a link that was gone")
            return
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: brew).isEmpty)
    }

    @Test func skipsAFolderThatIsNotWritable() throws {
        let (base, helper, _, home) = try self.setup()
        let brew = base.appendingPathComponent("brew").path
        let local = base.appendingPathComponent("local").path
        chmod(brew, 0o555)
        defer { chmod(brew, 0o755) }
        #expect(
            CommandInstall.install(helper: helper, home: home, folders: [brew, local])
                == .installed(link: local + "/warmctl", pathLine: nil))
    }

    @Test func fallsBackToLocalBinWithThePathLine() throws {
        let (base, helper, _, home) = try self.setup()
        let missing = base.appendingPathComponent("nope").path
        let outcome = CommandInstall.install(helper: helper, home: home, folders: [missing])
        let link = home + "/.local/bin/warmctl"
        #expect(outcome == .installed(link: link, pathLine: CommandInstall.pathLine))
        var info = stat()
        #expect(stat(home + "/.local/bin", &info) == 0 && (info.st_mode & 0o777) == 0o700)
        #expect(CommandInstall.pathLine == #"echo 'export PATH="$HOME/.local/bin:$PATH"' >> ~/.zshrc"#)
        #expect(outcome.message.hasSuffix("Add the folder to your PATH with: " + CommandInstall.pathLine))
    }

    @Test func aLinkToTheAppsMainExecutableIsRefused() throws {
        let (base, helper, menu, home) = try self.setup()
        let brew = base.appendingPathComponent("brew").path
        let link = brew + "/warmctl"
        #expect(symlink(menu, link) == 0)
        #expect(CommandInstall.entry(at: link, helper: helper) == .otherLink(menu))
        guard case let .refused(text) = CommandInstall.install(helper: helper, home: home, folders: [brew]) else {
            Issue.record("installed over another link")
            return
        }
        #expect(text.contains(link))
        guard case .refused = CommandInstall.remove(link: link, helper: helper) else {
            Issue.record("removed another link")
            return
        }
        #expect(CommandInstall.entry(at: link, helper: helper) == .otherLink(menu))
    }

    @Test func aDanglingLinkIsRefused() throws {
        let (base, helper, _, home) = try self.setup()
        let brew = base.appendingPathComponent("brew").path
        let link = brew + "/warmctl"
        #expect(symlink(base.appendingPathComponent("gone").path, link) == 0)
        #expect(CommandInstall.entry(at: link, helper: helper) == .dangling(base.appendingPathComponent("gone").path))
        guard case .refused = CommandInstall.install(helper: helper, home: home, folders: [brew]) else {
            Issue.record("installed over a dangling link")
            return
        }
        guard case .refused = CommandInstall.remove(link: link, helper: helper) else {
            Issue.record("removed a dangling link")
            return
        }
    }

    @Test func aRegularFileIsRefused() throws {
        let (base, helper, _, home) = try self.setup()
        let brew = base.appendingPathComponent("brew").path
        let file = brew + "/warmctl"
        #expect(FileManager.default.createFile(atPath: file, contents: Data("mine".utf8)))
        guard case let .refused(text) = CommandInstall.install(helper: helper, home: home, folders: [brew]) else {
            Issue.record("installed over a file")
            return
        }
        #expect(text.contains("(a file)"))
        guard case .refused = CommandInstall.remove(link: file, helper: helper) else {
            Issue.record("removed a file")
            return
        }
        #expect(try String(contentsOfFile: file, encoding: .utf8) == "mine")
    }

    @Test func planReportsOursBeforeChoosingAFolder() {
        let ours = "/b/warmctl"
        let plan = CommandInstall.plan(
            helper: "/A.app/Contents/Helpers/warmctl", home: "/h", folders: ["/a", "/b"], writable: { _ in true },
            entry: { $0 == ours ? .ours : .none })
        #expect(plan == .installed(link: ours))
        let fresh = CommandInstall.plan(
            helper: "/A.app/Contents/Helpers/warmctl", home: "/h", folders: ["/a", "/b"], writable: { $0 == "/b" },
            entry: { _ in .none })
        #expect(fresh == .install(link: "/b/warmctl", createFolder: false, pathLine: nil))
    }
}

// MARK: - D3, D4: hygiene

@Suite struct F0bHygiene {
    /// The Keychain calls and the keychain tool, built from pieces so this file does not match itself.
    static let patterns: [NSRegularExpression] = {
        let item = "Sec" + "Item"
        let names = ["Add", "CopyMatching", "Update", "Delete"].map { item + $0 }
        let calls = "\\b(" + names.joined(separator: "|") + ")\\s*\\("
        let keychain = "\\b" + "Sec" + "Keychain" + "\\w*"
        let tool = "/usr/bin/" + "security"
        return [calls, keychain, NSRegularExpression.escapedPattern(for: tool)].map {
            try! NSRegularExpression(pattern: $0)
        }
    }()

    static func offending(_ text: String) -> Bool {
        Self.patterns.contains { $0.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil }
    }

    static func swiftFiles(under folder: String) -> [URL] {
        let root = F0b.ui.appendingPathComponent(folder)
        let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
        return (walker?.allObjects as? [URL] ?? []).filter { $0.pathExtension == "swift" }
    }

    @Test func noSourceOrTestUsesTheKeychain() throws {
        let files = Self.swiftFiles(under: "Sources") + Self.swiftFiles(under: "Tests")
        #expect(files.count > 50)
        var hits: [String] = []
        for file in files {
            let lines = try String(contentsOf: file, encoding: .utf8).split(
                separator: "\n", omittingEmptySubsequences: false)
            for (number, line) in lines.enumerated() where Self.offending(String(line)) {
                hits.append("\(file.lastPathComponent):\(number + 1)")
            }
        }
        #expect(hits == [])
    }

    @Test func theGuardCatchesEachInertCase() throws {
        let text = try String(
            contentsOf: F0b.fixtures.appendingPathComponent("keychain-guard-cases.txt"), encoding: .utf8)
        let cases = text.split(separator: "\n").map(String.init).filter { !$0.hasPrefix("//") }
        #expect(cases.count == 6)
        for line in cases { #expect(Self.offending(line), "not caught: \(line)") }
        #expect(!Self.offending("SecStaticCodeCreateWithPath(url, [], &code)"))
    }

    @Test func swift6ModeStaysOn() throws {
        let manifest = try WarmctlName.read("Package.swift")
        let first = try #require(manifest.split(separator: "\n").first)
        let version = try #require(first.split(separator: ":").last?.trimmingCharacters(in: .whitespaces))
        let major = Int(version.split(separator: ".").first ?? "") ?? 0
        #expect(major >= 6)
        for banned in [".v4", ".v5", "swiftLanguageVersions", "strict-concurrency=minimal", "-swift-version"] {
            #expect(!manifest.contains(banned), "Package.swift contains \(banned)")
        }
    }
}

// MARK: - F: the String Catalog

@Suite struct StringCatalog {
    @Test func theCheckStringResolvesToItsEnglishValue() {
        #expect(CatalogText.catalogCheck() == "The string catalog works.")
        #expect(CatalogText.catalogCheck() != "catalog.check")
    }

    @Test func theHelperLooksInTheEnclosingAppsResources() {
        let helper = URL(fileURLWithPath: "/Applications/Warm-up.app/Contents/Helpers/warmctl")
        let paths = CatalogText.helperCandidates(executable: helper).map(\.path)
        #expect(paths == ["/Applications/Warm-up.app/Contents/Resources"])
        #expect(CatalogText.helperCandidates(executable: URL(fileURLWithPath: "/usr/local/bin/warmctl")).isEmpty)
    }

    @Test func doctorPrintsTheCheckStringOrSaysTheCatalogIsMissing() {
        let found = DoctorCommand.stringsCheck("The string catalog works.")
        #expect(found.ok && found.text == "The string catalog works.")
        let missing = DoctorCommand.stringsCheck(CatalogText.checkKey)
        #expect(!missing.ok && missing.text == "the string catalog was not found")
    }
}

// MARK: - D1: timed core functions (only under Scripts/perf_gate.sh)

@Suite struct PerfGate {
    static let enabled = ProcessInfo.processInfo.environment["WARMUP_PERF_GATE"] == "1"

    static func median(_ runs: Int = 10, _ body: () -> Void) -> Double {
        var times: [Double] = []
        for _ in 0..<runs {
            let start = ContinuousClock.now
            body()
            let elapsed = ContinuousClock.now - start
            times.append(Double(elapsed.components.attoseconds) / 1e15 + Double(elapsed.components.seconds) * 1000)
        }
        times.sort()
        return (times[runs / 2 - 1] + times[runs / 2]) / 2
    }

    @Test(.enabled(if: PerfGate.enabled)) func coreFunctionsMeetTheBudget() throws {
        let budget = try #require(
            ProcessInfo.processInfo.environment["WARMUP_PERF_BUDGET_MS"].flatMap(Double.init),
            "the budget comes from Scripts/perf_gate.sh")
        let saved = try JSONDecoder().decode(
            SavedStatus.self, from: try Data(contentsOf: F0b.fixtures.appendingPathComponent("perf-large.json")))
        let snapshot = saved.snapshot
        let now = Date(timeIntervalSince1970: Double(saved.readAt) / 1000)
        let rows = saved.history?.rows ?? []
        let status = saved.status
        let projection = saved.projection
        var sink = 0
        let render = Self.median {
            sink &+= StatusCLI.render(snapshot, json: false, now: now).stdout.count
            sink &+= StatusCLI.render(snapshot, json: true, now: now).stdout.count
        }
        let glance = Self.median {
            sink &+=
                GlanceBuilder.make(
                    status: status, today: "2026-11-12", observedAt: saved.observedAt,
                    runs: RunTimes.make(status: status, projection: projection), history: rows
                ).headline.count
        }
        let week = Self.median {
            sink &+= WeekSummary.make(today: "2026-11-12", status: status, history: rows, truncated: false).count
        }
        for (name, value) in [("StatusCLI.render", render), ("GlanceBuilder.make", glance), ("WeekSummary.make", week)]
        {
            print("PERF \(name) median_ms=\(String(format: "%.3f", value)) budget_ms=\(budget)")
            #expect(value < budget, "\(name) median \(value) ms is over \(budget) ms")
        }
        #expect(sink > 0)
    }
}
