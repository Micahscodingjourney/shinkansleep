//
//  CommuteReportCard.swift
//  Shinkansleep — Features/Report
//
//  Wave 3 (report): the monthly report as one card, also rendered to the shared image
//  (ImageRenderer + ShareLink, like Year in Sleep). Every number comes from `CommuteReport`.
//  The shared image carries no stations, plan names or dates beyond the month.
//

import SwiftUI

struct CommuteReportCard: View {
    var report: CommuteReport
    var livery: TrainLiveryStyle
    var calendar: Calendar
    var forSharing = false

    private var japanese: Bool { ExperienceStore.prefersJapanese }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            if report.isEmpty {
                Text("No mornings recorded this month. Your report fills in as your alarms ring.")
                    .font(.system(.subheadline, design: .rounded))
                    .foregroundStyle(Theme.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                tiles
                highlights
            }
            if forSharing {
                Text("Shinkansleep: sleep in when your train runs late")
                    .font(.system(.caption, design: .rounded))
                    .foregroundStyle(Theme.secondaryInk)
            }
        }
        .padding(20)
        .background(Theme.card, in: .rect(cornerRadius: Theme.cornerRadius))
    }

    // MARK: Header

    private var monthTitle: String {
        report.month.firstDay(calendar: calendar)?.formatted(.dateTime.month(.wide).year()) ?? ""
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Commute report · \(monthTitle)")
                .font(.system(.headline, design: .rounded))
                .foregroundStyle(Theme.secondaryInk)
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(report.persona.emoji)
                    .font(.system(size: 40))
                    .accessibilityHidden(true)
                Text(report.persona.title)
                    .font(.system(size: 34, weight: .heavy, design: .rounded))
                    .foregroundStyle(Theme.ink)
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
            }
            Text(report.persona.subtitle)
                .font(.system(.subheadline, design: .rounded))
                .foregroundStyle(Theme.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
            ShinkansenView(cars: 3, isSleeping: report.extraSleepMinutes > 0, livery: livery)
                .frame(height: 30)
                .padding(.top, 2)
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Tiles

    private var tiles: some View {
        Grid(horizontalSpacing: 10, verticalSpacing: 10) {
            GridRow {
                ReportTile(value: SleepBank.format(minutes: report.delayMinutes, japanese: japanese),
                           caption: "lost to delays", symbol: "clock.badge.exclamationmark", tint: Theme.amber)
                ReportTile(value: SleepBank.format(minutes: report.extraSleepMinutes, japanese: japanese),
                           caption: "extra sleep banked", symbol: "moon.zzz.fill", tint: Theme.green)
            }
            GridRow {
                ReportTile(value: "\(report.smoothMornings)/\(report.smoothMornings + report.disruptedMornings)",
                           caption: "smooth mornings", symbol: "checkmark.seal.fill", tint: Theme.blue)
                ReportTile(value: "\(report.longestSmoothStreak)",
                           caption: "smooth in a row", symbol: "flame.fill", tint: Theme.red)
            }
        }
    }

    // MARK: Highlights

    @ViewBuilder
    private var highlights: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let slot = report.bestSlot {
                highlight(symbol: "star.fill", tint: Theme.green) {
                    Text("Most reliable departure: \(slot.label), smooth \(slot.reliability.successes) of \(slot.reliability.trials) times (\(percent(slot.reliability.lower))–\(percent(slot.reliability.upper)) likely)")
                }
            }
            if let worst = report.worstWeekday {
                highlight(symbol: "calendar.badge.exclamationmark", tint: Theme.amber) {
                    Text("Toughest day: \(weekdayName(worst.weekday)), late \(worst.disrupted) of ^[\(worst.mornings) time](inflect: true)")
                }
            }
            if let biggest = report.biggestDelay {
                highlight(symbol: "mountain.2.fill", tint: Theme.blue) {
                    Text("Biggest delay: \(biggest.minutes) min on the \(japanese ? biggest.line.japaneseFullName : biggest.line.fullName)")
                }
            }
            if report.longestNapStreak > 1 {
                highlight(symbol: "bed.double.fill", tint: Theme.green) {
                    Text("Delay naps \(report.longestNapStreak) days in a row")
                }
            }
            if report.minutesLost > 0 {
                highlight(symbol: "hourglass", tint: Theme.secondaryInk) {
                    Text("Net time lost after the extra sleep: \(SleepBank.format(minutes: report.minutesLost, japanese: japanese))")
                }
            } else if report.delayMinutes > 0 {
                highlight(symbol: "hand.thumbsup.fill", tint: Theme.green) {
                    Text("The extra sleep made up for every delay minute")
                }
            }
        }
    }

    private func highlight(symbol: String, tint: Color, text: () -> Text) -> some View {
        Label {
            text()
                .font(.system(.subheadline, design: .rounded, weight: .semibold))
                .foregroundStyle(Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: symbol)
                .foregroundStyle(tint)
        }
    }

    private func percent(_ value: Double) -> String {
        value.formatted(.percent.precision(.fractionLength(0)))
    }

    private func weekdayName(_ weekday: Int) -> String {
        let symbols = calendar.weekdaySymbols
        return symbols.indices.contains(weekday - 1) ? symbols[weekday - 1] : ""
    }
}

/// One big number with a caption.
private struct ReportTile: View {
    var value: String
    var caption: LocalizedStringKey
    var symbol: String
    var tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Image(systemName: symbol)
                .font(.system(.body, weight: .bold))
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            Text(value)
                .font(.system(.title2, design: .rounded, weight: .heavy))
                .foregroundStyle(Theme.ink)
                .monospacedDigit()
                .minimumScaleFactor(0.6)
                .lineLimit(1)
            Text(caption)
                .font(.system(.caption, design: .rounded, weight: .semibold))
                .foregroundStyle(Theme.secondaryInk)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(tint.opacity(0.1), in: .rect(cornerRadius: 16))
        .accessibilityElement(children: .combine)
    }
}

extension CommuteReport.Persona {
    var emoji: String {
        switch self {
        case .warmingUp: "🌱"
        case .sleepBanker: "😴"
        case .stormRider: "⛈️"
        case .smoothOperator: "🚄"
        case .steadyCommuter: "🙂"
        }
    }

    var title: LocalizedStringKey {
        switch self {
        case .warmingUp: "Warming up"
        case .sleepBanker: "Sleep banker"
        case .stormRider: "Storm rider"
        case .smoothOperator: "Smooth operator"
        case .steadyCommuter: "Steady commuter"
        }
    }

    var subtitle: LocalizedStringKey {
        switch self {
        case .warmingUp: "A few more mornings and your report gets interesting."
        case .sleepBanker: "Delays gave you at least an hour of extra sleep this month."
        case .stormRider: "A rough month on the rails, and you made it through."
        case .smoothOperator: "Nine mornings out of ten ran like clockwork."
        case .steadyCommuter: "Mostly smooth, with the odd hiccup."
        }
    }
}
