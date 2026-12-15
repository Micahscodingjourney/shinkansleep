//
//  MorningCards.swift
//  Shinkansleep — Intelligence
//
//  Home cards shown after an alarm rang:
//  - the morning briefing (replay / stop),
//  - a one-tap, three-face check-in (stored only on this iPhone; it is the smart-wake
//    bandit's reward) with "I'm on the platform" for commute learning,
//  - a prep-time suggestion once the Bayesian estimate is confident (never applied silently).
//

import SwiftUI

struct MorningCards: View {
    @Environment(IntelligenceCoordinator.self) private var intelligence
    @Environment(AppServices.self) private var services
    @State private var platformLogged = false

    var body: some View {
        let now = Date()
        VStack(spacing: 12) {
            if let ring = intelligence.store.pendingCheckIn(now: now) {
                if let briefing = intelligence.briefing, intelligence.store.briefingEnabled {
                    briefingCard(briefing.text)
                }
                checkInCard(ring)
            }
            ForEach(suggestions) { item in
                prepCard(item.plan, item.suggestion)
            }
        }
    }

    private struct PrepItem: Identifiable {
        var plan: TrainPlan
        var suggestion: PrepSuggestion
        var id: UUID { plan.id }
    }

    private var suggestions: [PrepItem] {
        var result: [PrepItem] = []
        for plan in services.planStore.enabledPlans {
            if let suggestion = intelligence.store.prepSuggestion(for: plan) { result.append(PrepItem(plan: plan, suggestion: suggestion)) }
        }
        return result
    }

    private func briefingCard(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Morning briefing", systemImage: "sun.horizon.fill")
                .font(.system(.subheadline, design: .rounded, weight: .semibold))
                .foregroundStyle(Theme.amber)
            Text(text)
                .font(.system(.body, design: .rounded))
                .foregroundStyle(Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                if intelligence.speaker.isSpeaking { intelligence.speaker.stop() } else { intelligence.speak(text) }
            } label: {
                Label(intelligence.speaker.isSpeaking ? "Stop" : "Play",
                      systemImage: intelligence.speaker.isSpeaking ? "stop.fill" : "play.fill")
            }
            .buttonStyle(.bordered)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.cornerRadius))
    }

    private func checkInCard(_ ring: RingEvent) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("How do you feel this morning?")
                .font(.system(.headline, design: .rounded))
                .foregroundStyle(Theme.ink)
            HStack(spacing: 12) {
                face("😫", mood: 1, label: "Groggy")
                face("😐", mood: 3, label: "Okay")
                face("😊", mood: 5, label: "Refreshed")
            }
            HStack {
                Button(platformLogged ? "Platform time saved" : "I'm on the platform") {
                    intelligence.reachedPlatform()
                    // Counts a caught train for streaks and badges (wake journal).
                    ExperienceStore.shared.reachedPlatform()
                    platformLogged = true
                }
                .disabled(platformLogged)
                .font(.footnote)
                Spacer()
                Button("Skip") { intelligence.store.skipCheckIn() }
                    .font(.footnote)
            }
            Text("Stays on this iPhone. Helps smart wake learn your best moment.")
                .font(.caption2)
                .foregroundStyle(Theme.secondaryInk)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.cornerRadius))
    }

    private func face(_ emoji: String, mood: Int, label: String) -> some View {
        Button {
            intelligence.checkIn(mood: mood)
        } label: {
            Text(emoji).font(.system(size: 36))
                .frame(maxWidth: .infinity, minHeight: 56)
                .background(Theme.cream, in: RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func prepCard(_ plan: TrainPlan, _ suggestion: PrepSuggestion) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(plan.label, systemImage: "figure.walk")
                .font(.system(.subheadline, design: .rounded, weight: .semibold))
            Text(suggestion.message)
                .font(.system(.footnote, design: .rounded))
                .foregroundStyle(Theme.secondaryInk)
            Button("Use \(suggestion.minutes) min") {
                var updated = plan
                updated.prepMinutes = suggestion.minutes
                Task { await services.save(updated) }
            }
            .buttonStyle(.bordered)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.cornerRadius))
    }
}
