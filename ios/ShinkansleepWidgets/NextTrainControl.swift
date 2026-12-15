//
//  NextTrainControl.swift
//  ShinkansleepWidgets
//
//  Control Center / Lock Screen / Action button control (iOS 18 controls API).
//  Shows the next departure and its delay; tapping it opens the app on the line status.
//  Assign it to the Action button in Settings → Action Button → Controls → Shinkansleep.
//

import AppIntents
import SwiftUI
import WidgetKit

struct NextTrainControl: ControlWidget {
    static let kind = "com.shinkansleep.controls.nextTrain"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind, provider: Provider()) { value in
            ControlWidgetButton(action: OpenStatusIntent()) {
                Label {
                    Text(value.title)
                    Text(value.subtitle)
                } icon: {
                    Image(systemName: value.symbol)
                }
            }
            .tint(value.isDelayed ? Theme.amber : Theme.green)
        }
        .displayName("Next train")
        .description("Your next departure and its delay. Opens Shinkansleep.")
    }
}

extension NextTrainControl {
    struct Value: Sendable, Equatable {
        var title: String
        var subtitle: String
        var symbol: String
        var isDelayed: Bool

        static let placeholder = Value(title: "Hayabusa 7:05", subtitle: "+25 min", symbol: "tram.fill", isDelayed: true)
        static let empty = Value(title: "Shinkansleep", subtitle: "No train planned", symbol: "tram", isDelayed: false)
    }

    struct Provider: ControlValueProvider {
        var previewValue: Value { .placeholder }

        func currentValue() async throws -> Value {
            Self.value(from: SharedSnapshotStore.read(), now: Date())
        }

        static func value(from snapshot: WidgetSnapshot?, now: Date) -> Value {
            guard let snapshot, let next = snapshot.nextAlarm(after: now) ?? snapshot.plans.first(where: { $0.plan.isEnabled })
            else { return .empty }
            let calendar = Calendar.current
            let status = snapshot.displayStatus(for: next.plan.line, now: now)
            var title = next.plan.line.trainName
            if let decision = next.wakeDecision {
                let departure = WakePlanner.expectedDeparture(plan: next.plan, decision: decision, calendar: calendar)
                title += " " + SmartWakeWindow.clock(departure, calendar)
            }
            let delayed = status?.kind == .delayed || status?.kind == .suspended
            return Value(title: title, subtitle: PlatformCopy.statusShort(status),
                         symbol: delayed ? "tram.fill.tunnel" : "tram.fill", isDelayed: delayed)
        }
    }
}
