//
//  WatchJourneyView.swift
//  ShinkansleepWatch
//
//  The morning on the wrist: the current `JourneyTimeline` phase, minutes to departure, the
//  next milestone and an "On the platform" button that feeds commute learning on the phone.
//

import SwiftUI

struct WatchJourneyView: View {
    let entry: SharedPlanEntry
    let walkMinutes: Int

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { timeline in
            let journey = snapshot(now: timeline.date)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    Text(LocalizedStringKey(journey.phase.title))
                        .font(.system(.headline, design: .rounded))
                        .foregroundStyle(entry.plan.line.color)
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text("\(journey.minutesToDeparture)")
                            .font(.system(size: 40, weight: .bold, design: .rounded).monospacedDigit())
                            .contentTransition(.numericText())
                        Text("min to departure")
                            .font(.system(.caption, design: .rounded))
                            .foregroundStyle(.secondary)
                    }
                    ProgressView(value: journey.phase >= .onboard ? journey.rideProgress : journey.progress)
                        .tint(entry.plan.line.color)
                    if let next = journey.nextMilestone {
                        LabeledContent(LocalizedStringKey(next.title)) {
                            Text(next.at, format: .dateTime.hour().minute())
                        }
                        .font(.system(.caption, design: .rounded))
                    }
                    Text("\(entry.plan.line.trainName) from \(entry.plan.departureStation) at \(journey.expectedDeparture, format: .dateTime.hour().minute())")
                        .font(.system(.caption2, design: .rounded))
                        .foregroundStyle(.secondary)
                    if journey.phase < .onboard {
                        Button {
                            SmartAlarmController.shared.reachedPlatform()
                        } label: {
                            Label("On the platform", systemImage: "figure.stand")
                        }
                        .tint(Theme.green)
                    }
                }
            }
        }
        .navigationTitle(entry.plan.label)
    }

    private func snapshot(now: Date) -> JourneySnapshot {
        let decision = entry.decision?.wakeDecision
            ?? WakeDecision(wakeAt: entry.alarmAt ?? now, extraSleepMinutes: 0, reason: .noData)
        return JourneyTimeline.compute(plan: entry.plan, decision: decision, now: now, calendar: .current,
                                       walkMinutes: walkMinutes)
    }
}
