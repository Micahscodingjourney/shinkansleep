//
//  VisitorStore.swift
//  Shinkansleep — Features/Visitor
//
//  Wave 3 (visitor, docs/WAVE3.md §5): visitor mode state for the app.
//  - Settings (`VisitorSettings` in UserDefaults; the "English first" mirror is read by `AppLanguage`).
//  - Connectivity (NWPathMonitor) for the "Offline, last updated …" state.
//  - The offline pack: `GET /v1/visitor/pack?lines=` plus `GET /v1/last-train` answers for the
//    saved trips, stored as one JSON file in Application Support.
//
//  Only line ids and station slugs go to the server; nothing personal. Nothing here touches an
//  alarm: offline simply means no fresh status, and `WakePlanner` then keeps the normal time.
//

import Foundation
import Network
import Observation

@MainActor
@Observable
final class VisitorStore {
    static let shared = VisitorStore()

    /// Visitor settings; saved on every change.
    var settings: VisitorSettings {
        didSet {
            guard settings != oldValue else { return }
            settings.save(to: defaults)
        }
    }

    /// The saved offline pack, nil until the first download.
    private(set) var pack: OfflinePack?
    /// Network reachability (true until the monitor says otherwise).
    private(set) var isOnline = true
    private(set) var isDownloading = false
    /// Last download problem, in English, nil when fine.
    private(set) var lastError: String?

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let fileURL: URL?
    @ObservationIgnored private var monitor: NWPathMonitor?

    private init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.settings = VisitorSettings.load(from: defaults)
        let directory = try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                     appropriateFor: nil, create: true)
        self.fileURL = directory?.appending(path: "visitor-pack.json")
        if let fileURL, let data = try? Data(contentsOf: fileURL) {
            self.pack = OfflinePack.decodeArchive(data)
        }
        startMonitoring()
    }

    // MARK: State

    /// What the offline pill says, given when the line statuses were last refreshed.
    func offlineState(lastStatusAt: Date?) -> OfflineState {
        OfflineState.make(isOnline: isOnline, pack: pack, lastStatusAt: lastStatusAt)
    }

    /// True when the pack is missing, old, or lacks a line the user now rides.
    func packNeedsDownload(plans: [TrainPlan], now: Date = .now) -> Bool {
        guard let pack else { return true }
        return pack.needsRefresh(now: now) || !pack.covers(VisitorMode.packLines(plans: plans))
    }

    // MARK: Download

    /// Downloads the pack for the default visitor lines and the user's plan lines, then saves
    /// tonight's last train for every saved trip whose stations the server knows. Fails soft: the
    /// old pack stays when anything goes wrong.
    func downloadPack(baseURL: URL, plans: [TrainPlan], session: URLSession = .shared) async {
        guard !isDownloading else { return }
        isDownloading = true
        defer { isDownloading = false }
        let lines = VisitorMode.packLines(plans: plans)
        do {
            guard var components = URLComponents(url: baseURL.appending(path: "v1/visitor/pack"),
                                                 resolvingAgainstBaseURL: false) else { throw URLError(.badURL) }
            components.queryItems = [URLQueryItem(name: "lines", value: lines.map(\.rawValue).joined(separator: ","))]
            guard let url = components.url else { throw URLError(.badURL) }
            var request = URLRequest(url: url, timeoutInterval: 25)
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw URLError(.badServerResponse)
            }
            let serverPack = try OfflinePack.decodePack(data)
            var updated = OfflinePack(pack: serverPack, downloadedAt: .now, lastTrains: pack?.lastTrains ?? [])
            await saveLastTrains(into: &updated, baseURL: baseURL, plans: plans, session: session)
            pack = updated
            lastError = nil
            persist()
        } catch {
            lastError = String(localized: "Couldn't download the offline pack. We'll keep what you have.")
        }
    }

    /// Fetches `/v1/last-train` for each saved trip (both ends known to the catalog), tonight.
    private func saveLastTrains(into pack: inout OfflinePack, baseURL: URL, plans: [TrainPlan],
                                session: URLSession) async {
        let client = LastTrainClient(baseURL: baseURL, session: session)
        var seen = Set<String>()
        for plan in plans.prefix(OfflinePack.maxLastTrains) {
            guard let arrival = plan.arrivalStation,
                  let from = LastTrain.stationSlug(for: plan.departureStation),
                  let to = LastTrain.stationSlug(for: arrival), from != to,
                  seen.insert(OfflinePack.tripKey(from: from, to: to)).inserted else { continue }
            if case .connection(let connection) = await client.fetch(from: from, to: to, at: .now) {
                pack.save(SavedLastTrain(from: from, to: to, connection: connection, fetchedAt: .now))
            }
        }
    }

    /// Deletes the saved pack (Settings).
    func deletePack() {
        pack = nil
        if let fileURL { try? FileManager.default.removeItem(at: fileURL) }
    }

    private func persist() {
        guard let pack, let fileURL, let data = try? pack.encoded() else { return }
        try? data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    // MARK: Connectivity

    private func startMonitoring() {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { path in
            let online = path.status == .satisfied
            Task { @MainActor in VisitorStore.shared.setOnline(online) }
        }
        monitor.start(queue: DispatchQueue(label: "shinkansleep.visitor.path"))
        self.monitor = monitor
    }

    private func setOnline(_ online: Bool) {
        if isOnline != online { isOnline = online }
    }
}
