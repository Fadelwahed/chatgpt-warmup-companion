import Foundation
import Testing

@testable import WarmupCore

/// "What's new" in Help (app 0.7.14).
@Suite struct WhatsNewTests {
    /// What is wrong with a list of versions, so the same rules can be tried on wrong lists below.
    static func problems(_ releases: [WhatsNew.Release], current: String) -> [String] {
        var problems: [String] = []
        if releases.first?.version != current { problems.append("the current version is not first") }
        if releases.count > 3 { problems.append("more than three versions") }
        for (newer, older) in zip(releases, releases.dropFirst())
        where newer.version.compare(older.version, options: .numeric) != .orderedDescending {
            problems.append("\(older.version) is not older than \(newer.version)")
        }
        for release in releases where !(1...4).contains(release.lines.count) {
            problems.append("\(release.version) has \(release.lines.count) lines")
        }
        let texts = releases.flatMap { [$0.heading] + $0.lines }
        problems += Fixes051.offending(texts).map { "not plain words: \($0)" }
        for text in texts {
            for needle in ["install_", "enr_", "/Users/", "~/", ".mjs", "@", "whatsnew."] where text.contains(needle) {
                problems.append("\(needle) in: \(text)")
            }
        }
        return problems
    }

    static func release(_ version: String, _ lines: [String] = ["Something changed."]) -> WhatsNew.Release {
        WhatsNew.Release(version: version, lines: lines)
    }

    @Test func theListFollowsTheRules() {
        #expect(Self.problems(WhatsNew.releases, current: VersionCommand.version).isEmpty)
    }

    /// Every key has its words in the catalog; `releases` would leave a missing one out without a word.
    @Test func everyLineHasItsWords() {
        #expect(WhatsNew.releases.map(\.version) == WhatsNew.keys.map(\.version))
        #expect(WhatsNew.releases.map(\.lines.count) == WhatsNew.keys.map(\.lines.count))
    }

    @Test func helpShowsTheHeadingAndOneBulletPerLine() throws {
        let first = try #require(WhatsNew.releases.first)
        #expect(first.heading == "What's new in \(VersionCommand.version)")
        #expect(first.body == "• Help now starts with what changed in each version.")
        #expect(Self.release("1.0", ["One.", "Two."]).body == "• One.\n• Two.")
    }

    @Test func missingWordsAreLeftOutAndNeverShownAsKeys() {
        #expect(WhatsNew.catalogText("whatsnew.no.such.key") == nil)
        #expect(WhatsNew.releases { _ in nil }.isEmpty)
        let partly = WhatsNew.releases { $0 == "whatsnew.0.7.13.install" ? "Words." : nil }
        #expect(partly == [Self.release("0.7.13", ["Words."])])
    }

    @Test func wrongListsAreCaught() {
        let good = [Self.release("0.7.10"), Self.release("0.7.9")]
        #expect(Self.problems(good, current: "0.7.10").isEmpty)
        #expect(!Self.problems(good, current: "0.7.11").isEmpty)
        #expect(!Self.problems([], current: "0.7.10").isEmpty)
        #expect(!Self.problems([Self.release("0.7.9"), Self.release("0.7.10")], current: "0.7.9").isEmpty)
        #expect(!Self.problems([Self.release("0.7.9"), Self.release("0.7.9")], current: "0.7.9").isEmpty)
        #expect(!Self.problems(["4", "3", "2", "1"].map { Self.release($0) }, current: "4").isEmpty)
        #expect(!Self.problems([Self.release("1", [])], current: "1").isEmpty)
        #expect(!Self.problems([Self.release("1", ["a", "b", "c", "d", "e"])], current: "1").isEmpty)
        #expect(!Self.problems([Self.release("1", ["The next slot is shown."])], current: "1").isEmpty)
        #expect(!Self.problems([Self.release("1", ["Look in ~/Library."])], current: "1").isEmpty)
    }
}
