//
//  TransferLegEditor.swift
//  Shinkansleep — Features/AlarmEditor
//
//  Wave 1 (docs/WAVE1.md §3): one change of train in the editor. Station (autocomplete),
//  line (suggested from the station, like the first leg; never a silent default), departure
//  time, ride minutes and the minutes the change needs. Transfer legs only feed the
//  connection odds; they never move the alarm.
//

import SwiftUI

/// Editable form of a `PlanLeg`. `line` stays nil until the user (or a confident
/// suggestion) picks one, so a leg is never saved on a line nobody chose.
struct LegDraft: Identifiable, Equatable {
    let id: UUID
    var line: ShinkansenLine?
    var fromStation: String
    var departure: Date
    var rideMinutes: Int
    var minTransferMinutes: Int

    init(id: UUID = UUID(), line: ShinkansenLine? = nil, fromStation: String = "", departure: Date,
         rideMinutes: Int = 20, minTransferMinutes: Int = PlanLeg.defaultMinTransferMinutes) {
        self.id = id
        self.line = line
        self.fromStation = fromStation
        self.departure = departure
        self.rideMinutes = rideMinutes
        self.minTransferMinutes = minTransferMinutes
    }

    init(leg: PlanLeg) {
        self.init(line: leg.line, fromStation: leg.fromStation,
                  departure: WakeSchedule.date(from: leg.departureTime),
                  rideMinutes: leg.rideMinutes, minTransferMinutes: leg.minTransferMinutes)
    }

    private var trimmedStation: String { fromStation.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// True when the leg has a station and a line.
    var isComplete: Bool { line != nil && !trimmedStation.isEmpty }

    /// The saved leg, or nil while it is incomplete.
    var planLeg: PlanLeg? {
        guard let line, !trimmedStation.isEmpty else { return nil }
        return PlanLeg(line: line, fromStation: trimmedStation,
                       departureTime: WakeSchedule.components(from: departure),
                       rideMinutes: max(0, rideMinutes), minTransferMinutes: max(0, minTransferMinutes))
    }
}

/// The rows for one change of train, inside the editor's "Changes" section.
struct TransferLegRow: View {
    @Binding var leg: LegDraft
    /// 1-based position after the first train, for titles ("Change 1").
    var number: Int
    /// Final destination, to sharpen the line suggestion.
    var destination: String?
    var onRemove: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var suggestions: [LineSuggestion] {
        guard let from = StationCatalog.match(name: leg.fromStation) else { return [] }
        let to = destination.flatMap { StationCatalog.match(name: $0) }
        return LineSuggester.suggest(from: from, to: to, departure: WakeSchedule.components(from: leg.departure))
    }

    var body: some View {
        let suggestions = self.suggestions
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Change \(number)", systemImage: "arrow.triangle.swap")
                    .font(.system(.headline, design: .rounded, weight: .bold))
                    .foregroundStyle(Theme.ink)
                Spacer()
                Button(role: .destructive) {
                    onRemove()
                } label: {
                    Image(systemName: "minus.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.red)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove change \(number)")
            }

            StationField(placeholder: "Change at, e.g. Tokyo",
                         accessibilityName: "Change at",
                         systemImage: "arrow.triangle.swap",
                         text: $leg.fromStation)

            VStack(alignment: .leading, spacing: 8) {
                Text(leg.line == nil ? "Which line?" : "Line")
                    .font(.system(.footnote, design: .rounded, weight: .semibold))
                    .foregroundStyle(leg.line == nil ? Theme.amber : Theme.secondaryInk)
                ChipFlowLayout(spacing: 8) {
                    ForEach(suggestions.prefix(4)) { suggestion in
                        Button {
                            leg.line = suggestion.line
                        } label: {
                            LineChip(line: suggestion.line, isSelected: suggestion.line == leg.line)
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint(suggestion.reason)
                    }
                    if let line = leg.line, !suggestions.prefix(4).contains(where: { $0.line == line }) {
                        LineChip(line: line, isSelected: true)
                    }
                    Menu {
                        ForEach(LineCategory.allCases) { category in
                            Menu(LocalizedStringKey(category.title)) {
                                ForEach(category.lines) { line in
                                    Button(line.displayName) { leg.line = line }
                                }
                            }
                        }
                    } label: {
                        Label("Other line", systemImage: "ellipsis.circle")
                            .font(.system(.subheadline, design: .rounded, weight: .semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(Theme.blue.opacity(0.08), in: .capsule)
                    }
                }
            }

            DatePicker("Departs at", selection: $leg.departure, displayedComponents: .hourAndMinute)
            Stepper(value: $leg.rideMinutes, in: PlanLeg.rideRange, step: 1) {
                LabeledContent("Ride", value: String(localized: "\(leg.rideMinutes) min"))
            }
            .accessibilityValue("\(leg.rideMinutes) minutes")
            Stepper(value: $leg.minTransferMinutes, in: PlanLeg.transferRange, step: 1) {
                LabeledContent("Time to change", value: String(localized: "\(leg.minTransferMinutes) min"))
            }
            .accessibilityValue("\(leg.minTransferMinutes) minutes")
        }
        .padding(.vertical, 4)
        .onChange(of: suggestions.first?.line) { _, _ in autoPick(suggestions) }
        .onAppear { autoPick(suggestions) }
        .animation(reduceMotion ? nil : .spring(duration: 0.3, bounce: 0.2), value: leg.line)
    }

    /// A confident suggestion picks the line when none is chosen yet.
    private func autoPick(_ suggestions: [LineSuggestion]) {
        guard leg.line == nil, let top = suggestions.first,
              top.confidence >= AlarmEditorView.autoPickConfidence else { return }
        leg.line = top.line
    }
}
