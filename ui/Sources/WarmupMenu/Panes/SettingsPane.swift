import AppKit
import SwiftUI
import WarmupCore

/// Start-up choices, alerts, measurement, privacy and the engine connection, behind Cmd-comma.
struct SettingsPane: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Form {
            Section("General") {
                Toggle("Open Warm-up at login", isOn: Binding(
                    get: { self.model.launchAtLogin }, set: { self.model.setLaunchAtLogin($0) }))
                    .accessibilityHint("Adds Warm-up to Login Items so the menu-bar icon and alerts start with your Mac")
                if let issue = self.model.launchIssue { Label(issue, systemImage: "exclamationmark.triangle") }
                if self.model.launchPending {
                    Label(
                        "Waiting for approval: allow Warm-up in System Settings > General > Login Items.",
                        systemImage: "hourglass")
                }
                Picker("Menu bar shows", selection: self.$model.menuBarMode) {
                    Text("Icon only").tag(MenuBarMode.iconOnly)
                    Text("Time left").tag(MenuBarMode.timeLeft)
                    Text("Next time").tag(MenuBarMode.nextTime)
                }
            }
            AlertsSection()
            MeasurementSection()
            PrivacySection()
            AdvancedSection()
        }
        .formStyle(.grouped)
    }
}

private struct AlertsSection: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var alerts: AlertController

    var body: some View {
        Section("Alerts") {
            Toggle("Notify me about missed warm-ups, problems and long pauses", isOn: Binding(
                get: { self.alerts.enabled }, set: { self.alerts.setEnabled($0) }))
                .disabled(!self.alerts.available || !self.model.isBound || self.alerts.pending)
                .accessibilityHint("Off by default. Notifies you of missed or failed warm-ups, and once a day during a pause longer than a day")
            if self.alerts.pending {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Waiting for your answer in the macOS notification prompt…").font(.callout)
                }
            }
            Text("Warm-up checks after each scheduled time and every 15 minutes while it runs.").font(.callout)
            if let issue = self.alerts.issue {
                Label(issue, systemImage: "bell.slash")
            } else if !self.alerts.available {
                Label("Alerts need the installed Warm-up app.", systemImage: "info.circle")
            } else if !self.model.isBound {
                Label("Alerts need a verified engine connection.", systemImage: "info.circle")
            }
        }
    }
}

/// The "count from" day for "Did it help?" (F1), picked in the schedule's zone. Stored on this Mac
/// only; nothing is sent to the engine. The row always shows a date picker and keeps one shape;
/// nothing is stored until Start (work order 145; the 0.7.0 reveal never worked on screen).
private struct MeasurementSection: View {
    @EnvironmentObject private var model: AppModel
    @State private var draft = Date()

    var body: some View {
        let zone = self.zone
        let stored = self.model.effectCountFromDay != nil
        let day = self.day(zone: zone)
        let countFrom = self.model.effectCountFromDay.flatMap {
            EffectReport.countFromStart(day: $0, zone: zone.identifier)
        }
        let now = Int(Date().timeIntervalSince1970 * 1000)
        let latest = Date().addingTimeInterval(Double(EffectReport.maxDaysAhead) * 86_400)
        Section("Measurement") {
            Text(EffectReport.measurementLine(countFrom: countFrom, now: now)).font(.callout)
            HStack {
                DatePicker(
                    "Count \"Did it help?\" from", selection: day, in: ...latest,
                    displayedComponents: .date
                )
                .environment(\.timeZone, zone)
                .environment(\.locale, Locale(identifier: "en_GB"))  // day before month, like "Fri 27 Nov"
                PickedDay(date: day.wrappedValue, zone: zone)
                Button(stored ? "Clear" : "Start") {
                    if stored {
                        self.model.setCountFrom(nil)
                        self.draft = Date()
                    } else {
                        self.model.setCountFrom(ClockTime.day(from: self.draft, zone: zone))
                    }
                }
                .accessibilityLabel(stored ? "Clear the count from date" : "Start counting from this date")
            }
            Text(EffectReport.stopRule).font(.callout)
        }
    }

    private var zone: TimeZone {
        self.model.status.flatMap { TimeZone(identifier: $0.schedule.zone) } ?? .current
    }

    /// No day stored: shows and sets the draft only. A day stored: shows it; a pick sends the picked day.
    private func day(zone: TimeZone) -> Binding<Date> {
        Binding(
            get: {
                guard let day = self.model.effectCountFromDay else { return self.draft }
                guard let start = EffectReport.countFromStart(day: day, zone: zone.identifier) else {
                    return Date()
                }
                return Date(timeIntervalSince1970: Double(start) / 1000)
            },
            set: { picked in
                guard self.model.effectCountFromDay != nil else {
                    self.draft = picked
                    return
                }
                self.model.setCountFrom(ClockTime.day(from: picked, zone: zone))
            })
    }
}

private struct PrivacySection: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Section("Privacy") {
            Toggle("Hide account names", isOn: self.$model.hideAccountNames)
                .accessibilityHint("Shows Account 1, Account 2 instead of names on screen and in the menu")
            Text("Warm-up makes no network requests; the engine sends the warm-ups.").font(.callout)
            Text(
                "It keeps private files on this Mac: the engine connection, a sleep journal (14 days), a usage log "
                    + "(60 days), account nicknames and reviewed sends."
            )
            .font(.callout)
            Text("Copied summaries never include account names or IDs.").font(.callout)
            if let folder = BindingStore.defaultStore()?.directory {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
                    .accessibilityLabel("Show Warm-up's private folder in Finder")
            }
        }
    }
}

private struct AdvancedSection: View {
    @EnvironmentObject private var model: AppModel
    @State private var wakeHelp = false

    var body: some View {
        Section("Advanced") {
            if ReconnectCard.shown(issue: self.model.bindingIssue) {
                ReconnectCardView()
            } else if let issue = self.model.bindingIssue {
                Label(issue.description, systemImage: "lock.trianglebadge.exclamationmark")
            } else {
                Label("Engine connection: verified", systemImage: "checkmark.seal")
            }
            LabeledContent("Version", value: self.model.versionLine)
            if let issue = self.model.readIssue { Label(issue, systemImage: "exclamationmark.triangle") }
            HStack {
                Button("Copy Status Summary") { self.model.copyStatusDiagnostic() }
                    .disabled(self.model.status == nil || self.model.bindingIssue != nil)
                    .accessibilityHint("Copies codes, counts and local times only. No account names or identifiers.")
                if let copied = self.model.copyConfirmation, copied.hasPrefix("Status") {
                    Label(copied, systemImage: "doc.on.clipboard").font(.callout)
                }
            }
            DisclosureGroup("How to wake the Mac for a warm-up", isExpanded: self.$wakeHelp) { WakeReadinessView() }
            CommandLineToolView()
        }
    }
}

/// "Install command line tool" (F0b C): links the app's `Contents/Helpers/warmctl` into a folder on the
/// PATH without an administrator password. `CommandInstall` decides; it never overwrites anything.
private struct CommandLineToolView: View {
    @State private var message: String?
    @State private var installedLink: String?

    private var helper: String { CommandInstall.helperPath(appBundle: Bundle.main.bundlePath) }

    var body: some View {
        if FileManager.default.isExecutableFile(atPath: self.helper) {
            HStack {
                Button("Install command line tool") {
                    self.apply(CommandInstall.install(helper: self.helper, home: NSHomeDirectory()))
                }
                .accessibilityHint(
                    "Links the \(CommandName.binary) command into a folder on your PATH. It never replaces a file.")
                if let link = self.installedLink {
                    Button("Remove") { self.apply(CommandInstall.remove(link: link, helper: self.helper)) }
                        .accessibilityHint("Removes the link only if it still points to this app.")
                }
            }
            // What is on disk decides, also after a restart or a change made elsewhere.
            .onAppear { self.refresh() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                self.refresh()
            }
            if let message = self.message {
                Text(message).font(.callout).textSelection(.enabled)
            }
        }
    }

    private func apply(_ outcome: CommandInstall.Outcome) {
        self.message = outcome.message
        self.refresh()
    }

    private func refresh() {
        self.installedLink = CommandInstall.installedLink(helper: self.helper, home: NSHomeDirectory())
    }
}

/// Whether the Mac will be awake for the next slot, with a copyable command to schedule a wake.
private struct WakeReadinessView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Text(
            "To book a wake for every warm-up of the next 4 weeks, run scripts/schedule-wakes.sh from the Warm-up "
                + "repository. It asks for your password and replaces only the wakes it booked before."
        )
        .font(.callout)
        switch self.model.wake {
        case let .ready(wakeAt):
            Label("A wake is booked for \(wakeAt).", systemImage: "alarm")
        case .notScheduled:
            let admission = self.model.nextLocalAdmission ?? "the next warm-up"
            Label("No wake is set before \(admission).", systemImage: "moon.zzz")
            Text("If the Mac is asleep at that minute, the warm-up is missed. Keep it awake and plugged in, or add a repeating wake. macOS keeps one repeating wake, so it can cover only one time a day. A closed lid on battery power still sleeps.")
                .font(.callout)
            if let local = self.model.nextLocalAdmission {
                let command = WakeReadiness.suggestedCommand(admission: local)
                HStack {
                    Text(command)
                        .font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled)
                    Spacer()
                    Button("Copy Command") { self.model.copyText(command, confirmation: "Wake command copied") }
                        .accessibilityHint("Copies a Terminal command that wakes the Mac 5 minutes before this time every day. It asks for an administrator password.")
                }
                if let copied = self.model.copyConfirmation, copied.hasPrefix("Wake") {
                    Label(copied, systemImage: "doc.on.clipboard").font(.callout)
                }
                if self.model.wakeRepeatExists {
                    Label(
                        "This Mac already has a repeating wake or power schedule. This command replaces it.",
                        systemImage: "exclamationmark.triangle"
                    )
                    .font(.callout)
                }
            }
        case .unknown:
            Label("The Mac's wake schedule could not be read.", systemImage: "questionmark.circle")
        }
    }
}
