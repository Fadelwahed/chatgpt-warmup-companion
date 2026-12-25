import ArgumentParser
import Foundation
import Security
import WarmupCore

// F0b A (CLI 0): the command line face. Thin: it parses arguments, reads the outside facts (the pmset
// schedule, the app's signature) and prints what WarmupCore returns. Command structure, `--json` and
// exit codes follow the pattern of CodexBar's and Nameplate's CLIs (MIT); no code was copied.

struct GlobalOptions: ParsableArguments {
    @Flag(help: "Print one JSON object with schemaVersion.")
    var json = false

    @Flag(help: "Indent the JSON.")
    var pretty = false

    @Flag(
        help: """
            Show account names as "Account N" and hide private folder names and email addresses. The app's \
            "Hide account names" switch also applies.
            """
    )
    var redact = false

    var output: OutputOptions { OutputOptions(json: self.json, pretty: self.pretty, redact: self.redact) }
}

@main
struct Warmctl: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: CommandName.binary,
        abstract: "Warm-up from the command line. Reads only: it never sends, signs in or asks a question.",
        discussion: """
            Examples:
              \(CommandName.binary) status
              \(CommandName.binary) status --json --pretty
              \(CommandName.binary) doctor
            """,
        version: VersionCommand.version,
        subcommands: [Status.self, Doctor.self, Version.self, Reads.self])
}

/// Context for one run, from `HOME` (or the account's home when unset).
enum Run {
    static var environment: [String: String] { ProcessInfo.processInfo.environment }

    static func context() throws -> CommandContext {
        guard
            let locations = CommandLocations.resolve(
                environment: Self.environment, accountHome: EngineEnvironment.currentUserHome())
        else {
            Self.emit(CommandOutput(stdout: "", stderr: "Warm-up: the home folder could not be found.", code: 69))
            throw ExitCode(CommandOutput.unavailable)
        }
        return CommandContext.load(locations: locations, app: Self.app, environment: Self.environment)
    }

    /// The app this copy sits in. A helper in `Warm-up.app/Contents/Helpers` does not see the app as its
    /// main bundle (only `Contents/MacOS` does), so the app is found from the executable's real path,
    /// which also follows the link the install button makes.
    static var app: AppInfo {
        guard let executable = Bundle.main.executableURL?.resolvingSymlinksInPath() else { return .outside }
        let folder = executable.deletingLastPathComponent()
        guard folder.path.hasSuffix("/Contents/Helpers"),
            let bundle = Bundle(url: folder.deletingLastPathComponent().deletingLastPathComponent()),
            let identifier = bundle.bundleIdentifier, identifier.hasPrefix(AppSettings.suiteName)
        else { return .outside }
        return AppInfo(
            version: bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
            build: bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String, bundlePath: bundle.bundlePath)
    }

    static func emit(_ output: CommandOutput) {
        if !output.stdout.isEmpty { FileHandle.standardOutput.write(Data(output.stdout.utf8)) }
        if let line = output.stderr { FileHandle.standardError.write(Data((line + "\n").utf8)) }
    }

    static func finish(_ output: CommandOutput) throws {
        Self.emit(output)
        if output.code != 0 { throw ExitCode(output.code) }
    }
}

extension Warmctl {
    struct Status: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "The state in one sentence, the next warm-up and what needs you, with the reading's age.",
            discussion: StatusCommand.savedHelp
        )

        @OptionGroup var global: GlobalOptions

        @Flag(help: ArgumentHelp(StatusCommand.freshHelp))
        var fresh = false

        func run() async throws {
            let context = try Run.context()
            let reader: LiveStatusReader? = (try? context.binding.get()).map {
                EngineStatusReader(binding: $0, home: context.locations.home)
            }
            try Run.finish(
                await StatusCommand.run(context, reader: reader, fresh: self.fresh, options: self.global.output))
        }
    }

    struct Doctor: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Checks tools, folders, permissions, booked wakes and the signature, and prints each fix.")

        @OptionGroup var global: GlobalOptions

        func run() async throws {
            let context = try Run.context()
            let probes = DoctorCommand.Probes(pmset: await Probe.pmset(), signer: Probe.signer(context.app.bundlePath))
            try Run.finish(DoctorCommand.run(context, probes: probes, options: self.global.output))
        }
    }

    struct Version: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Versions of this command, the app and the engine, and the tools it found.")

        @OptionGroup var global: GlobalOptions

        func run() throws {
            try Run.finish(VersionCommand.run(try Run.context(), options: self.global.output))
        }
    }

    struct Reads: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Every location Warm-up reads and keeps.")

        @OptionGroup var global: GlobalOptions

        func run() throws {
            try Run.finish(ReadsCommand.run(try Run.context(), options: self.global.output))
        }
    }
}

/// The outside facts `doctor` reads. Both are read only.
enum Probe {
    /// `/usr/bin/pmset -g sched`, exactly as the app reads it (3 seconds, `LANG=C`). Nil on any failure.
    static func pmset() async -> String? {
        let output = try? await ProcessRunner().run(
            executable: "/usr/bin/pmset", arguments: ["-g", "sched"],
            environment: ["PATH": "/usr/bin:/bin", "LANG": "C"],
            workingDirectory: "/", timeout: .seconds(3), terminateOnOverflow: true)
        guard let output, output.exitCode == 0, !output.timedOut else { return nil }
        return String(data: output.stdout, encoding: .utf8)
    }

    /// The leaf signing certificate's name of the app bundle, read from its code signature. Nil unless the
    /// signature is valid for every file it covers, the helper included.
    static func signer(_ bundlePath: String?) -> String? {
        guard let bundlePath else { return nil }
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: bundlePath) as CFURL, [], &code) == errSecSuccess,
            let code
        else { return nil }
        let checks = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        guard SecStaticCodeCheckValidity(code, checks, nil) == errSecSuccess else { return nil }
        var info: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard SecCodeCopySigningInformation(code, flags, &info) == errSecSuccess,
            let dictionary = info as? [String: Any],
            let certificates = dictionary[kSecCodeInfoCertificates as String] as? [SecCertificate],
            let leaf = certificates.first
        else { return nil }
        return SecCertificateCopySubjectSummary(leaf) as String?
    }
}
