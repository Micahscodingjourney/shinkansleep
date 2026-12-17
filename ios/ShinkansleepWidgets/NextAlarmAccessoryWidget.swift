//
//  NextAlarmAccessoryWidget.swift
//  ShinkansleepWidgets
//
//  Lock Screen accessories:
//  - circular: next alarm time inside a ring that fills as the night passes (8 h before → alarm),
//  - rectangular: next alarm + line status,
//  - inline: "⏰ 6:50 · Hayabusa +25 min".
//

import SwiftUI
import WidgetKit

struct NextAlarmAccessoryWidget: Widget {
    static let kind = "com.shinkansleep.widgets.nextAlarm"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Self.kind, provider: SnapshotProvider()) { entry in
            NextAlarmAccessoryView(entry: entry)
                .containerBackground(for: .widget) { Color.clear }
                .widgetURL(PlatformLink.status)
        }
        .configurationDisplayName("Next alarm")
        .description("Your next Shinkansleep alarm and your line's status.")
        .supportedFamilies([.accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

struct NextAlarmAccessoryView: View {
    let entry: SnapshotEntry
    @Environment(\.widgetFamily) private var family

    /// The ring spans the 8 hours before the alarm.
    static let ringHours: Double = 8

    var body: some View {
        switch family {
        case .accessoryCircular: circular
        case .accessoryRectangular: rectangular
        default: inline
        }
    }

    // MARK: Circular

    @ViewBuilder
    private var circular: some View {
        if let alarm = entry.nextAlarm?.alarmAt {
            let start = min(entry.date, alarm.addingTimeInterval(-Self.ringHours * 3600))
            ProgressView(timerInterval: start...alarm, countsDown: false) {
                Image(systemName: "alarm.fill")
            } currentValueLabel: {
                VStack(spacing: -2) {
                    Image(systemName: "alarm.fill")
                        .font(.system(size: 9))
                    Text(WidgetText.clock(alarm))
                        .font(.system(size: 13, weight: .bold, design: .rounded).monospacedDigit())
                        .minimumScaleFactor(0.6)
                }
            }
            .progressViewStyle(.circular)
            .widgetAccentable()
        } else {
            ZStack {
                AccessoryWidgetBackground()
                Image(systemName: "alarm")
                    .font(.system(size: 18, weight: .semibold))
            }
        }
    }

    // MARK: Rectangular

    @ViewBuilder
    private var rectangular: some View {
        if let next = entry.nextAlarm, let alarm = next.alarmAt {
            let status = entry.status(for: next.plan.line)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Image(systemName: "alarm.fill")
                    Text(WidgetText.clock(alarm))
                        .font(.system(.headline, design: .rounded, weight: .bold).monospacedDigit())
                    if let extra = next.decision?.extraSleepMinutes, extra > 0 {
                        Text("+\(extra) sleep")
                            .font(.system(.caption, design: .rounded, weight: .semibold))
                    }
                }
                .widgetAccentable()
                HStack(spacing: 4) {
                    Image(systemName: (status?.kind ?? .unknown).symbol)
                    Text("\(next.plan.line.trainName) \(PlatformCopy.statusShort(status))")
                        .lineLimit(1)
                }
                .font(.system(.caption, design: .rounded))
                // Wave 1 (polish): the night before, the bedtime confidence line replaces the label.
                if let confidence = BedtimeConfidence.evaluate(now: entry.date, nextAlarmAt: alarm,
                                                               lastRefreshAt: entry.snapshot.lastRefreshAt,
                                                               fetchError: entry.snapshot.fetchError) {
                    Text(confidence.text(japanese: AppLanguage.isJapanese, calendar: .current))
                        .font(.system(.caption2, design: .rounded, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                } else {
                    Text(next.plan.label)
                        .font(.system(.caption2, design: .rounded))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            VStack(alignment: .leading) {
                Label("No alarm set", systemImage: "alarm")
                    .font(.system(.headline, design: .rounded))
                Text("Open Shinkansleep to add your train.")
                    .font(.system(.caption, design: .rounded))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Inline

    @ViewBuilder
    private var inline: some View {
        if let next = entry.nextAlarm, let alarm = next.alarmAt {
            let status = entry.status(for: next.plan.line)
            Label("\(WidgetText.clock(alarm)) · \(next.plan.line.trainName) \(PlatformCopy.statusShort(status))",
                  systemImage: "alarm.fill")
        } else {
            Label("No alarm", systemImage: "alarm")
        }
    }
}

#Preview(as: .accessoryRectangular) {
    NextAlarmAccessoryWidget()
} timeline: {
    SnapshotEntry.sample()
}
