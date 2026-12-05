import AppKit
import SwiftUI
import WarmupCore

extension AppModel {
    /// The on-screen name for an Accounts row: its label (nickname or "Account N"), else the Router
    /// account while names are shown, else "Not enrolled".
    fileprivate func accountLabel(_ row: AccountRow) -> String {
        if let enrollment = row.enrollmentId, let label = self.labels[enrollment] { return label }
        return self.hideAccountNames ? "Not enrolled" : row.routerAccountId
    }
}

struct AccountsPane: View {
    @EnvironmentObject private var model: AppModel
    @State private var selection: String?
    @State private var renaming: AccountRow?
    /// Turned-off accounts are listed last and hidden until asked for, for this session only (0.7.0).
    @State private var showTurnedOff = false

    var body: some View {
        let rows = self.model.accounts?.rows ?? []
        let turnedOff = rows.filter { AccountText.readiness($0) == "Turned off" }
        let others = rows.filter { AccountText.readiness($0) != "Turned off" }
        // With every account turned off there is nothing to tuck away: list them instead of a blank table.
        let visible = AccountText.listed(others: others, turnedOff: turnedOff, showTurnedOff: self.showTurnedOff)
        VStack(alignment: .leading) {
            if let issue = self.model.accountsIssue { Label(issue, systemImage: "exclamationmark.triangle").padding(.horizontal) }
            if self.model.accountsStale, let good = self.model.accountsReadAt {
                StaleBanner(since: self.model.friendly(good)).padding(.horizontal)
            }
            if let reason = self.model.controlsUnavailableReason, self.model.accounts != nil, !self.model.mutating {
                Label("Actions unavailable: \(reason)", systemImage: "info.circle").font(.callout).padding(.horizontal)
            }
            let zone = self.model.status?.schedule.zone ?? TimeZone.current.identifier
            Table(visible, selection: self.$selection) {
                TableColumn("Account") { row in AccountNameCell(model: self.model, row: row) }
                    // Room for "Ready · Account 2"; longer states truncate first (0.6.4). The ideal widths
                    // add up to fit the default window with the actions column whole (0.6.5).
                    .width(min: 160, ideal: 200)
                TableColumn("Last warm-up") { row in
                    let text = AccountText.last(row, zone: zone)
                    Text(text).lineLimit(2).fixedSize(horizontal: false, vertical: true).help(text)
                }
                .width(min: 120, ideal: 160)
                TableColumn("5-hour window") { row in UsageCellView(model: self.model, row: row) }
                    .width(min: 150, ideal: 180)
                TableColumn("Scheduled") { row in
                    if let enrollment = row.enrollmentId, row.enabled, self.model.supports("scheduled_accounts") {
                        ScheduledToggle(
                            model: self.model, enrollment: enrollment,
                            label: self.model.accountLabel(row))
                    } else {
                        Text("—").accessibilityLabel("Not applicable")
                    }
                }
                .width(min: 70, ideal: 76)
                TableColumn("") { row in
                    AccountActions(model: self.model, row: row) { self.renaming = row }
                }
                .width(min: 36, ideal: 40)
            }
            .accessibilityLabel("Accounts")
            .overlay {
                if (self.model.accounts?.rows ?? []).isEmpty {
                    EmptyStateView(
                        state: .accounts(
                            isBound: self.model.isBound, loaded: self.model.accounts != nil,
                            failed: self.model.accountsIssue != nil))
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                // Each button sets the value its title names.
                if !turnedOff.isEmpty, !others.isEmpty {
                    if self.showTurnedOff {
                        Button("Hide turned-off accounts") { self.showTurnedOff = false }.buttonStyle(.link)
                    } else {
                        Button("Show turned-off accounts (\(turnedOff.count))") { self.showTurnedOff = true }
                            .buttonStyle(.link)
                    }
                }
                // A selected row that was just hidden is not described.
                if let id = self.selection, let row = visible.first(where: { $0.id == id }) {
                    let usage = self.model.usageLine(enrollmentId: row.enrollmentId) ?? self.model.usageMissingLabel
                    Label("Usage at last send: \(usage)", systemImage: "gauge.with.dots.needle.50percent").font(.callout)
                    if let cap = row.enrollmentId.flatMap({ self.model.status?.caps?[$0] }) {
                        Label("Daily limit: \(cap) scheduled warm-up\(cap == 1 ? "" : "s")", systemImage: "number.circle").font(.callout)
                    }
                }
                if let notice = self.model.overlapNotice {
                    Label(notice, systemImage: "clock.arrow.circlepath").font(.callout)
                }
                if let report = self.model.report {
                    HStack {
                        Label(report.headline, systemImage: ReportSection.symbol(report.kind))
                            .accessibilityLabel("Result: \(report.headline)")
                        if report.overlap != nil {
                            Button("Run Anyway…") { Task { await self.model.runAnyway(report) } }
                                .disabled(!self.model.controlsAvailable)
                        }
                    }
                }
            }
            .padding([.horizontal, .bottom])
            // Announced once by the Overview pane, which stays loaded in the window.
        }
        .sheet(item: self.$renaming) { row in RenameSheet(model: self.model, row: row) }
        // Hiding names closes an open Rename sheet, whose field shows the nickname.
        .onChange(of: self.model.hideAccountNames) { _, hidden in if hidden { self.renaming = nil } }
    }

}

/// "**Work** · Ready": the bold label, then the state in words with its symbol. The state follows the
/// same rule as the CLI (a block or cooldown in status), and says "last seen Tue" for an old reading.
private struct AccountNameCell: View {
    @ObservedObject var model: AppModel
    let row: AccountRow

    var body: some View {
        let label = self.model.accountLabel(self.row)
        let status = self.model.status
        let state = self.row.enrollmentId.flatMap { id in status?.accounts.first { $0.enrollmentId == id } }
        let now = Int(Date().timeIntervalSince1970 * 1000)
        let look = AccountText.needsLook(self.row, state: state, now: now)
        let number = AccountNaming.numberBeside(
            label: label, number: self.row.enrollmentId.flatMap { self.model.accountNumbers[$0] })
        let words = AccountText.stateLine(
            readiness: AccountText.readiness(self.row, state: state, now: now), observedAt: state?.usage?.observedAt,
            nicknamed: number != nil, now: now, zone: status?.schedule.zone ?? TimeZone.current.identifier)
        // Two lines, so the state is never cut off at the default width (0.6.3).
        VStack(alignment: .leading, spacing: 2) {
            Text(label).fontWeight(.semibold).lineLimit(1).truncationMode(.middle).help(label)
            HStack(spacing: 4) {
                // Orange on the symbol only; the words keep text contrast.
                Label(words, systemImage: AccountText.symbol(self.row, state: state, now: now))
                    .lineLimit(1)
                    .labelStyle(LegendLabelStyle(tint: look ? .orange : .secondary))
                    .foregroundStyle(look ? Color.primary : Color.secondary)
                    .help(words)
                // A nicknamed account also shows its number, which run results use (0.6.4).
                if let number {
                    // Kept whole at narrow widths; the state truncates first (its text is in VoiceOver).
                    Text("· \(number)").foregroundStyle(.secondary).lineLimit(1).fixedSize().layoutPriority(1)
                }
            }
            .font(.callout)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The short window as the provider reported it at the last warm-up (F2): a bar of the used part,
/// neutral once the reset has passed, the words, and the weekly window as a caption.
private struct UsageCellView: View {
    @ObservedObject var model: AppModel
    let row: AccountRow

    var body: some View {
        if let enrollment = self.row.enrollmentId, let status = self.model.status,
            let account = status.accounts.first(where: { $0.enrollmentId == enrollment })
        {
            // Re-evaluated every minute, so "% left" turns into "Ended" once the reset passes.
            TimelineView(.periodic(from: .now, by: 60)) { context in
                let now = Int(context.date.timeIntervalSince1970 * 1000)
                self.cell(UsageText.cell(usage: account.usage, now: now, zone: status.schedule.zone))
            }
        } else {
            Text("—").accessibilityLabel("No usage")
        }
    }

    private func cell(_ cell: UsageCell) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if cell.fraction != nil || cell.ended {
                ProgressView(value: cell.fraction ?? 0)
                    .controlSize(.small)
                    .tint(cell.ended ? Color.secondary : Color.accentColor)
                    .accessibilityHidden(true)
            }
            Text(cell.main).lineLimit(1).help(cell.main)
            if let weekly = cell.weekly { Text(weekly).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
            // When the reading was taken, on its own line so it is never cut off (0.7.0).
            if let seen = cell.seen { Text(seen).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Whether scheduled warm-ups include this account (Increment B2), as a checkbox. A change applies
/// at once (0.5 tiers) and sends the value clicked, not a flip. Table cells get the model passed in:
/// macOS `Table` cells do not inherit environment objects (0.4 crashed opening Accounts).
private struct ScheduledToggle: View {
    @ObservedObject var model: AppModel
    let enrollment: String
    let label: String

    var body: some View {
        let on = self.model.isScheduled(self.enrollment)
        Toggle("Scheduled", isOn: Binding(get: { on }, set: { self.model.setScheduled(self.enrollment, to: $0, account: self.label) }))
            .labelsHidden()
            .modifier(ActionGate(model: self.model, help: on ? "Scheduled warm-ups include this account" : "Scheduled warm-ups leave this account out"))
            .accessibilityLabel("Scheduled warm-ups for \(self.label)")
    }
}

/// The row's actions: rename (local, always available for an enrolled account), and the engine
/// actions warm up, enroll and the daily limit (Increment B4), each confirmed first.
private struct AccountActions: View {
    @ObservedObject var model: AppModel
    let row: AccountRow
    let rename: () -> Void

    var body: some View {
        let enrolled = self.row.enrollmentId != nil && self.row.enabled
        let canEnroll = self.row.enrollmentState == "not_enrolled" && self.row.eligible
        let label = self.model.accountLabel(self.row)
        let gated = !self.model.controlsAvailable
        if enrolled || canEnroll || self.row.enrollmentId != nil {
            Menu {
                if self.row.enrollmentId != nil {
                    // The field would show the saved nickname, which Hide account names keeps off screen.
                    Button("Rename…", action: self.rename).accessibilityLabel("Rename \(label)")
                        .disabled(self.model.hideAccountNames)
                }
                if let enrollment = self.row.enrollmentId, enrolled {
                    Button("Warm Up…") {
                        self.model.request(.runAccount(enrollmentId: enrollment, allowSlotOverlap: false), account: label)
                    }
                    .disabled(gated)
                    if self.model.supports("daily_caps") {
                        let cap = self.model.status?.caps?[enrollment]
                        Menu("Daily Limit: \(cap.map { "\($0) a day" } ?? "none")") {
                            ForEach([1, 2, 3, 4, 6], id: \.self) { count in
                                Button("\(count) a day") { self.cap(enrollment, count) }
                            }
                            Button("No limit") { self.cap(enrollment, nil) }
                        }
                        .disabled(gated)
                    }
                }
                if canEnroll {
                    Button("Enroll…") {
                        // The Router account is named only while names are shown.
                        let shown = self.model.hideAccountNames ? nil : self.row.routerAccountId
                        self.model.request(.enroll(routerAccountId: self.row.routerAccountId), account: shown)
                    }
                        .disabled(gated)
                }
            } label: {
                Label("Actions", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
            }
            // A compact row menu, so the column fits beside the others at the default width (0.6.3).
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(self.model.controlsUnavailableReason.map { "Rename only: \($0)" } ?? "Actions. Warm Up and Enroll ask first; Daily Limit applies at once.")
            .accessibilityLabel("Actions for \(label)")
        } else {
            Text("—").accessibilityLabel("No action available")
        }
    }

    private func cap(_ enrollment: String, _ count: Int?) {
        self.model.setting(.cap(enrollmentId: enrollment, count: count), account: self.model.accountLabel(self.row))
    }
}

/// A nickname for one account (F3), saved on this Mac only. The engine ID shows only while names
/// are not hidden.
private struct RenameSheet: View {
    @ObservedObject var model: AppModel
    let row: AccountRow
    @State private var name: String
    @Environment(\.dismiss) private var dismiss

    init(model: AppModel, row: AccountRow) {
        self.model = model
        self.row = row
        self._name = State(initialValue: row.enrollmentId.flatMap { model.accountNames.nickname(for: $0) } ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Rename \(self.model.accountLabel(self.row))").font(.headline)
            TextField("Name", text: self.$name, prompt: Text("Work"))
                .onSubmit { self.save() }
            if !self.model.hideAccountNames {
                Text(self.row.routerAccountId).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            }
            Text("Saved on this Mac only and never copied. Leave it empty to remove the name.")
                .font(.callout)
                .foregroundStyle(.secondary)
            if let issue = self.model.saveIssue { Label(issue, systemImage: "exclamationmark.triangle").font(.callout) }
            HStack {
                Spacer()
                Button("Cancel") { self.dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { self.save() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 360)
    }

    private func save() {
        guard let enrollment = self.row.enrollmentId else { return }
        if AccountNames.clean(self.name) == (self.model.accountNames.nickname(for: enrollment) ?? "") {
            self.dismiss()
            return
        }
        self.model.rename(account: enrollment, to: self.name)
        if self.model.saveIssue == nil { self.dismiss() }
    }
}
