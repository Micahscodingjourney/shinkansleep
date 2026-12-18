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
    /// Visible "…" menu (Edit / Delete). Hidden when nil.
    var onEdit: (() -> Void)? = nil
    var onDelete: (() -> Void)? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    // Not `private`: keeps the memberwise init internal (HomeView calls it from another file).
    @State var dragOffset: CGFloat = 0
    @State var confirmsDelete = false

    var body: some View {
        // Dynamic Type: rows stack vertically at accessibility sizes instead of truncating.
        let large = dynamicTypeSize.isAccessibilitySize
        let outer = large ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
                          : AnyLayout(HStackLayout(alignment: .center, spacing: 16))
        let row = large ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                        : AnyLayout(HStackLayout(spacing: 8))
        outer {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 8) {
                    row {
                        LineChip(line: plan.line)
                        Text(WakeSchedule.summary(for: plan.weekdays))
                            .font(.system(.footnote, design: .rounded, weight: .semibold))
                            .foregroundStyle(Theme.secondaryInk)
                    }
                    // Wave 2 (networkui): live map of the plan's first train.
                    LineMapButton(plan: plan)
                    if onEdit != nil || onDelete != nil {
                        Spacer(minLength: 0)
                        optionsMenu
                    }
                }
                Text(plan.label)
                    .font(.system(.title3, design: .rounded, weight: .bold))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(large ? 4 : 2)
                row {
                    // Wave 2 (evening): evening plans have no wake alarm.
                    if plan.isEvening {
                        Label("Last train home", systemImage: "moon.stars.fill")
                    } else {
                        Label(WakeSchedule.label(for: plan.normalWakeTime), systemImage: "alarm.fill")
                    }
                    Label("\(plan.routeLabel) \(WakeSchedule.label(for: plan.departureTime))",
                          systemImage: "tram.fill")
                }
                .font(.system(.subheadline, design: .rounded))
                .foregroundStyle(Theme.secondaryInk)
                .lineLimit(large ? 3 : 1)
                .minimumScaleFactor(0.8)

                if let record, record.extraSleepMinutes > 0, plan.isEnabled {
                    Text("Ringing at \(record.fireDate.formatted(date: .omitted, time: .shortened)) · +\(record.extraSleepMinutes) min 😴")
                        .font(.system(.subheadline, design: .rounded, weight: .bold))
                        .foregroundStyle(Theme.green)
                }

                // Wave 2 (seats): which car to board for a seat (or the exit), for the next ride.
                SeatCardView(plan: plan)
                // Wave 3 (camera): today's train and platform saved from a departure board.
                BoardPinChip(plan: plan)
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
        .confirmationDialog("Delete this train?", isPresented: $confirmsDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { onDelete?() }
        } message: {
            Text("Its alarm is removed too.")
        }
    }

    /// The visible Edit / Delete menu (also reachable by long press and VoiceOver actions).
    private var optionsMenu: some View {
        Menu {
            if let onEdit {
                Button("Edit", systemImage: "pencil", action: onEdit)
            }
            if onDelete != nil {
                Button("Delete", systemImage: "trash", role: .destructive) { confirmsDelete = true }
            }
        } label: {
            Image(systemName: "ellipsis.circle.fill")
                .font(.system(.title3, design: .rounded))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(plan.line.color)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(.rect)
        }
        .accessibilityLabel("Train options")
        // The card already offers Edit and Delete as VoiceOver actions.
        .accessibilityHidden(true)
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
        let departs = WakeSchedule.label(for: plan.departureTime)
        let wake = WakeSchedule.label(for: plan.normalWakeTime)
        let days = WakeSchedule.summary(for: plan.weekdays)
        var text = String(localized: "\(plan.label). \(plan.line.localizedFullName), \(plan.routeLabel), departs \(departs). Normal wake \(wake), \(days).")
        if !plan.isEnabled { text += " " + String(localized: "Alarm off.") }
        if let record, record.extraSleepMinutes > 0, plan.isEnabled {
            let time = record.fireDate.formatted(date: .omitted, time: .shortened)
            text += " " + String(localized: "Moved to \(time), \(record.extraSleepMinutes) extra minutes.")
        }
        if let status, status.kind == .suspended { text += " " + String(localized: "Line suspended.") }
        return text
    }

}
