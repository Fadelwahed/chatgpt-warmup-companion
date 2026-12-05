import AppKit
import SwiftUI
import WarmupCore

struct StatusPane: View {
    @EnvironmentObject private var model: AppModel
    let openSchedule: () -> Void
    let openSettings: () -> Void

    var body: some View {
        Form {
            if self.model.readIssue != nil, self.model.status != nil, let good = self.model.lastGoodRead {
                Section {
                    HStack {
                        StaleBanner(since: self.model.friendly(good))
                        Spacer()
                        Button("Refresh") { Task { await self.model.refreshAll(force: true) } }
                            .disabled(self.model.refreshing)
                    }
                }
            }
            // A state that blocks everything leads the pane (2026-11-23 UI pass).
            if ReconnectCard.shown(issue: self.model.bindingIssue) { Section { ReconnectCardView() } }
            if let issue = self.model.bindingIssue,
                let setup = EmptyState.setup(issue, executable: Bundle.main.executablePath ?? "WarmupMenu")
            {
                Section { SetupStateView(state: setup) }
            }
            Section { HeroCard(openSchedule: self.openSchedule) }
            if let report = self.model.report { ReportSection(report: report) }
            if let notice = self.model.overlapNotice {
                Section("Last result") { Label(notice, systemImage: "clock.arrow.circlepath") }
            }
            if self.model.setupNeeded, self.model.isBound { SetupCardSection() }
            if self.model.status != nil { TodaySection(openSchedule: self.openSchedule) }
            if let status = self.model.status, self.attentionShown {
                UnresolvedSection(status: status, openSchedule: self.openSchedule)
            }
            if !self.model.week.isEmpty { LastSevenDaysSection(openSchedule: self.openSchedule) }
            if let effect = self.model.effect { EffectSection(effect: effect, openSettings: self.openSettings) }
            if self.model.status != nil { HealthSection() }
            // Reviewed sends leave one quiet line at the end of Overview (0.7.0).
            if self.model.status != nil, !self.attentionShown, !self.model.reviewedUnresolved.isEmpty {
                Section { ReviewedLine(count: self.model.reviewedUnresolved.count) }
            }
        }
        .formStyle(.grouped)
    }

    /// Needs attention shows while unreviewed rows exist, or while reviewed ones are listed again;
    /// otherwise reviewed rows leave one quiet line that lists them again (060-FIX1 item 8).
    private var attentionShown: Bool {
        !self.model.visibleUnresolved.isEmpty || (self.model.showReviewed && !self.model.reviewedUnresolved.isEmpty)
    }
}

/// The verdict at a glance: state symbol, one headline, the next time once with its countdown, the
/// last slot with a way to explain it, the two actions, and when status was last read.
private struct HeroCard: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let openSchedule: () -> Void

    var body: some View {
        let glance = self.model.glance
        let headline = HeroText.headline(glance)
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 16) {
                Image(systemName: glance.symbolName)
                    .font(.title)
                    .imageScale(.large)
                    .foregroundStyle(glance.state.tint)
                    // The state symbol morphs when the state changes and pulses while a change runs;
                    // both follow Reduce Motion.
                    .contentTransition(.symbolEffect(.replace))
                    .animation(self.reduceMotion ? nil : .default, value: glance.symbolName)
                    .symbolEffect(.pulse, isActive: self.model.mutating)
                    .padding(12)
                    .background(Circle().fill(glance.state.tint.opacity(0.16)))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    Text(headline)
                        .font(.title3.weight(.semibold))
                        .accessibilityLabel("Warm-up: \(headline)")
                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        if let line = HeroText.next(glance, countdown: self.countdown(at: context.date)) {
                            Label(line, systemImage: "timer").font(.callout)
                        }
                    }
                    if let last = glance.lastOutcome, let slot = glance.lastOutcomeSlot {
                        HStack(spacing: 8) {
                            Text(last).font(.callout)
                            Button("Explain") {
                                self.openSchedule()
                                Task { await self.model.explain(slot: slot) }
                            }
                            .controlSize(.small)
                            .accessibilityLabel("Explain \(last)")
                            .accessibilityHint("Shows what happened at this time for each account")
                        }
                    }
                    ForEach(glance.notes, id: \.self) { Text($0).font(.callout) }
                }
                Spacer(minLength: 0)
                VStack(alignment: .trailing, spacing: 4) {
                    Button("Refresh") { Task { await self.model.refreshAll(force: true) } }
                        .disabled(!self.model.isBound || self.model.refreshing)
                    Text(self.model.lastChecked.map { "Checked \(self.model.friendly($0))" } ?? "Not checked yet")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if let status = self.model.status {
                HStack {
                    Button("Warm Up Now…") { self.model.request(.runAll(allowSlotOverlap: false)) }
                        .accessibilityHint("Sends one request to each enabled account after you confirm")
                    if status.scheduleEnabled {
                        Button("Pause Scheduling…") {
                            self.model.request(.pause(expectedRevision: status.scheduleRevision))
                        }
                    } else {
                        Button("Resume Scheduling…") {
                            self.model.request(.resume(expectedRevision: status.scheduleRevision))
                        }
                    }
                    if self.model.mutating {
                        ProgressView().controlSize(.small).accessibilityLabel("Change in progress")
                        Text("Working…").font(.callout)
                    }
                }
                .disabled(!self.model.controlsAvailable)
                if let reason = self.model.controlsUnavailableReason, !self.model.mutating {
                    Label(reason, systemImage: "info.circle").font(.callout)
                }
                if self.model.reconcileRequired {
                    Label(
                        "The last change has an unknown outcome. Refresh before trying again.",
                        systemImage: "questionmark.diamond")
                }
            } else if self.model.refreshing {
                ProgressView().controlSize(.small).accessibilityLabel("Reading status")
            }
        }
        .padding(.vertical, 6)
    }

    private func countdown(at now: Date) -> String? {
        guard self.model.glance.state == .scheduled, let status = self.model.status, status.scheduleEnabled,
            let next = status.next, let due = Countdown.date(of: next, zone: status.schedule.zone)
        else { return nil }
        return Countdown.phrase(from: now, to: due)
    }
}

/// Asked once: alerts and opening at login. It goes away when answered or dismissed.
private struct SetupCardSection: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var alerts: AlertController

    var body: some View {
        Section("Finish setting up") {
            Toggle("Notify me about missed warm-ups, problems and long pauses", isOn: Binding(
                get: { self.alerts.enabled }, set: { self.alerts.setEnabled($0) }))
                .disabled(!self.alerts.available || self.alerts.pending)
            Toggle("Open Warm-up at login", isOn: Binding(
                get: { self.model.launchAtLogin }, set: { self.model.setLaunchAtLogin($0) }))
            // A switch that could not change keeps the card and says why here.
            if let issue = self.alerts.issue { Label(issue, systemImage: "exclamationmark.triangle").font(.callout) }
            if let issue = self.model.launchIssue { Label(issue, systemImage: "exclamationmark.triangle").font(.callout) }
            HStack {
                Text("You can change both later in Settings.").font(.callout)
                Spacer()
                Button("Done") { self.model.answerSetup() }
            }
        }
    }
}

extension TodayMark.Kind {
    /// Reinforcing tint; the glyph and words carry the meaning.
    fileprivate var tint: Color {
        switch self {
        case .confirmed: .green
        case .uncertain: .orange
        case .problem, .missed: .red
        case .skipped, .upcoming: .secondary
        }
    }
}

/// Today's times as equal cells: time, mark and one line. Each opens that time on Schedule.
private struct TodaySection: View {
    @EnvironmentObject private var model: AppModel
    let openSchedule: () -> Void

    var body: some View {
        Section("Today") {
            // Marks, availability and click targets come from the date shown now (060-FIX4 item 3).
            TimelineView(.periodic(from: .now, by: 30)) { context in
                let marks = self.model.todayMarks(at: context.date)
                if let marks, !marks.isEmpty {
                    HStack(spacing: 8) {
                        ForEach(marks, id: \.time) { mark in
                            self.cell(mark, words: mark.cellWords(countdown: self.countdown(mark, at: context.date)))
                        }
                    }
                } else {
                    Text(TodayMark.emptyText(available: marks != nil)).font(.callout)
                }
            }
        }
    }

    private func cell(_ mark: TodayMark, words: String) -> some View {
        Button {
            self.open(mark)
        } label: {
            VStack(spacing: 4) {
                Text(mark.shown).font(.headline.monospacedDigit())
                Text(mark.kind.glyph).font(.title3).foregroundStyle(mark.kind.tint)
                Text(words).font(.callout).lineLimit(1)
            }
            .frame(maxWidth: .infinity, minHeight: 28)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.secondary.opacity(0.07)))
        }
        .buttonStyle(.plain)
        .help("\(mark.shown) \(words). Show details.")
        .accessibilityLabel("Open \(mark.shown) details")
        .accessibilityValue(words)
    }

    /// The countdown, only for the next time when it is the mark's own slot.
    private func countdown(_ mark: TodayMark, at now: Date) -> String? {
        guard mark.kind == .upcoming, let status = self.model.status, status.scheduleEnabled, let next = status.next,
            next.slot == mark.slot, let due = Countdown.date(of: next, zone: status.schedule.zone)
        else { return nil }
        return Countdown.phrase(from: now, to: due)
    }

    /// Opens the slot of the date the mark was shown for.
    private func open(_ mark: TodayMark) {
        guard let slot = mark.slot else { return }
        self.openSchedule()
        Task { await self.model.explain(slot: slot) }
    }
}

/// One section over the last seven days: the sentence, the strip with clickable marks, and the
/// breakdown in a disclosure.
private struct LastSevenDaysSection: View {
    @EnvironmentObject private var model: AppModel
    let openSchedule: () -> Void
    @State private var details = false

    var body: some View {
        Section {
            if let report = self.model.weekReport {
                Text(report.headline).font(.headline)
                if let causes = report.causeLine {
                    Text(causes).font(.callout).foregroundStyle(.secondary).accessibilityLabel(causes)
                }
            }
            if let stale = self.model.weekStaleLine { Text(stale).font(.callout) }
            WeekStrip(
                days: self.model.week, runs: RunTimes.make(status: self.model.status, projection: self.model.projection)
            ) { slot in
                self.openSchedule()
                Task { await self.model.explain(slot: slot) }
            }
            if self.model.weekTruncated {
                Text("Only the most recent results fit; older days may be incomplete.").font(.callout)
            }
            if let report = self.model.weekReport {
                DisclosureGroup("Details", isExpanded: self.$details) {
                    ForEach(Array(report.details.enumerated()), id: \.offset) { Text($0.element).font(.callout) }
                    HStack {
                        Button("Copy Weekly Report") { self.model.copyWeekReport() }
                            .accessibilityHint("Copies counts and reasons; accounts are numbered, not named")
                        if let copied = self.model.copyConfirmation, copied.hasPrefix("Weekly") {
                            Label(copied, systemImage: "doc.on.clipboard").font(.callout)
                        }
                    }
                }
            }
        } header: {
            Text("Last 7 days")
        } footer: {
            WeekLegend(days: self.model.week)
        }
    }
}

/// "3 reviewed sends without a result · Show", at the end of Overview when only reviewed rows exist.
private struct ReviewedLine: View {
    @EnvironmentObject private var model: AppModel
    let count: Int

    var body: some View {
        let words = UnresolvedText.reviewed(count: self.count)
        HStack(spacing: 4) {
            Text("\(words) ·").foregroundStyle(.secondary)
            Button("Show") { self.model.showReviewed = true }
                .buttonStyle(.link)
                .accessibilityLabel("Show \(words)")
        }
        .font(.callout)
    }
}

/// Possible sends without a recorded outcome that are not marked as reviewed, grouped by slot; the
/// list folds away past three groups. Reviewed rows are listed again on request (F8).
private struct UnresolvedSection: View {
    @EnvironmentObject private var model: AppModel
    let status: EngineStatus
    let openSchedule: () -> Void
    @State private var expanded = false

    /// The minute each slot ran or runs (app 0.6.9), so groups name the same time as Today.
    private var runs: RunTimes { RunTimes.make(status: self.status, projection: self.model.projection) }

    var body: some View {
        let today = FriendlyTime.today(zone: self.status.schedule.zone)
        let visible = self.model.visibleUnresolved
        let groups = UnresolvedGroup.make(visible, today: today, runs: self.runs)
        Section("Needs attention") {
            if !visible.isEmpty {
                HStack {
                    Label(
                        UnresolvedText.line(count: visible.count, truncated: self.status.unresolvedTruncated == true),
                        systemImage: "questionmark.diamond")
                    Spacer()
                    Button("Mark as Reviewed") { self.model.markReviewed() }
                        .controlSize(.small)
                        .help("Hides these rows in Warm-up only. Nothing is sent to the engine.")
                        .accessibilityLabel(
                            "Mark \(visible.count) send\(visible.count == 1 ? "" : "s") without a result as reviewed")
                }
                if groups.count <= 3 {
                    self.rows(groups)
                } else {
                    DisclosureGroup("Show \(groups.count) times", isExpanded: self.$expanded) { self.rows(groups) }
                }
            }
            if let issue = self.model.saveIssue {
                Label(issue, systemImage: "exclamationmark.triangle").font(.callout)
            }
            self.reviewed(today: today)
        }
    }

    private func rows(_ groups: [UnresolvedGroup]) -> some View {
        ForEach(groups) { group in
            HStack {
                Text(group.text).font(.callout)
                Spacer()
                if let slot = group.slot {
                    Button("Explain") {
                        self.openSchedule()
                        Task { await self.model.explain(slot: slot) }
                    }
                    .controlSize(.small)
                    .accessibilityLabel("Explain \(group.text)")
                }
            }
        }
    }

    /// "Show reviewed" lists hidden rows again; each button sets the value its title names.
    @ViewBuilder
    private func reviewed(today: String?) -> some View {
        let reviewed = self.model.reviewedUnresolved
        if !reviewed.isEmpty {
            if self.model.showReviewed {
                ForEach(UnresolvedGroup.make(reviewed, today: today, runs: self.runs)) { group in
                    Label("\(group.text) · reviewed", systemImage: "checkmark.circle")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Button("Hide") { self.model.showReviewed = false }
                    .buttonStyle(.link)
                    .accessibilityLabel("Hide reviewed sends without a result")
            } else {
                Button("Show reviewed (\(reviewed.count))") { self.model.showReviewed = true }
                    .buttonStyle(.link)
                    .accessibilityLabel("Show \(UnresolvedText.reviewed(count: reviewed.count))")
            }
        }
    }
}

/// "Did it help?": whether warm-ups start a fresh short window, from the usage headers at each send,
/// with progress toward a decision, the decision card (F1) and the per-send list.
private struct EffectSection: View {
    @EnvironmentObject private var model: AppModel
    let effect: EffectState
    let openSettings: () -> Void
    @State private var details = false

    var body: some View {
        let summary = self.effect.summary
        Section {
            Text(EffectReport.headline(summary, upcoming: self.effect.countFromUpcoming)).font(.headline)
            VStack(alignment: .leading, spacing: 4) {
                ProgressView(value: self.effect.progressFraction)
                    .controlSize(.small)
                    .accessibilityLabel("Measurement progress")
                    .accessibilityValue(self.effect.progress)
                Text(self.effect.progress).font(.callout)
            }
            if let decision = self.effect.decision {
                DecisionCard(decision: decision)
            } else if self.effect.countFromLabel == nil {
                HStack {
                    Text(EffectReport.noCountFrom).font(.callout)
                    Spacer()
                    Button(EffectReport.setStartDate) { self.openSettings() }
                        .accessibilityHint("Opens Settings to choose the day the decision period starts")
                }
            }
            if summary.total > 0 || !self.effect.rows.isEmpty {
                DisclosureGroup("Details", isExpanded: self.$details) {
                    ForEach(summary.lines, id: \.self) { Text($0).font(.callout) }
                    Text(EffectReport.stopRule).font(.callout)
                    ForEach(self.effect.rows) { row in EffectRowView(row: row) }
                    HStack {
                        Button("Copy Effect Report") { self.model.copyEffectReport() }
                            .accessibilityHint("Copies counts and sends; accounts are numbered, not named")
                        if let copied = self.model.copyConfirmation, copied.hasPrefix("Effect") {
                            Label(copied, systemImage: "doc.on.clipboard").font(.callout)
                        }
                    }
                }
            }
        } header: {
            Text("Did it help?")
        } footer: {
            Text(EffectReport.footer).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// The decision once enough sends are measured. Only "turn the schedule off" offers Pause
/// Scheduling…, through the same confirmed action as the hero.
private struct DecisionCard: View {
    @EnvironmentObject private var model: AppModel
    let decision: EffectDecision

    var body: some View {
        HStack {
            Label(self.decision.text, systemImage: self.symbol).font(.callout.weight(.semibold))
            Spacer()
            if self.decision.offersPause, let status = self.model.status, status.scheduleEnabled {
                Button("Pause Scheduling…") { self.model.request(.pause(expectedRevision: status.scheduleRevision)) }
                    .modifier(ActionGate(model: self.model, help: "Asks for confirmation, then pauses scheduling"))
                    .accessibilityLabel("Pause scheduling, as the measurement suggests")
            }
        }
    }

    private var symbol: String {
        switch self.decision {
        case .keep: "checkmark.circle"
        case .stop: "pause.circle"
        case .undecided: "questionmark.circle"
        }
    }
}

/// One send: time, account, effect and when its window reset.
private struct EffectRowView: View {
    let row: EffectRow

    var body: some View {
        HStack(spacing: 8) {
            Text(self.row.time).monospacedDigit()
            Text(self.row.label).fontWeight(.semibold)
            Text(self.row.effectWords)
            Spacer(minLength: 4)
            if !self.row.resetText.isEmpty { Text(self.row.resetText).foregroundStyle(.secondary) }
        }
        .font(.callout)
        .accessibilityElement(children: .combine)
    }
}

/// Seven day columns, oldest first. Each mark opens that time's explanation.
private struct WeekStrip: View {
    let days: [WeekDay]
    /// The minute each slot ran or runs, as on Today; labels stay the keys for clicks.
    let runs: RunTimes
    let open: (String) -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            ForEach(self.days) { day in
                let isToday = day.id == self.days.last?.id
                VStack(spacing: 6) {
                    Text(Wording.weekday(day.weekday)).font(.caption.weight(.semibold))
                    Text(String(day.date.suffix(2))).font(.caption.monospacedDigit())
                    Divider()
                    if day.slots.isEmpty {
                        Image(systemName: "circle.dashed").foregroundStyle(.tertiary).accessibilityHidden(true)
                    }
                    ForEach(day.slots) { slot in
                        let shown = slot.shown(runs: self.runs)
                        Button {
                            self.open("\(day.date)T\(slot.time)")
                        } label: {
                            VStack(spacing: 1) {
                                Image(systemName: slot.mark.symbolName).foregroundStyle(slot.mark.tint)
                                Text(shown).font(.caption.monospacedDigit())
                            }
                            .frame(minWidth: 28, minHeight: 28)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("\(shown) \(slot.mark.words). Show details.")
                        .accessibilityLabel("\(shown) \(slot.mark.words)")
                        .accessibilityHint("Shows what happened")
                    }
                    if let manual = day.manualText {
                        Text(manual).font(.caption)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(isToday ? Color.accentColor.opacity(0.12) : Color.secondary.opacity(0.07)))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(isToday ? Color.accentColor.opacity(0.5) : .clear))
                .accessibilityElement(children: .contain)
                .accessibilityLabel((isToday ? "Today, " : "") + day.spoken(runs: self.runs))
            }
        }
        .padding(.vertical, 4)
    }
}

/// Leading-aligned, listing only the marks present this week.
private struct WeekLegend: View {
    let days: [WeekDay]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
                ForEach(WeekDay.marksPresent(self.days), id: \.self) { mark in
                    Label(mark.words.capitalizedFirst, systemImage: mark.symbolName)
                        .labelStyle(LegendLabelStyle(tint: mark.tint))
                }
                if self.days.contains(where: { $0.slots.isEmpty }) {
                    Label("No record", systemImage: "circle.dashed").labelStyle(LegendLabelStyle(tint: .secondary))
                }
            }
            Text(self.hint)
        }
        .font(.subheadline)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var hint: String {
        let click = "Click a time to see what happened."
        return self.days.contains { $0.manualRuns > 0 } ? "\(WeekDay.manualLegend) \(click)" : click
    }
}

extension String {
    fileprivate var capitalizedFirst: String { self.prefix(1).uppercased() + self.dropFirst() }
}

/// Plain checks in one collapsed row: "All checks pass" or the first check that needs a look.
private struct HealthSection: View {
    @EnvironmentObject private var model: AppModel
    @State private var expanded = false

    var body: some View {
        if let status = self.model.status {
            let rows = HealthCheck.rows(
                status: status, observedAt: self.model.lastObservedAt, wake: self.model.wake,
                nextLocalAdmission: self.model.nextLocalAdmission, week: self.model.weekReport)
            let fine = HealthCheck.allFine(rows)
            Section {
                DisclosureGroup(isExpanded: self.$expanded) {
                    ForEach(rows) { row in
                        LabeledContent {
                            Text(row.value).multilineTextAlignment(.trailing)
                        } label: {
                            // Orange on the symbol only: orange text is about 2.2:1 on a light background.
                            Label(row.title, systemImage: row.symbolName)
                                .labelStyle(LegendLabelStyle(tint: row.level == .warning ? .orange : .primary))
                        }
                    }
                } label: {
                    Label(HealthCheck.collapsed(rows), systemImage: fine ? "checkmark.seal" : "exclamationmark.triangle")
                }
            } header: {
                Text("Health")
            }
        }
    }
}

/// First run or a refused binding: what is wrong and the one-time step, at the top of Overview.
private struct SetupStateView: View {
    @EnvironmentObject private var model: AppModel
    let state: EmptyState

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(self.state.title, systemImage: self.state.symbol).font(.headline)
            if let description = self.state.description {
                Text(description).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            if let command = self.state.command {
                Text(command)
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Copy Command") { self.model.copyText(command, confirmation: "Setup command copied") }
                        .accessibilityHint("Copies only the Terminal command. Nothing runs until you paste it.")
                    if let copied = self.model.copyConfirmation, copied.hasPrefix("Setup") {
                        Label(copied, systemImage: "doc.on.clipboard").font(.callout)
                    }
                }
            }
        }
    }
}
