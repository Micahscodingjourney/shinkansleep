//
//  AlarmSnoozeActivity.swift
//  ShinkansleepWidgets
//
//  The Live Activity AlarmKit shows while a Shinkansleep alarm is snoozed (its countdown
//  state). AlarmKit expects the app's widget extension to provide one whenever an alarm has a
//  countdown presentation; without it the system may dismiss the alarm.
//  The snooze length was chosen by SnoozePolicy so the user still makes the train.
//

import ActivityKit
import AlarmKit
import SwiftUI
import WidgetKit

struct AlarmSnoozeActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: AlarmAttributes<ShinkansleepAlarmMetadata>.self) { context in
            SnoozeLockScreenView(state: context.state)
                .activityBackgroundTint(TrainPalette.boardTile.opacity(0.92))
                .activitySystemActionForegroundColor(.white)
                .widgetURL(PlatformLink.status)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    MiniTrain(livery: .classicBlueStripe)
                        .frame(width: 44)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    SnoozeCountdownText(state: context.state)
                        .font(.system(.title3, design: .rounded, weight: .bold).monospacedDigit())
                }
                DynamicIslandExpandedRegion(.bottom) {
                    Text("Snoozing. You'll still make your train.")
                        .font(.system(.caption, design: .rounded))
                }
            } compactLeading: {
                Image(systemName: "moon.zzz.fill")
            } compactTrailing: {
                SnoozeCountdownText(state: context.state)
                    .font(.system(.caption, design: .rounded, weight: .semibold).monospacedDigit())
                    .frame(maxWidth: 48)
            } minimal: {
                Image(systemName: "moon.zzz.fill")
            }
            .widgetURL(PlatformLink.status)
        }
    }
}

private struct SnoozeLockScreenView: View {
    var state: AlarmPresentationState

    var body: some View {
        HStack(spacing: 14) {
            MiniTrain(livery: .classicBlueStripe)
                .frame(width: 56)
            VStack(alignment: .leading, spacing: 2) {
                Text("Snoozing")
                    .font(.system(.headline, design: .rounded))
                Text("You'll still make your train.")
                    .font(.system(.caption, design: .rounded))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            SnoozeCountdownText(state: state)
                .font(.system(.title2, design: .rounded, weight: .heavy).monospacedDigit())
        }
        .foregroundStyle(.white)
        .padding(16)
    }
}

/// Time left until the alarm rings again.
private struct SnoozeCountdownText: View {
    var state: AlarmPresentationState

    var body: some View {
        if case .countdown(let countdown) = state.mode {
            Text(countdown.fireDate, style: .timer)
                .multilineTextAlignment(.trailing)
        } else {
            Image(systemName: "alarm.fill")
        }
    }
}
