import AppKit
import SwiftUI
import WarmupCore

// State is always shown as text plus a symbol, never by color alone; color only reinforces it.
// Every control that changes engine state asks for confirmation, runs one allowlisted command
// and shows its reply. Results that arrive later are announced to VoiceOver.

/// Speaks a short message to VoiceOver without moving focus.
@MainActor
enum Announcer {
    static func say(_ text: String) {
        AccessibilityNotification.Announcement(text).post()
    }
}

extension GlanceState {
    /// Reinforcing tint for the state; the words and symbol carry the meaning.
    var tint: Color {
        switch self {
        case .scheduled: .green
        case .running: .blue
        case .paused: .gray
        case .attention, .noUpcoming: .orange
        case .blocked: .red
        case .setupRequired, .checking, .unavailable: .secondary
        }
    }
}

extension WeekDay.Mark {
    var tint: Color {
        switch self {
        case .confirmed: .green
        case .uncertain: .orange
        case .problem: .red
        case .missed: .red
        case .skipped: .gray
        }
    }
}

/// Shown wherever values from an older read stay on screen after a failed one.
struct StaleBanner: View {
    let since: String

    var body: some View {
        Label("Showing the last successful read, \(self.since).", systemImage: "clock.badge.exclamationmark")
    }
}

/// After an engine update: the operator's command to reconnect (F4). Warm-up never rebinds itself;
/// it only fills in the command, which runs when the operator pastes it into Terminal.
struct ReconnectCardView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Reconnect to the engine", systemImage: "link.badge.plus").font(.headline)
            Text("The engine changed since Warm-up connected to it. Run this command in Terminal to reconnect.")
                .font(.callout)
            if let command = self.command {
                Text(command)
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Copy Command") { self.model.copyText(command, confirmation: "Reconnect command copied") }
                        .accessibilityLabel("Copy reconnect command")
                        .accessibilityHint("Copies only the Terminal command. Nothing runs until you paste it.")
                    if let copied = self.model.copyConfirmation, copied.hasPrefix("Reconnect") {
                        Label(copied, systemImage: "doc.on.clipboard").font(.callout)
                    }
                }
            } else {
                Text("Refresh to read where the engine is; the command then appears here.").font(.callout)
            }
        }
    }

    private var command: String? {
        guard let status = self.model.status, let executable = Bundle.main.executablePath else { return nil }
        return ReconnectCard.command(executable: executable, status: status)
    }
}

struct LegendLabelStyle: LabelStyle {
    let tint: Color

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 3) {
            configuration.icon.foregroundStyle(self.tint)
            configuration.title
        }
    }
}

struct ReportSection: View {
    @EnvironmentObject private var model: AppModel
    let report: OperationReport

    var body: some View {
        Section {
            HStack {
                Label(self.report.headline, systemImage: Self.symbol(self.report.kind))
                    .accessibilityLabel("Result: \(self.report.headline)")
                Spacer()
                Button("Dismiss") { self.model.dismissReport() }
                    .controlSize(.small)
                    .accessibilityLabel("Dismiss result")
            }
            ForEach(Array(self.report.details.enumerated()), id: \.offset) { Text($0.element).font(.callout) }
            if let overlap = self.report.overlap {
                Button("Run Anyway…") { Task { await self.model.runAnyway(self.report) } }
                    .disabled(!self.model.controlsAvailable)
                    .accessibilityHint("Checks that the warm-up due at \(overlap.admission) is still next, then asks for confirmation")
            }
        } header: {
            Text("Last result" + (self.model.reportAt.map { ", \(self.model.friendly($0))" } ?? ""))
        }
    }

    static func symbol(_ kind: OperationReport.Kind) -> String {
        switch kind {
        case .completed: "checkmark.circle"
        case .partial: "exclamationmark.circle"
        case .refused: "xmark.octagon"
        case .busy: "hourglass"
        case .noWork: "minus.circle"
        case .conflict: "arrow.triangle.2.circlepath.circle"
        case .overlap: "clock.badge.exclamationmark"
        case .unknown: "questionmark.diamond"
        }
    }
}

/// "Fri 27 Nov" beside a date picker, whose system field prints digits only (0.7.1). VoiceOver skips
/// it: the picker already speaks its date.
struct PickedDay: View {
    let date: Date
    let zone: TimeZone

    var body: some View {
        Text(FriendlyTime.picked(self.date, zone: self.zone))
            .font(.callout).foregroundStyle(.secondary).monospacedDigit().accessibilityHidden(true)
    }
}

/// Dims an action while controls are unavailable and says why in its tooltip.
struct ActionGate: ViewModifier {
    @ObservedObject var model: AppModel
    let help: String

    func body(content: Content) -> some View {
        content.disabled(!self.model.controlsAvailable).help(self.model.controlsUnavailableReason ?? self.help)
    }
}

/// A pane with nothing to show, in the system's empty-state layout.
struct EmptyStateView: View {
    let state: EmptyState

    var body: some View {
        ContentUnavailableView {
            Label(self.state.title, systemImage: self.state.symbol)
        } description: {
            if let description = self.state.description { Text(description) }
        }
    }
}
