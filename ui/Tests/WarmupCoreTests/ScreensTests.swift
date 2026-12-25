import Foundation
import Testing

/// Throwaway check, never merged: runs `Scripts/screens.sh` and prints what it saw.
@Suite struct ScreensTests {
    @Test func photographHelp() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [root.appendingPathComponent("Scripts/screens.sh").path]
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
    }
}
