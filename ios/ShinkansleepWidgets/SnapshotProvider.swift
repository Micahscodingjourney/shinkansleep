//
//  SnapshotProvider.swift
//  ShinkansleepWidgets
//
//  One timeline provider for every widget: reads the App Group snapshot and emits entries
//  every 15 minutes (so countdowns and "stale" labels stay honest) plus one at the next alarm.
//  The app reloads timelines whenever something visible changes.
//

import SwiftUI
import WidgetKit

struct SnapshotEntry: TimelineEntry, Sendable {
    let date: Date
    let snapshot: WidgetSnapshot
    /// True when there is no snapshot yet (app never opened / App Group missing).
    let isEmpty: Bool

    var nextAlarm: SharedPlanEntry? { snapshot.nextAlarm(after: date) }

    /// The plan whose alarm rings next, or the first enabled plan.
    var focusPlan: SharedPlanEntry? {
        nextAlarm ?? snapshot.plans.first { $0.plan.isEnabled }
    }

    /// Status for display at this entry's date (old data shows as "No data").
    func status(for line: ShinkansenLine) -> LineStatus? {
        snapshot.displayStatus(for: line, now: date)
    }

    static func sample(date: Date = Date()) -> SnapshotEntry {
        SnapshotEntry(date: date, snapshot: .sample(now: date), isEmpty: false)
    }
}

extension WidgetSnapshot {
    /// Preview / placeholder data: a Hayabusa from Sendai running 25 min late.
    static func sample(now: Date) -> WidgetSnapshot {
        let plan = TrainPlan.sample()
        let calendar = Calendar.current
        let normal = WakePlanner.nextOccurrence(of: plan, after: now, calendar: calendar) ?? now.addingTimeInterval(8 * 3600)
        let wake = normal.addingTimeInterval(20 * 60)
        let decision = WakeDecision(wakeAt: wake, extraSleepMinutes: 20, reason: .delayed(minutes: 25))
        return WidgetSnapshot(
            generatedAt: now,
            plans: [SharedPlanEntry(plan: plan, decision: SharedDecision(decision), alarmAt: wake, normalWakeAt: normal)],
            statuses: [
                LineStatus(line: .tohoku, kind: .delayed, delayMinutes: 25, message: "Snow near Morioka",
                           source: "sample", fetchedAt: now),
                LineStatus(line: .tokaido, kind: .normal, delayMinutes: nil, message: nil, source: "sample", fetchedAt: now),
                LineStatus(line: .joetsu, kind: .suspended, delayMinutes: nil, message: nil, source: "sample", fetchedAt: now),
            ],
            lastRefreshAt: now
        )
    }
}

struct SnapshotProvider: TimelineProvider {
    func placeholder(in context: Context) -> SnapshotEntry {
        .sample()
    }

    func getSnapshot(in context: Context, completion: @escaping (SnapshotEntry) -> Void) {
        if context.isPreview {
            completion(.sample())
        } else {
            completion(Self.currentEntry(at: Date()))
        }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<SnapshotEntry>) -> Void) {
        completion(Self.timeline(now: Date()))
    }

    static func currentEntry(at date: Date) -> SnapshotEntry {
        if let snapshot = SharedSnapshotStore.read() {
            return SnapshotEntry(date: date, snapshot: snapshot, isEmpty: false)
        }
        return SnapshotEntry(date: date, snapshot: .empty, isEmpty: true)
    }

    static func timeline(now: Date) -> Timeline<SnapshotEntry> {
        JapanTimeMode.apply()
        let stored = SharedSnapshotStore.read()
        let snapshot = stored ?? .empty
        var dates: [Date] = (0..<12).map { now.addingTimeInterval(Double($0) * 15 * 60) }
        if let alarm = snapshot.nextAlarm(after: now)?.alarmAt, alarm < now.addingTimeInterval(12 * 3600) {
            dates.append(alarm)
            dates.append(alarm.addingTimeInterval(60))
        }
        let entries = Set(dates).sorted().map { SnapshotEntry(date: $0, snapshot: snapshot, isEmpty: stored == nil) }
        return Timeline(entries: entries, policy: .after(now.addingTimeInterval(60 * 60)))
    }
}
