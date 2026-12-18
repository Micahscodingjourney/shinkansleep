//
//  VisitorTripView.swift
//  Shinkansleep — Features/Visitor
//
//  Wave 3 (visitor, docs/WAVE3.md §5): the "Tokyo → Kyoto" quick trip, explained in plain English.
//  - Which train (the pass-covered Hikari with a JR Pass, the Nozomi without), from `QuickTrip`.
//  - How often trains at that time arrive within 10 min of the timetable: the wave 1 odds engine
//    (`ConnectionOdds`) on the Tōkaidō delay distribution from `GET /v1/delay-distribution`
//    (a confirmed live delay wins for trains in the next hour; offline → the fallback, labelled).
//  - "Nap until Kyoto": hands off to the wave 1 nap alarm, pre-filled; the user starts it there.
//  Information only: nothing here moves the morning alarm.
//

import SwiftUI

struct VisitorTripView: View {
    var trip: QuickTrip

    @Environment(AppServices.self) private var services
    @Environment(\.dismiss) private var dismiss
    @State private var visitor = VisitorStore.shared
    @State private var departure = VisitorTripView.defaultDeparture()
    @State private var distribution: DelayDistribution?
    @State private var showNap = false

    @AppStorage("nap.lastLine") private var napLine = ShinkansenLine.tokaido.rawValue
    @AppStorage("nap.lastFrom") private var napFrom = ""
    @AppStorage("nap.lastTo") private var napTo = ""
    @AppStorage("nap.lastMargin") private var napMargin = NapPlanner.defaultMarginMinutes
    @AppStorage("nap.lastAllStations") private var napAllStations = false

    /// Minutes still counted as "on time" in the odds sentence.
    private static let lateTolerance = 10

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    departureCard
                    stepsCard
                    Button {
                        prepareNap()
                    } label: {
                        Label("Nap until \(trip.toName)", systemImage: "moon.zzz.fill")
                    }
                    .buttonStyle(PrimaryButtonStyle(tint: Theme.blue))
                    Text("Start the nap once you're on the train. The nap alarm is separate from your morning alarm.")
                        .font(.system(.footnote, design: .rounded))
                        .foregroundStyle(Theme.secondaryInk)
                        .frame(maxWidth: .infinity)
                        .multilineTextAlignment(.center)
                }
                .padding(20)
            }
            .creamBackground()
            .navigationTitle("\(trip.fromName) → \(trip.toName)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
            .task(id: departure) { await loadDistribution() }
            .sheet(isPresented: $showNap) { NapView() }
        }
    }

    // MARK: Sections

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                LineChip(line: trip.line)
                Spacer()
                OfflineStatePill(state: visitor.offlineState(lastStatusAt: services.statusCache.lastUpdatedAt))
            }
            if let from = StationCatalog.station(id: trip.from), let to = StationCatalog.station(id: trip.to) {
                Text("\(Romaji.label(from)) → \(Romaji.label(to))")
                    .font(.system(.title2, design: .rounded, weight: .heavy))
                    .foregroundStyle(Theme.ink)
                    .accessibilityAddTraits(.isHeader)
            }
            if visitor.settings.pass.hasPass {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Text(trip.passService)
                            .font(.system(.subheadline, design: .rounded, weight: .bold))
                        PassVerdictLabel(verdict: JRPass.check(line: trip.line, service: trip.passService).verdict)
                    }
                    HStack(spacing: 8) {
                        Text(trip.fastService)
                            .font(.system(.subheadline, design: .rounded, weight: .bold))
                        PassVerdictLabel(verdict: JRPass.check(line: trip.line, service: trip.fastService).verdict)
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private var departureCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            DatePicker("Leaving around", selection: $departure, displayedComponents: [.hourAndMinute])
                .font(.system(.headline, design: .rounded))
            if let arrival {
                Text("Arriving around \(arrival, format: .dateTime.hour().minute())")
                    .font(.system(.subheadline, design: .rounded))
                    .foregroundStyle(Theme.secondaryInk)
            }
        }
        .card()
    }

    private var stepsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("How it works")
                .font(.system(.headline, design: .rounded, weight: .bold))
                .foregroundStyle(Theme.ink)
                .accessibilityAddTraits(.isHeader)
            ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(verbatim: "\(index + 1)")
                        .font(.system(.subheadline, design: .rounded, weight: .heavy))
                        .foregroundStyle(.white)
                        .frame(width: 24, height: 24)
                        .background(trip.line.color, in: .circle)
                        .accessibilityHidden(true)
                    // Built in Core from code numbers (`VisitorTripExplainer`), English by design.
                    Text(verbatim: step)
                        .font(.system(.body, design: .rounded))
                        .foregroundStyle(Theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .card()
    }

    // MARK: Facts (numbers from code)

    private var rideMinutes: Int? { trip.suggestedMinutes(pass: visitor.settings.pass) }

    private var arrival: Date? {
        rideMinutes.map { departure.addingTimeInterval(TimeInterval($0 * 60)) }
    }

    /// The line's status when it is fresh (≤ 10 min old, the app's fail-safe rule); nil otherwise.
    private var freshStatus: LineStatus? {
        guard let status = services.statusCache.status(for: trip.line),
              Date().timeIntervalSince(status.fetchedAt) <= 10 * 60 else { return nil }
        return status
    }

    /// The delay distribution used for the odds: a confirmed live delay for trains in the next hour,
    /// otherwise the server's forecast, otherwise the fallback.
    private var effectiveDistribution: DelayDistribution {
        if let status = freshStatus, status.kind == .delayed, let minutes = status.delayMinutes,
           departure.timeIntervalSinceNow < 60 * 60 {
            return .known(line: trip.line, delayMinutes: minutes)
        }
        return distribution ?? .fallback(line: trip.line)
    }

    private var odds: JourneyOdds? {
        guard let arrival, freshStatus?.kind != .suspended else { return nil }
        let leg = OddsLeg(line: trip.line, scheduledDeparture: departure, scheduledArrival: arrival,
                          delay: effectiveDistribution, minTransferMinutes: 0)
        return ConnectionOdds.compute(legs: [leg],
                                      deadline: arrival.addingTimeInterval(TimeInterval(Self.lateTolerance * 60)))
    }

    private var steps: [String] {
        let isOffline = !visitor.isOnline
        let facts = QuickTripFacts(trip: trip, pass: visitor.settings.pass, pOnTime: odds?.pOnTime,
                                   oddsSource: effectiveDistribution.source, lateToleranceMinutes: Self.lateTolerance,
                                   status: isOffline ? nil : freshStatus, isOffline: isOffline,
                                   napMarginMinutes: napMargin)
        return VisitorTripExplainer.steps(facts)
    }

    // MARK: Actions

    private func loadDistribution() async {
        guard visitor.isOnline, !services.settings.demoDelayEnabled else {
            distribution = nil
            return
        }
        let client = DelayAPIClient(baseURL: services.settings.backendURL)
        distribution = try? await client.delayDistribution(line: trip.line, at: departure)
    }

    /// Pre-fills the nap sheet with this trip (fastest-service stop list: the safe count) and opens it.
    private func prepareNap() {
        napLine = trip.line.rawValue
        napFrom = trip.from
        napTo = trip.to
        napAllStations = false
        showNap = true
    }

    /// The next :00 or :30 at least 15 minutes away.
    static func defaultDeparture(now: Date = .now, calendar: Calendar = .current) -> Date {
        let soon = now.addingTimeInterval(15 * 60)
        let minute = calendar.component(.minute, from: soon)
        let add = minute == 0 || minute == 30 ? 0 : (minute < 30 ? 30 - minute : 60 - minute)
        let rounded = soon.addingTimeInterval(TimeInterval(add * 60))
        return calendar.dateInterval(of: .minute, for: rounded)?.start ?? rounded
    }
}
