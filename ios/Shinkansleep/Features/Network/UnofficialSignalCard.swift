//
//  UnofficialSignalCard.swift
//  Shinkansleep — Features/Network
//
//  Wave 2 (networkui), docs/WAVE2.md §3 J: a Home card when `GET /v1/anomalies/:line` has an
//  early-trouble signal for a line the user rides: "Unofficial: trains haven't moved for 6 min
//  near Kamata", clearly labelled "Not an official announcement", with the server's evidence
//  lines and a way into the live map. Hidden when there is no fresh, confident signal.
//
//  Safety (docs/AI.md §1): information only. The card never moves an alarm and offers no
//  action that adds sleep; the alarm keeps following the official status.
//

import SwiftUI

struct UnofficialSignalCard: View {
    @Environment(AppServices.self) private var services
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var client: PositionsClient { PositionsClient.shared }

    /// Every line of every plan (all legs), in the app's line order.
    private var watchedLines: [ShinkansenLine] {
        let wanted = Set(services.planStore.plans.flatMap(\.legLines))
        return ShinkansenLine.allCases.filter { wanted.contains($0) }
    }

    var body: some View {
        let lines = watchedLines
        TimelineView(.everyMinute) { context in
            let active = client.activeSignals(for: lines, now: context.date)
            VStack(spacing: 12) {
                ForEach(active) { item in
                    let leg = firstLeg(on: item.line)
                    UnofficialSignalCardBody(line: item.line, signal: item.signal,
                                             userStation: leg?.from, towards: leg?.to)
                        .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(reduceMotion ? nil : .spring(duration: 0.5), value: active)
        }
        // Checks once a minute while Home is on screen and the app is active.
        .task(id: TaskKey(lines: lines, active: scenePhase == .active)) {
            guard scenePhase == .active, !lines.isEmpty else { return }
            while !Task.isCancelled {
                await client.refreshAnomalies(for: lines)
                try? await Task.sleep(for: .seconds(PositionsClient.anomalyInterval))
            }
        }
    }

    /// The first leg of the first plan riding `line`, to centre the map on the user's station.
    private func firstLeg(on line: ShinkansenLine) -> (from: String, to: String?)? {
        guard let plan = services.planStore.plans.first(where: { $0.line == line }) else { return nil }
        let leg = NetworkMap.firstLeg(of: plan)
        return (leg.from, leg.to)
    }

    private struct TaskKey: Equatable {
        var lines: [ShinkansenLine]
        var active: Bool
    }
}

/// One signal.
struct UnofficialSignalCardBody: View {
    var line: ShinkansenLine
    var signal: AnomalySignal
    var userStation: String? = nil
    var towards: String? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    // Not `private`: keeps the memberwise init internal.
    @State var showsMap = false

    private var japanese: Bool { AppLanguage.isJapanese }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Label("Unofficial", systemImage: "antenna.radiowaves.left.and.right")
                        .font(.system(.caption, design: .rounded, weight: .heavy))
                        .textCase(.uppercase)
                        .foregroundStyle(Theme.amber)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Theme.amber.opacity(0.15), in: .capsule)
                        .symbolEffect(.variableColor.iterative, isActive: !reduceMotion)
                    Spacer(minLength: 4)
                    LineChip(line: line)
                }
                Text(UnofficialSignalText.headline(signal, japanese: japanese))
                    .font(.system(.headline, design: .rounded))
                    .foregroundStyle(Theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Label("Not an official announcement", systemImage: "exclamationmark.bubble.fill")
                    .font(.system(.subheadline, design: .rounded, weight: .bold))
                    .foregroundStyle(Theme.amber)
                if !signal.evidence.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(signal.evidence, id: \.self) { item in
                            Label(item, systemImage: "smallcircle.filled.circle")
                                .font(.system(.footnote, design: .rounded))
                                .foregroundStyle(Theme.secondaryInk)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                Text("Spotted by our detector from live train positions (\(UnofficialSignalText.percent(signal.p)) confident). Your alarm follows the official status only.")
                    .font(.system(.caption, design: .rounded))
                    .foregroundStyle(Theme.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)

            Button {
                showsMap = true
            } label: {
                Label("See the live map", systemImage: "point.topleft.down.to.point.bottomright.curvepath.fill")
                    .font(.system(.subheadline, design: .rounded, weight: .bold))
            }
            .buttonStyle(.bordered)
            .tint(line.color)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
        .overlay(alignment: .leading) {
            // Amber hazard stripe instead of the line colour: this is not official.
            UnevenRoundedRectangle(topLeadingRadius: Theme.cornerRadius, bottomLeadingRadius: Theme.cornerRadius)
                .fill(Theme.amber)
                .frame(width: 8)
                .accessibilityHidden(true)
        }
        .sheet(isPresented: $showsMap) {
            LineMapView(line: line, userStation: userStation, towards: towards)
        }
    }
}

/// Words for an unofficial signal. Numbers come from the server's fields, formatted here.
enum UnofficialSignalText {
    /// "Unofficial: trains haven't moved for 6 min near Kamata".
    static func headline(_ signal: AnomalySignal, japanese: Bool) -> String {
        let place = placePhrase(signal.segment, japanese: japanese)
        let minutes = signal.minutes
        switch signal.kind {
        case .stalled:
            return String(localized: "Unofficial: trains haven't moved for \(minutes) min \(place)")
        case .gap:
            return String(localized: "Unofficial: no train has passed for \(minutes) min \(place)")
        case .other:
            return String(localized: "Unofficial: something looks unusual \(place)")
        }
    }

    /// "near Kamata" or "between Kamata and Kawasaki".
    static func placePhrase(_ segment: AnomalySignal.Segment, japanese: Bool) -> String {
        let from = NetworkMap.stationName(segment.from, japanese: japanese)
        if let to = segment.to, NetworkMap.foldKey(to) != NetworkMap.foldKey(segment.from) {
            return String(localized: "between \(from) and \(NetworkMap.stationName(to, japanese: japanese))")
        }
        return String(localized: "near \(from)")
    }

    /// "82%".
    static func percent(_ p: Double) -> String {
        let clamped = p.isFinite ? min(1, max(0, p)) : 0
        return clamped.formatted(.percent.precision(.fractionLength(0)))
    }
}

#if DEBUG
#Preview("Unofficial signal") {
    ScrollView {
        UnofficialSignalCardBody(line: .keihinTohoku, signal: NetworkPreviewData.stalled().signal!)
            .padding(20)
    }
    .background(Theme.cream)
}
#endif
