//
//  WatchHomeView.swift
//  ShinkansleepWatch
//
//  Glanceable home: the next alarm in split-flap digits, a delay badge, the line status rail
//  and a small Shinkansen in the user's livery. In the morning it leads to the journey view,
//  and while the wrist is buzzing it is replaced by a big "I'm up" button.
//

import SwiftUI

struct WatchRootView: View {
    @State private var store = WatchStore.shared
    @State private var alarm = SmartAlarmController.shared

    var body: some View {
        NavigationStack {
            if case .waking(let reason) = alarm.phase {
                WakeNowView(reason: reason) { alarm.confirmAwake() }
            } else {
                WatchHomeView(context: store.context, phase: alarm.phase)
            }
        }
    }
}

struct WatchHomeView: View {
    let context: WatchContext?
    let phase: SmartAlarmController.Phase

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { timeline in
            content(now: timeline.date)
        }
        .navigationTitle("Shinkansleep")
    }

    @ViewBuilder
    private func content(now: Date) -> some View {
        if let snapshot = context?.snapshot {
            let livery = TrainLiveryStyle.style(for: snapshot.liveryID)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if let next = snapshot.nextAlarm(after: now), let alarmAt = next.alarmAt {
                        NextAlarmBlock(entry: next, alarmAt: alarmAt, status: snapshot.displayStatus(for: next.plan.line, now: now))
                        ShinkansenView(accent: next.plan.line.color, cars: 3,
                                       isSleeping: alarmAt > now.addingTimeInterval(30 * 60), livery: livery)
                            .frame(height: 18)
                            .frame(maxWidth: .infinity)
                        if let journey = journeyEntry(snapshot, now: now) {
                            NavigationLink {
                                WatchJourneyView(entry: journey, walkMinutes: snapshot.walkMinutes)
                            } label: {
                                Label("Journey", systemImage: "tram.fill")
                            }
                        }
                    } else if let journey = journeyEntry(snapshot, now: now) {
                        NavigationLink {
                            WatchJourneyView(entry: journey, walkMinutes: snapshot.walkMinutes)
                        } label: {
                            Label("This morning's journey", systemImage: "tram.fill")
                        }
                    } else {
                        Text("No alarm set")
                            .font(.system(.headline, design: .rounded))
                        Text("Add your train on your iPhone.")
                            .font(.system(.footnote, design: .rounded))
                            .foregroundStyle(.secondary)
                    }

                    LineStatusRail(snapshot: snapshot, now: now)

                    WristWakeCard(context: context, phase: phase)

                    Button {
                        SmartAlarmController.shared.confirmAwake()
                    } label: {
                        Label("I'm up", systemImage: "sun.max.fill")
                    }
                    .tint(Theme.amber)
                }
            }
        } else {
            VStack(spacing: 8) {
                Image(systemName: "iphone")
                    .font(.title2)
                Text("Open Shinkansleep on your iPhone to sync your alarm.")
                    .font(.system(.footnote, design: .rounded))
                    .multilineTextAlignment(.center)
            }
        }
    }

    /// The plan whose morning is in progress (from 30 min before the alarm to 3 h after).
    private func journeyEntry(_ snapshot: WidgetSnapshot, now: Date) -> SharedPlanEntry? {
        snapshot.plans.first { entry in
            guard entry.plan.isEnabled, let wake = entry.decision?.wakeAt ?? entry.alarmAt else { return false }
            return now >= wake.addingTimeInterval(-30 * 60) && now <= wake.addingTimeInterval(3 * 3600)
        }
    }
}

// MARK: - Pieces

struct NextAlarmBlock: View {
    let entry: SharedPlanEntry
    let alarmAt: Date
    let status: LineStatus?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            SplitFlapDisplay(time: alarmAt, fontSize: 26, stagger: 0.05, haptics: false)
                .frame(maxWidth: .infinity, alignment: .center)
                .accessibilityLabel(Text("Alarm at \(alarmAt, format: .dateTime.hour().minute())"))
            HStack(spacing: 6) {
                DelayBadge(decision: entry.decision, status: status)
                Spacer(minLength: 0)
                Text(entry.plan.label)
                    .font(.system(.caption2, design: .rounded))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }
}

struct DelayBadge: View {
    let decision: SharedDecision?
    let status: LineStatus?

    var body: some View {
        let extra = decision?.extraSleepMinutes ?? 0
        let kind = status?.kind ?? .unknown
        let text = extra > 0 ? "+\(extra) min sleep" : PlatformCopy.statusShort(status)
        Label(text, systemImage: extra > 0 ? "moon.zzz.fill" : kind.symbol)
            .font(.system(.caption2, design: .rounded, weight: .semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background((extra > 0 ? Theme.amber : kind.color).opacity(0.3), in: .capsule)
    }
}

/// One dot per watched line, coloured by status, on a thin rail.
struct LineStatusRail: View {
    let snapshot: WidgetSnapshot
    let now: Date

    var body: some View {
        let lines = Array(snapshot.watchedLines.prefix(4))
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(lines, id: \.self) { line in
                    let status = snapshot.displayStatus(for: line, now: now)
                    let kind = status?.kind ?? .unknown
                    HStack(spacing: 6) {
                        Capsule()
                            .fill(line.color)
                            .frame(width: 4, height: 14)
                        Image(systemName: kind.symbol)
                            .foregroundStyle(kind.color)
                            .font(.caption2)
                        Text(line.englishName)
                            .font(.system(.caption2, design: .rounded, weight: .semibold))
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        Text(PlatformCopy.statusShort(status))
                            .font(.system(.caption2, design: .rounded))
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(6)
            .background(.white.opacity(0.08), in: .rect(cornerRadius: 10))
        }
    }
}

struct WristWakeCard: View {
    let context: WatchContext?
    let phase: SmartAlarmController.Phase

    var body: some View {
        if context?.wristWakeEnabled == true {
            VStack(alignment: .leading, spacing: 2) {
                Label("Wake on my wrist", systemImage: "applewatch.radiowaves.left.and.right")
                    .font(.system(.caption, design: .rounded, weight: .semibold))
                Text(detail)
                    .font(.system(.caption2, design: .rounded))
                    .foregroundStyle(.secondary)
            }
            .padding(6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.green.opacity(0.18), in: .rect(cornerRadius: 10))
        }
    }

    private var detail: String {
        switch phase {
        case .armed(let window):
            return "Armed: \(Self.clock(window.earliest))–\(Self.clock(window.latest)), never later."
        case .listening(let window):
            return "Listening for light sleep until \(Self.clock(window.latest))."
        case .waking(let reason), .done(let reason):
            return reason
        case .idle:
            if context?.arming == nil { return "No wake window tonight." }
            return "Opens when you open the app tonight."
        }
    }

    private static func clock(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }
}

struct WakeNowView: View {
    let reason: String
    let confirm: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            Text("Good morning")
                .font(.system(.headline, design: .rounded))
            Text(reason)
                .font(.system(.caption2, design: .rounded))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button(action: confirm) {
                Text("I'm up")
                    .font(.system(.title3, design: .rounded, weight: .bold))
                    .frame(maxWidth: .infinity, minHeight: 50)
            }
            .tint(Theme.amber)
        }
    }
}
