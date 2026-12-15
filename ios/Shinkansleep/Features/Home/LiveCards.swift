//
//  LiveCards.swift
//  Shinkansleep — Features/Home
//
//  Optional live cards on Home, each hidden when its data is missing:
//  - the night-before forecast (words only until the server's model passes its ship gate),
//  - the disruption analysis for a delayed or suspended line (cause, typical clearance,
//    options, and why we think so: only fields from the server),
//  - rider reports (one-tap buttons + the unconfirmed crowd badge),
//  - buddy lines (lines friends shared with you).
//  None of them changes an alarm.
//

import SwiftUI

struct LiveCards: View {
    var reportLine: ShinkansenLine?
    var onReport: (ShinkansenLine) -> Void

    @Environment(AppServices.self) private var services
    @Environment(ExperienceStore.self) private var experience

    var body: some View {
        VStack(spacing: 12) {
            if let forecast = experience.forecast,
               let plan = services.planStore.plan(id: forecast.planID) {
                ForecastCardView(card: forecast.card, plan: plan)
            }
            ForEach(experience.watchedLines()) { line in
                if let card = experience.disruptions[line] {
                    DisruptionCardView(line: line, card: card)
                }
            }
            if let line = reportLine {
                CrowdCard(line: line, onReport: { onReport(line) })
            }
            if !experience.buddies.isEmpty {
                BuddyLinesCard()
            }
        }
    }
}

// MARK: - Forecast

struct ForecastCardView: View {
    var card: ForecastCard
    var plan: TrainPlan

    private var tint: Color {
        switch card.level {
        case .low: Theme.green
        case .some: Theme.blue
        case .higher, .high: Theme.amber
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Tomorrow's outlook", systemImage: "moon.stars.fill")
                .font(.system(.subheadline, design: .rounded, weight: .semibold))
                .foregroundStyle(tint)
            Text(card.headline)
                .font(.system(.headline, design: .rounded))
                .foregroundStyle(Theme.ink)
            if let percent = card.percentText {
                Text(percent)
                    .font(.system(.subheadline, design: .rounded, weight: .semibold))
                    .foregroundStyle(Theme.ink)
            }
            ForEach(card.reasons, id: \.self) { reason in
                Label(reason, systemImage: "info.circle")
                    .font(.system(.footnote, design: .rounded))
                    .foregroundStyle(Theme.secondaryInk)
            }
            Text("For \(plan.line.englishName) trains around your departure. A forecast never moves your alarm; only a confirmed delay does.")
                .font(.system(.caption, design: .rounded))
                .foregroundStyle(Theme.secondaryInk)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Disruption

struct DisruptionCardView: View {
    var line: ShinkansenLine
    var card: DisruptionCard
    @State private var showsWhy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(card.causeLabel, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(.subheadline, design: .rounded, weight: .semibold))
                    .foregroundStyle(Theme.amber)
                Spacer()
                LineChipLabel(line: line)
            }
            Text(card.summary)
                .font(.system(.body, design: .rounded))
                .foregroundStyle(Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
            if let clearance = card.clearance {
                Label(clearance, systemImage: "clock.arrow.circlepath")
                    .font(.system(.subheadline, design: .rounded))
                    .foregroundStyle(Theme.ink)
            }
            if !card.options.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Options")
                        .font(.system(.footnote, design: .rounded, weight: .bold))
                        .foregroundStyle(Theme.secondaryInk)
                    ForEach(card.options, id: \.self) { option in
                        Label(option, systemImage: "arrow.triangle.branch")
                            .font(.system(.footnote, design: .rounded))
                            .foregroundStyle(Theme.ink)
                    }
                }
            }
            if !card.why.isEmpty {
                DisclosureGroup("Why we think so", isExpanded: $showsWhy) {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(card.why, id: \.self) { line in
                            Text(line)
                                .font(.system(.footnote, design: .rounded))
                                .foregroundStyle(Theme.secondaryInk)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.top, 4)
                }
                .font(.system(.footnote, design: .rounded, weight: .semibold))
            }
            Text("Your alarm follows the official status only.")
                .font(.system(.caption, design: .rounded))
                .foregroundStyle(Theme.secondaryInk)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }
}

private struct LineChipLabel: View {
    var line: ShinkansenLine
    var body: some View {
        Text(line.englishName)
            .font(.system(.caption, design: .rounded, weight: .bold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(line.color.opacity(0.15), in: .capsule)
            .foregroundStyle(line.color)
    }
}

// MARK: - Crowd

/// Compact card on Home: the unconfirmed rider badge plus a button that opens the report sheet.
struct CrowdCard: View {
    var line: ShinkansenLine
    var onReport: () -> Void

    @Environment(AppServices.self) private var services
    @Environment(ExperienceStore.self) private var experience

    var body: some View {
        let badge = CrowdBadge.make(belief: experience.crowdBeliefs[line], snapshot: services.refresh.crowd[line])
        VStack(alignment: .leading, spacing: 10) {
            if let badge {
                Label(badge.text(japanese: ExperienceStore.prefersJapanese), systemImage: "person.3.fill")
                    .font(.system(.subheadline, design: .rounded, weight: .semibold))
                    .foregroundStyle(Theme.amber)
            }
            HStack {
                Text("On the \(line.englishName) Shinkansen? Tell other riders.")
                    .font(.system(.subheadline, design: .rounded))
                    .foregroundStyle(Theme.ink)
                Spacer(minLength: 8)
                Button("Report", systemImage: "megaphone.fill", action: onReport)
                    .buttonStyle(.bordered)
                    .tint(Theme.blue)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }
}

/// "Not moving / Slow / Crowded / Resumed": one tap, anonymous, rate-limited.
struct CrowdReportSheet: View {
    var line: ShinkansenLine

    @Environment(AppServices.self) private var services
    @Environment(ExperienceStore.self) private var experience
    @Environment(\.dismiss) private var dismiss
    @State private var sending = false

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                Text("What's happening on the \(line.englishName) Shinkansen?")
                    .font(.system(.title3, design: .rounded, weight: .bold))
                    .foregroundStyle(Theme.ink)
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                    ForEach(CrowdReportKind.allCases, id: \.self) { kind in
                        reportButton(kind)
                    }
                }
                if let message = experience.reportMessage {
                    Text(message)
                        .font(.system(.footnote, design: .rounded))
                        .foregroundStyle(Theme.secondaryInk)
                }
                Text("Reports are anonymous (a random id made on this iPhone) and shown to others as unconfirmed. They never change anyone's alarm.")
                    .font(.system(.caption, design: .rounded))
                    .foregroundStyle(Theme.secondaryInk)
                Spacer()
            }
            .padding(20)
            .creamBackground()
            .navigationTitle("Rider report")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .presentationDetents([.medium])
    }

    private func reportButton(_ kind: CrowdReportKind) -> some View {
        Button {
            sending = true
            Task {
                await experience.sendReport(line: line, kind: kind, station: station)
                sending = false
            }
        } label: {
            Label(LocalizedStringKey(kind.label), systemImage: kind.symbol)
                .font(.system(.body, design: .rounded, weight: .semibold))
                .frame(maxWidth: .infinity, minHeight: 52)
        }
        .buttonStyle(.bordered)
        .tint(kind == .resumed ? Theme.green : Theme.amber)
        .disabled(sending || !experience.canReport(line: line, kind: kind))
    }

    /// The departure station of the user's plan on this line, if any.
    private var station: String? {
        services.planStore.plans.first { $0.line == line }?.departureStation
    }
}

// MARK: - Buddies

struct BuddyLinesCard: View {
    @Environment(AppServices.self) private var services
    @Environment(ExperienceStore.self) private var experience

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Buddy lines", systemImage: "person.2.fill")
                .font(.system(.subheadline, design: .rounded, weight: .semibold))
                .foregroundStyle(Theme.blue)
            ForEach(experience.buddies) { buddy in
                BuddyRow(buddy: buddy, status: services.statusCache.status(for: buddy.line)) {
                    experience.removeBuddy(buddy)
                }
            }
            Text("Only on this iPhone. Your buddies don't see that you follow them.")
                .font(.system(.caption, design: .rounded))
                .foregroundStyle(Theme.secondaryInk)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }
}

private struct BuddyRow: View {
    var buddy: BuddyLine
    var status: LineStatus?
    var onRemove: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(buddy.name ?? buddy.line.englishName)
                    .font(.system(.body, design: .rounded, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                Text(subtitle)
                    .font(.system(.caption, design: .rounded))
                    .foregroundStyle(Theme.secondaryInk)
            }
            Spacer()
            LineStatusChip(line: buddy.line, status: status)
                .scaleEffect(0.85)
        }
        .contextMenu {
            Button("Stop following", systemImage: "person.badge.minus", role: .destructive, action: onRemove)
        }
        .accessibilityAction(named: "Stop following", onRemove)
    }

    private var subtitle: String {
        var parts = ["\(buddy.line.englishName) Shinkansen"]
        if let station = buddy.station { parts.append(station) }
        return parts.joined(separator: " · ")
    }
}

/// Confirmation when a buddy link was opened.
struct BuddyInviteSheet: View {
    var buddy: BuddyLine
    @Environment(ExperienceStore.self) private var experience
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 16) {
            ShinkansenView(accent: buddy.line.color, cars: 2)
                .frame(height: 40)
            Text(title)
                .font(.system(.title3, design: .rounded, weight: .bold))
                .foregroundStyle(Theme.ink)
            Text("You'll see the \(buddy.line.englishName) Shinkansen's status on Home. Nothing is shared back.")
                .font(.system(.body, design: .rounded))
                .foregroundStyle(Theme.secondaryInk)
                .multilineTextAlignment(.center)
            if let station = buddy.station {
                Label(station, systemImage: "mappin.and.ellipse")
                    .font(.system(.subheadline, design: .rounded))
                    .foregroundStyle(Theme.secondaryInk)
            }
            Button("Follow", systemImage: "person.badge.plus") {
                experience.addBuddy(buddy)
                dismiss()
            }
            .buttonStyle(PrimaryButtonStyle())
            Button("Not now") {
                experience.incomingBuddy = nil
                dismiss()
            }
        }
        .padding(24)
        .presentationDetents([.medium])
    }

    private var title: LocalizedStringKey {
        guard let name = buddy.name else { return "Follow this line?" }
        return "Follow \(name)'s line?"
    }
}

/// "Share my line" for the user's own plan.
struct ShareLineButton: View {
    var plan: TrainPlan

    var body: some View {
        ShareLink(item: BuddyLine.url(line: plan.line, station: plan.departureStation, name: nil),
                  subject: Text("My Shinkansen"),
                  message: Text("Follow my \(plan.line.englishName) Shinkansen in Shinkansleep")) {
            Label("Share my line", systemImage: "person.2.wave.2.fill")
        }
    }
}
