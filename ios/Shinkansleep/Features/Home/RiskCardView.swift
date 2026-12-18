//
//  RiskCardView.swift
//  Shinkansleep — Features/Home
//
//  Wave 2 (risk), docs/WAVE2.md §4 K: the night-before card. When a plan's line has a medium
//  or high chance of being suspended (or 30+ min late) around tomorrow's train — strong gusts,
//  heavy rain or snow against the line's own operating limits, JMA warnings, a recent strong
//  quake — it says so: "High chance the Keiyō line is suspended by 7:00 (gusts 22 m/s).
//  Leave earlier?", with the reasons behind it.
//
//  Safety: "Wake me at 5:30" proposes an *earlier* one-off alarm through the same confirm path
//  as the decision card (`ProposedAction.setOneOffWake` → `AskService.confirm`, with Undo).
//  `RiskAdvisor` only offers times strictly before both the scheduled alarm and the normal
//  wake, and the proposal must pass `ProposedAction.validate`. A risk never adds sleep.
//

import SwiftUI

struct RiskCardView: View {
    @Environment(AppServices.self) private var services
    @Environment(IntelligenceCoordinator.self) private var intelligence
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var pending: PendingRiskWake?
    @State private var confirmation: RiskConfirmation?

    private var client: RiskClient { RiskClient.shared }
    private var calendar: Calendar { services.refresh.calendar }
    private var japanese: Bool { JourneyOddsMonitor.japanese }

    /// Refetch while Home is visible (the server caches 5 min; the client refetches after 20).
    private static let refreshEvery: Duration = .seconds(15 * 60)

    var body: some View {
        TimelineView(.everyMinute) { context in
            if let card = topCard(now: context.date) {
                cardView(card, now: context.date)
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
            } else if let confirmation {
                confirmationBanner(confirmation)
            }
        }
        .animation(reduceMotion ? nil : .spring(duration: 0.45, bounce: 0.25), value: client.lastFetchedAt)
        .task(id: services.planStore.enabledPlans) {
            while !Task.isCancelled {
                await client.refresh(contexts: contexts(now: Date()), baseURL: services.settings.backendURL)
                try? await Task.sleep(for: Self.refreshEvery)
            }
        }
        .confirmationDialog(Text("Leave \(pending?.minutes ?? 0) min earlier?"), isPresented: isConfirming,
                            titleVisibility: .visible, presenting: pending) { pending in
            Button {
                confirm(pending)
            } label: {
                Text("Set alarm to \(pending.clock)")
            }
            Button("Cancel", role: .cancel) { self.pending = nil }
        } message: { pending in
            Text("Your alarm rings at \(pending.clock) this once. You can undo this.")
        }
    }

    private var isConfirming: Binding<Bool> {
        Binding(get: { pending != nil }, set: { if !$0 { pending = nil } })
    }

    // MARK: Data

    /// Each enabled plan's next morning: the pending alarm's occurrence, else the next one.
    private func contexts(now: Date) -> [RiskPlanContext] {
        let calendar = self.calendar
        return services.planStore.enabledPlans.compactMap { plan -> RiskPlanContext? in
            let occurrence: Date
            var alarmAt: Date?
            if let record = services.alarms.record(for: plan.id), record.fireDate > now {
                occurrence = record.normalWakeAt
                alarmAt = record.fireDate
            } else if let next = WakePlanner.nextOccurrence(of: plan, after: now, calendar: calendar) {
                occurrence = next
            } else {
                return nil
            }
            let departure = WakePlanner.departureDate(for: plan, wakeDate: occurrence, calendar: calendar)
            return RiskPlanContext(planID: plan.id, line: plan.line, occurrence: occurrence, alarmAt: alarmAt,
                                   departure: departure)
        }
    }

    private func topCard(now: Date) -> RiskCardModel? {
        RiskAdvisor.topCard(contexts: contexts(now: now), risk: { client.risk(for: $0, now: now) },
                            now: now, calendar: calendar)
    }

    // MARK: Card

    private func cardView(_ card: RiskCardModel, now: Date) -> some View {
        let tint = Self.tint(for: card.level)
        return VStack(alignment: .leading, spacing: 12) {
            header(card, tint: tint)

            if !card.drivers.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(card.drivers.prefix(3).enumerated()), id: \.offset) { _, driver in
                        Label {
                            Text(verbatim: driver.localized(japanese: japanese))
                                .fixedSize(horizontal: false, vertical: true)
                        } icon: {
                            Image(systemName: "smallcircle.filled.circle")
                                .foregroundStyle(tint)
                                .accessibilityHidden(true)
                        }
                        .font(.system(.footnote, design: .rounded))
                        .foregroundStyle(Theme.ink)
                    }
                }
            }

            if !card.warnings.isEmpty {
                WarningChips(warnings: card.warnings, tint: tint)
            }

            if let confirmation, confirmation.planID == card.planID {
                confirmationBanner(confirmation)
            } else if let earlier = card.earlier, let proposal = action(card, earlier: earlier, now: now) {
                Button {
                    Haptics.tap()
                    pending = proposal
                } label: {
                    Label {
                        Text("Wake me at \(proposal.clock)")
                    } icon: {
                        Image(systemName: "alarm.fill")
                    }
                    .font(.system(.subheadline, design: .rounded, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Theme.blue, in: .capsule)
                }
                .trainTapStyle(haptics: false)
                .accessibilityHint(Text("Asks before moving your alarm earlier"))
            } else if card.alreadyEarlier {
                Label {
                    Text("Your alarm already rings earlier.")
                } icon: {
                    Image(systemName: "checkmark.circle.fill")
                }
                .font(.system(.subheadline, design: .rounded, weight: .semibold))
                .foregroundStyle(Theme.green)
            }

            Text("From JMA warnings, Open-Meteo forecasts and P2P quake reports; not an official announcement. This card can only make your alarm earlier, never later.")
                .font(.system(.caption, design: .rounded))
                .foregroundStyle(Theme.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
        }
        .card()
        .overlay(alignment: .top) {
            Capsule()
                .fill(tint.gradient)
                .frame(height: 4)
                .padding(.horizontal, 28)
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("riskCard")
    }

    private func header(_ card: RiskCardModel, tint: Color) -> some View {
        let name = japanese ? card.line.japaneseFullName : card.line.englishName
        let clock = SmartWakeWindow.clock(card.departure, calendar)
        return HStack(alignment: .center, spacing: 14) {
            RiskGauge(percent: card.percent, tint: tint, symbol: Self.symbol(for: card))
            VStack(alignment: .leading, spacing: 4) {
                Text("Suspension risk")
                    .font(.system(.caption, design: .rounded, weight: .heavy))
                    .textCase(.uppercase)
                    .foregroundStyle(tint)
                headline(card, name: name, clock: clock)
                    .font(.system(.headline, design: .rounded, weight: .bold))
                    .foregroundStyle(Theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                if card.earlier != nil {
                    Text("Leave earlier?")
                        .font(.system(.subheadline, design: .rounded, weight: .semibold))
                        .foregroundStyle(Theme.blue)
                }
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    private func headline(_ card: RiskCardModel, name: String, clock: String) -> Text {
        switch (card.level, card.gustMs) {
        case (.high, .some(let gust)):
            Text("High chance the \(name) line is suspended by \(clock) (gusts \(gust) m/s).")
        case (.high, .none):
            Text("High chance the \(name) line is suspended by \(clock).")
        case (_, .some(let gust)):
            Text("Some chance the \(name) line is suspended by \(clock) (gusts \(gust) m/s).")
        case (_, .none):
            Text("Some chance the \(name) line is suspended by \(clock).")
        }
    }

    private func confirmationBanner(_ confirmation: RiskConfirmation) -> some View {
        HStack(spacing: 10) {
            Label(confirmation.text, systemImage: "checkmark.circle.fill")
                .font(.system(.subheadline, design: .rounded, weight: .semibold))
                .foregroundStyle(Theme.green)
            Spacer(minLength: 4)
            if confirmation.canUndo, intelligence.ask?.canUndo == true {
                Button {
                    undo(confirmation)
                } label: {
                    Text("Undo")
                }
                .font(.system(.subheadline, design: .rounded, weight: .bold))
                .tint(Theme.blue)
            }
        }
        .padding(12)
        .background(Theme.green.opacity(0.1), in: .rect(cornerRadius: 14))
    }

    // MARK: Actions

    /// The validated proposal behind "Wake me at 5:30", or nil (no Ask service, or the plan
    /// changed so that the time is no longer valid).
    private func action(_ card: RiskCardModel, earlier: RiskEarlierWake, now: Date) -> PendingRiskWake? {
        guard intelligence.ask != nil else { return nil }
        let proposal = ProposedAction.setOneOffWake(planID: card.planID, date: card.occurrence,
                                                    hour: earlier.hour, minute: earlier.minute)
        guard case .success = proposal.validate(plans: services.planStore.plans, now: now, calendar: calendar) else {
            return nil
        }
        return PendingRiskWake(proposal: proposal, planID: card.planID, minutes: earlier.minutes,
                               clock: SmartWakeWindow.clock(earlier.wake, calendar))
    }

    private func confirm(_ pending: PendingRiskWake) {
        self.pending = nil
        Task {
            let ok = await intelligence.ask?.confirm(pending.proposal) ?? false
            if ok {
                Haptics.success()
                confirmation = RiskConfirmation(planID: pending.planID, canUndo: true,
                                                text: String(localized: "Alarm set to \(pending.clock)."))
            } else {
                Haptics.warning()
                confirmation = RiskConfirmation(planID: pending.planID, canUndo: false,
                                                text: String(localized: "That change is no longer possible."))
            }
        }
    }

    private func undo(_ confirmation: RiskConfirmation) {
        Task {
            await intelligence.ask?.undo()
            self.confirmation = RiskConfirmation(planID: confirmation.planID, canUndo: false,
                                                 text: String(localized: "Restored your alarm."))
        }
    }

    // MARK: Style

    static func tint(for level: RiskLevel) -> Color {
        switch level {
        case .low: Theme.green
        case .medium: Theme.amber
        case .high: Theme.red
        }
    }

    static func symbol(for card: RiskCardModel) -> String {
        if card.quake != nil { return "waveform.path.ecg" }
        if card.gustMs != nil { return "wind" }
        return card.level == .high ? "exclamationmark.octagon.fill" : "cloud.rain.fill"
    }
}

// MARK: - Pieces

private struct PendingRiskWake: Equatable {
    var proposal: ProposedAction
    var planID: UUID
    var minutes: Int
    var clock: String
}

private struct RiskConfirmation: Equatable {
    var planID: UUID
    var canUndo: Bool
    var text: String
}

/// A round gauge with the risk in the middle ("73%") and the weather glyph above it.
private struct RiskGauge: View {
    var percent: Int
    var tint: Color
    var symbol: String
    @ScaledMetric(relativeTo: .title2) private var size: CGFloat = 64
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown: Double = 0

    init(percent: Int, tint: Color, symbol: String) {
        self.percent = percent
        self.tint = tint
        self.symbol = symbol
    }

    var body: some View {
        ZStack {
            Circle()
                .stroke(Theme.secondaryInk.opacity(0.15), lineWidth: 6)
            Circle()
                .trim(from: 0, to: shown)
                .stroke(tint.gradient, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                .rotationEffect(.degrees(-90))
            VStack(spacing: 0) {
                Image(systemName: symbol)
                    .font(.system(size: size * 0.22, weight: .bold))
                    .foregroundStyle(tint)
                    .symbolEffect(.pulse, isActive: !reduceMotion)
                Text(verbatim: "\(percent)%")
                    .font(.system(size: size * 0.26, weight: .heavy, design: .rounded).monospacedDigit())
                    .foregroundStyle(Theme.ink)
            }
        }
        .frame(width: size, height: size)
        .accessibilityElement()
        .accessibilityLabel(Text("\(percent) percent chance of suspension"))
        .onAppear { animate() }
        .onChange(of: percent) { _, _ in animate() }
    }

    private func animate() {
        let target = Double(percent) / 100
        if reduceMotion {
            shown = target
        } else {
            withAnimation(.spring(duration: 0.9, bounce: 0.25)) { shown = target }
        }
    }
}

/// JMA warnings as small chips ("Strong wind advisory (Chiba)").
private struct WarningChips: View {
    var warnings: [String]
    var tint: Color

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) { chips }
            VStack(alignment: .leading, spacing: 6) { chips }
        }
    }

    @ViewBuilder
    private var chips: some View {
        ForEach(warnings.prefix(3), id: \.self) { warning in
            Label {
                Text(verbatim: warning)
                    .lineLimit(2)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
                    .accessibilityHidden(true)
            }
            .font(.system(.caption, design: .rounded, weight: .bold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(tint.opacity(0.15), in: .capsule)
            .foregroundStyle(tint)
        }
    }
}
