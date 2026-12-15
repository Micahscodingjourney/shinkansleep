//
//  BedsideWidget.swift
//  ShinkansleepWidgets
//
//  StandBy-friendly bedside widget in BedsideClockView's night palette: a big, dim,
//  red-shifted alarm time on black (no blue light), the countdown, and the line status.
//  StandBy shows small widgets full height; the medium size suits the Home Screen.
//  In StandBy's night mode the system tints everything red; `.widgetAccentable()` marks the
//  parts that keep the accent in accented / vibrant rendering.
//

import SwiftUI
import WidgetKit

struct BedsideWidget: Widget {
    static let kind = "com.shinkansleep.widgets.bedside"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Self.kind, provider: SnapshotProvider()) { entry in
            BedsideView(entry: entry)
                .containerBackground(for: .widget) { BedsideClockView.NightPalette.background }
                .widgetURL(PlatformLink.status)
        }
        .configurationDisplayName("Bedside")
        .description("Your alarm in calm night colours, for StandBy.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct BedsideView: View {
    let entry: SnapshotEntry
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var renderingMode

    private typealias Night = BedsideClockView.NightPalette

    var body: some View {
        let fullColor = renderingMode == .fullColor
        VStack(spacing: 4) {
            if let next = entry.nextAlarm, let alarm = next.alarmAt {
                Label("Alarm", systemImage: "alarm.fill")
                    .font(.system(.caption, design: .rounded, weight: .semibold))
                    .foregroundStyle(fullColor ? Night.soft : .primary)
                Text(SplitFlapDisplay.timeString(alarm))
                    .font(.system(size: family == .systemSmall ? 52 : 64, weight: .semibold, design: .rounded).monospacedDigit())
                    .minimumScaleFactor(0.5)
                    .lineLimit(1)
                    .foregroundStyle(fullColor ? Night.time : .primary)
                    .shadow(color: fullColor ? Night.time.opacity(0.35) : .clear, radius: 8)
                    .widgetAccentable()
                Text(alarm, style: .relative)
                    .font(.system(.caption2, design: .rounded))
                    .foregroundStyle(fullColor ? Night.ember : .secondary)
                    .multilineTextAlignment(.center)
                statusLine(next)
            } else {
                Image(systemName: "moon.zzz.fill")
                    .font(.system(size: 36))
                    .foregroundStyle(fullColor ? Night.soft : .primary)
                Text("No alarm")
                    .font(.system(.headline, design: .rounded))
                    .foregroundStyle(fullColor ? Night.soft : .primary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Sleep Focus: dim further.
        .opacity(entry.snapshot.sleepFocusActive ? 0.75 : 1)
    }

    @ViewBuilder
    private func statusLine(_ next: SharedPlanEntry) -> some View {
        let status = entry.status(for: next.plan.line)
        let kind = status?.kind ?? .unknown
        HStack(spacing: 4) {
            Image(systemName: kind.symbol)
            Text("\(next.plan.line.trainName) \(PlatformCopy.statusShort(status))")
                .lineLimit(1)
        }
        .font(.system(.caption2, design: .rounded))
        .foregroundStyle(renderingMode == .fullColor ? Night.ember : .secondary)
    }
}

#Preview(as: .systemSmall) {
    BedsideWidget()
} timeline: {
    SnapshotEntry.sample()
}
