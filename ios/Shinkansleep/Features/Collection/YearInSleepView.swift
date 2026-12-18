//
//  YearInSleepView.swift
//  Shinkansleep — Features/Collection
//
//  "Year in Sleep" as a train journey: the months are stations along the line, the size of
//  each stop is the sleep that month gave you, and the biggest delay is a landmark (Fuji) by
//  its station. Shareable as an image (ImageRenderer + ShareLink).
//

import SwiftUI

struct YearInSleepView: View {
    @Environment(ExperienceStore.self) private var experience
    @Environment(\.shinkansenLivery) private var livery
    @Environment(\.displayScale) private var displayScale
    @State private var year = Calendar.current.component(.year, from: .now)
    @State private var poster: Image?

    var body: some View {
        let summary = experience.bank.yearSummary(year: year, calendar: experience.calendar)
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                yearPicker
                YearJourneyCard(summary: summary, livery: livery)
                // Wave 3 (report): the monthly commute report and 定期 advice.
                CommuteReportLink()
                if let poster {
                    ShareLink(item: poster,
                              preview: SharePreview(Text("My \(String(year)) in sleep"), image: poster)) {
                        Label("Share my year", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .frame(maxWidth: .infinity)
                }
            }
            .padding(20)
        }
        .task(id: summary) { render(summary) }
    }

    private var yearPicker: some View {
        HStack {
            Button { year -= 1 } label: { Image(systemName: "chevron.left") }
                .accessibilityLabel("Previous year")
            Spacer()
            Text(String(year))
                .font(.system(.title2, design: .rounded, weight: .heavy))
                .foregroundStyle(Theme.ink)
                .monospacedDigit()
            Spacer()
            Button { year += 1 } label: { Image(systemName: "chevron.right") }
                .accessibilityLabel("Next year")
                .disabled(year >= Calendar.current.component(.year, from: .now))
        }
        .font(.title3.weight(.bold))
    }

    private func render(_ summary: YearInSleep) {
        let renderer = ImageRenderer(content: YearJourneyCard(summary: summary, livery: livery, forSharing: true)
            .frame(width: 390)
            .padding(16)
            .background(Theme.cream))
        renderer.scale = displayScale
        poster = renderer.uiImage.map { Image(uiImage: $0) }
    }
}

/// The journey itself (also the shared image).
struct YearJourneyCard: View {
    var summary: YearInSleep
    var livery: TrainLiveryStyle
    var forSharing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            VStack(spacing: 0) {
                ForEach(0..<12, id: \.self) { month in
                    MonthStop(month: month, minutes: summary.monthlyMinutes[month],
                              maxMinutes: max(1, summary.monthlyMinutes.max() ?? 1),
                              landmark: landmark(for: month), isLast: month == 11)
                }
            }
            footer
        }
        .padding(20)
        .background(Theme.card, in: .rect(cornerRadius: Theme.cornerRadius))
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Year in Sleep \(String(summary.year))")
                .font(.system(.headline, design: .rounded))
                .foregroundStyle(Theme.secondaryInk)
            Text(SleepBank.format(minutes: summary.totalMinutes, japanese: ExperienceStore.prefersJapanese))
                .font(.system(size: 44, weight: .heavy, design: .rounded))
                .foregroundStyle(Theme.ink)
            Text("of extra sleep over \(summary.daysWithExtraSleep) mornings")
                .font(.system(.subheadline, design: .rounded))
                .foregroundStyle(Theme.secondaryInk)
            ShinkansenView(cars: 3, isSleeping: summary.totalMinutes > 0, livery: livery)
                .frame(height: 34)
                .padding(.top, 4)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var footer: some View {
        if summary.longestStreakDays > 1 {
            Label("Longest run: \(summary.longestStreakDays) delay naps in a row", systemImage: "flame.fill")
                .font(.system(.subheadline, design: .rounded, weight: .semibold))
                .foregroundStyle(Theme.amber)
        }
        if forSharing {
            Text("Shinkansleep: sleep in when your Shinkansen runs late")
                .font(.system(.caption, design: .rounded))
                .foregroundStyle(Theme.secondaryInk)
        }
    }

    private func landmark(for month: Int) -> YearInSleep.Day? {
        guard let day = summary.biggestDelayDay else { return nil }
        return Calendar.current.component(.month, from: day.date) == month + 1 ? day : nil
    }
}

private struct MonthStop: View {
    var month: Int
    var minutes: Int
    var maxMinutes: Int
    var landmark: YearInSleep.Day?
    var isLast: Bool

    private var monthName: String {
        Calendar.current.shortMonthSymbols[month]
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            station
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(monthName)
                        .font(.system(.subheadline, design: .rounded, weight: .bold))
                        .foregroundStyle(Theme.ink)
                    Spacer()
                    Text(minutes > 0 ? SleepBank.format(minutes: minutes, japanese: ExperienceStore.prefersJapanese) : "–")
                        .font(.system(.subheadline, design: .rounded, weight: .semibold))
                        .foregroundStyle(minutes > 0 ? Theme.green : Theme.secondaryInk)
                        .monospacedDigit()
                }
                if let landmark {
                    Label {
                        if let delay = landmark.delayMinutes {
                            Text("Biggest delay: \(delay) min on \(landmark.date.formatted(.dateTime.month().day()))")
                        } else {
                            Text("Longest lie-in: \(landmark.extraMinutes) min on \(landmark.date.formatted(.dateTime.month().day()))")
                        }
                    } icon: {
                        Image(systemName: "mountain.2.fill")
                    }
                    .font(.system(.caption, design: .rounded, weight: .semibold))
                    .foregroundStyle(Theme.blue)
                }
            }
            .padding(.bottom, 12)
        }
        // Equal-height trick: the rail fills the row so the stations join up.
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    /// The station marker on the line, sized by the month's sleep.
    private var station: some View {
        let fraction = Double(minutes) / Double(maxMinutes)
        let size = 12 + 14 * fraction
        return ZStack(alignment: .top) {
            if !isLast {
                Rectangle()
                    .fill(Theme.blue.opacity(0.35))
                    .frame(width: 4)
                    .padding(.top, 13)
                    .frame(maxHeight: .infinity)
            }
            Circle()
                .fill(minutes > 0 ? Theme.green : Theme.card)
                .stroke(Theme.blue, lineWidth: 3)
                .frame(width: size, height: size)
                .frame(width: 28, height: 28)
        }
        .frame(width: 28)
    }
}

/// Home card: "Shinkansleep has saved you 6 h 40 min of sleep this year".
struct SleepBankCard: View {
    @Environment(ExperienceStore.self) private var experience
    var onOpen: () -> Void

    var body: some View {
        let year = Calendar.current.component(.year, from: .now)
        let summary = experience.bank.yearSummary(year: year, calendar: experience.calendar)
        Button(action: onOpen) {
            HStack(spacing: 14) {
                Image(systemName: "moon.zzz.fill")
                    .font(.system(size: 26, weight: .bold))
                    .foregroundStyle(Theme.green)
                    .frame(width: 48, height: 48)
                    .background(Theme.green.opacity(0.12), in: .circle)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Sleep bank")
                        .font(.system(.subheadline, design: .rounded, weight: .semibold))
                        .foregroundStyle(Theme.secondaryInk)
                    Text(headline(summary.totalMinutes))
                        .font(.system(.body, design: .rounded, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .foregroundStyle(Theme.secondaryInk)
            }
            .card()
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens your Year in Sleep, badges and trains")
    }

    private func headline(_ minutes: Int) -> LocalizedStringKey {
        guard minutes > 0 else { return "Every delay nap gets saved here" }
        let amount = SleepBank.format(minutes: minutes, japanese: ExperienceStore.prefersJapanese)
        return "Shinkansleep has saved you \(amount) of sleep this year"
    }
}
