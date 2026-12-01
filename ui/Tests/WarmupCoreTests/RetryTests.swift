import Foundation
import Testing
@testable import WarmupCore

/// App 0.7.11: engine 1.3.0's one later retry, in the week strip and the slot detail.
@Suite struct Retry {
    // 2026-11-12 08:00 in Asia/Gaza (UTC+2), the fixture's next slot.
    static let eight = 1_794_463_200_000
    static let slot = "2026-11-11T08:00"

    /// Status with no ledger, no running batch and a newer finished slot, so `slot` is not the latest.
    func status() throws -> EngineStatus {
        let output = try Fixture.output("status-enabled") {
            $0["slotLedger"] = []
            $0["activeBatch"] = NSNull()
            $0["blockedSlots"] = []
            $0["lastSlotOutcome"] = NSNull()
        }
        return try #require(ReplyValidator.payload(EngineStatus.self, from: output))
    }

    /// The account's first try: failed on the network before anything was sent.
    static func failed(_ id: String?, batch: String? = "blocked") -> HistoryEntry {
        var row = HistoryEntry(
            enrollmentId: id, status: "blocked", reason: "transport_before_send", mode: "scheduled", slot: Self.slot,
            at: Self.eight - 86_400_000, dispatched: false)
        row.batchOutcome = batch
        return row
    }

    static func row(_ id: String?, _ status: String, retry: Bool? = nil, slot: String = Self.slot) -> HistoryEntry {
        var row = HistoryEntry(
            enrollmentId: id, status: status, reason: "run_complete", mode: "scheduled", slot: slot,
            at: Self.eight - 86_400_000 + 600_000, dispatched: status != "blocked")
        row.retry = retry
        return row
    }

    /// A newer finished slot, so the one under test is an older day's mark.
    static let newer = [Self.row("enr_a", "success", slot: "2026-11-12T08:00")]

    func mark(_ rows: [HistoryEntry]) throws -> WeekDay.Mark? {
        let week = WeekSummary.make(today: "2026-11-12", status: try self.status(), history: rows + Self.newer)
        return week.first { $0.date == "2026-11-11" }?.slots.first?.mark
    }

    @Test func bothAccountsRetriedToSuccessIsConfirmed() throws {
        let rows = [
            Self.failed("enr_a"), Self.failed("enr_b"),
            Self.row("enr_a", "success", retry: true), Self.row("enr_b", "success", retry: true),
        ]
        #expect(try self.mark(rows) == .confirmed)
    }

    @Test func oneRetriedOneConfirmedFirstIsConfirmed() throws {
        let rows = [
            Self.row("enr_a", "success"), Self.failed("enr_b", batch: "partial"),
            Self.row("enr_b", "success", retry: true),
        ]
        #expect(try self.mark(rows) == .confirmed)
    }

    @Test func aFailedRetryMarksAsItsOwnRow() throws {
        let retry = Self.row("enr_a", "blocked", retry: true)
        #expect(try self.mark([Self.failed("enr_a"), retry]) == WeekSummary.mark([retry]))
        #expect(try self.mark([Self.failed("enr_a"), retry]) == .problem)
    }

    @Test func rowsWithoutAnAccountAreKept() throws {
        // Only an account's own earlier rows give way to its retry row.
        let rows = [Self.failed(nil, batch: nil), Self.row("enr_a", "success", retry: true)]
        #expect(try self.mark(rows) == .problem)
    }

    @Test func retryFieldsDecodeAndOlderShapesStillDecode() throws {
        let decoder = JSONDecoder()
        let old = try decoder.decode(
            HistoryEntry.self, from: Data(#"{"enrollmentId":"enr_01","status":"success","mode":"scheduled"}"#.utf8))
        #expect(old.retry == nil)
        let new = try decoder.decode(
            HistoryEntry.self,
            from: Data(#"{"enrollmentId":"enr_01","status":"success","mode":"scheduled","retry":true}"#.utf8))
        #expect(new.retry == true)

        // Engine 1.2.6 shape: no "retry" key at all (the 1.3.0 fixture carries "retry": null).
        let plain = try #require(
            ReplyValidator.payload(
                SlotExplanationResult.self,
                from: try Fixture.output("slot-admitted") {
                    var explanation = $0["explanation"] as? [String: Any] ?? [:]
                    explanation.removeValue(forKey: "retry")
                    $0["explanation"] = explanation
                }))
        #expect(plain.explanation.retry == nil)
        let ran = try #require(
            ReplyValidator.payload(
                SlotExplanationResult.self,
                from: try Fixture.output("slot-admitted") {
                    var explanation = $0["explanation"] as? [String: Any] ?? [:]
                    explanation["retry"] = ["at": Self.eight, "state": "ran", "outcome": "success"]
                    $0["explanation"] = explanation
                }))
        #expect(ran.explanation.retry == SlotRetry(at: Self.eight, state: "ran", outcome: "success", dropped: nil))
        let none = try #require(
            ReplyValidator.payload(
                SlotExplanationResult.self,
                from: try Fixture.output("slot-admitted") {
                    var explanation = $0["explanation"] as? [String: Any] ?? [:]
                    explanation["retry"] = NSNull()
                    $0["explanation"] = explanation
                }))
        #expect(none.explanation.retry == nil)
    }

    static func retry(_ state: String, outcome: String? = nil, dropped: String? = nil) -> SlotRetry {
        SlotRetry(at: Self.eight, state: state, outcome: outcome, dropped: dropped)
    }

    @Test func retryLineSaysWhatHappened() {
        let zone = "Asia/Gaza"
        #expect(RetryText.line(nil, zone: zone) == nil)
        #expect(RetryText.line(Self.retry("pending"), zone: zone) == "Retry at 08:00.")
        #expect(RetryText.line(Self.retry("ran", outcome: "success"), zone: zone) == "Retried at 08:00: confirmed.")
        #expect(
            RetryText.line(Self.retry("ran", outcome: "partial"), zone: zone)
                == "Retried at 08:00: not every account confirmed.")
        #expect(
            RetryText.line(Self.retry("ran", outcome: nil), zone: zone)
                == "Retried at 08:00: no result recorded yet.")
        for outcome in ["blocked", "failed", "uncertain"] {
            #expect(
                RetryText.line(Self.retry("ran", outcome: outcome), zone: zone)
                    == "Retried at 08:00: did not go through.")
        }
        let reasons: [(String?, String)] = [
            ("retry_window_passed", "the Mac was not awake in time"),
            ("retry_gate_schedule_disabled", "scheduling was paused"),
            ("retry_gate_manual_since", "a manual warm-up had already gone out"),
            ("retry_superseded", "a later warm-up took its place"),
            ("retry_gate_clock_unsafe", "a safety check stopped it"),
            ("something_new", "a safety check stopped it"),
            (nil, "a safety check stopped it"),
        ]
        for (code, words) in reasons {
            #expect(
                RetryText.line(Self.retry("dropped", dropped: code), zone: zone)
                    == "Retry at 08:00 did not run: \(words).")
        }
    }

    @Test func retryTimeUsesTheScheduleZone() {
        // 06:00Z: 19:00 in Auckland (UTC+13 in November), whatever the Mac's own zone.
        #expect(RetryText.line(Self.retry("pending"), zone: "Pacific/Auckland") == "Retry at 19:00.")
        #expect(RetryText.line(Self.retry("pending"), zone: "UTC") == "Retry at 06:00.")
    }

    @Test func retryLinesUsePlainWords() {
        let codes = [
            "retry_window_passed", "retry_gate_schedule_disabled", "retry_gate_manual_since", "retry_superseded",
            "retry_gate_other",
        ]
        let ran = [
            Self.retry("ran", outcome: "success"), Self.retry("ran", outcome: "partial"), Self.retry("ran"),
        ]
        let lines =
            [Self.retry("pending"), Self.retry("ran", outcome: "blocked")] + ran
            + codes.map { Self.retry("dropped", dropped: $0) }
        let texts = lines.compactMap { RetryText.line($0, zone: "Asia/Gaza") }
        #expect(texts.count == lines.count)
        #expect(Fixes051.offending(texts).isEmpty)
        #expect(!texts.contains { $0.contains("_") })
    }
}
