//
//  PositionsClient.swift
//  Shinkansleep — Services
//
//  Wave 2 (networkui), docs/WAVE2.md §3: live train positions (`GET /v1/positions/:line`) for
//  the line map and the Live Activity's "N stations away", and unofficial early-trouble signals
//  (`GET /v1/anomalies/:line`) for the Home card.
//
//  - Fetch on demand, and every 30 s while a map is on screen (`poll(_:)` runs inside the
//    view's `.task`, so it stops when the view goes away).
//  - Fails soft: 404 (`unsupported_line`) marks the line as having no position feed (re-asked
//    after 30 min); any other failure keeps the last snapshot and says so. Nothing throws.
//  - Information only. Nothing here touches alarms: unofficial signals never add sleep.
//  - Only the line id goes to the server.
//

import Foundation
import Observation

@MainActor
@Observable
final class PositionsClient {
    static let shared = PositionsClient()

    /// Refresh cadence while a map is visible (the backend caches 30 s too).
    static let pollInterval: Duration = .seconds(30)
    /// Minimum gap between two anomaly fetches for a line.
    static let anomalyInterval: TimeInterval = 60
    /// How long a 404 is believed before asking again.
    static let unsupportedRetry: TimeInterval = 30 * 60
    /// Request timeout (short: this also runs from background refreshes).
    nonisolated static let timeout: TimeInterval = 6
    /// Timeout while a map is on screen: a sleeping free-plan server takes up to ~50 s to boot,
    /// and a 6 s timeout turned that into "Can't reach the train map".
    nonisolated static let mapTimeout: TimeInterval = 25
    /// Retry gap while a visible map has nothing to show yet because the server didn't answer.
    static let failedRetryInterval: Duration = .seconds(5)

    enum FeedState: String, Equatable, Sendable {
        /// Never asked.
        case idle
        /// First fetch in flight.
        case loading
        /// The last fetch worked.
        case live
        /// The server has no position feed for this line (404).
        case unsupported
        /// The last fetch failed (network, server error or unexpected JSON).
        case failed
    }

    struct LineFeed: Equatable, Sendable {
        var state: FeedState = .idle
        /// The last good snapshot (kept through later failures).
        var snapshot: PositionsSnapshot?
        /// When the last request finished, nil if never.
        var checkedAt: Date?
    }

    /// Position feeds by line. Observed: the map redraws (and the trains slide) on each update.
    private(set) var feeds: [ShinkansenLine: LineFeed] = [:]
    /// The latest anomaly response per line (nil signal = all quiet).
    private(set) var anomalies: [ShinkansenLine: AnomalyResponse] = [:]

    @ObservationIgnored private var inFlight: Set<ShinkansenLine> = []
    @ObservationIgnored private var anomalyCheckedAt: [ShinkansenLine: Date] = [:]
    @ObservationIgnored private var anomalyUnsupportedAt: [ShinkansenLine: Date] = [:]

    /// The backend base URL (Settings → Status server).
    @ObservationIgnored var baseURL: @MainActor () -> URL = { AppServices.shared.settings.backendURL }
    @ObservationIgnored var session: URLSession = .shared

    init() {}

    func feed(for line: ShinkansenLine) -> LineFeed { feeds[line] ?? LineFeed() }

    // MARK: Positions

    /// Fetches `line`'s positions now (skipped while a fetch is running, and for a line the
    /// server said it doesn't cover, until `unsupportedRetry` has passed).
    func refresh(_ line: ShinkansenLine, now: Date = Date(), timeout: TimeInterval = PositionsClient.timeout) async {
        guard !inFlight.contains(line) else { return }
        var feed = feeds[line] ?? LineFeed()
        if feed.state == .unsupported, let checked = feed.checkedAt,
           now.timeIntervalSince(checked) < Self.unsupportedRetry { return }
        inFlight.insert(line)
        defer { inFlight.remove(line) }
        if feed.snapshot == nil, feed.state != .unsupported {
            feed.state = .loading
            feeds[line] = feed
        }

        let result = await Self.fetch(url: baseURL().appending(path: "v1/positions/\(line.rawValue)"), session: session, timeout: timeout)
        feed.checkedAt = Date()
        switch result {
        case .ok(let data):
            if let snapshot = PositionsSnapshot.decode(data) {
                feed.snapshot = snapshot
                feed.state = .live
            } else {
                feed.state = .failed
            }
        case .notFound:
            feed.snapshot = nil
            feed.state = .unsupported
        case .failed:
            feed.state = .failed
        }
        feeds[line] = feed
    }

    /// Refreshes `line` every 30 s until the calling task is cancelled (use from `.task`).
    /// Uses the longer map timeout, and retries sooner while the first answer is still missing.
    func poll(_ line: ShinkansenLine) async {
        while !Task.isCancelled {
            await refresh(line, timeout: Self.mapTimeout)
            let current = self.feed(for: line)
            let waiting = current.state == .failed && current.snapshot == nil
            try? await Task.sleep(for: waiting ? Self.failedRetryInterval : Self.pollInterval)
        }
    }

    /// "Your train is N stations away" for the journey Live Activity: only while walking to the
    /// station or waiting on the platform, only from fresh positions, and only when the plan's
    /// first leg has a direction (boarding station → transfer or destination). nil otherwise.
    func stationsAway(for plan: TrainPlan, phase: JourneyPhase, now: Date = Date()) async -> Int? {
        guard phase == .walkingToStation || phase == .onPlatform else { return nil }
        let leg = NetworkMap.firstLeg(of: plan)
        let current = feed(for: leg.line)
        if current.checkedAt.map({ now.timeIntervalSince($0) > 25 }) ?? true {
            await refresh(leg.line, now: now)
        }
        let latest = feed(for: leg.line)
        guard latest.state == .live, let snapshot = latest.snapshot,
              NetworkMap.isFresh(snapshot.observedAt, now: now) else { return nil }
        let stations = Self.stations(for: leg.line, snapshot: snapshot)
        let loop = NetworkMap.isLoop(leg.line)
        guard let direction = NetworkMap.direction(stations: stations, from: leg.from, to: leg.to, loop: loop) else {
            return nil
        }
        return NetworkMap.stationsAway(stations: stations, trains: snapshot.trains, userStation: leg.from,
                                       direction: direction, loop: loop)
    }

    /// The station list to draw: the server's, or the catalog's when it sent none.
    static func stations(for line: ShinkansenLine, snapshot: PositionsSnapshot?) -> [String] {
        if let stations = snapshot?.stations, !stations.isEmpty { return stations }
        return NetworkMap.catalogStations(for: line)
    }

    // MARK: Anomalies

    /// Fetches anomaly signals for `lines` (at most once a minute per line). Failures keep the
    /// previous answer, which ages out through `AnomalyResponse.showableSignal(now:)`.
    func refreshAnomalies(for lines: [ShinkansenLine], now: Date = Date()) async {
        let due = lines.filter { line in
            if let checked = anomalyCheckedAt[line], now.timeIntervalSince(checked) < Self.anomalyInterval { return false }
            if let missing = anomalyUnsupportedAt[line], now.timeIntervalSince(missing) < Self.unsupportedRetry { return false }
            return true
        }
        guard !due.isEmpty else { return }
        for line in due { anomalyCheckedAt[line] = now }
        let base = baseURL()
        let session = session
        let results = await withTaskGroup(of: (ShinkansenLine, FetchResult).self) { group in
            for line in due.prefix(8) {
                group.addTask {
                    (line, await Self.fetch(url: base.appending(path: "v1/anomalies/\(line.rawValue)"), session: session))
                }
            }
            var collected: [(ShinkansenLine, FetchResult)] = []
            for await item in group { collected.append(item) }
            return collected
        }
        for (line, result) in results {
            switch result {
            case .ok(let data):
                anomalies[line] = AnomalyResponse.decode(data)
            case .notFound:
                anomalyUnsupportedAt[line] = now
                anomalies[line] = nil
            case .failed:
                break
            }
        }
    }

    /// Signals worth a Home card at `now`, in `lines` order.
    func activeSignals(for lines: [ShinkansenLine], now: Date = Date()) -> [ActiveAnomaly] {
        lines.compactMap { line in
            anomalies[line]?.showableSignal(now: now).map { ActiveAnomaly(line: line, signal: $0) }
        }
    }

    #if DEBUG
    /// Previews: show `snapshot` without a server.
    func preview(_ snapshot: PositionsSnapshot?, state: FeedState = .live, for line: ShinkansenLine,
                 anomaly: AnomalyResponse? = nil) {
        feeds[line] = LineFeed(state: state, snapshot: snapshot, checkedAt: Date())
        anomalies[line] = anomaly
        anomalyCheckedAt[line] = Date.distantFuture
    }
    #endif

    // MARK: Plumbing

    enum FetchResult: Sendable {
        case ok(Data)
        case notFound
        case failed
    }

    nonisolated static func fetch(url: URL, session: URLSession, timeout: TimeInterval = PositionsClient.timeout) async -> FetchResult {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { return .failed }
            switch http.statusCode {
            case 200..<300: return .ok(data)
            case 404: return .notFound
            default: return .failed
            }
        } catch {
            return .failed
        }
    }
}

/// An unofficial signal for one line, ready for a Home card.
struct ActiveAnomaly: Identifiable, Sendable, Equatable {
    var line: ShinkansenLine
    var signal: AnomalySignal
    var id: String { line.rawValue }
}
