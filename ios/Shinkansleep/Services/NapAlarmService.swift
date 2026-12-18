//
//  NapAlarmService.swift
//  Shinkansleep — Services
//
//  "Nap until Kyōto" (docs/WAVE1.md §6): a one-off AlarmKit alarm a chosen number of minutes
//  before the user's stop, moved as the ETA moves.
//
//  - Sensors: CMMotionManager device motion at 25 Hz (user acceleration + gravity), turned into
//    one `MotionFeatures` epoch every 5 s; GNSS speed from `CLLocationUpdate.liveUpdates` only
//    when location access was already granted (never asked for here). In tunnels the filter runs
//    on motion alone.
//  - Model: `ArrivalHMM` (position, stops passed) → `NapPlanner` (ETA, alarm time, clamps) with
//    the `NapConformalPad` learnt from past naps (kept on this iPhone only).
//  - Alarm: its own AlarmKit alarm id. It is scheduled the moment the nap starts (the fail-safe,
//    from the timetable) and re-scheduled as the plan moves: the new alarm is accepted before the
//    old one is cancelled. It never goes through `AlarmService`, so the morning alarm
//    (`WakePlanner.decide` → `AlarmService`) is never touched.
//  - Staying current: while the app runs, a 5 s loop; the "Nap" Live Activity shows the ETA on
//    the Lock Screen and keeps the nap in view. iOS may suspend the app; the AlarmKit alarm then
//    rings at the last computed time (which never exceeds schedule + confirmed delay), and the
//    filter catches up from the schedule when the app runs again.
//  - Watch: a cue (`NapWatchCue`) so the watch taps a minute before the phone rings.
//  - Calibration: when the filter detects the destination stop, the ETA that was in force before
//    the alarm is scored against it and fed to the conformal pad.
//

import ActivityKit
import CoreLocation
import CoreMotion
import Foundation
import Observation
import WatchConnectivity

@MainActor
@Observable
final class NapAlarmService {
    static let shared = NapAlarmService()

    private enum Key {
        static let trip = "nap.activeTrip.v1"
        static let filter = "nap.filter.v1"
        static let alarm = "nap.scheduledAlarm.v1"
        static let pad = "nap.conformalPad.v1"
    }

    /// What is scheduled with AlarmKit for the nap.
    private struct ScheduledNapAlarm: Codable, Equatable {
        var alarmID: UUID
        var fireDate: Date
    }

    /// Seconds per filter epoch.
    nonisolated static let epoch: TimeInterval = 5
    /// How often the line status is re-fetched during a nap.
    private static let statusInterval: TimeInterval = 120
    /// Longest gap the filter predicts across without observations.
    private static let maximumGap: TimeInterval = 4 * 60 * 60

    // MARK: Observable state

    private(set) var trip: NapTrip?
    private(set) var plan: NapPlan?
    private(set) var estimate: ArrivalHMM.Estimate?
    /// When the AlarmKit alarm rings (nil when none is scheduled).
    private(set) var alarmAt: Date?
    /// The nap alarm has rung and was stopped.
    private(set) var alarmFinished = false
    private(set) var lastError: String?
    private(set) var motionAvailable = false
    private(set) var usingLocation = false
    private(set) var pad: NapConformalPad

    var isActive: Bool { trip != nil }

    // MARK: Internals

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let simulated: Bool
    @ObservationIgnored private let sampler = NapMotionSampler()
    @ObservationIgnored private var filter: ArrivalHMM?
    @ObservationIgnored private var scheduled: ScheduledNapAlarm?
    @ObservationIgnored private var loopTask: Task<Void, Never>?
    @ObservationIgnored private var locationTask: Task<Void, Never>?
    @ObservationIgnored private var statusTask: Task<Void, Never>?
    @ObservationIgnored private var lastStepAt: Date?
    @ObservationIgnored private var previousHorizontalMean: Vector3?
    @ObservationIgnored private var latestSpeed: (value: Double, at: Date)?
    @ObservationIgnored private var previousSpeed: Double?
    @ObservationIgnored private var lastStatusFetch: Date?
    @ObservationIgnored private var lastActivityUpdate: Date?
    @ObservationIgnored private var lastPersist: Date?
    @ObservationIgnored private var lastCue: NapWatchCue?
    @ObservationIgnored private var cueDelivered = false
    /// Early-side ETA in force before the alarm rang (scored against the detected arrival).
    @ObservationIgnored private var predictionBeforeAlarm: Date?
    @ObservationIgnored private var arrivalRecorded = false
    @ObservationIgnored private var isScheduling = false

    private init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        simulated = ScreenshotMode.isActive
        pad = Self.load(NapConformalPad.self, defaults, Key.pad) ?? NapConformalPad()
    }

    // MARK: Start and stop

    /// Starts a nap. Schedules the alarm right away from the timetable, then follows the train.
    /// Returns false (with `lastError`) when alarms are not allowed.
    @discardableResult
    func start(route: NapRoute, marginMinutes: Int, startedMoving: Bool, minutesSinceDeparture: Double = 0,
               now: Date = Date()) async -> Bool {
        if isActive { await end() }
        lastError = nil
        let alarms = AppServices.shared.alarms
        if !simulated, !alarms.isAuthorized {
            await alarms.requestAuthorization()
            guard alarms.isAuthorized else {
                lastError = String(localized: "Allow Shinkansleep to set alarms in Settings to take a nap.")
                return false
            }
        }
        let status = AppServices.shared.statusCache.status(for: route.line)
        let trip = NapTrip(route: route, marginMinutes: marginMinutes, startedAt: now, startedMoving: startedMoving,
                           minutesSinceDeparture: minutesSinceDeparture,
                           delayAtStartMinutes: NapPlanner.currentDelay(line: route.line, status: status, now: now))
        self.trip = trip
        filter = trip.makeFilter()
        alarmFinished = false
        arrivalRecorded = false
        predictionBeforeAlarm = nil
        lastStepAt = now
        previousHorizontalMean = nil
        previousSpeed = nil
        lastCue = nil
        persist(force: true)

        // Fail-safe first: an alarm from the timetable before any sensor data.
        replan(now: now)
        await syncAlarm(now: now)
        guard scheduled != nil || simulated else {
            let message = lastError
            await end()
            lastError = message ?? String(localized: "Couldn't set the nap alarm.")
            return false
        }
        startSensors()
        await startActivity(now: now)
        startLoop()
        return true
    }

    /// Ends the nap: cancels its alarm, the Live Activity and the watch tap.
    func end() async {
        loopTask?.cancel()
        loopTask = nil
        locationTask?.cancel()
        locationTask = nil
        statusTask?.cancel()
        statusTask = nil
        sampler.stop()
        if let scheduled, !simulated {
            try? AlarmKitBridge.cancel(id: scheduled.alarmID)
        }
        if let trip {
            sendCue(NapWatchCue(napID: trip.id, tapAt: nil, destinationName: trip.route.destinationName,
                                sentAt: Date()))
        }
        await NapActivityBridge.endAll()
        scheduled = nil
        alarmAt = nil
        trip = nil
        plan = nil
        estimate = nil
        filter = nil
        alarmFinished = false
        usingLocation = false
        latestSpeed = nil
        defaults.removeObject(forKey: Key.trip)
        defaults.removeObject(forKey: Key.filter)
        defaults.removeObject(forKey: Key.alarm)
    }

    /// Changes the margin of the running nap (re-plans on the next step).
    func setMargin(_ minutes: Int) {
        guard var trip else { return }
        trip.marginMinutes = NapPlanner.clampMargin(minutes)
        self.trip = trip
        persist(force: true)
        Task { await self.tick(now: Date()) }
    }

    /// After a relaunch: picks up a nap that was running.
    func resumeIfNeeded(now: Date = Date()) {
        guard trip == nil, let saved = Self.load(NapTrip.self, defaults, Key.trip) else { return }
        scheduled = Self.load(ScheduledNapAlarm.self, defaults, Key.alarm)
        // A nap long past its arrival is over.
        if now.timeIntervalSince(saved.scheduledArrival) > 3 * 60 * 60 {
            trip = saved
            Task { await self.end() }
            return
        }
        trip = saved
        alarmAt = scheduled?.fireDate
        if let data = defaults.data(forKey: Key.filter), let restored = ArrivalHMM.decode(data) {
            filter = restored
            lastStepAt = saved.startedAt.addingTimeInterval(restored.elapsedSeconds)
        } else {
            filter = saved.makeFilter()
            lastStepAt = saved.startedAt
        }
        if let scheduled, !simulated, let ids = AlarmKitBridge.currentAlarmIDs(), !ids.contains(scheduled.alarmID),
           now >= scheduled.fireDate {
            alarmFinished = true
        }
        startSensors()
        Task { await self.startActivity(now: now) }
        startLoop()
    }

    // MARK: Loop

    private func startLoop() {
        loopTask?.cancel()
        loopTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.tick(now: Date())
                try? await Task.sleep(for: .seconds(NapAlarmService.epoch))
            }
        }
    }

    private func tick(now: Date) async {
        guard trip != nil, filter != nil else { return }
        observe(now: now)
        replan(now: now)
        checkAlarmFinished(now: now)
        recordArrivalIfDetected(now: now)
        await syncAlarm(now: now)
        await updateActivity(now: now, force: false)
        refreshStatusIfDue(now: now)
        persist(force: false)
        autoEndIfDone(now: now)
    }

    /// Steps the filter up to `now`: missing epochs (the app was suspended) are predicted from the
    /// schedule, the last one gets this window's sensor features.
    private func observe(now: Date) {
        guard var filter else { return }
        let last = lastStepAt ?? now
        let gap = min(max(now.timeIntervalSince(last), 0), Self.maximumGap)
        let epochs = Int((gap / Self.epoch).rounded(.down))
        guard epochs >= 1 else { return }
        if epochs > 1 {
            filter.advance(by: Double(epochs - 1) * Self.epoch, epoch: Self.epoch)
            previousHorizontalMean = nil
            previousSpeed = nil
        }
        let samples = sampler.drain()
        var speed: Double?
        if let latest = latestSpeed, now.timeIntervalSince(latest.at) <= 10 { speed = latest.value }
        let output = MotionFeatureExtractor.features(userAcceleration: samples.user, gravity: samples.gravity,
                                                     duration: Self.epoch,
                                                     previousHorizontalMean: previousHorizontalMean,
                                                     speed: speed, previousSpeed: previousSpeed)
        filter.step(output?.features, dt: Self.epoch)
        previousHorizontalMean = output?.horizontalMean
        previousSpeed = speed
        self.filter = filter
        lastStepAt = last.addingTimeInterval(Double(epochs) * Self.epoch)
    }

    private func replan(now: Date) {
        guard let trip, let filter else { return }
        let estimate = filter.estimate()
        let status = AppServices.shared.statusCache.status(for: trip.route.line)
        var plan = NapPlanner.plan(trip: trip, estimate: estimate, status: status, padMinutes: pad.padMinutes,
                                   now: now)
        // Wave 3 (listen): a heard "次は/まもなく<your stop>" can only pull the nap alarm earlier.
        plan = AnnouncementNapBridge.applied(to: plan, napID: trip.id, now: now)
        self.estimate = estimate
        self.plan = plan
        if !alarmFinished, let fire = scheduled?.fireDate, now < fire {
            predictionBeforeAlarm = plan.earlyETA
        }
    }

    // MARK: Alarm

    private func syncAlarm(now: Date) async {
        guard let trip, let plan, !alarmFinished, !isScheduling else { return }
        guard NapPlanner.shouldReschedule(current: scheduled?.fireDate, proposed: plan.alarmAt, now: now) else {
            if !cueDelivered, let lastCue { cueDelivered = sendCue(lastCue) }
            return
        }
        isScheduling = true
        defer { isScheduling = false }
        let previous = scheduled
        let id = UUID()
        let fire = plan.alarmAt
        let station = trip.route.destinationName
        let title = String(localized: "Wake up! \(station) in \(trip.marginMinutes) min")
        let metadata = ShinkansleepAlarmMetadata(planID: trip.id, line: trip.route.line.rawValue,
                                                 extraSleepMinutes: 0, snoozeMinutes: nil)
        do {
            if !simulated {
                try await AlarmKitBridge.schedule(id: id, at: fire, title: title, metadata: metadata,
                                                  soundFile: AlarmSound.current(defaults).fileName)
            }
        } catch {
            // Keep the previous alarm (if any): it is still a valid, earlier-or-equal fail-safe.
            lastError = String(localized: "Couldn't set the nap alarm.")
            return
        }
        // The nap may have been ended while AlarmKit was scheduling.
        guard self.trip?.id == trip.id else {
            if !simulated { try? AlarmKitBridge.cancel(id: id) }
            return
        }
        scheduled = ScheduledNapAlarm(alarmID: id, fireDate: fire)
        alarmAt = fire
        lastError = nil
        if let previous, !simulated { try? AlarmKitBridge.cancel(id: previous.alarmID) }
        persist(force: true)
        let cue = NapWatchCue(napID: trip.id, tapAt: plan.watchTapAt, destinationName: station, sentAt: now)
        lastCue = cue
        cueDelivered = sendCue(cue)
        await updateActivity(now: now, force: true)
    }

    /// The alarm left AlarmKit after its time: it rang and was stopped.
    private func checkAlarmFinished(now: Date) {
        guard !alarmFinished, let scheduled, now >= scheduled.fireDate else { return }
        if simulated {
            alarmFinished = true
            return
        }
        guard let ids = AlarmKitBridge.currentAlarmIDs(), !ids.contains(scheduled.alarmID) else { return }
        alarmFinished = true
    }

    private func recordArrivalIfDetected(now: Date) {
        guard !arrivalRecorded, let estimate, estimate.arrivedProbability >= 0.5 else { return }
        arrivalRecorded = true
        guard let predicted = predictionBeforeAlarm else { return }
        // Detection trails the stop by about the braking-to-still time; take it back a little.
        pad.record(predictedArrival: predicted, actualArrival: now.addingTimeInterval(-30))
        save(pad, Key.pad)
    }

    private func autoEndIfDone(now: Date) {
        guard alarmFinished, let fire = scheduled?.fireDate ?? alarmAt else { return }
        if arrivalRecorded || now.timeIntervalSince(fire) > 20 * 60 {
            Task { await self.end() }
        }
    }

    // MARK: Sensors

    private func startSensors() {
        motionAvailable = sampler.isAvailable
        sampler.start()
        startLocationIfAllowed()
    }

    private func startLocationIfAllowed() {
        locationTask?.cancel()
        let status = CLLocationManager().authorizationStatus
        guard status == .authorizedWhenInUse || status == .authorizedAlways else {
            usingLocation = false
            return
        }
        usingLocation = true
        let handler: @MainActor @Sendable (Double?) -> Void = { [weak self] speed in
            guard let self, let speed else { return }
            self.latestSpeed = (speed, Date())
        }
        locationTask = Task {
            await NapLocationBridge.observeSpeed(handler)
        }
    }

    // MARK: Status

    private func refreshStatusIfDue(now: Date) {
        guard let trip, statusTask == nil, !simulated else { return }
        if let last = lastStatusFetch, now.timeIntervalSince(last) < Self.statusInterval { return }
        lastStatusFetch = now
        let line = trip.route.line
        let client = DelayAPIClient(baseURL: AppServices.shared.settings.backendURL)
        statusTask = Task { [weak self] in
            // Only the line id leaves the phone.
            let status = try? await client.fetchStatus(for: line)
            guard let self else { return }
            if let status { AppServices.shared.statusCache.store([status]) }
            self.statusTask = nil
        }
    }

    // MARK: Live Activity

    private func activityState(now: Date) -> NapActivityAttributes.ContentState? {
        guard let plan else { return nil }
        return NapActivityAttributes.ContentState(
            eta: plan.eta,
            alarmAt: alarmAt ?? plan.alarmAt,
            stopsLeft: plan.stopsLeft,
            progress: plan.progress,
            nextStopName: NapRoute.name(of: plan.nextStopID),
            delayMinutes: plan.confirmedDelayMinutes,
            isHolding: (estimate?.probability(of: .holding) ?? 0) > 0.5,
            updatedAt: now)
    }

    private func startActivity(now: Date) async {
        guard let trip, let state = activityState(now: now), !simulated else { return }
        let attributes = NapActivityAttributes(napID: trip.id, line: trip.route.line,
                                               originName: trip.route.originName,
                                               destinationName: trip.route.destinationName,
                                               marginMinutes: trip.marginMinutes)
        await NapActivityBridge.start(attributes: attributes, state: state,
                                      staleDate: now.addingTimeInterval(10 * 60))
        lastActivityUpdate = now
    }

    private func updateActivity(now: Date, force: Bool) async {
        guard let trip, !simulated, let state = activityState(now: now) else { return }
        if !force, let last = lastActivityUpdate, now.timeIntervalSince(last) < 30 { return }
        lastActivityUpdate = now
        await NapActivityBridge.update(napID: trip.id, state: state, staleDate: now.addingTimeInterval(10 * 60))
    }

    // MARK: Watch

    /// Queues the cue for the watch. Returns false when the watch is not reachable for transfers
    /// yet (the cue is re-sent on a later step).
    @discardableResult
    private func sendCue(_ cue: NapWatchCue) -> Bool {
        guard !simulated, WCSession.isSupported() else { return true }
        WatchSyncService.shared.activate()
        let session = WCSession.default
        guard session.activationState == .activated else { return false }
        guard session.isPaired, session.isWatchAppInstalled, let data = cue.encoded() else { return true }
        session.transferUserInfo([NapWatchCue.payloadKey: data])
        return true
    }

    // MARK: Persistence

    private func persist(force: Bool) {
        guard let trip else { return }
        let now = Date()
        if !force, let last = lastPersist, now.timeIntervalSince(last) < 60 { return }
        lastPersist = now
        save(trip, Key.trip)
        if let scheduled { save(scheduled, Key.alarm) }
        if let filter, let data = ArrivalHMM.encode(filter) { defaults.set(data, forKey: Key.filter) }
    }

    private func save<T: Encodable>(_ value: T, _ key: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        defaults.set(data, forKey: key)
    }

    private static func load<T: Decodable>(_ type: T.Type, _ defaults: UserDefaults, _ key: String) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}

// MARK: - Motion sampler

/// Device motion on a background queue into a lock-protected buffer, drained every epoch.
final class NapMotionSampler: @unchecked Sendable {
    static let hz = 25.0

    private let lock = NSLock()
    private var user: [Vector3] = []
    private var gravity: [Vector3] = []
    private let manager = CMMotionManager()
    private let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "shinkansleep.nap.motion"
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .utility
        return queue
    }()

    var isAvailable: Bool { manager.isDeviceMotionAvailable }

    func start() {
        guard manager.isDeviceMotionAvailable, !manager.isDeviceMotionActive else { return }
        manager.deviceMotionUpdateInterval = 1 / Self.hz
        manager.startDeviceMotionUpdates(to: queue, withHandler: Self.handler(self))
    }

    func stop() {
        manager.stopDeviceMotionUpdates()
        _ = drain()
    }

    func drain() -> (user: [Vector3], gravity: [Vector3]) {
        lock.lock()
        defer { lock.unlock() }
        let drained = (user: user, gravity: gravity)
        user.removeAll(keepingCapacity: true)
        gravity.removeAll(keepingCapacity: true)
        return drained
    }

    fileprivate func append(_ a: Vector3, _ g: Vector3) {
        lock.lock()
        user.append(a)
        gravity.append(g)
        // A long suspension must not grow the buffer without bound (at most ~1 min kept).
        if user.count > 1500 {
            user.removeFirst(user.count - 1500)
            gravity.removeFirst(gravity.count - 1500)
        }
        lock.unlock()
    }

    /// Built outside any actor so the handler is not main-actor isolated (it runs on `queue`).
    private nonisolated static func handler(_ sampler: NapMotionSampler) -> CMDeviceMotionHandler {
        { motion, _ in
            guard let motion else { return }
            let a = motion.userAcceleration
            let g = motion.gravity
            sampler.append(Vector3(x: a.x, y: a.y, z: a.z), Vector3(x: g.x, y: g.y, z: g.z))
        }
    }
}

// MARK: - Location (speed only)

enum NapLocationBridge {
    /// Streams GNSS speed (m/s, nil when the fix is poor) until the task is cancelled. Only call
    /// with location access already granted: the nap never asks for it.
    nonisolated static func observeSpeed(_ handler: @escaping @MainActor @Sendable (Double?) -> Void) async {
        do {
            for try await update in CLLocationUpdate.liveUpdates(.otherNavigation) {
                if Task.isCancelled { break }
                guard let location = update.location else { continue }
                let good = location.speed >= 0 && location.speedAccuracy >= 0 && location.speedAccuracy < 5
                    && location.horizontalAccuracy >= 0 && location.horizontalAccuracy < 100
                let speed: Double? = good ? location.speed : nil
                await handler(speed)
            }
        } catch {
            // Location stopped (denied, unavailable): the filter carries on with motion alone.
        }
    }
}

// MARK: - Live Activity bridge

/// The only place that touches `Activity<NapActivityAttributes>`. Nonisolated, Sendable inputs.
enum NapActivityBridge {
    typealias State = NapActivityAttributes.ContentState

    nonisolated static func start(attributes: NapActivityAttributes, state: State, staleDate: Date) async {
        for activity in Activity<NapActivityAttributes>.activities where activity.attributes.napID != attributes.napID {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
        let content = ActivityContent(state: state, staleDate: staleDate, relevanceScore: 90)
        if let running = Activity<NapActivityAttributes>.activities.first(where: {
            $0.attributes.napID == attributes.napID && ($0.activityState == .active || $0.activityState == .stale)
        }) {
            await running.update(content)
            return
        }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        do {
            _ = try Activity.request(attributes: attributes, content: content, pushType: nil)
        } catch {
            // Not allowed now (background, turned off, too many): the alarm still works.
        }
    }

    nonisolated static func update(napID: UUID, state: State, staleDate: Date) async {
        let content = ActivityContent(state: state, staleDate: staleDate, relevanceScore: 90)
        for activity in Activity<NapActivityAttributes>.activities where activity.attributes.napID == napID {
            await activity.update(content)
        }
    }

    nonisolated static func endAll() async {
        for activity in Activity<NapActivityAttributes>.activities {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }
}
