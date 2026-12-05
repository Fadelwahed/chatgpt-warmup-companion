import Foundation
import Testing

@testable import WarmupCore

/// App 0.7.12: one redaction point for log lines, a fixed allow-list for engine codes, and a source
/// check that no account name or ID reaches a logger unredacted.
@Suite struct LogRedaction {
    static let home = "/Users/someone"

    @Test func accountNamesAreReplaced() {
        let line = Log.redact("renamed Work Laptop to Spare", accounts: ["Work Laptop", "Spare"], home: Self.home)
        #expect(line == "renamed <account> to <account>")
    }

    @Test func enrollmentIDsAreReplaced() {
        let line = Log.redact(
            "enr_secret_01 and enr_7f3c2b9e-1d4a-4c11-9b0e-2a6f8d1e5c3b", enrollments: ["enr_secret_01"],
            home: Self.home)
        #expect(line == "<enrollment> and <enrollment>")
    }

    @Test func routerAccountIDsAreReplaced() {
        let line = Log.redact("router router_a is ready", routerAccounts: ["router_a"], home: Self.home)
        #expect(line == "router <router-account> is ready")
    }

    @Test func homePathsAreReplaced() {
        let line = Log.redact(
            "read /Users/someone/.local/share/x/state.json then /Users/someone", home: Self.home)
        #expect(line == "read <home-path> then <home-path>")
        #expect(Log.redact("/Users/someoneelse/file", home: Self.home) == "/Users/someoneelse/file")
        #expect(Log.redact("/Users/someone, then", home: Self.home) == "<home-path>, then")
        #expect(Log.redact("(/Users/someone/a b)", home: Self.home) == "(<home-path> b)")
        #expect(Log.redact("at /Users/someone/x.json.", home: Self.home) == "at <home-path>.")
    }

    @Test func plainTextIsUnchanged() {
        #expect(Log.redact("3 of 4 times ran", home: Self.home) == "3 of 4 times ran")
        #expect(Log.redact("", accounts: [""], home: Self.home) == "")
    }
}

@Suite struct LogPublicValues {
    static let hostile = ["sk-live_abc123", "user@example.com"]

    @Test func knownCodesPass() {
        #expect(Log.code("ready") == "ready")
        #expect(Log.code("no_tick_between") == "no_tick_between")
        #expect(Log.code("stream_or_transport_uncertain") == "stream_or_transport_uncertain")
    }

    @Test func hostileCodesBecomeOther() {
        for value in Self.hostile {
            #expect(Log.code(value) == "other")
        }
        #expect(Log.code("") == "other")
        #expect(Log.code("ready ") == "other")
    }

    /// The same text goes into the log line and the signpost's end field.
    @Test func hostileOutcomeAndReasonInEngineFields() {
        for value in Self.hostile {
            let fields = Log.engineFields(
                command: "status", outcome: value, reason: value, issue: nil, elapsed: .milliseconds(12))
            #expect(fields == "command=status outcome=other reason=other ms=12")
            #expect(!fields.contains(value))
        }
        let known = Log.engineFields(
            command: "history", outcome: "ready", reason: "success", issue: nil, elapsed: .milliseconds(1_500))
        #expect(known == "command=history outcome=ready reason=success ms=1500")
    }

    @Test func issuesLogTheirCaseOnly() {
        for value in Self.hostile {
            for issue: ClientIssue in [.engineNotReady(value), .featureUnavailable(value), .bindingChanged(value)] {
                let fields = Log.engineFields(
                    command: "status", outcome: nil, reason: nil, issue: issue, elapsed: .zero)
                #expect(!fields.contains(value))
                #expect(fields.hasPrefix("command=status issue="))
            }
        }
        #expect(
            Log.engineFields(command: "status", outcome: nil, reason: nil, issue: .timedOut, elapsed: .seconds(10))
                == "command=status issue=timed_out ms=10000")
    }

    @Test func unknownCommandBecomesOther() {
        let fields = Log.engineFields(
            command: "sk-live_abc123", outcome: "ready", reason: "success", issue: nil, elapsed: .zero)
        #expect(fields == "command=other outcome=ready reason=success ms=0")
    }

    @Test func processFieldsCarryNoText() {
        let output = ProcessOutput(
            stdout: Data("sk-live_abc123".utf8), stderr: Data("user@example.com".utf8), exitCode: 2,
            stdoutOverflow: false, stderrOverflow: true, timedOut: false, terminatedBySignal: false)
        let fields = Log.processFields(output, elapsed: .milliseconds(40))
        #expect(fields == "exit=2 timedOut=false overflow=true signal=false ms=40")
        #expect(Log.processFields(nil, elapsed: .milliseconds(3)) == "launch=failed ms=3")
    }

    /// A routine read and its child log only at `.debug` (not stored unless the log is streamed);
    /// failures and unusual outcomes keep `.info` or higher.
    @Test func routineReadsLogAtDebug() {
        #expect(Log.engineLevel(outcome: "ready", issue: nil) == .debug)
        #expect(Log.engineLevel(outcome: "idle", issue: nil) == .debug)
        #expect(Log.engineLevel(outcome: "blocked", issue: nil) == .info)
        #expect(Log.engineLevel(outcome: "sk-live_abc123", issue: nil) == .info)
        #expect(Log.engineLevel(outcome: nil, issue: .timedOut) == .error)
        let clean = ProcessOutput(
            stdout: Data(), stderr: Data(), exitCode: 0, stdoutOverflow: false, stderrOverflow: false,
            timedOut: false, terminatedBySignal: false)
        #expect(Log.processLevel(clean) == .debug)
        var nonZero = clean
        nonZero.exitCode = 2
        #expect(Log.processLevel(nonZero) == .info)
        var timedOut = clean
        timedOut.timedOut = true
        #expect(Log.processLevel(timedOut) == .error)
        #expect(Log.processLevel(nil) == .error)
    }

    @Test func pageNamesAreFixed() {
        #expect(Log.Page.allCases.map(\.rawValue) == ["Overview", "Schedule", "Accounts", "Settings"])
    }

    @Test func stallThresholdIsHalfASecond() {
        #expect(!MainThreadWatchdog.isStall(.milliseconds(500)))
        #expect(MainThreadWatchdog.isStall(.milliseconds(501)))
        #expect(!MainThreadWatchdog.isStall(.milliseconds(20)))
    }
}

/// Every logger or signpost call in the app's sources passes account names, IDs, labels and paths
/// only through `Log.redact`, and marks a value public only when it is an allow-listed code, a
/// count or a fixed field string.
@Suite struct LogSourceHygiene {
    static let sources: URL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Sources")

    static let methods = "debug|info|notice|log|warning|error|fault|critical|trace|beginInterval|endInterval|emitEvent"

    /// Every logger or signposter call in the sources, with its arguments joined onto one line even
    /// when the call spans several.
    static func logLines() throws -> [(String, String)] {
        let files =
            FileManager.default.enumerator(at: Self.sources, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
        #expect(!files.isEmpty)
        let receivers = "Log\\.(engine|read|schedule|alerts|ui|process)|signposter|logger"
        let call = try Regex("(\(receivers))\\.(\(Self.methods))\\(")
        var lines: [(String, String)] = []
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            for match in text.matches(of: call) {
                var depth = 0
                var end = match.range.upperBound
                for index in text[match.range.lowerBound...].indices {
                    if text[index] == "(" { depth += 1 }
                    if text[index] == ")" {
                        depth -= 1
                        if depth == 0 {
                            end = text.index(after: index)
                            break
                        }
                    }
                }
                let joined = text[match.range.lowerBound..<end].split(separator: "\n")
                    .map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
                lines.append((file.lastPathComponent, joined))
            }
        }
        return lines
    }

    @Test func sensitiveValuesPassRedact() throws {
        let sensitive = #/(?i)(account|enrollment|router|label|nickname|name|identity|email|path|home)/#
        let lines = try Self.logLines()
        #expect(!lines.isEmpty)
        for (file, line) in lines {
            // Each interpolation `\(...)`: a sensitive word inside it must come with Log.redact.
            for piece in line.split(separator: "\\(").dropFirst() {
                let inner = piece.prefix { $0 != "\"" }.replacing("engineName", with: "")
                if inner.contains(sensitive) {
                    #expect(inner.contains("Log.redact("), "\(file): \(line)")
                }
            }
        }
    }

    @Test func publicValuesAreFixedFields() throws {
        let allowed = ["fields,", "Log.code(", "page.rawValue,", "milliseconds,", "command.engineName,"]
        for (file, line) in try Self.logLines() {
            for piece in line.split(separator: "\\(").dropFirst() where piece.contains("privacy: .public") {
                let inner = piece.prefix { $0 != "\"" }
                #expect(allowed.contains { inner.hasPrefix($0) }, "\(file): \(line)")
            }
        }
    }
}
