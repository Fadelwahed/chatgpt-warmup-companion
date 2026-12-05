import AppKit
import SwiftUI
import WarmupCore

struct SchedulePane: View {
    @EnvironmentObject private var model: AppModel
    @State private var editing = false
    @State private var earlier = false
    /// The selected row, by occurrence: the two fall-back 01:30s share one slot but not one row.
    @State private var selectedRow: String?
    /// Rows from "Earlier this week" are tagged with this prefix and their slot.
    private static let pastPrefix = "past:"

    var body: some View {
        // HStack, not HSplitView: on the host the split view let the List take its full content
        // height, which pushed the schedule below the window (found in U4 inspection).
        HStack(spacing: 0) {
            List(selection: self.rowSelection) {
                if self.model.projectionStale, let good = self.model.projectionReadAt {
                    StaleBanner(since: self.model.friendly(good))
                }
                if let issue = self.model.projectionIssue, self.model.projection != nil {
                    Label(issue, systemImage: "exclamationmark.triangle")
                }
                if let projection = self.model.projection {
                    self.summarySection(projection)
                    self.todaySection(projection)
                    self.comingSection(projection)
                    self.earlierSection(today: projection.localDate)
                } else if let issue = self.model.projectionIssue ?? self.model.readIssue {
                    Label(issue, systemImage: "exclamationmark.triangle")
                    Button("Refresh") { Task { await self.model.refreshAll(force: true) } }
                } else {
                    Text(self.model.isBound ? "Loading schedule…" : "Setup required")
                }
                if self.model.supports("schedule_vacations") || self.model.supports("schedule_undo") {
                    VacationSection(input: self.model.vacationInput)
                }
            }
            .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            SlotDetail().frame(minWidth: 300, maxWidth: .infinity, maxHeight: .infinity)
        }
        .sheet(isPresented: self.$editing) {
            ScheduleEditSheet(input: self.model.editorInput).environmentObject(self.model)
        }
        .onAppear { self.selectInitial() }
        .onChange(of: self.model.projection == nil) { self.selectInitial() }
        .onChange(of: self.model.selectedSlot) { _, slot in
            if let slot, self.isPast(slot) { self.earlier = true }
        }
        .onChange(of: self.model.explanation?.explanation.slot) { _, slot in
            if let slot { Announcer.say("Details loaded for \(FriendlyTime.slot(slot, today: self.model.projection?.localDate))") }
        }
        .onChange(of: self.model.proposalIssue) { _, issue in
            if let issue { Announcer.say(issue) }
        }
        .onChange(of: self.model.proposal == nil) { _, isNil in
            if !isNil { Announcer.say("Proposed schedule ready. It is not saved.") }
        }
    }

    /// "08:00, 13:00, 18:00 · every day" with Edit Times…, then spacing advice (F7).
    private func summarySection(_ projection: ScheduleProjection) -> some View {
        Section {
            HStack {
                Text(self.summary(projection)).font(.callout)
                Spacer()
                Button("Edit Times…") { self.editing = true }
                    .disabled(!self.model.isBound)
                    .accessibilityHint("Opens the time editor. Nothing changes until you preview and save.")
            }
            ForEach(self.spacingAdvice, id: \.self) { advice in
                Label(advice, systemImage: "exclamationmark.triangle").font(.callout)
            }
            if let wakes = ScheduleWakeText.summary(
                plan: self.model.wakePlan, scheduleEnabled: projection.scheduleEnabled)
            {
                Text(wakes).font(.callout).accessibilityLabel(wakes)
                if let caption = ScheduleWakeText.caption(
                    plan: self.model.wakePlan, scheduleEnabled: projection.scheduleEnabled)
                {
                    Text(caption).font(.caption).foregroundStyle(.secondary)
                }
            }
            if let notice = projection.zoneNotice {
                Label("Time zone changed from \(notice.previousZone) to \(notice.zone).", systemImage: "globe")
            }
            if !projection.scheduleEnabled { Label("Scheduling is paused.", systemImage: "pause.circle") }
        }
    }

    /// Today's times with the week strip's mark or a countdown (X6).
    @ViewBuilder
    private func todaySection(_ projection: ScheduleProjection) -> some View {
        if let day = projection.days.first(where: { $0.date == projection.localDate }) {
            let marks = self.model.week.first { $0.date == day.date }?.slots ?? []
            Section {
                if let exclusion = day.exclusion {
                    Label(ScheduleRowText.excluded(exclusion), systemImage: "calendar.badge.minus")
                } else if day.admissions.isEmpty {
                    Text("No warm-ups")
                }
                ForEach(day.admissions) { admission in
                    let mark = marks.first { $0.time == String(admission.slot.suffix(5)) }?.mark
                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        let now = Int(context.date.timeIntervalSince1970 * 1000)
                        HStack {
                            AdmissionRow(
                                admission: admission,
                                words: ScheduleRowText.words(
                                    admission: admission, mark: mark, isNext: admission.next == true, now: now))
                            if let only = ScheduleRowText.todayOnly(
                                admission: admission, projection: projection, now: now)
                            {
                                Text(only).foregroundStyle(.secondary)
                            }
                            if let wake = ScheduleWakeText.row(
                                admission: admission, plan: self.model.wakePlan, now: now)
                            {
                                self.wakeLabel(wake)
                            }
                        }
                        .contentShape(Rectangle())
                        .accessibilityElement(children: .combine)
                    }
                    .tag(admission.id)
                    .accessibilityHint("Shows what happened at this time")
                }
            } header: {
                Text(self.dayTitle(day, zone: projection.zone))
            }
        }
    }

    /// Tomorrow and the following days: one line per day that repeats the recurring times (X6).
    @ViewBuilder
    private func comingSection(_ projection: ScheduleProjection) -> some View {
        let rows = ScheduleFold.days(
            projection: projection, recurring: self.model.status?.schedule.times ?? [],
            today: FriendlyTime.today(zone: projection.zone))
        if !rows.isEmpty {
            Section("Coming days") {
                ForEach(rows) { row in
                    switch row {
                    case let .folded(date, text):
                        let wakes = projection.days.first { $0.date == date }
                            .flatMap { ScheduleWakeText.day($0.admissions, plan: self.model.wakePlan) }
                        HStack {
                            Text(text)
                            Spacer()
                            if let wakes { Text(wakes).foregroundStyle(.secondary) }
                        }
                        .accessibilityElement(children: .combine)
                    case let .expanded(day):
                        HStack {
                            Text(self.dayTitle(day, zone: projection.zone)).font(.headline)
                            Spacer()
                            if let wakes = ScheduleWakeText.day(day.admissions, plan: self.model.wakePlan) {
                                Text(wakes).foregroundStyle(.secondary)
                            }
                        }
                        .accessibilityElement(children: .combine)
                        if let exclusion = day.exclusion {
                            Label(ScheduleRowText.excluded(exclusion), systemImage: "calendar.badge.minus")
                        } else if day.admissions.isEmpty {
                            Text("No warm-ups")
                        }
                        ForEach(day.admissions) { admission in
                            AdmissionRow(admission: admission)
                                .padding(.leading, 12)
                                .tag(admission.id)
                                .accessibilityHint("Shows what happened at this time")
                        }
                    }
                }
            }
        }
    }

    /// Past days from the week strip, so its links for past times land on a row.
    @ViewBuilder
    private func earlierSection(today: String) -> some View {
        let days = self.model.week.filter { $0.date < today }
        if !days.isEmpty {
            Section {
                DisclosureGroup("Earlier this week", isExpanded: self.$earlier) {
                    ForEach(days.reversed()) { day in
                        // Every row in this List needs an identity unique across days (0.6.1).
                        Text(ScheduleDayName.name(day.date, today: today)).font(.headline).id("day:\(day.date)")
                        if day.slots.isEmpty {
                            Text("No warm-ups recorded").foregroundStyle(.secondary).id("empty:\(day.date)")
                        }
                        ForEach(day.slots) { slot in
                            HStack {
                                Text(slot.time).monospacedDigit()
                                Spacer()
                                Text(ScheduleRowText.past(slot.mark))
                            }
                            .padding(.leading, 12)
                            .contentShape(Rectangle())
                            .accessibilityElement(children: .combine)
                            .accessibilityHint("Shows what happened at this time")
                            .tag(Self.pastPrefix + slot.id)
                        }
                    }
                }
            }
        }
    }

    /// "wake booked" with an alarm, or a plain "no wake": a secondary mark, never a warning.
    @ViewBuilder
    private func wakeLabel(_ text: String) -> some View {
        if text == ScheduleWakeText.booked {
            Label(text, systemImage: ScheduleWakeText.bookedSymbol).foregroundStyle(.secondary)
        } else {
            Text(text).foregroundStyle(.secondary)
        }
    }

    private var spacingAdvice: [String] {
        SpacingAdvice.make(
            times: self.model.status?.schedule.times ?? [],
            windowMinutes: SpacingAdvice.observedWindow(log: self.model.usageLog))
    }

    /// Selecting a row explains its slot; a slot chosen elsewhere selects its first row.
    private var rowSelection: Binding<String?> {
        Binding(
            get: {
                if let row = self.selectedRow, self.slot(for: row) == self.model.selectedSlot { return row }
                let rows = self.model.projection?.days.flatMap(\.admissions) ?? []
                if let row = rows.first(where: { $0.slot == self.model.selectedSlot }) { return row.id }
                guard let slot = self.model.selectedSlot, self.isPast(slot) else { return nil }
                return Self.pastPrefix + slot
            },
            set: { row in
                self.selectedRow = row
                if let row, let slot = self.slot(for: row) { Task { await self.model.explain(slot: slot) } }
            })
    }

    private func slot(for row: String) -> String? {
        if row.hasPrefix(Self.pastPrefix) { return String(row.dropFirst(Self.pastPrefix.count)) }
        return self.model.projection?.days.flatMap(\.admissions).first { $0.id == row }?.slot
    }

    /// A slot listed under "Earlier this week".
    private func isPast(_ slot: String) -> Bool {
        guard let today = self.model.projection?.localDate else { return false }
        let date = String(slot.prefix(10))
        let time = String(slot.suffix(5))
        return date < today
            && self.model.week.contains { $0.date == date && $0.slots.contains { $0.time == time } }
    }

    /// On open, select the unseen problem, else the latest finished time today, else the next one
    /// (X5). A time already chosen (from Overview or the menu) is kept.
    private func selectInitial() {
        guard self.model.selectedSlot == nil, let projection = self.model.projection else { return }
        let today = projection.days.first { $0.date == projection.localDate }?.admissions ?? []
        let now = Int(Date().timeIntervalSince1970 * 1000)
        guard
            let slot = ScheduleSelection.initial(
                unseenProblem: self.model.glance.unseenProblemSlot, today: today, now: now)
        else { return }
        self.model.selectedSlot = slot
        Task { if self.model.selectedSlot == slot { await self.model.explain(slot: slot) } }
    }

    /// "08:00, 13:00, 18:00 · every day", with the zone only when it is not the Mac's.
    private func summary(_ projection: ScheduleProjection) -> String {
        let times = self.model.status?.schedule.times.joined(separator: ", ") ?? ""
        let days = projection.weekdays.count == 7 ? "every day" : projection.weekdays.map(Wording.weekday).joined(separator: ", ")
        let zone = projection.zone == TimeZone.current.identifier ? "" : " · times in \(projection.zone)"
        return "\(times) · \(days)\(zone)"
    }

    /// "Today, Mon 23 Nov · 3 warm-ups".
    /// "Today, Sun 22 Nov · 3 warm-ups": "Today" only for the current date in `zone` (060-FIX6 item 5).
    private func dayTitle(_ day: ProjectedDay, zone: String) -> String {
        ScheduleDayName.title(day.date, count: day.attemptsPerAccount, today: FriendlyTime.today(zone: zone))
    }
}

/// The time editor in a sheet (X4): Add, Move, Remove, Days; Preview; the proposal with its marks;
/// then Save… (the existing confirmed save) or Cancel (drops the unsaved proposal).
private struct ScheduleEditSheet: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var input: EditorInput
    @Environment(\.dismiss) private var dismiss
    @State private var openedAt = Date()

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section("Edit times") { ScheduleEditor(input: self.input) }
                if let proposal = self.model.proposal {
                    Section {
                        Label("Proposed schedule, not saved", systemImage: "eye")
                        if let summary = self.model.proposalEdit?.summary { Text(summary).font(.callout) }
                    }
                    let current = self.model.proposalBaseline
                    let added = ProposalDiff.added(current: current, proposed: proposal.days)
                    let removed = ProposalDiff.removed(current: current, proposed: proposal.days)
                    ForEach(proposal.days) { day in
                        Section(self.dayTitle(day, today: proposal.localDate)) {
                            if let exclusion = day.exclusion {
                                Label(ScheduleRowText.excluded(exclusion), systemImage: "calendar.badge.minus")
                            }
                            ForEach(day.admissions) { admission in
                                let key = ProposalDiff.key(date: day.date, admission: admission.admission)
                                AdmissionRow(admission: admission, badge: added.contains(key) ? "New" : nil)
                            }
                            // Keyed by date and time: a removed recurring time repeats across days (0.6.1).
                            ForEach((removed[day.date] ?? []).map { "\(day.date)T\($0)" }, id: \.self) { slot in
                                Label("\(slot.suffix(5)) removed", systemImage: "minus.circle")
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                if let report = self.recentReport {
                    Section {
                        Label(report.headline, systemImage: ReportSection.symbol(report.kind))
                            .accessibilityLabel("Result: \(report.headline)")
                    }
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                Spacer()
                Button(self.model.proposal == nil ? "Done" : "Cancel") {
                    self.model.discardProposal()
                    self.dismiss()
                }
                .keyboardShortcut(.cancelAction)
                if self.model.proposal != nil {
                    Button("Save…") { self.model.saveProposal() }
                        .disabled(!self.model.controlsAvailable)
                        .accessibilityHint("Asks for confirmation, then saves the proposed schedule")
                }
            }
            .padding()
        }
        .frame(minWidth: 520, idealWidth: 560, minHeight: 440, idealHeight: 560)
    }

    /// The result of a save made while the sheet is open.
    private var recentReport: OperationReport? {
        guard let report = self.model.report, let at = self.model.reportAt, at >= self.openedAt else { return nil }
        return report
    }

    private func dayTitle(_ day: ProjectedDay, today: String) -> String {
        let relative = FriendlyTime.day(day.date, today: today)
        let full = FriendlyTime.day(day.date, today: nil)
        return relative == full ? full : "\(relative), \(full)"
    }
}

/// Dates for new time off; an ObservableObject because the app avoids the @State macro here.
@MainActor
final class VacationInput: ObservableObject {
    @Published var start = Date().addingTimeInterval(86_400)
    @Published var end = Date().addingTimeInterval(2 * 86_400)
}

/// Increment B: time off (B1) and one undo of the latest time edit (B3).
private struct VacationSection: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var input: VacationInput

    var body: some View {
        Section("Time off") {
            if self.model.supports("schedule_vacations") {
                let ranges = self.model.status?.schedule.vacations ?? []
                let today = self.model.projection?.localDate
                if ranges.isEmpty { Text("No time off saved.").font(.callout) }
                ForEach(ranges, id: \.self) { range in
                    let started = today.map { range.start <= $0 } ?? false
                    HStack {
                        Label(VacationText.range(start: range.start, end: range.end), systemImage: "airplane")
                        Spacer()
                        Button(started ? "End After Today" : "Remove") {
                            self.model.setting(.include(start: range.start, end: range.end))
                        }
                        .modifier(ActionGate(model: self.model, help: "Scheduled warm-ups return for the days after today"))
                    }
                }
                // Shown in the engine's zone, the same calendar the command is encoded in.
                let zone = self.model.status.flatMap { TimeZone(identifier: $0.schedule.zone) } ?? .current
                let tomorrow = self.tomorrow(zone: zone)
                HStack {
                    DatePicker("From", selection: self.$input.start, in: tomorrow..., displayedComponents: .date)
                        .environment(\.timeZone, zone)
                        .environment(\.locale, Locale(identifier: "en_GB"))  // day before month, like "Fri 27 Nov"
                    PickedDay(date: self.input.start, zone: zone)
                }
                HStack {
                    DatePicker(
                        "To", selection: self.$input.end, in: max(self.input.start, tomorrow)...,
                        displayedComponents: .date
                    )
                    .environment(\.timeZone, zone)
                    .environment(\.locale, Locale(identifier: "en_GB"))  // day before month, like "Fri 27 Nov"
                    PickedDay(date: self.input.end, zone: zone)
                }
                Button("Add Time Off") { self.model.addVacation(from: self.input.start, to: self.input.end) }
                    .modifier(ActionGate(model: self.model, help: "No scheduled warm-ups on these days, both included"))
                Text("Time off starts tomorrow at the earliest. To stop today's warm-ups, pause scheduling.")
                    .font(.callout)
            }
            if self.model.supports("schedule_undo"), self.model.status?.undoAvailable == true {
                Button("Undo Last Time Change…") { self.model.setting(.undo) }
                    .modifier(ActionGate(model: self.model, help: "Restores the schedule before your last time change"))
            }
        }
        .onAppear {
            // The defaults were set at launch; after days of running they could be today or earlier.
            let tomorrow = self.tomorrow(zone: self.model.status.flatMap { TimeZone(identifier: $0.schedule.zone) } ?? .current)
            if self.input.start < tomorrow { self.input.start = tomorrow }
            if self.input.end < self.input.start { self.input.end = self.input.start }
        }
    }

    private func tomorrow(zone: TimeZone) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: Date())) ?? Date()
    }
}

/// Form input for the editor. A plain ObservableObject (no SwiftUI macros), so the app builds
/// with the Command Line Tools alone. Display state only; nothing here reaches the engine unsaved.
final class EditorInput: ObservableObject {
    enum Scope: String, CaseIterable { case today = "Today only", recurring = "Every day" }
    enum Change: String, CaseIterable { case add = "Add", move = "Move", remove = "Remove", weekdays = "Days" }

    @Published var scope: Scope = .recurring
    @Published var change: Change = .add
    /// An existing time, chosen from the schedule (Move and Remove).
    @Published var current = ""
    /// A new time from the time picker (Add and Move).
    /// Anchored in UTC on a fixed day: only the hour and minute are used, and UTC has no
    /// clock change that could make a valid time such as 02:30 unrepresentable.
    @Published var newTime = ClockTime.date(from: "09:00", zone: ClockTime.utc, now: Date(timeIntervalSince1970: 0)) ?? Date()
    @Published var days: Set<Int> = Set(1...7)
}

private struct ScheduleEditor: View {
    typealias Scope = EditorInput.Scope
    typealias Change = EditorInput.Change

    @EnvironmentObject private var model: AppModel
    @ObservedObject var input: EditorInput

    private var change: Change { self.input.change }

    /// Today-only edits work on today's times (which may include a today-only addition);
    /// recurring edits work on the recurring times.
    private var times: [String] {
        if self.input.scope == .today, let projection = self.model.projection,
            let today = projection.days.first(where: { $0.date == projection.localDate })
        {
            return Array(Set(today.admissions.map(\.logicalTime))).sorted()
        }
        return self.model.status?.schedule.times ?? []
    }

    var body: some View {
        Picker("Change", selection: self.$input.change) { ForEach(Change.allCases, id: \.self) { Text($0.rawValue) } }
            .pickerStyle(.segmented)
        if self.change == .weekdays {
            HStack {
                ForEach(1...7, id: \.self) { day in
                    Toggle(Wording.weekday(day), isOn: Binding(
                        get: { self.input.days.contains(day) },
                        set: { on in if on { self.input.days.insert(day) } else { self.input.days.remove(day) } }))
                        .toggleStyle(.button)
                        .accessibilityLabel(Wording.weekdayName(day))
                }
            }
            Text("Day changes start tomorrow. Today keeps its current times.").font(.callout)
            if self.input.days.isEmpty { Label("Choose at least one day.", systemImage: "info.circle").font(.callout) }
        } else {
            Picker("Applies to", selection: self.$input.scope) { ForEach(Scope.allCases, id: \.self) { Text($0.rawValue) } }
                .onChange(of: self.input.scope) {
                    if !self.times.contains(self.input.current) { self.input.current = "" }
                }
            if self.change != .add {
                Picker("Time", selection: self.$input.current) {
                    Text("Choose…").tag("")
                    ForEach(self.times, id: \.self) { Text($0).tag($0) }
                }
            }
            if self.change != .remove {
                DatePicker(self.change == .move ? "New time" : "Time", selection: self.$input.newTime, displayedComponents: .hourAndMinute)
                    .environment(\.timeZone, ClockTime.utc)
                    .environment(\.locale, Locale(identifier: "en_GB"))  // 24-hour, like the schedule
            }
            Text(self.input.scope == .today ? "Changes only today's times that have not run yet." : "Starts tomorrow.")
                .font(.callout)
        }
        HStack {
            Button("Preview") { if let edit = self.edit { Task { await self.model.preview(edit) } } }
                .disabled(self.edit == nil || self.model.mutating || !self.model.isBound)
                .accessibilityHint("Shows the schedule this change would produce. Nothing is saved.")
            if let issue = self.model.proposalIssue { Label(issue, systemImage: "exclamationmark.triangle") }
        }
    }

    /// The edit in the engine's argument shape, or nil while the input is incomplete. The engine
    /// validates it again in preview and once more under its lock on save.
    private var edit: ScheduleEdit? {
        let today = self.input.scope == .today
        let picked = ClockTime.string(from: self.input.newTime, zone: ClockTime.utc)
        let current = self.input.current
        switch self.change {
        case .add: return .add(time: picked, today: today)
        // The chosen time must belong to the active scope: switching scope can leave an old choice.
        case .remove: return self.times.contains(current) ? .remove(time: current, today: today) : nil
        case .move: return self.times.contains(current) && current != picked ? .move(from: current, to: picked, today: today) : nil
        case .weekdays: return self.input.days.isEmpty ? nil : .weekdays(self.input.days.sorted())
        }
    }
}

private struct AdmissionRow: View {
    let admission: ProjectedAdmission
    var badge: String?
    /// Today's rows use the Schedule row words (X6) in place of the engine state.
    var words: String?

    var body: some View {
        HStack {
            Text(self.admission.admission).monospacedDigit()
            if self.admission.admission != self.admission.logicalTime {
                Text("moved from \(self.admission.logicalTime)").foregroundStyle(.secondary)
            }
            if let repeated = self.admission.repeatedLocalTime {
                Text(repeated == 1 ? "first (clocks go back)" : "second (clocks go back)").foregroundStyle(.secondary)
            }
            Spacer()
            if let badge = self.badge { Label(badge, systemImage: "plus.circle").foregroundStyle(.tint) }
            if self.admission.next == true, self.words == nil {
                Label("Next", systemImage: "arrow.right.circle").labelStyle(.titleAndIcon)
            }
            // The state is the row's content, so it keeps full contrast.
            Text(self.words ?? Wording.admission(state: self.admission.state, cause: self.admission.cause))
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

private struct SlotDetail: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Group {
            if let result = self.model.explanation {
                let e = result.explanation
                let today = FriendlyTime.today(zone: result.zone)
                Form {
                    Section(FriendlyTime.slot(e.slot, today: today)) {
                        Label(
                            Wording.slotHeadline(verdict: e.verdict, exclusion: e.exclusion),
                            systemImage: Wording.verdictSymbol(e.verdict)
                        ).font(.headline)
                        // A detail still read as running is reloaded once the batch ends (AppModel).
                        if e.verdict != "in_progress", let note = self.model.batchNote(for: e.slot) {
                            Label(note, systemImage: "exclamationmark.triangle").font(.callout)
                        }
                        if let admission = e.admission, admission != e.logicalTime {
                            LabeledContent("Ran at", value: admission)
                        }
                        if let line = RetryText.line(e.retry, zone: result.zone) { Text(line).font(.callout) }
                        if let missed = e.notAdmitted {
                            LabeledContent("Reason", value: Wording.reason(missed.cause))
                            // What happened, whether it still applies, what to do; the sleep note keeps its symbol.
                            let sleep = self.model.sleepNote(for: e, zone: result.zone)
                            ForEach(Array(self.model.missLines(for: e, zone: result.zone).enumerated()), id: \.offset) {
                                if $0.element == sleep {
                                    Label($0.element, systemImage: "moon.zzz").font(.callout)
                                } else {
                                    Text($0.element).font(.callout)
                                }
                            }
                        }
                        if let line = MissExplanation.jobLine(
                            seenAfterwards: e.heartbeat.observedAfterAdmission, verdict: e.verdict)
                        {
                            Text(line).font(.callout)
                        }
                    }
                    ForEach(Array(e.accounts.enumerated()), id: \.offset) { index, account in
                        // Labels on screen (nicknames unless hidden); the copied summary keeps ordinals only.
                        Section(self.model.labels[account.enrollmentId] ?? "Account \(index + 1)") {
                            LabeledContent("Request", value: Wording.dispatch(account.dispatch))
                            LabeledContent("Response", value: Wording.response(account.response))
                            if let reason = account.reason { LabeledContent("Reason", value: Wording.reason(reason)) }
                            Text(Wording.guidance(account.guidance)).font(.callout)
                        }
                    }
                    Section {
                        HStack {
                            Button("Copy Summary") { self.model.copyDiagnostic() }
                                .help("No account names or IDs")
                                .accessibilityHint("Copies reason codes and times only. No account names or IDs.")
                            if let copied = self.model.copyConfirmation, copied.hasPrefix("Warm-up summary") {
                                Label(copied, systemImage: "doc.on.clipboard").font(.callout)
                            }
                        }
                    }
                }
                .formStyle(.grouped)
            } else if self.model.bindingIssue != nil || !self.model.isBound {
                // No usable connection (none, or the engine changed while running): say why, not a
                // spinner or a generic read error.
                EmptyStateView(state: .detailsUnavailable(self.model.bindingIssue))
            } else if let issue = self.model.explanationIssue {
                Label(issue, systemImage: "exclamationmark.triangle").padding()
            } else if self.model.selectedSlot != nil {
                // A time is selected and its details are still being read.
                ProgressView("Loading details…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                EmptyStateView(state: .noSlotSelected)
            }
        }
    }
}
