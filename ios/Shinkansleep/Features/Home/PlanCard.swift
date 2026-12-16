//
//  PlanCard.swift
//  Shinkansleep — Features/Home
//
//  One train plan. Swipe it left or right and a Shinkansen whooshes past that way.
//

import SwiftUI

struct PlanCard: View {
    var plan: TrainPlan
    var record: ScheduledAlarm?
    var status: LineStatus?
    var onToggle: (Bool) -> Void
    var onSwipe: (TrainDirection) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    // Not `private`: keeps the memberwise init internal (HomeView calls it from another file).
    @State var dragOffset: CGFloat = 0

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    LineChip(line: plan.line)
                    Text(WakeSchedule.summary(for: plan.weekdays))
                        .font(.system(.footnote, design: .rounded, weight: .semibold))
                        .foregroundStyle(Theme.secondaryInk)
                }
                Text(plan.label)
                    .font(.system(.title3, design: .rounded, weight: .bold))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(2)
                HStack(spacing: 14) {
                    Label(WakeSchedule.label(for: plan.normalWakeTime), systemImage: "alarm.fill")
                    Label("\(plan.routeLabel) \(WakeSchedule.label(for: plan.departureTime))",
                          systemImage: "tram.fill")
                }
                .font(.system(.subheadline, design: .rounded))
                .foregroundStyle(Theme.secondaryInk)
                .lineLimit(1)
                .minimumScaleFactor(0.8)

                if let record, record.extraSleepMinutes > 0, plan.isEnabled {
                    Text("Ringing at \(record.fireDate.formatted(date: .omitted, time: .shortened)) · +\(record.extraSleepMinutes) min 😴")
                        .font(.system(.subheadline, design: .rounded, weight: .bold))
                        .foregroundStyle(Theme.green)
                }
            }
            Spacer(minLength: 0)
            Toggle("Alarm on", isOn: Binding(get: { plan.isEnabled }, set: { onToggle($0) }))
                .labelsHidden()
                .tint(plan.line.color)
        }
        .card()
        .overlay(alignment: .leading) {
            // Line-colored stripe, like the train's livery.
            UnevenRoundedRectangle(topLeadingRadius: Theme.cornerRadius, bottomLeadingRadius: Theme.cornerRadius)
                .fill(plan.line.color)
                .frame(width: 8)
                .accessibilityHidden(true)
        }
        .opacity(plan.isEnabled ? 1 : 0.6)
        .offset(x: dragOffset)
        .simultaneousGesture(swipe)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
        .accessibilityHint("Double tap to edit.")
        .accessibilityAction(named: plan.isEnabled ? "Turn alarm off" : "Turn alarm on") {
            onToggle(!plan.isEnabled)
        }
    }

    private var swipe: some Gesture {
        DragGesture(minimumDistance: 24)
            .onChanged { value in
                guard abs(value.translation.width) > abs(value.translation.height) else { return }
                if !reduceMotion { dragOffset = value.translation.width * 0.25 }
            }
            .onEnded { value in
                let width = value.translation.width
                if abs(width) > 70, abs(width) > abs(value.translation.height) {
                    onSwipe(width < 0 ? .left : .right)
                }
                if reduceMotion {
                    dragOffset = 0
                } else {
                    withAnimation(.spring(duration: 0.35, bounce: 0.4)) { dragOffset = 0 }
                }
            }
    }

    private var accessibilityText: String {
        var text = "\(plan.label). \(plan.line.englishName) Shinkansen from \(plan.departureStation)\(plan.arrivalStation.map { " to \($0)" } ?? "") at \(WakeSchedule.label(for: plan.departureTime)). Normal wake \(WakeSchedule.label(for: plan.normalWakeTime)), \(WakeSchedule.summary(for: plan.weekdays))."
        if !plan.isEnabled { text += " Alarm off." }
        if let record, record.extraSleepMinutes > 0, plan.isEnabled {
            text += " Moved to \(record.fireDate.formatted(date: .omitted, time: .shortened)), \(record.extraSleepMinutes) extra minutes."
        }
        if let status, status.kind == .suspended { text += " Line suspended." }
        return text
    }
}
