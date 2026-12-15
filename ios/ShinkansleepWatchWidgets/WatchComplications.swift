//
//  WatchComplications.swift
//  ShinkansleepWatchWidgets
//
//  Complications and Smart Stack widgets on Apple Watch. They read the snapshot the watch app
//  stores in its App Group (`SharedSnapshotStore`, written when the phone's context arrives):
//  - accessoryCircular: next alarm time inside a ring that fills over the 8 hours before it,
//  - accessoryRectangular: next alarm, extra sleep and the line's status (the Smart Stack card),
//  - accessoryCorner: alarm time with a status gauge,
//  - accessoryInline: "⏰ 6:50 · Hayabusa +25 min".
//  Entries carry a relevance score that rises in the 2 hours before the alarm and stays high
//  through the morning journey, so the Smart Stack brings the card up when it matters.
//

import SwiftUI
import WidgetKit

@main
struct ShinkansleepWatchWidgetsBundle: WidgetBundle {
    var body: some Widget {
        WatchNextAlarmWidget()
    }
}

// MARK: - Timeline

struct WatchEntry: TimelineEntry, Sendable {
    let date: Date
    let snapshot: WidgetSnapshot?
    let relevance: TimelineEntryRelevance?

    var next: SharedPlanEntry? { snapshot?.nextAlarm(after: date) }

    func status(for line: ShinkansenLine) -> LineStatus? {
        snapshot?.displayStatus(for: line, now: date)
    }
}

struct WatchSnapshotProvider: TimelineProvider {
    func placeholder(in context: Context) -> WatchEntry {
        Self.sample(now: Date())
    }

    func getSnapshot(in context: Context, completion: @escaping (WatchEntry) -> Void) {
        completion(context.isPreview ? Self.sample(now: Date()) : Self.entries(now: Date()).first ?? Self.sample(now: Date()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<WatchEntry>) -> Void) {
        let now = Date()
        completion(Timeline(entries: Self.entries(now: now), policy: .after(now.addingTimeInterval(3600))))
    }

    static func entries(now: Date) -> [WatchEntry] {
        let snapshot = SharedSnapshotStore.read()
        var dates = (0..<12).map { now.addingTimeInterval(Double($0) * 15 * 60) }
        if let alarm = snapshot?.nextAlarm(after: now)?.alarmAt, alarm < now.addingTimeInterval(12 * 3600) {
            dates.append(alarm.addingTimeInterval(-2 * 3600))
            dates.append(alarm)
            dates.append(alarm.addingTimeInterval(60))
        }
        return Set(dates.filter { $0 >= now }).sorted().map { date in
            WatchEntry(date: date, snapshot: snapshot, relevance: relevance(snapshot, at: date))
        }
    }

    /// Smart Stack hint: 0 far from any alarm, rising to 1 at the alarm, high for the hour
    /// after it (the journey), low again later.
    static func relevance(_ snapshot: WidgetSnapshot?, at date: Date) -> TimelineEntryRelevance? {
        guard let snapshot else { return nil }
        let recent = snapshot.plans.compactMap(\.alarmAt).filter { $0 <= date && date.timeIntervalSince($0) < 3600 }
        if !recent.isEmpty {
            return TimelineEntryRelevance(score: 0.9, duration: 15 * 60)
        }
        guard let alarm = snapshot.nextAlarm(after: date)?.alarmAt else { return TimelineEntryRelevance(score: 0) }
        let hours = alarm.timeIntervalSince(date) / 3600
        let score = hours <= 2 ? Float(1 - hours / 2 * 0.5) : 0.1
        return TimelineEntryRelevance(score: score, duration: 15 * 60)
    }

    static func sample(now: Date) -> WatchEntry {
        let plan = TrainPlan.sample()
        let wake = now.addingTimeInterval(6 * 3600)
        let decision = WakeDecision(wakeAt: wake, extraSleepMinutes: 20, reason: .delayed(minutes: 25))
        let snapshot = WidgetSnapshot(
            generatedAt: now,
            plans: [SharedPlanEntry(plan: plan, decision: SharedDecision(decision), alarmAt: wake,
                                    normalWakeAt: wake.addingTimeInterval(-20 * 60))],
            statuses: [LineStatus(line: .tohoku, kind: .delayed, delayMinutes: 25, message: nil, source: "sample", fetchedAt: now)]
        )
        return WatchEntry(date: now, snapshot: snapshot, relevance: nil)
    }
}

// MARK: - Widget

struct WatchNextAlarmWidget: Widget {
    static let kind = "com.shinkansleep.watch.nextAlarm"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Self.kind, provider: WatchSnapshotProvider()) { entry in
            WatchComplicationView(entry: entry)
                .containerBackground(for: .widget) { Color.clear }
        }
        .configurationDisplayName("Next alarm")
        .description("Your next Shinkansleep alarm and your line's status.")
        .supportedFamilies([.accessoryCircular, .accessoryRectangular, .accessoryCorner, .accessoryInline])
    }
}

struct WatchComplicationView: View {
    let entry: WatchEntry
    @Environment(\.widgetFamily) private var family

    static let ringHours: Double = 8

    var body: some View {
        switch family {
        case .accessoryCircular: circular
        case .accessoryRectangular: rectangular
        case .accessoryCorner: corner
        default: inline
        }
    }

    private static func clock(_ date: Date) -> String {
        date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
    }

    @ViewBuilder
    private var circular: some View {
        if let alarm = entry.next?.alarmAt {
            let start = min(entry.date, alarm.addingTimeInterval(-Self.ringHours * 3600))
            ProgressView(timerInterval: start...alarm, countsDown: false) {
                Image(systemName: "alarm.fill")
            } currentValueLabel: {
                Text(Self.clock(alarm))
                    .font(.system(size: 12, weight: .bold, design: .rounded).monospacedDigit())
                    .minimumScaleFactor(0.6)
            }
            .progressViewStyle(.circular)
            .widgetAccentable()
        } else {
            ZStack {
                AccessoryWidgetBackground()
                Image(systemName: "alarm")
            }
        }
    }

    @ViewBuilder
    private var rectangular: some View {
        if let next = entry.next, let alarm = next.alarmAt {
            let status = entry.status(for: next.plan.line)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Image(systemName: "alarm.fill")
                    Text(Self.clock(alarm))
                        .font(.system(.headline, design: .rounded, weight: .bold).monospacedDigit())
                    if let extra = next.decision?.extraSleepMinutes, extra > 0 {
                        Text("+\(extra) sleep")
                            .font(.system(.caption2, design: .rounded, weight: .semibold))
                    }
                }
                .widgetAccentable()
                Text("\(next.plan.line.trainName) \(PlatformCopy.statusShort(status))")
                    .font(.system(.caption, design: .rounded))
                    .lineLimit(1)
                Text(next.plan.label)
                    .font(.system(.caption2, design: .rounded))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            VStack(alignment: .leading) {
                Label("No alarm set", systemImage: "alarm")
                    .font(.system(.headline, design: .rounded))
                Text("Add your train on iPhone.")
                    .font(.system(.caption2, design: .rounded))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private var corner: some View {
        if let next = entry.next, let alarm = next.alarmAt {
            let delay = Double(entry.status(for: next.plan.line)?.delayMinutes ?? 0)
            Image(systemName: "alarm.fill")
                .font(.title3)
                .widgetLabel {
                    Gauge(value: min(delay, 60), in: 0...60) {
                        Text("Delay")
                    } currentValueLabel: {
                        Text(Self.clock(alarm))
                    } minimumValueLabel: {
                        Text(Self.clock(alarm))
                    } maximumValueLabel: {
                        Text(delay > 0 ? "+\(Int(delay))" : "OK")
                    }
                    .tint(delay > 0 ? .orange : .green)
                }
                .widgetAccentable()
        } else {
            Image(systemName: "alarm")
                .font(.title3)
                .widgetLabel("No alarm")
        }
    }

    @ViewBuilder
    private var inline: some View {
        if let next = entry.next, let alarm = next.alarmAt {
            let status = entry.status(for: next.plan.line)
            Label("\(Self.clock(alarm)) · \(next.plan.line.trainName) \(PlatformCopy.statusShort(status))",
                  systemImage: "alarm.fill")
        } else {
            Label("No alarm", systemImage: "alarm")
        }
    }
}
