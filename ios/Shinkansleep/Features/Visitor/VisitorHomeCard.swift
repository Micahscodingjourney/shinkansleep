//
//  VisitorHomeCard.swift
//  Shinkansleep — Features/Visitor
//
//  Wave 3 (visitor, docs/WAVE3.md §5): the visitor home card. Shown on Home only in visitor
//  mode: the offline state, the pass, and the "Tokyo → Kyoto" quick trip.
//

import SwiftUI

struct VisitorHomeCard: View {
    @Environment(AppServices.self) private var services
    @State private var visitor = VisitorStore.shared
    @State private var trip: QuickTrip?

    var body: some View {
        if visitor.settings.isOn {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline) {
                    Label("Visiting Japan", systemImage: "airplane.arrival")
                        .font(.system(.headline, design: .rounded, weight: .bold))
                        .foregroundStyle(Theme.ink)
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    if visitor.settings.pass.hasPass {
                        Text(LocalizedStringKey(visitor.settings.pass.label))
                            .font(.system(.caption, design: .rounded, weight: .bold))
                            .foregroundStyle(Theme.green)
                    }
                }

                OfflineStatePill(state: visitor.offlineState(lastStatusAt: services.statusCache.lastUpdatedAt))

                Button {
                    trip = .tokyoKyoto
                } label: {
                    QuickTripRow(trip: .tokyoKyoto, pass: visitor.settings.pass)
                }
                .buttonStyle(.plain)
                .accessibilityHint("Shows which train to take, how often it's on time, and a nap alarm before Kyoto.")

                if visitor.isOnline, visitor.packNeedsDownload(plans: services.planStore.plans) {
                    Button("Save an offline pack", systemImage: "arrow.down.circle") {
                        Task {
                            await visitor.downloadPack(baseURL: services.settings.backendURL,
                                                       plans: services.planStore.plans)
                        }
                    }
                    .font(.system(.subheadline, design: .rounded, weight: .semibold))
                    .disabled(visitor.isDownloading)
                }
            }
            .card()
            .sheet(item: $trip) { trip in
                VisitorTripView(trip: trip)
            }
        }
    }
}

/// "Tokyo → Kyoto · Hikari · about 2 h 40 min" row.
private struct QuickTripRow: View {
    var trip: QuickTrip
    var pass: JRPassKind

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "tram.fill")
                .font(.title2)
                .foregroundStyle(trip.line.color)
                .frame(width: 40, height: 40)
                .background(trip.line.color.opacity(0.12), in: .circle)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(trip.fromName) → \(trip.toName)")
                    .font(.system(.title3, design: .rounded, weight: .bold))
                    .foregroundStyle(Theme.ink)
                if let minutes = trip.suggestedMinutes(pass: pass) {
                    Text("\(trip.suggestedService(pass: pass)) · about \(VisitorTripExplainer.duration(minutes))")
                        .font(.system(.subheadline, design: .rounded))
                        .foregroundStyle(Theme.secondaryInk)
                }
            }
            Spacer()
            Image(systemName: "chevron.right")
                .foregroundStyle(Theme.secondaryInk)
                .accessibilityHidden(true)
        }
        .contentShape(.rect)
    }
}

/// "Offline, last updated 2 hours ago" / "Offline pack saved yesterday".
struct OfflineStatePill: View {
    var state: OfflineState

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .accessibilityHidden(true)
            text
        }
        .font(.system(.footnote, design: .rounded, weight: .semibold))
        .foregroundStyle(tint)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(tint.opacity(0.12), in: .capsule)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var text: some View {
        switch state {
        case .online(let updated?):
            Text("Online · offline pack saved \(updated, format: .relative(presentation: .named))")
        case .online(.none):
            Text("Online · no offline pack yet")
        case .offline(let lastUpdated):
            Text("Offline, last updated \(lastUpdated, format: .relative(presentation: .named))")
        case .offlineNoData:
            Text("Offline · stations and the nap alarm still work")
        }
    }

    private var symbol: String {
        state.isOffline ? "wifi.slash" : "wifi"
    }

    private var tint: Color {
        state.isOffline ? Theme.amber : Theme.green
    }
}
