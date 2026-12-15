//
//  JourneyLiveActivity.swift
//  ShinkansleepWidgets
//
//  "Journey mode" Live Activity (JourneyActivityAttributes).
//  - Lock Screen: a mini departure board: split-flap departure time, delay badge, a rail with
//    the little Shinkansen at the progress point, and the next milestone. The night before it
//    shows "Alarm 6:30, may shift to 6:50 if delays hold".
//  - Dynamic Island: compact leading = train glyph, compact trailing = minutes to departure
//    (alarm time while asleep); minimal = train glyph in a progress ring; expanded = route,
//    delay, platform hint and the next milestone.
//

import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

struct JourneyLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: JourneyActivityAttributes.self) { context in
            JourneyLockScreenView(attributes: context.attributes, state: context.state,
                                  isStale: context.isStale)
                .activityBackgroundTint(TrainPalette.boardTile.opacity(0.92))
                .activitySystemActionForegroundColor(.white)
                .widgetURL(PlatformLink.status)
        } dynamicIsland: { context in
            let state = context.state
            let attributes = context.attributes
            let livery = TrainLiveryStyle.style(for: attributes.liveryID)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    VStack(alignment: .leading, spacing: 2) {
                        MiniTrain(livery: livery)
                            .frame(width: 44)
                        Text(attributes.line.trainName)
                            .font(.system(.caption, design: .rounded, weight: .bold))
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    VStack(alignment: .trailing, spacing: 2) {
                        DelayBadge(kind: state.statusKind, delayMinutes: state.delayMinutes, compact: true)
                        if state.isNight {
                            Text("Alarm \(WidgetText.clock(state.wakeAt))")
                                .font(.system(.caption2, design: .rounded))
                        } else {
                            Text(timerInterval: Date.now...max(Date.now, state.expectedDeparture), countsDown: true)
                                .font(.system(.caption, design: .rounded, weight: .semibold).monospacedDigit())
                                .multilineTextAlignment(.trailing)
                        }
                    }
                }
                DynamicIslandExpandedRegion(.center) {
                    Text("\(attributes.departureStation) → \(WidgetText.clock(state.expectedDeparture))")
                        .font(.system(.headline, design: .rounded, weight: .bold))
                        .lineLimit(1)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 4) {
                        ProgressRail(kind: state.statusKind, delayMinutes: state.delayMinutes,
                                     progress: state.progress, livery: livery)
                            .frame(height: 16)
                        HStack {
                            Text(state.nightNote ?? state.nextMilestoneText)
                                .font(.system(.caption, design: .rounded))
                                .lineLimit(2)
                            Spacer(minLength: 4)
                            if let hint = state.platformHint, !state.isNight {
                                Text(hint)
                                    .font(.system(.caption2, design: .rounded))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            if !state.isNight {
                                // Opens the app's rider-report sheet for this line.
                                Link(destination: PlatformLink.report(attributes.line)) {
                                    Label("Report", systemImage: "megaphone.fill")
                                        .font(.system(.caption2, design: .rounded, weight: .semibold))
                                }
                            }
                        }
                    }
                }
            } compactLeading: {
                MiniTrain(livery: livery)
                    .frame(width: 26)
            } compactTrailing: {
                CompactTrailing(state: state)
            } minimal: {
                ProgressView(timerInterval: progressRange(state), countsDown: false) {
                    EmptyView()
                } currentValueLabel: {
                    Image(systemName: "tram.fill")
                        .font(.system(size: 10))
                }
                .progressViewStyle(.circular)
                .tint(state.statusKind.color)
            }
            .keylineTint(state.statusKind.color)
            .widgetURL(PlatformLink.status)
        }
    }
}

/// From the alarm to departure; while asleep, the last 8 hours before the alarm.
private func progressRange(_ state: JourneyActivityAttributes.ContentState) -> ClosedRange<Date> {
    if state.isNight {
        let start = state.wakeAt.addingTimeInterval(-8 * 3600)
        return start...max(start.addingTimeInterval(60), state.wakeAt)
    }
    return state.wakeAt...max(state.wakeAt.addingTimeInterval(60), state.expectedDeparture)
}

private struct CompactTrailing: View {
    let state: JourneyActivityAttributes.ContentState

    var body: some View {
        if state.isNight {
            Text(WidgetText.clock(state.wakeAt))
                .font(.system(.caption, design: .rounded, weight: .bold).monospacedDigit())
                .foregroundStyle(state.statusKind.color)
        } else if state.phase >= .onboard {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(Theme.green)
        } else {
            Text(timerInterval: Date.now...max(Date.now, state.expectedDeparture), countsDown: true, showsHours: false)
                .font(.system(.caption, design: .rounded, weight: .bold).monospacedDigit())
                .foregroundStyle(state.statusKind.color)
                .frame(maxWidth: 44)
                .multilineTextAlignment(.trailing)
        }
    }
}

// MARK: - Lock Screen

struct JourneyLockScreenView: View {
    let attributes: JourneyActivityAttributes
    let state: JourneyActivityAttributes.ContentState
    var isStale: Bool = false

    var body: some View {
        let livery = TrainLiveryStyle.style(for: attributes.liveryID)
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(state.isNight ? "ALARM" : "DEPARTS")
                        .font(.system(.caption2, design: .monospaced, weight: .bold))
                        .foregroundStyle(TrainPalette.amber)
                    FlapTime(time: state.isNight ? state.wakeAt : state.expectedDeparture, fontSize: 26)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(attributes.line.trainName) · \(attributes.departureStation)")
                        .font(.system(.subheadline, design: .rounded, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(attributes.planLabel)
                        .font(.system(.caption, design: .rounded))
                        .foregroundStyle(.white.opacity(0.7))
                        .lineLimit(1)
                    DelayBadge(kind: state.statusKind, delayMinutes: state.delayMinutes, compact: true)
                }
                Spacer(minLength: 0)
            }

            ProgressRail(kind: state.statusKind, delayMinutes: state.delayMinutes,
                         progress: state.progress, livery: livery)
                .frame(height: 20)

            HStack(alignment: .firstTextBaseline) {
                Text(state.nightNote ?? state.nextMilestoneText)
                    .font(.system(.footnote, design: .rounded, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                Spacer(minLength: 6)
                if state.isNight {
                    Image(systemName: "moon.zzz.fill")
                        .foregroundStyle(.white.opacity(0.7))
                } else if state.phase < .onboard {
                    Text(timerInterval: Date.now...max(Date.now, state.expectedDeparture), countsDown: true)
                        .font(.system(.footnote, design: .rounded, weight: .bold).monospacedDigit())
                        .foregroundStyle(TrainPalette.amber)
                        .multilineTextAlignment(.trailing)
                        .frame(maxWidth: 70)
                }
            }
            if let hint = state.platformHint, !state.isNight {
                Text(hint)
                    .font(.system(.caption, design: .rounded))
                    .foregroundStyle(.white.opacity(0.75))
                    .lineLimit(1)
            }
            if isStale {
                Text("Last update \(WidgetText.clock(state.updatedAt)) · open the app to refresh")
                    .font(.system(.caption2, design: .rounded))
                    .foregroundStyle(.white.opacity(0.6))
            }
            HStack(spacing: 8) {
                Button(intent: RefreshStatusIntent()) {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .tint(.white)
                .font(.system(.caption, design: .rounded, weight: .semibold))
                Spacer(minLength: 0)
            }
        }
        .padding(14)
    }
}

#Preview("Lock Screen", as: .content, using: JourneyActivityAttributes.preview) {
    JourneyLiveActivity()
} contentStates: {
    JourneyActivityAttributes.ContentState.previewNight
    JourneyActivityAttributes.ContentState.previewMorning
}

extension JourneyActivityAttributes {
    static let preview = JourneyActivityAttributes(planID: UUID(), planLabel: "Commute to Tokyo", line: .tohoku,
                                                    departureStation: "Sendai", liveryID: "classicBlueStripe")
}

extension JourneyActivityAttributes.ContentState {
    static var previewNight: Self {
        let wake = Date.now.addingTimeInterval(7 * 3600)
        return Self(phase: .sleeping, wakeAt: wake, normalWakeAt: wake, expectedDeparture: wake.addingTimeInterval(65 * 60),
                    expectedArrival: wake.addingTimeInterval(155 * 60), delayMinutes: 0, statusKind: .delayed,
                    progress: 0, nextMilestoneText: "Alarm 6:30", nextMilestoneAt: wake,
                    nightNote: "Alarm 6:30, may shift to 6:50 if delays hold", platformHint: nil, updatedAt: .now)
    }

    static var previewMorning: Self {
        let wake = Date.now.addingTimeInterval(-30 * 60)
        return Self(phase: .gettingReady, wakeAt: wake, normalWakeAt: wake.addingTimeInterval(-20 * 60),
                    expectedDeparture: wake.addingTimeInterval(75 * 60), expectedArrival: wake.addingTimeInterval(165 * 60),
                    delayMinutes: 25, statusKind: .delayed, progress: 0.4, nextMilestoneText: "Leave home 7:20",
                    nextMilestoneAt: .now.addingTimeInterval(20 * 60), nightNote: nil,
                    platformHint: "Be on the platform by 7:35", updatedAt: .now)
    }
}
