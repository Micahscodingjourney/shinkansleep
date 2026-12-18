//
//  EveningPlanSection.swift
//  Shinkansleep — Features/Evening
//
//  Wave 2 (evening): the plan editor's "Morning or evening" section. An evening plan is "get
//  me home on the last train" from the departure station to the destination: it never sets a
//  wake-up alarm, and its getting-ready time is the walk to the station (used for "leave by").
//

import SwiftUI

struct EveningPlanSection: View {
    @Binding var plan: TrainPlan

    /// The walk to the station is short; the morning's getting-ready time can be long.
    static let walkRange: ClosedRange<Int> = 0...60

    var body: some View {
        Section {
            Picker("Kind of trip", selection: $plan.kind) {
                Text("Morning alarm").tag(PlanKind.morning)
                Text("Last train home").tag(PlanKind.evening)
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("planKindPicker")
            if plan.isEvening {
                Stepper(value: $plan.prepMinutes, in: Self.walkRange, step: 1) {
                    LabeledContent("Walk to the station", value: "\(plan.prepMinutes) min")
                }
                .accessibilityValue("\(plan.prepMinutes) minutes")
            }
        } header: {
            Text("Morning or evening")
        } footer: {
            Text(plan.isEvening
                 ? "Evening plans never set a wake-up alarm. From 21:00 we watch tonight's last train from your station to where you're going, with live delays, and tell you when to leave. Wake-up and extra sleep below are not used."
                 : "Morning plans wake you before your train, a little later when it runs late.")
        }
        .onChange(of: plan.kind) { _, kind in
            guard kind == .evening else { return }
            plan.prepMinutes = min(max(plan.prepMinutes, Self.walkRange.lowerBound), Self.walkRange.upperBound)
        }
    }
}
