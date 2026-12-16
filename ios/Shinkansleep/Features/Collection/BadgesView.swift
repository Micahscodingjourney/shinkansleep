//
//  BadgesView.swift
//  Shinkansleep — Features/Collection
//
//  Streaks and badges, recomputed from the wake journal (Core `Achievements`).
//

import SwiftUI

extension Badge {
    var symbol: String {
        switch self {
        case .firstExtraSleep: "moon.zzz.fill"
        case .snowDaySurvivor: "snowflake"
        case .typhoonSleeper: "hurricane"
        case .neverMissed: "checkmark.seal.fill"
        case .earlyBird: "sunrise.fill"
        case .sleepBank10h: "banknote.fill"
        }
    }

    var tint: Color {
        switch self {
        case .firstExtraSleep: Theme.green
        case .snowDaySurvivor: Color(hex: "#5B8DEF")
        case .typhoonSleeper: Color(hex: "#7B4FA0")
        case .neverMissed: Theme.blue
        case .earlyBird: Theme.amber
        case .sleepBank10h: Color(hex: "#D4AF37")
        }
    }
}

struct BadgesView: View {
    @Environment(ExperienceStore.self) private var experience

    var body: some View {
        let report = experience.report
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                StreakRow(current: report.currentStreak, longest: report.longestStreak)
                Text("Badges")
                    .font(.system(.title3, design: .rounded, weight: .bold))
                    .foregroundStyle(Theme.ink)
                    .accessibilityAddTraits(.isHeader)
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                    ForEach(Badge.allCases, id: \.self) { badge in
                        BadgeTile(badge: badge, award: report.awards.first { $0.badge == badge })
                    }
                }
                Text("Tap “I'm on the platform” on the morning card to count a caught train. Everything stays on this iPhone.")
                    .font(.system(.footnote, design: .rounded))
                    .foregroundStyle(Theme.secondaryInk)
            }
            .padding(20)
        }
    }
}

private struct StreakRow: View {
    var current: Int
    var longest: Int

    var body: some View {
        HStack(spacing: 12) {
            stat(value: current, label: "Current streak", symbol: "flame.fill", tint: Theme.amber)
            stat(value: longest, label: "Best streak", symbol: "trophy.fill", tint: Theme.green)
        }
    }

    private func stat(value: Int, label: LocalizedStringKey, symbol: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(label, systemImage: symbol)
                .font(.system(.subheadline, design: .rounded, weight: .semibold))
                .foregroundStyle(tint)
            Text("\(value) trains")
                .font(.system(.title2, design: .rounded, weight: .heavy))
                .foregroundStyle(Theme.ink)
                .contentTransition(.numericText())
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: .rect(cornerRadius: Theme.cornerRadius))
        .accessibilityElement(children: .combine)
    }
}

private struct BadgeTile: View {
    var badge: Badge
    var award: BadgeAward?

    var body: some View {
        let earned = award != nil
        VStack(spacing: 8) {
            Image(systemName: badge.symbol)
                .font(.system(size: 30, weight: .bold))
                .foregroundStyle(earned ? badge.tint : Theme.secondaryInk.opacity(0.5))
                .frame(width: 56, height: 56)
                .background((earned ? badge.tint : Theme.secondaryInk).opacity(0.12), in: .circle)
            Text(LocalizedStringKey(badge.title))
                .font(.system(.subheadline, design: .rounded, weight: .bold))
                .foregroundStyle(Theme.ink)
                .multilineTextAlignment(.center)
            if let award {
                Text(award.earnedAt, format: .dateTime.year().month().day())
                    .font(.system(.caption, design: .rounded))
                    .foregroundStyle(Theme.secondaryInk)
            } else {
                Text(LocalizedStringKey(badge.rule))
                    .font(.system(.caption, design: .rounded))
                    .foregroundStyle(Theme.secondaryInk)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 170)
        .background(Theme.card, in: .rect(cornerRadius: Theme.cornerRadius))
        .opacity(earned ? 1 : 0.8)
        .accessibilityElement(children: .combine)
        .accessibilityValue(earned ? Text("Earned") : Text("Not earned yet"))
    }
}

/// A train dashes across with the new badge riding along, plus the trainPass haptic.
/// Shown once per newly earned badge (ExperienceStore.celebration).
struct BadgeCelebration: View {
    var badge: Badge
    var onDone: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.shinkansenLivery) private var livery
    @State private var progress: CGFloat = 0
    @State private var shown = false

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            VStack(spacing: 12) {
                ShinkansenView(cars: 3, facing: .left, livery: livery)
                    .frame(width: min(width * 0.8, 320))
                    .offset(x: reduceMotion ? 0 : width * (1 - 2 * progress))
                VStack(spacing: 6) {
                    Image(systemName: badge.symbol)
                        .font(.system(size: 34, weight: .bold))
                        .foregroundStyle(badge.tint)
                    Text("New badge!")
                        .font(.system(.subheadline, design: .rounded, weight: .semibold))
                        .foregroundStyle(Theme.secondaryInk)
                    Text(LocalizedStringKey(badge.title))
                        .font(.system(.title2, design: .rounded, weight: .heavy))
                        .foregroundStyle(Theme.ink)
                }
                .padding(20)
                .background(Theme.card, in: .rect(cornerRadius: Theme.cornerRadius))
                .scaleEffect(shown ? 1 : 0.6)
                .opacity(shown ? 1 : 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(.ultraThinMaterial)
        .contentShape(.rect)
        .onTapGesture(perform: onDone)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(named: "Close", onDone)
        .hapticCue(.trainPass(), trigger: shown)
        .task {
            if reduceMotion {
                withAnimation(.easeInOut(duration: 0.3)) { shown = true }
            } else {
                withAnimation(.timingCurve(0.45, 0, 0.25, 1, duration: 1.1)) { progress = 1 }
                try? await Task.sleep(for: .seconds(0.45))
                withAnimation(.spring(response: 0.45, dampingFraction: 0.6)) { shown = true }
            }
            try? await Task.sleep(for: .seconds(3.2))
            onDone()
        }
    }
}
