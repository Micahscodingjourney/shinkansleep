//
//  AlarmEditorView.swift
//  Shinkansleep — Features/AlarmEditor
//
//  Create or edit a TrainPlan: label, line, station, departure, normal wake,
//  prep time, max extra sleep (0–90, step 5) and weekdays. Stations autocomplete
//  (StationField) and, once one is picked, a card suggests the line (LineSuggester).
//

import SwiftUI

struct AlarmEditorView: View {
    /// nil = create a new plan.
    var existing: TrainPlan?
    /// Called after a successful save (e.g. to send a train past on Home).
    var onSaved: (TrainPlan) -> Void = { _ in }

    @Environment(AppServices.self) private var services
    @Environment(\.dismiss) private var dismiss

    @State private var draft: TrainPlan
    @State private var departure: Date
    @State private var wake: Date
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
        _departure = State(initialValue: WakeSchedule.date(from: plan.departureTime))
        _wake = State(initialValue: WakeSchedule.date(from: plan.normalWakeTime))
    }

    private static func newPlan() -> TrainPlan {
        var plan = TrainPlan.sample()
        plan.label = ""
        plan.departureStation = ""
        return plan
    }

    var body: some View {
        Form {
            Section {
                TextField("Commute to Tokyo", text: $draft.label)
                    .font(.system(.title3, design: .rounded, weight: .semibold))
                    .accessibilityLabel("Name")
                StationField(placeholder: "Departure station, e.g. Sendai",
                             accessibilityName: "Departure station",
                             systemImage: "tram.fill",
                             text: $draft.departureStation)
                StationField(placeholder: "Going to, e.g. Tokyo",
                             accessibilityName: "Going to",
                             systemImage: "mappin.and.ellipse",
                             text: arrivalBinding)
            } header: {
                Text("Your train")
            } footer: {
                if let missing = missingTripField {
                    Text(missing)
                }
            }

            Section {
                if !lineSuggestions.isEmpty {
                    LineSuggestionCard(suggestions: lineSuggestions, selection: draft.line) { line in
                        withAnimation(reduceMotion ? nil : .spring(duration: 0.4, bounce: 0.3)) {
                            draft.line = line
                        }
                    }
                    .transition(.opacity)
                }
                LinePicker(selection: $draft.line)
                    .listRowInsets(EdgeInsets(top: 12, leading: 12, bottom: 12, trailing: 12))
            } header: {
                Text("Line")
            } footer: {
                if lineSuggestions.isEmpty {
                    Text("Pick your station above and we'll suggest the line.")
                }
            }
            .animation(reduceMotion ? nil : .spring(duration: 0.4, bounce: 0.2), value: lineSuggestions.map(\.line))

            Section {
                DatePicker("Departs at", selection: $departure, displayedComponents: .hourAndMinute)
                DatePicker("Normal wake-up", selection: $wake, displayedComponents: .hourAndMinute)
                Stepper(value: $draft.prepMinutes, in: 0...180, step: 5) {
                    LabeledContent("Getting ready", value: "\(draft.prepMinutes) min")
                }
                .accessibilityValue("\(draft.prepMinutes) minutes")
                if let warning = timingWarning {
                    Label(warning, systemImage: "exclamationmark.triangle.fill")
                        .font(.system(.footnote, design: .rounded))
                        .foregroundStyle(Theme.amber)
                }
            } header: {
                Text("Times")
            } footer: {
                Text("Getting ready = from alarm to standing on the platform.")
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
            } header: {
                Text("Repeat")
            } footer: {
                Text(draft.weekdays.isEmpty ? "No days picked: rings once." : WakeSchedule.summary(for: draft.weekdays))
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
            .buttonStyle(PrimaryButtonStyle(tint: draft.line.color))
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
        .onChange(of: draft.line) { _, _ in passBy.fire(.left) }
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

    /// Line suggestions once the departure station is a known station.
    private var lineSuggestions: [LineSuggestion] {
        guard let from = StationCatalog.match(name: draft.departureStation) else { return [] }
        let to = draft.arrivalStation.flatMap { StationCatalog.match(name: $0) }
        return LineSuggester.suggest(from: from, to: to, departure: WakeSchedule.components(from: departure))
    }

    /// A trip needs a name, where it starts and where it's going.
    private var canSave: Bool {
        !draft.label.trimmingCharacters(in: .whitespaces).isEmpty && draft.hasRoute
    }

    /// Why Save is greyed out, when it's because of a missing station.
    private var missingTripField: String? {
        let from = draft.departureStation.trimmingCharacters(in: .whitespacesAndNewlines)
        let to = (draft.arrivalStation ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        switch (from.isEmpty, to.isEmpty) {
        case (true, true): return "Add where you get on and where you're going."
        case (true, false): return "Add the station you get on at."
        case (false, true): return "Add where you're going to save this train."
        default: return nil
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
            return "With \(draft.prepMinutes) min to get ready you'd miss this train. Wake earlier or shorten prep."
        }
        return nil
    }

    /// Fills the form from a reviewed ticket scan. Nothing is saved until the user taps Save.
    private func applyTicket(_ plan: TrainPlan) {
        if draft.label.trimmingCharacters(in: .whitespaces).isEmpty { draft.label = plan.label }
        draft.line = plan.line
        if !plan.departureStation.isEmpty { draft.departureStation = plan.departureStation }
        if let arrival = plan.arrivalStation, !arrival.isEmpty { draft.arrivalStation = arrival }
        draft.weekdays = plan.weekdays
        departure = WakeSchedule.date(from: plan.departureTime)
        wake = WakeSchedule.date(from: plan.normalWakeTime)
    }

    private func save() {
        var plan = draft
        plan.label = plan.label.trimmingCharacters(in: .whitespacesAndNewlines)
        plan.departureStation = plan.departureStation.trimmingCharacters(in: .whitespacesAndNewlines)
        let arrival = plan.arrivalStation?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        plan.arrivalStation = arrival.isEmpty ? nil : arrival
        plan.departureTime = WakeSchedule.components(from: departure)
        plan.normalWakeTime = WakeSchedule.components(from: wake)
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
    @Binding var selection: ShinkansenLine
    /// Which group of lines is showing; starts on the selected line's group.
    @State private var category: LineCategory?

    private var shownCategory: LineCategory { category ?? selection.category }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Kind of line", selection: Binding(get: { shownCategory }, set: { category = $0 })) {
                ForEach(LineCategory.allCases) { group in
                    Text(group.shortTitle).tag(group)
                }
            }
            .pickerStyle(.segmented)

            Text(shownCategory.title)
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
