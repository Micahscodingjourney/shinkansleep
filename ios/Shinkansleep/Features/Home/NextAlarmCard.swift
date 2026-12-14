//
//  NextAlarmCard.swift
//  Shinkansleep — Features/Home
//
//  Big friendly card: the time the alarm will ring, the normal time it replaced,
//  and "+20 min sleep 😴" when a delay bought extra sleep.
//

import SwiftUI

struct NextAlarmCard: View {
    var next: NextAlarm?
    var onAddTrain: () -> Void

    // Not `private`: a private memberwise-initialized property would make the synthesized
    // memberwise init fileprivate, and HomeView (another file) calls it.
    @ScaledMetric(relativeTo: .largeTitle) var timeSize: CGFloat = 72

    private var isShifted: Bool { (next?.record.extraSleepMinutes ?? 0) > 0 }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                Text(next == nil ? "No alarm set" : "Next alarm")
                    .font(.system(.headline, design: .rounded))
                    .foregroundStyle(Theme.secondaryInk)
                Spacer()
                HStack(spacing: 0) {
                    SmokeView(direction: .right, intensity: isShifted ? 0.35 : 0.6)
                        .frame(width: 44)
                    // The mascot naps when you get extra sleep.
                    ShinkansenView(accent: (next?.plan.line ?? .tohoku).color, cars: 1, isSleeping: isShifted)
                }
                .frame(width: 130, height: 44)
                .accessibilityHidden(true)
            }

            if let next {
                content(for: next)
            } else {
                Text("Add your Shinkansen and sleep in when it runs late.")
                    .font(.system(.title3, design: .rounded, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                Button("Add my train", systemImage: "plus", action: onAddTrain)
                    .buttonStyle(PrimaryButtonStyle())
            }
        }
        .card()
        .accessibilityElement(children: next == nil ? .contain : .ignore)
        .accessibilityLabel(next.map(accessibilityText) ?? "No alarm set")
    }

    @ViewBuilder
    private func content(for next: NextAlarm) -> some View {
        let record = next.record
        let isShifted = record.extraSleepMinutes > 0

        Text(record.fireDate, format: .dateTime.hour().minute())
            .font(.system(size: timeSize, weight: .heavy, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(Theme.ink)
            .minimumScaleFactor(0.5)
            .lineLimit(1)
            .contentTransition(.numericText())

        if isShifted {
            HStack(spacing: 10) {
                Text(record.normalWakeAt, format: .dateTime.hour().minute())
                    .strikethrough()
                    .foregroundStyle(Theme.secondaryInk)
                Text("+\(record.extraSleepMinutes) min sleep 😴")
                    .fontWeight(.bold)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Theme.green.opacity(0.15), in: .capsule)
                    .foregroundStyle(Theme.green)
            }
            .font(.system(.title3, design: .rounded))
            if let note = record.note {
                Label(note, systemImage: "clock.badge.exclamationmark")
                    .font(.system(.subheadline, design: .rounded))
                    .foregroundStyle(Theme.amber)
            }
        } else {
            Text(reasonText(next))
                .font(.system(.subheadline, design: .rounded))
                .foregroundStyle(next.decision?.reason == .suspended ? Theme.red : Theme.secondaryInk)
        }

        Divider().padding(.vertical, 2)

        HStack {
            Label(next.plan.label, systemImage: "tram.fill")
                .font(.system(.body, design: .rounded, weight: .semibold))
                .foregroundStyle(Theme.ink)
                .lineLimit(2)
            Spacer()
            Text(record.fireDate, format: .dateTime.weekday(.abbreviated))
                .font(.system(.subheadline, design: .rounded))
                .foregroundStyle(Theme.secondaryInk)
        }
    }

    private func reasonText(_ next: NextAlarm) -> String {
        switch next.decision?.reason {
        case .suspended:
            "\(next.plan.line.englishName) Shinkansen is suspended — alarm stays at your normal time. Check your route."
        case .belowThreshold:
            "Small delay reported — not enough to change your alarm."
        case .stale, .noData, nil:
            "Normal time. We'll move it later only if your train is confirmed late."
        case .onTime, .delayed, .capped:
            "Your \(next.plan.line.trainName) is on time."
        }
    }

    private func accessibilityText(_ next: NextAlarm) -> String {
        let time = next.record.fireDate.formatted(date: .omitted, time: .shortened)
        var text = "Next alarm at \(time), for \(next.plan.label)."
        if next.record.extraSleepMinutes > 0 {
            let normal = next.record.normalWakeAt.formatted(date: .omitted, time: .shortened)
            text += " \(next.record.extraSleepMinutes) minutes of extra sleep. Normal time was \(normal)."
            if let note = next.record.note { text += " \(note)." }
        } else {
            text += " " + reasonText(next)
        }
        return text
    }
}
