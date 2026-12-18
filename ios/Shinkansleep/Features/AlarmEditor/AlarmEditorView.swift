//
//  AlarmEditorView.swift
//  Shinkansleep — Features/AlarmEditor
//
//  Create or edit a TrainPlan: stations, line, departure, prep time and the wake time
//  derived from them, max extra sleep (0–90, step 5), weekdays and holidays, plus optional
//  changes of train and an "arrive by" time (wave 1: they feed the connection odds only).
//  Stations autocomplete (StationField) and, once one is picked, a card suggests the line
//  (LineSuggester). A new plan has no line until the user or a confident suggestion picks
//  one; Save stays disabled until then. The name is optional ("Shinagawa → Kyoto").
//

import SwiftUI

struct AlarmEditorView: View {
    /// nil = create a new plan.
    var existing: TrainPlan?
    /// Called after a successful save (e.g. to send a train past on Home).
    var onSaved: (TrainPlan) -> Void = { _ in }

    /// A suggestion at least this confident picks the line by itself when none is chosen.
    static let autoPickConfidence = 0.8

    @Environment(AppServices.self) private var services
    @Environment(\.dismiss) private var dismiss

    @State private var draft: TrainPlan
    /// The first train's line; nil until picked (no silent default).
    @State private var selectedLine: ShinkansenLine?
    /// True while the line came from a suggestion rather than a tap, so a better
    /// suggestion (after the destination is filled in) may replace it.
    @State private var lineWasAutoPicked = false
    @State private var departure: Date
    @State private var wake: Date
    /// The user set their own wake time instead of departure − getting ready.
    @State private var wakeIsManual: Bool
    @State private var legs: [LegDraft]
    @State private var firstRideMinutes: Int
    @State private var hasArriveBy: Bool
    @State private var arriveBy: Date
    @State private var isSaving = false
    @State private var confirmDelete = false
    @State private var passBy = PassByState()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showTicketScan = false

    init(existing: TrainPlan? = nil, onSaved: @escaping (TrainPlan) -> Void = { _ in }) {
        self.existing = existing
        self.onSaved = onSaved
        let plan = existing ?? Self.newPlan()
        _draft = State(initialValue: plan)
        _selectedLine = State(initialValue: existing?.line)
        _departure = State(initialValue: WakeSchedule.date(from: plan.departureTime))
        let derived = TrainPlan.wakeTime(forDeparture: plan.departureTime, prepMinutes: plan.prepMinutes)
        let isManual = existing.map { Self.sameClockTime($0.normalWakeTime, derived) == false } ?? false
        _wakeIsManual = State(initialValue: isManual)
        _wake = State(initialValue: WakeSchedule.date(from: isManual ? plan.normalWakeTime : derived))
        _legs = State(initialValue: plan.transfers.map(LegDraft.init(leg:)))
        _firstRideMinutes = State(initialValue: plan.firstLegRideMinutes ?? 30)
        _hasArriveBy = State(initialValue: plan.arriveBy != nil)
        _arriveBy = State(initialValue: WakeSchedule.date(from: plan.arriveBy ?? DateComponents(hour: 9, minute: 0)))
    }

    private static func newPlan() -> TrainPlan {
        var plan = TrainPlan.sample()
        plan.label = ""
        plan.departureStation = ""
        return plan
    }

    private static func sameClockTime(_ a: DateComponents, _ b: DateComponents) -> Bool {
        (a.hour ?? 0) == (b.hour ?? 0) && (a.minute ?? 0) == (b.minute ?? 0)
    }

    var body: some View {
        Form {
            Section {
                StationField(placeholder: "Departure station, e.g. Sendai",
                             accessibilityName: "Departure station",
                             systemImage: "tram.fill",
                             text: $draft.departureStation)
                StationField(placeholder: "Going to, e.g. Tokyo",
                             accessibilityName: "Going to",
                             systemImage: "mappin.and.ellipse",
                             text: arrivalBinding)
                TextField(namePlaceholder, text: $draft.label)
                    .font(.system(.body, design: .rounded, weight: .semibold))
                    .accessibilityLabel("Name (optional)")
            } header: {
                Text("Your train")
            } footer: {
                if let missing = missingTripField {
                    Text(missing)
                }
            }

            // Wave 2 (evening): morning alarm or last train home (evening plans never set a wake alarm).
            EveningPlanSection(plan: $draft)

            Section {
                if !lineSuggestions.isEmpty {
                    LineSuggestionCard(suggestions: lineSuggestions, selection: selectedLine) { line in
                        withAnimation(reduceMotion ? nil : .spring(duration: 0.4, bounce: 0.3)) {
                            pickLine(line)
                        }
                    }
                    .transition(.opacity)
                }
                LinePicker(selection: Binding(get: { selectedLine }, set: { if let line = $0 { pickLine(line) } }))
                    .listRowInsets(EdgeInsets(top: 12, leading: 12, bottom: 12, trailing: 12))
            } header: {
                Text("Line")
            } footer: {
                if selectedLine == nil {
                    Text(lineSuggestions.isEmpty
                         ? "Pick your stations above and we'll suggest the line, or pick the line of the first train you board."
                         : "Pick the line of the first train you board.")
                } else if lineSuggestions.isEmpty {
                    Text("Pick your station above and we'll suggest the line.")
                }
            }
            .animation(reduceMotion ? nil : .spring(duration: 0.4, bounce: 0.2), value: lineSuggestions.map(\.line))
            .onChange(of: lineSuggestions.first?.line) { _, _ in autoPickLine() }

            Section {
                DatePicker("Departs at", selection: $departure, displayedComponents: .hourAndMinute)
                Stepper(value: $draft.prepMinutes, in: 0...180, step: 5) {
                    LabeledContent("Getting ready", value: String(localized: "\(draft.prepMinutes) min"))
                }
                .accessibilityValue("\(draft.prepMinutes) minutes")
                DatePicker("Wake-up", selection: wakeBinding, displayedComponents: .hourAndMinute)
                if wakeIsManual {
                    Button("Wake \(draft.prepMinutes) min before departure", systemImage: "arrow.uturn.backward") {
                        wakeIsManual = false
                        wake = WakeSchedule.date(from: derivedWake)
                    }
                    .font(.system(.subheadline, design: .rounded, weight: .semibold))
                }
                if let warning = timingWarning {
                    Label(warning, systemImage: "exclamationmark.triangle.fill")
                        .font(.system(.footnote, design: .rounded))
                        .foregroundStyle(Theme.amber)
                }
            } header: {
                Text("Times")
            } footer: {
                Text(wakeIsManual
                     ? "Getting ready = from alarm to standing on the platform. You set your own wake-up time."
                     : "Getting ready = from alarm to standing on the platform. Wake-up follows: departure minus getting ready.")
            }
            .onChange(of: departure) { _, _ in followDeparture() }
            .onChange(of: draft.prepMinutes) { _, _ in followDeparture() }

            Section {
                ForEach($legs) { $leg in
                    let number = (legs.firstIndex(where: { $0.id == leg.id }) ?? 0) + 1
                    TransferLegRow(leg: $leg, number: number, destination: draft.arrivalStation) {
                        withAnimation(reduceMotion ? nil : .default) {
                            legs.removeAll { $0.id == leg.id }
                        }
                    }
                }
                Button("Add a change of train", systemImage: "plus.circle.fill") {
                    withAnimation(reduceMotion ? nil : .default) { addLeg() }
                }
                if !legs.isEmpty || hasArriveBy {
                    Stepper(value: $firstRideMinutes, in: PlanLeg.rideRange, step: 1) {
                        LabeledContent(legs.isEmpty ? "Ride" : "First train ride", value: String(localized: "\(firstRideMinutes) min"))
                    }
                    .accessibilityValue("\(firstRideMinutes) minutes")
                }
                Toggle("Arrive by", isOn: $hasArriveBy.animation(reduceMotion ? nil : .default))
                if hasArriveBy {
                    DatePicker("Need to be there", selection: $arriveBy, displayedComponents: .hourAndMinute)
                }
            } header: {
                Text("Changes and arrival")
            } footer: {
                Text("Optional. We use these to tell you the odds of making every change in time. Only your first train can move the alarm.")
            }

            Section {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Max extra sleep")
                        Spacer()
                        Text(draft.maxExtraSleepMinutes == 0 ? "Off" : "\(draft.maxExtraSleepMinutes) min 😴")
                            .fontWeight(.bold)
                            .foregroundStyle(Theme.green)
                            .monospacedDigit()
                    }
                    Slider(value: maxExtraBinding, in: 0...90, step: 5) {
                        Text("Max extra sleep")
                    } minimumValueLabel: {
                        Text("0")
                    } maximumValueLabel: {
                        Text("90")
                    }
                    .tint(Theme.green)
                    .accessibilityValue(draft.maxExtraSleepMinutes == 0 ? "Off" : "\(draft.maxExtraSleepMinutes) minutes")
                }
            } header: {
                Text("When it's late")
            } footer: {
                Text("We only move your alarm later on a confirmed delay of 10 min or more, and never past the time you'd need to still catch it.")
            }

            Section {
                WeekdayPicker(selection: $draft.weekdays)
                if !draft.weekdays.isEmpty {
                    Toggle("Skip public holidays", isOn: $draft.skipHolidays)
                }
            } header: {
                Text("Repeat")
            } footer: {
                Text(repeatFooter)
            }

            Section {
                Toggle("Alarm on", isOn: $draft.isEnabled)
            }

            if existing != nil {
                Section {
                    Button("Delete train", systemImage: "trash", role: .destructive) {
                        confirmDelete = true
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .creamBackground()
        .fontDesign(.rounded)
        .navigationTitle(existing == nil ? "New train" : "Edit train")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            Button {
                save()
            } label: {
                if isSaving {
                    ProgressView().tint(.white)
                } else {
                    Label("Save", systemImage: "checkmark")
                }
            }
            .buttonStyle(PrimaryButtonStyle(tint: selectedLine?.color ?? Theme.blue))
            .disabled(!canSave || isSaving)
            .padding(.horizontal, 20)
            .padding(.bottom, 8)
            .background(Theme.cream.opacity(0.9))
        }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showTicketScan = true
                } label: {
                    Label("Scan ticket", systemImage: "ticket")
                }
            }
        }
        .sheet(isPresented: $showTicketScan) {
            TicketScanSheet { applyTicket($0) }
        }
        .trainPassBy(passBy)
        .confirmationDialog("Delete this train?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                guard let existing else { return }
                Task {
                    await services.delete(planID: existing.id)
                    dismiss()
                }
            }
        }
        .onChange(of: selectedLine) { _, _ in passBy.fire(.left) }
        .onAppear { autoPickLine() }
    }

    // MARK: Logic

    private var maxExtraBinding: Binding<Double> {
        Binding(
            get: { Double(draft.maxExtraSleepMinutes) },
            set: { draft.maxExtraSleepMinutes = Int(($0 / 5).rounded()) * 5 }
        )
    }

    /// The "Going to" text; empty means no destination.
    private var arrivalBinding: Binding<String> {
        Binding(
            get: { draft.arrivalStation ?? "" },
            set: { draft.arrivalStation = $0.isEmpty ? nil : $0 }
        )
    }

    /// Wake-up picker: a change the user makes by hand stops it following the departure.
    private var wakeBinding: Binding<Date> {
        Binding(
            get: { wake },
            set: { newValue in
                wake = newValue
                wakeIsManual = !Self.sameClockTime(WakeSchedule.components(from: newValue), derivedWake)
            }
        )
    }

    /// Departure − getting ready.
    private var derivedWake: DateComponents {
        TrainPlan.wakeTime(forDeparture: WakeSchedule.components(from: departure), prepMinutes: draft.prepMinutes)
    }

    /// The departure or prep time changed: the wake time follows unless the user set their own.
    private func followDeparture() {
        guard !wakeIsManual else { return }
        wake = WakeSchedule.date(from: derivedWake)
    }

    /// Placeholder of the optional name: the automatic one when the stations are in.
    private var namePlaceholder: String {
        let auto = draft.autoLabel
        return auto.isEmpty ? String(localized: "Name (optional)") : auto
    }

    private var repeatFooter: String {
        if draft.weekdays.isEmpty { return String(localized: "No days picked: rings once.") }
        let summary = WakeSchedule.summary(for: draft.weekdays)
        return draft.skipHolidays ? String(localized: "\(summary), not on Japanese public holidays.") : summary
    }

    /// Line suggestions once the departure station is a known station.
    private var lineSuggestions: [LineSuggestion] {
        guard let from = StationCatalog.match(name: draft.departureStation) else { return [] }
        let to = draft.arrivalStation.flatMap { StationCatalog.match(name: $0) }
        return LineSuggester.suggest(from: from, to: to, departure: WakeSchedule.components(from: departure))
    }

    /// The user picked a line (tap on the card or the picker).
    private func pickLine(_ line: ShinkansenLine) {
        selectedLine = line
        lineWasAutoPicked = false
    }

    /// A confident suggestion picks the line when none was chosen by hand.
    private func autoPickLine() {
        guard selectedLine == nil || lineWasAutoPicked,
              let top = lineSuggestions.first, top.confidence >= Self.autoPickConfidence,
              top.line != selectedLine else { return }
        selectedLine = top.line
        lineWasAutoPicked = true
    }

    /// Adds a change of train after the last leg, starting at the suggested transfer
    /// station when there is one. Its line stays empty until picked or suggested.
    private func addLeg() {
        let calendar = Calendar.current
        let previousArrival: Date
        if let last = legs.last {
            previousArrival = last.departure.addingTimeInterval(TimeInterval(last.rideMinutes * 60))
        } else {
            previousArrival = departure.addingTimeInterval(TimeInterval(firstRideMinutes * 60))
        }
        let start = calendar.date(byAdding: .minute, value: PlanLeg.defaultMinTransferMinutes + 2, to: previousArrival)
            ?? previousArrival
        let station = legs.isEmpty
            ? (lineSuggestions.first(where: { $0.line == selectedLine })?.transferStation?.nameEn ?? "")
            : ""
        legs.append(LegDraft(fromStation: station, departure: start))
    }

    /// A trip needs where it starts, where it's going and the line; every change of
    /// train needs a station and a line. The name is optional.
    private var canSave: Bool {
        draft.hasRoute && selectedLine != nil && legs.allSatisfy(\.isComplete)
    }

    /// Why Save is greyed out, when it's because of a missing station.
    private var missingTripField: String? {
        let from = draft.departureStation.trimmingCharacters(in: .whitespacesAndNewlines)
        let to = (draft.arrivalStation ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        switch (from.isEmpty, to.isEmpty) {
        case (true, true): return String(localized: "Add where you get on and where you're going.")
        case (true, false): return String(localized: "Add the station you get on at.")
        case (false, true): return String(localized: "Add where you're going to save this train.")
        default:
            if !legs.allSatisfy(\.isComplete) {
                return String(localized: "Each change of train needs a station and a line.")
            }
            return nil
        }
    }

    /// Wake + prep later than departure means you'd miss the train even on time.
    private var timingWarning: String? {
        let calendar = Calendar.current
        let wakeMinutes = calendar.component(.hour, from: wake) * 60 + calendar.component(.minute, from: wake)
        var departMinutes = calendar.component(.hour, from: departure) * 60 + calendar.component(.minute, from: departure)
        if departMinutes < wakeMinutes { departMinutes += 24 * 60 }
        let slack = departMinutes - wakeMinutes - draft.prepMinutes
        if slack < 0 {
            return String(localized: "With \(draft.prepMinutes) min to get ready you'd miss this train. Wake earlier or shorten prep.")
        }
        return nil
    }

    /// Fills the form from a reviewed ticket scan. Nothing is saved until the user taps Save.
    private func applyTicket(_ plan: TrainPlan) {
        if draft.label.trimmingCharacters(in: .whitespaces).isEmpty { draft.label = plan.label }
        pickLine(plan.line)
        if !plan.departureStation.isEmpty { draft.departureStation = plan.departureStation }
        if let arrival = plan.arrivalStation, !arrival.isEmpty { draft.arrivalStation = arrival }
        draft.weekdays = plan.weekdays
        departure = WakeSchedule.date(from: plan.departureTime)
        wake = WakeSchedule.date(from: plan.normalWakeTime)
        wakeIsManual = !Self.sameClockTime(plan.normalWakeTime,
                                           TrainPlan.wakeTime(forDeparture: plan.departureTime,
                                                              prepMinutes: draft.prepMinutes))
    }

    private func save() {
        guard let line = selectedLine else { return }
        var plan = draft
        plan.line = line
        plan.departureStation = plan.departureStation.trimmingCharacters(in: .whitespacesAndNewlines)
        let arrival = plan.arrivalStation?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        plan.arrivalStation = arrival.isEmpty ? nil : arrival
        plan.label = plan.label.trimmingCharacters(in: .whitespacesAndNewlines)
        if plan.label.isEmpty { plan.label = plan.autoLabel }
        plan.departureTime = WakeSchedule.components(from: departure)
        plan.normalWakeTime = WakeSchedule.components(from: wake)
        plan.transfers = legs.compactMap(\.planLeg)
        plan.arriveBy = hasArriveBy ? WakeSchedule.components(from: arriveBy) : nil
        plan.firstLegRideMinutes = (!plan.transfers.isEmpty || hasArriveBy) ? max(0, firstRideMinutes) : nil
        isSaving = true
        Task {
            await services.save(plan)
            isSaving = false
            onSaved(plan)
            dismiss()
        }
    }
}

// MARK: - Line picker

struct LinePicker: View {
    /// nil = no line picked yet (a new plan): nothing is highlighted.
    @Binding var selection: ShinkansenLine?
    /// Which group of lines is showing; starts on the selected line's group.
    @State private var category: LineCategory?

    private var shownCategory: LineCategory { category ?? selection?.category ?? .shinkansen }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Kind of line", selection: Binding(get: { shownCategory }, set: { category = $0 })) {
                ForEach(LineCategory.allCases) { group in
                    Text(LocalizedStringKey(group.shortTitle)).tag(group)
                }
            }
            .pickerStyle(.segmented)

            Text(LocalizedStringKey(shownCategory.title))
                .font(.system(.footnote, design: .rounded, weight: .semibold))
                .foregroundStyle(Theme.secondaryInk)

            // A plain flow layout, not a LazyVGrid: a lazy grid inside a Form row makes the
            // Form's collection view re-size the cell in a loop and crash when the editor opens.
            ChipFlowLayout(spacing: 10) {
                ForEach(shownCategory.lines) { line in
                    Button {
                        selection = line
                    } label: {
                        LineChip(line: line, isSelected: line == selection)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(line.operatorName)
                }
            }
            .id(shownCategory)
        }
    }
}

/// Lays chips out left to right, wrapping to a new row when one doesn't fit.
struct ChipFlowLayout: Layout {
    var spacing: CGFloat = 10

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let width = rows.map(\.width).max() ?? 0
        let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(rows.count - 1, 0))
        let proposed = proposal.width ?? width
        return CGSize(width: proposed.isFinite ? proposed : width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(width maxWidth: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var current = Row()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let needed = current.indices.isEmpty ? size.width : current.width + spacing + size.width
            if needed > maxWidth, !current.indices.isEmpty {
                rows.append(current)
                current = Row()
            }
            current.width = current.indices.isEmpty ? size.width : current.width + spacing + size.width
            current.height = max(current.height, size.height)
            current.indices.append(index)
        }
        if !current.indices.isEmpty { rows.append(current) }
        return rows
    }
}

// MARK: - Weekday picker

struct WeekdayPicker: View {
    @Binding var selection: Set<Int>

    var body: some View {
        HStack(spacing: 6) {
            ForEach(1...7, id: \.self) { weekday in
                let isOn = selection.contains(weekday)
                Button {
                    if isOn { selection.remove(weekday) } else { selection.insert(weekday) }
                } label: {
                    Text(WakeSchedule.shortWeekdaySymbols[weekday - 1])
                        .font(.system(.body, design: .rounded, weight: .bold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .foregroundStyle(isOn ? .white : Theme.ink)
                        .background(isOn ? Theme.blue : Theme.blue.opacity(0.08), in: .circle)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(WakeSchedule.weekdaySymbols[weekday - 1])
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
    }
}

#Preview {
    NavigationStack { AlarmEditorView() }
        .environment(AppServices.shared)
}
