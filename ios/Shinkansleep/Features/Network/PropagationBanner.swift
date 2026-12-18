//
//  PropagationBanner.swift
//  Shinkansleep — Features/Network
//
//  Wave 3 (graph), docs/WAVE3.md §2 O: "The Yamanote delay will likely reach your Tōkaidō Line
//  train at Shinagawa in about 15 min". A banner on Home (for every line the user rides) and on
//  the line map (for that line) when `GET /v1/propagation` says a delay elsewhere in the network
//  is likely (p ≥ 0.5 in 30 min) to reach a line that is still running normally
//  (`PropagationAdvisor`). Hidden otherwise, offline, or on stale data.
//
//  Safety (docs/AI.md §1): information only. The banner never moves an alarm and offers no
//  action that adds sleep; the alarm keeps following the official status. Only line ids go to
//  the server; plans stay on the device.
//

import Foundation
import Observation
import SwiftUI

// MARK: - Client

/// Fetches `GET /v1/propagation?line=` for the lines on screen; refetches after 2 min while
/// visible. Fails soft: an error or a body outside the contract hides that line's banner.
@MainActor
@Observable
final class PropagationClient {
    static let shared = PropagationClient()
    /// Poll interval while a banner is on screen.
    static let interval: Duration = .seconds(120)

    private(set) var cache = PropagationCache()

    @ObservationIgnored private let session: URLSession
    @ObservationIgnored private var inFlight = Set<ShinkansenLine>()

    init(session: URLSession = .shared) {
        self.session = session
    }

    func refresh(lines: [ShinkansenLine], baseURL: URL, now: Date = Date()) async {
        let wanted = lines.filter { cache.needsFetch($0, now: now) && !inFlight.contains($0) }
        guard !wanted.isEmpty else { return }
        inFlight.formUnion(wanted)
        defer { inFlight.subtract(wanted) }
        let client = DelayAPIClient(baseURL: baseURL, session: session)
        let results = await withTaskGroup(of: (ShinkansenLine, PropagationForecast?).self) { group in
            for line in wanted {
                group.addTask { (line, try? await client.propagation(line: line)) }
            }
            var collected: [(ShinkansenLine, PropagationForecast?)] = []
            for await result in group { collected.append(result) }
            return collected
        }
        let fetchedAt = Date()
        for (line, forecast) in results {
            if let forecast {
                cache.store(forecast, fetchedAt: fetchedAt)
            } else {
                cache.markFailed(line, at: fetchedAt)
            }
        }
    }
}

extension DelayAPIClient {
    /// GET /v1/propagation?line=<id>: P(10+ min delay in 15/30/60 min | network now) and the
    /// delayed lines upstream. Throws on a transport error, a non-2xx answer or a body outside
    /// the contract.
    func propagation(line: ShinkansenLine) async throws -> PropagationForecast {
        guard var components = URLComponents(url: baseURL.appending(path: "v1/propagation"),
                                             resolvingAgainstBaseURL: false) else { throw APIError.invalidResponse }
        components.queryItems = [URLQueryItem(name: "line", value: line.rawValue)]
        guard let url = components.url else { throw APIError.invalidResponse }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        try Self.validate(response)
        guard let forecast = PropagationWire.parse(data, expecting: line) else { throw APIError.invalidResponse }
        return forecast
    }
}

// MARK: - Banner

/// Shows the most likely propagation alert among `lines` (default: every line of every plan).
struct PropagationBanner: View {
    /// The lines to watch; nil = every line the user's plans ride (Home).
    var lines: [ShinkansenLine]? = nil

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var services: AppServices { AppServices.shared }
    private var client: PropagationClient { PropagationClient.shared }

    private var watched: [ShinkansenLine] {
        if let lines { return lines }
        let wanted = Set(services.planStore.plans.flatMap(\.legLines))
        return ShinkansenLine.allCases.filter { wanted.contains($0) }
    }

    var body: some View {
        let watched = watched
        TimelineView(.everyMinute) { context in
            let alert = PropagationAdvisor.alerts(lines: watched, forecasts: client.cache.forecasts,
                                                  statuses: services.statusCache.statuses,
                                                  now: context.date).first
            Group {
                if let alert {
                    PropagationBannerBody(alert: alert)
                        .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(reduceMotion ? nil : .spring(duration: 0.5), value: alert)
        }
        .task(id: TaskKey(lines: watched, active: scenePhase == .active)) {
            guard scenePhase == .active, !watched.isEmpty else { return }
            while !Task.isCancelled {
                await client.refresh(lines: watched, baseURL: services.settings.backendURL)
                try? await Task.sleep(for: PropagationClient.interval)
            }
        }
    }

    private struct TaskKey: Equatable {
        var lines: [ShinkansenLine]
        var active: Bool
    }
}

/// One alert.
struct PropagationBannerBody: View {
    var alert: PropagationAlert

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.shinkansenHapticsEnabled) private var hapticsEnabled

    private var japanese: Bool { AppLanguage.isJapanese }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "point.3.connected.trianglepath.dotted")
                .font(.system(.title2, design: .rounded, weight: .bold))
                .foregroundStyle(Theme.amber)
                .symbolEffect(.pulse, isActive: !reduceMotion)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text("Delay on the way")
                        .font(.system(.caption, design: .rounded, weight: .heavy))
                        .textCase(.uppercase)
                        .foregroundStyle(Theme.amber)
                    Spacer(minLength: 4)
                    LineChip(line: alert.line)
                }
                Text(PropagationText.headline(alert, japanese: japanese))
                    .font(.system(.headline, design: .rounded))
                    .foregroundStyle(Theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Text(PropagationText.footnote(alert))
                    .font(.system(.caption, design: .rounded))
                    .foregroundStyle(Theme.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
        .overlay(alignment: .leading) {
            UnevenRoundedRectangle(topLeadingRadius: Theme.cornerRadius, bottomLeadingRadius: Theme.cornerRadius)
                .fill(Theme.amber)
                .frame(width: 8)
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
        .sensoryFeedback(.warning, trigger: alert.line) { _, _ in hapticsEnabled }
    }
}

/// Words for a propagation alert. Numbers come from the server's fields, formatted here.
enum PropagationText {
    /// "The Yamanote delay will likely reach your Tōkaidō Line train at Shinagawa in about 15 min".
    static func headline(_ alert: PropagationAlert, japanese: Bool) -> String {
        let line = alert.line.localizedName(japanese: japanese)
        let minutes = alert.minutes
        guard let up = alert.upstream else {
            return String(localized: "A delay will likely reach your \(line) train in about \(minutes) min")
        }
        let upstream = up.line.localizedName(japanese: japanese)
        let station = NetworkMap.stationName(up.via, japanese: japanese)
        return String(localized: "The \(upstream) delay will likely reach your \(line) train at \(station) in about \(minutes) min")
    }

    /// "61% likely within 30 min. Not official: your alarm follows the official status."
    static func footnote(_ alert: PropagationAlert) -> String {
        let percent = alert.percent
        switch alert.source {
        case .gnn:
            return String(localized: "\(percent)% likely within 30 min, from our network model. Not official: your alarm follows the official status.")
        case .diffusion:
            return String(localized: "\(percent)% likely within 30 min, from how delays spread through transfers. Not official: your alarm follows the official status.")
        }
    }
}

#if DEBUG
#Preview("Propagation banner") {
    ScrollView {
        PropagationBannerBody(alert: PropagationAlert(
            line: .tokaidoLine, p30: 0.61, minutes: 15,
            upstream: PropagationUpstream(line: .yamanote, delayMinutes: 20, via: "shinagawa"),
            source: .diffusion))
            .padding(20)
    }
    .background(Theme.cream)
}
#endif
