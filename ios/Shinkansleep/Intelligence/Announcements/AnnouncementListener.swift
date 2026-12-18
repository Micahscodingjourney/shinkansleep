//
//  AnnouncementListener.swift
//  Shinkansleep — Intelligence/Announcements
//
//  Wave 3 (listen), docs/WAVE3.md §4: the opt-in announcement listener.
//
//  - Runs only while the user turns it on: "platform mode" from Home (stops by itself after
//    30 minutes) or during a train nap (stops when the nap ends or its alarm has rung).
//  - Speech → text on device (`AnnouncementSpeechSession`, iOS 26 SpeechAnalyzer, ja-JP); text →
//    typed events (`AnnouncementSpotter`, pure Core); each event is checked against our feed
//    (`AnnouncementFeed`: a delay for a line we show as normal is "unconfirmed").
//  - Never stores audio. Transcripts and events live in memory only and are gone when the app
//    quits.
//  - During a nap, "次は<your stop>" / "まもなく<your stop>" can pull the nap alarm in through
//    `AnnouncementNapBridge` (earlier only). Nothing here touches the morning alarm.
//

import AVFoundation
import Foundation
import Observation

/// One event as the user sees it.
struct HeardAnnouncement: Identifiable, Equatable, Sendable {
    let id: UUID
    var event: AnnouncementEvent
    var heardAt: Date
    /// The line the user was on when it was heard (for the feed note).
    var contextLine: ShinkansenLine?
    /// True when this event pulled the nap alarm in.
    var movedNapAlarm = false
}

@MainActor
@Observable
final class AnnouncementListener {
    static let shared = AnnouncementListener()

    enum Mode: Equatable, Sendable {
        /// Waiting on a platform (optionally for a line).
        case platform(line: ShinkansenLine?)
        /// During the nap `napID`.
        case nap(napID: UUID, line: ShinkansenLine)

        var line: ShinkansenLine? {
            switch self {
            case .platform(let line): line
            case .nap(_, let line): line
            }
        }

        var isNap: Bool {
            if case .nap = self { return true }
            return false
        }
    }

    enum Phase: Equatable, Sendable {
        case off
        case preparing
        case downloading
        case listening
        /// Not possible on this iPhone (or the Japanese model is missing). Fail soft.
        case unavailable(String)
        case failed(String)
    }

    /// Platform mode stops by itself after this long.
    static let platformTimeout: TimeInterval = 30 * 60
    /// Events kept on screen.
    static let maxEvents = 8

    private(set) var phase: Phase = .off
    private(set) var mode: Mode?
    private(set) var heard: [HeardAnnouncement] = []
    /// The words being heard right now (memory only).
    private(set) var liveText = ""
    private(set) var startedAt: Date?

    var isRunning: Bool {
        switch phase {
        case .preparing, .downloading, .listening: true
        default: false
        }
    }

    var isListening: Bool { phase == .listening }

    /// Text for a failure or unavailability, nil otherwise.
    var problem: String? {
        switch phase {
        case .unavailable(let message), .failed(let message): message
        default: nil
        }
    }

    @ObservationIgnored private var session: AnyObject?
    @ObservationIgnored private var deduper = AnnouncementDeduper()
    @ObservationIgnored private var watchdog: Task<Void, Never>?
    @ObservationIgnored private var interruptionObserver: NSObjectProtocol?
    @ObservationIgnored private var generation = 0

    private init() {}

    // MARK: Start and stop

    func start(_ mode: Mode) async {
        if isRunning { await stop() }
        generation += 1
        let run = generation
        self.mode = mode
        heard = []
        liveText = ""
        deduper = AnnouncementDeduper()
        phase = .preparing

        guard #available(iOS 26.0, *) else {
            phase = .unavailable(String(localized: "Listening for announcements needs iOS 26."))
            return
        }
        guard await AnnouncementSpeechSession.requestMicrophone() else {
            phase = .failed(AnnouncementSpeechSession.Failure.microphoneDenied.message)
            return
        }
        await AnnouncementSpeechSession.requestSpeechAuthorizationIfNeeded()
        guard run == generation else { return }

        let speech = AnnouncementSpeechSession()
        session = speech
        do {
            try await speech.prepare { [weak self] in
                guard let self, run == self.generation else { return }
                self.phase = .downloading
            }
            guard run == generation else {
                await speech.stop()
                return
            }
            try await speech.start(onText: { [weak self] text, isFinal in
                guard let self, run == self.generation else { return }
                self.handle(text, isFinal: isFinal)
            }, onEnd: { [weak self] in
                guard let self, run == self.generation, self.isRunning else { return }
                Task { await self.stop() }
            })
            guard run == generation else {
                await speech.stop()
                return
            }
            phase = .listening
            startedAt = Date()
            startWatchdog(run: run)
            observeInterruptions()
        } catch {
            await speech.stop()
            guard run == generation else { return }
            session = nil
            let failure = error as? AnnouncementSpeechSession.Failure ?? .audio
            phase = failure.isUnavailable ? .unavailable(failure.message) : .failed(failure.message)
        }
    }

    /// Stops listening. Heard events stay on screen until `clear()`.
    func stop() async {
        generation += 1
        watchdog?.cancel()
        watchdog = nil
        if let interruptionObserver {
            NotificationCenter.default.removeObserver(interruptionObserver)
            self.interruptionObserver = nil
        }
        if #available(iOS 26.0, *), let speech = session as? AnnouncementSpeechSession {
            await speech.stop()
        }
        session = nil
        liveText = ""
        startedAt = nil
        if isRunning { phase = .off }
    }

    /// Forgets heard events and any failure message.
    func clear() {
        heard = []
        if !isRunning {
            phase = .off
            mode = nil
        }
    }

    // MARK: Results

    private func handle(_ text: String, isFinal: Bool) {
        liveText = String(text.suffix(120))
        guard isFinal else { return }
        process(text, now: Date())
    }

    /// Spots events in a final transcript, checks them against the feed and acts (earlier-only)
    /// on a running nap. Internal for previews.
    func process(_ text: String, now: Date) {
        let contextLine = mode?.line
        let statuses = AppServices.shared.statusCache.statuses
        for var event in AnnouncementSpotter.spot(text, context: .init(line: contextLine)) {
            guard deduper.admit(event, at: now) else { continue }
            event.feedCheck = AnnouncementFeed.check(event, statuses: statuses, contextLine: contextLine, now: now)
            var item = HeardAnnouncement(id: UUID(), event: event, heardAt: now, contextLine: contextLine)
            if case .nap(let napID, _) = mode, let trip = NapAlarmService.shared.trip, trip.id == napID,
               let cap = AnnouncementNapRule.wakeCap(for: event, trip: trip, now: now) {
                let before = AnnouncementNapBridge.wakeAt(napID: napID)
                AnnouncementNapBridge.offer(cap, napID: napID)
                let alarm = NapAlarmService.shared.alarmAt ?? .distantFuture
                item.movedNapAlarm = AnnouncementNapBridge.wakeAt(napID: napID) != before && cap < alarm
            }
            heard.insert(item, at: 0)
            if heard.count > Self.maxEvents { heard.removeLast(heard.count - Self.maxEvents) }
            feedback(for: event)
        }
    }

    private func feedback(for event: AnnouncementEvent) {
        switch event.kind {
        case .platformChange, .suspended, .delay, .substituteTransport:
            Haptics.warning()
        case .arriving, .nextStop, .stops, .transfer:
            Haptics.tap()
        }
    }

    // MARK: Lifetime

    private func startWatchdog(run: Int) {
        watchdog?.cancel()
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                guard let self, run == self.generation, self.isRunning else { return }
                if self.shouldStop(now: Date()) {
                    await self.stop()
                    return
                }
            }
        }
    }

    private func shouldStop(now: Date) -> Bool {
        switch mode {
        case .platform:
            guard let startedAt else { return false }
            return now.timeIntervalSince(startedAt) >= Self.platformTimeout
        case .nap(let napID, _):
            let naps = NapAlarmService.shared
            return naps.trip?.id != napID || naps.alarmFinished
        case nil:
            return true
        }
    }

    /// A phone call or Siri takes the microphone: stop (the user can start again).
    private func observeInterruptions() {
        if let interruptionObserver { NotificationCenter.default.removeObserver(interruptionObserver) }
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { [weak self] note in
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            guard raw == AVAudioSession.InterruptionType.began.rawValue else { return }
            MainActor.assumeIsolated {
                guard let self else { return }
                Task { await self.stop() }
            }
        }
    }
}
