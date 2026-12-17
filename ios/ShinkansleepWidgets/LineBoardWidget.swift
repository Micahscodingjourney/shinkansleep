//
//  LineBoardWidget.swift
//  ShinkansleepWidgets
//
//  Home Screen "Line board" (small / medium / large): live status for the user's lines as
//  LivingTrack rails, the next alarm, and interactive Refresh / Tomorrow-off buttons.
//

import AppIntents
import SwiftUI
import WidgetKit

struct LineBoardWidget: Widget {
    static let kind = "com.shinkansleep.widgets.lineBoard"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Self.kind, provider: SnapshotProvider()) { entry in
            LineBoardView(entry: entry)
                .containerBackground(for: .widget) { Theme.cream }
                .widgetURL(PlatformLink.status)
        }
        .configurationDisplayName("Line board")
        .description("Live status of your train lines and your next alarm.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

struct LineBoardView: View {
    let entry: SnapshotEntry
    @Environment(\.widgetFamily) private var family

    private var maxLines: Int {
        switch family {
        case .systemSmall: 2
        case .systemMedium: 3
        default: 6
        }
    }

    var body: some View {
        if entry.isEmpty || entry.snapshot.plans.isEmpty && entry.snapshot.statuses.isEmpty {
            EmptyBoard()
        } else {
            VStack(alignment: .leading, spacing: family == .systemSmall ? 6 : 8) {
                header
                ForEach(Array(entry.snapshot.watchedLines.prefix(maxLines)), id: \.self) { line in
                    LineRow(line: line, status: entry.status(for: line), compact: family == .systemSmall)
                }
                Spacer(minLength: 0)
                if family != .systemSmall {
                    footer
                }
            }
            .foregroundStyle(Theme.ink)
        }
    }

    @ViewBuilder
    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            if let next = entry.nextAlarm, let alarm = next.alarmAt {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Alarm")
                        .font(.system(.caption2, design: .rounded, weight: .semibold))
                        .foregroundStyle(Theme.secondaryInk)
                    Text(WidgetText.clock(alarm))
                        .font(.system(family == .systemSmall ? .title2 : .title, design: .rounded, weight: .bold).monospacedDigit())
                        .widgetAccentable()
                }
                if family != .systemSmall {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(next.plan.label)
                            .font(.system(.caption, design: .rounded, weight: .semibold))
                            .lineLimit(1)
                        Text(WidgetText.extraSleep(next))
                            .font(.system(.caption2, design: .rounded))
                            .foregroundStyle(next.decision?.extraSleepMinutes ?? 0 > 0 ? Theme.green : Theme.secondaryInk)
                    }
                }
            } else if let skipped = entry.snapshot.plans.first(where: { $0.skippedOccurrence != nil }),
                      let day = skipped.skippedOccurrence {
                Label("Off \(day.formatted(.dateTime.weekday(.abbreviated)))", systemImage: "moon.zzz.fill")
                    .font(.system(.headline, design: .rounded, weight: .bold))
            } else {
                Label("No alarm", systemImage: "alarm")
                    .font(.system(.headline, design: .rounded, weight: .bold))
            }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder
    private var footer: some View {
        HStack(spacing: 8) {
            Button(intent: RefreshStatusIntent()) {
                Label("Refresh", systemImage: "arrow.clockwise")
            }
            if let plan = entry.focusPlan {
                Button(intent: ToggleTomorrowAlarmIntent()) {
                    if plan.skippedOccurrence != nil {
                        Label("Turn alarm on", systemImage: "alarm")
                    } else {
                        Label("Tomorrow off", systemImage: "moon.zzz")
                    }
                }
            }
            Spacer(minLength: 0)
            Text(updatedText)
                .font(.system(.caption2, design: .rounded))
                .foregroundStyle(Theme.secondaryInk)
        }
        .font(.system(.caption, design: .rounded, weight: .semibold))
        .buttonStyle(.bordered)
        .tint(Theme.blue)
    }

    private var updatedText: String {
        guard let refreshed = entry.snapshot.lastRefreshAt else { return "" }
        if entry.snapshot.fetchError != nil { return "Offline · \(WidgetText.clock(refreshed))" }
        return "Updated \(WidgetText.clock(refreshed))"
    }
}

private struct LineRow: View {
    var line: ShinkansenLine
    var status: LineStatus?
    var compact: Bool

    var body: some View {
        let kind = status?.kind ?? .unknown
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Circle()
                    .fill(line.color)
                    .frame(width: 8, height: 8)
                    .widgetAccentable()
                Text(line.localizedName) // Wave 1 (polish): Japanese names in ja
                    .font(.system(compact ? .caption : .subheadline, design: .rounded, weight: .semibold))
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(PlatformCopy.statusShort(status))
                    .font(.system(.caption, design: .rounded, weight: .bold))
                    .foregroundStyle(kind.color)
                    .lineLimit(1)
            }
            StaticRail(kind: kind, delayMinutes: status?.delayMinutes)
                .frame(height: compact ? 10 : 12)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct EmptyBoard: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            MiniTrain(livery: .classicBlueStripe)
                .frame(width: 60)
            Text("Add your train in Shinkansleep")
                .font(.system(.subheadline, design: .rounded, weight: .semibold))
                .foregroundStyle(Theme.ink)
            Text("Your lines and alarm show up here.")
                .font(.system(.caption, design: .rounded))
                .foregroundStyle(Theme.secondaryInk)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

#Preview(as: .systemMedium) {
    LineBoardWidget()
} timeline: {
    SnapshotEntry.sample()
}
