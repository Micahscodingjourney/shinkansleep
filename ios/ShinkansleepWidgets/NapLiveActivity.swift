//
//  NapLiveActivity.swift
//  ShinkansleepWidgets
//
//  "Nap until Kyōto" on the Lock Screen and in the Dynamic Island: a sleeping train along
//  the ride, the nap alarm time and the ETA. The app (NapAlarmService) computes every number;
//  this only draws them. Nothing here can move an alarm.
//

import ActivityKit
import SwiftUI
import WidgetKit

struct NapLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: NapActivityAttributes.self) { context in
            NapLockScreenView(attributes: context.attributes, state: context.state)
                .activityBackgroundTint(TrainPalette.boardTile.opacity(0.92))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    MiniTrain(livery: .classicBlueStripe)
                        .frame(width: 44)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    VStack(alignment: .trailing, spacing: 0) {
                        Text("Alarm")
                            .font(.system(.caption2, design: .rounded))
                            .foregroundStyle(.secondary)
                        Text(context.state.alarmAt, style: .time)
                            .font(.system(.title3, design: .rounded, weight: .bold).monospacedDigit())
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    NapProgressBar(progress: context.state.progress, color: context.attributes.line.color)
                    Text("Napping to \(context.attributes.destinationName) · \(context.state.stopsLeft) stops left")
                        .font(.system(.caption, design: .rounded))
                }
            } compactLeading: {
                Image(systemName: "moon.zzz.fill")
            } compactTrailing: {
                Text(context.state.alarmAt, style: .time)
                    .font(.system(.caption, design: .rounded, weight: .semibold).monospacedDigit())
                    .frame(maxWidth: 56)
            } minimal: {
                Image(systemName: "moon.zzz.fill")
            }
        }
    }
}

private struct NapLockScreenView: View {
    var attributes: NapActivityAttributes
    var state: NapActivityAttributes.ContentState

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                MiniTrain(livery: .classicBlueStripe)
                    .frame(width: 56)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Nap until \(attributes.destinationName)")
                        .font(.system(.headline, design: .rounded))
                    Group {
                        if state.delayMinutes > 0 {
                            Text("Arrives \(state.eta, style: .time) · \(state.delayMinutes) min late")
                        } else if state.isHolding {
                            Text("Waiting between stations · arrives \(state.eta, style: .time)")
                        } else {
                            Text("Next: \(state.nextStopName) · arrives \(state.eta, style: .time)")
                        }
                    }
                    .font(.system(.caption, design: .rounded))
                    .foregroundStyle(.secondary)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 0) {
                    Text("Alarm")
                        .font(.system(.caption2, design: .rounded))
                        .foregroundStyle(.secondary)
                    Text(state.alarmAt, style: .time)
                        .font(.system(.title2, design: .rounded, weight: .heavy).monospacedDigit())
                }
            }
            NapProgressBar(progress: state.progress, color: attributes.line.color)
        }
        .foregroundStyle(.white)
        .padding(16)
    }
}

private struct NapProgressBar: View {
    var progress: Double
    var color: Color

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.2))
                Capsule()
                    .fill(color)
                    .frame(width: max(6, proxy.size.width * min(max(progress, 0), 1)))
            }
        }
        .frame(height: 6)
        .accessibilityLabel("\(Int((min(max(progress, 0), 1) * 100).rounded())) percent of the way")
    }
}
