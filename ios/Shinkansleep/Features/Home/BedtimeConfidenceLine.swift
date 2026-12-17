//
//  BedtimeConfidenceLine.swift
//  Shinkansleep — Features/Home
//
//  The bedtime confidence line on Home (docs/WAVE1.md §7 F4): the night before an alarm,
//  "Checked 22:40 ✓" or "Couldn't reach the server, the alarm stays 6:00". The wording and
//  the rules live in Core (`BedtimeConfidence`); the Lock Screen widget shows the same line.
//  When no line is due, `fallback` is shown instead (the plain server error, if any).
//

import SwiftUI

struct BedtimeConfidenceLine<Fallback: View>: View {
    var onNight: Bool
    @ViewBuilder var fallback: () -> Fallback

    @Environment(AppServices.self) private var services

    var body: some View {
        TimelineView(.everyMinute) { context in
            if let confidence = confidence(now: context.date) {
                Label(confidence.text(japanese: AppLanguage.isJapanese, calendar: services.refresh.calendar),
                      systemImage: confidence.symbol)
                    .font(.system(.footnote, design: .rounded, weight: .semibold))
                    .foregroundStyle(confidence.isWarning ? Theme.amber : (onNight ? Color(hex: "#7FE0C8") : Theme.green))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("bedtimeConfidence")
            } else {
                fallback()
            }
        }
    }

    private func confidence(now: Date) -> BedtimeConfidence? {
        let nextAlarm = services.planStore.enabledPlans
            .compactMap { services.alarms.record(for: $0.id)?.fireDate }
            .filter { $0 > now }
            .min()
        return BedtimeConfidence.evaluate(now: now, nextAlarmAt: nextAlarm,
                                          lastRefreshAt: services.refresh.lastRefreshAt,
                                          fetchError: services.refresh.lastFetchError)
    }
}
