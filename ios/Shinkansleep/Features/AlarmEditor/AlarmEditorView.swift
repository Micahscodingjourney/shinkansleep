//
//  AlarmEditorView.swift
//  Shinkansleep — Features/AlarmEditor
//
//  Create or edit a TrainPlan: label, line, station, departure, normal wake,
//  prep time, max extra sleep (0–90, step 5) and weekdays.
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
                TextField("Departure station, e.g. Sendai", text: $draft.departureStation)
                    .textContentType(.location)
                    .accessibilityLabel("Departure station")
            } header: {
                Text("Your train")
            }

            Section {
                LinePicker(selection: $draft.line)
                    .listRowInsets(EdgeInsets(top: 12, leading: 12, bottom: 12, trailing: 12))
            } header: {
                Text("Line")
            }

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

    private var canSave: Bool {
        !draft.label.trimmingCharacters(in: .whitespaces).isEmpty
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

    private func save() {
        var plan = draft
        plan.label = plan.label.trimmingCharacters(in: .whitespacesAndNewlines)
        plan.departureStation = plan.departureStation.trimmingCharacters(in: .whitespacesAndNewlines)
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

    private let columns = [GridItem(.adaptive(minimum: 110), spacing: 10)]

    var body: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 10) {
            ForEach(ShinkansenLine.allCases) { line in
                Button {
                    selection = line
                } label: {
                    LineChip(line: line, isSelected: line == selection)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.plain)
                .accessibilityHint(line.operatorName)
            }
        }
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
