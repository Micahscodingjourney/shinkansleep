//
//  PushService.swift
//  Shinkansleep — Services
//
//  Remote notifications: registers for APNs, posts token + plans to POST /v1/devices,
//  and turns silent pushes ({"shinkansleep":{"line","kind","delayMinutes"}}) into a
//  RefreshCoordinator run. The UIApplicationDelegate is installed with
//  @UIApplicationDelegateAdaptor in ShinkansleepApp.
//

import Foundation
import Observation
import UIKit
import UserNotifications

// MARK: - App delegate

@MainActor
final class ShinkansleepAppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        // Silent pushes don't need notification permission, only APNs registration.
        application.registerForRemoteNotifications()
        return true
    }

    func application(_ application: UIApplication,
                     didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        AppServices.shared.push.didRegister(deviceToken: deviceToken)
    }

    func application(_ application: UIApplication,
                     didFailToRegisterForRemoteNotificationsWithError error: any Error) {
        AppServices.shared.push.didFailToRegister(error.localizedDescription)
    }

    func application(_ application: UIApplication,
                     didReceiveRemoteNotification userInfo: [AnyHashable: Any]) async -> UIBackgroundFetchResult {
        let payload = PushPayload(userInfo: userInfo)
        return await AppServices.shared.push.handleSilentPush(payload)
    }

    // Show our "alarm moved" notifications even while the app is open.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }
}

// MARK: - Payload

/// Sendable parse of the backend's silent push.
struct PushPayload: Sendable, Equatable {
    var line: ShinkansenLine
    var kind: LineStatusKind
    var delayMinutes: Int?
    var message: String?

    init?(userInfo: [AnyHashable: Any]) {
        guard let body = userInfo["shinkansleep"] as? [String: Any],
              let lineRaw = body["line"] as? String,
              let line = ShinkansenLine(rawValue: lineRaw)
        else { return nil }
        self.line = line
        self.kind = (body["kind"] as? String).flatMap(LineStatusKind.init(rawValue:)) ?? .unknown
        if let number = body["delayMinutes"] as? NSNumber {
            self.delayMinutes = number.intValue
        } else {
            self.delayMinutes = nil
        }
        self.message = body["message"] as? String
    }

    func lineStatus(receivedAt: Date) -> LineStatus {
        LineStatus(line: line, kind: kind, delayMinutes: delayMinutes,
                   message: message, source: "push", fetchedAt: receivedAt)
    }
}

// MARK: - Push service

@MainActor
@Observable
final class PushService {
    private static let tokenKey = "push.apnsToken"

    private(set) var apnsTokenHex: String?
    private(set) var lastRegistrationError: String?
    private(set) var lastSyncedAt: Date?

    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let planStore: PlanStore
    @ObservationIgnored private let alarms: AlarmService
    @ObservationIgnored private let refresh: RefreshCoordinator
    @ObservationIgnored private var lastSyncedSignature: String?
    @ObservationIgnored var calendar: Calendar = .current

    init(settings: AppSettings, planStore: PlanStore, alarms: AlarmService, refresh: RefreshCoordinator) {
        self.settings = settings
        self.planStore = planStore
        self.alarms = alarms
        self.refresh = refresh
        apnsTokenHex = UserDefaults.standard.string(forKey: Self.tokenKey)
    }

    func didRegister(deviceToken: Data) {
        let hex = deviceToken.map { String(format: "%02x", $0) }.joined()
        apnsTokenHex = hex
        lastRegistrationError = nil
        UserDefaults.standard.set(hex, forKey: Self.tokenKey)
        lastSyncedSignature = nil
        Task { await syncRegistration() }
    }

    func didFailToRegister(_ message: String) {
        // Expected on the simulator. Background refresh + foreground refresh still work.
        lastRegistrationError = message
    }

    /// POST /v1/devices with the token and each enabled plan's upcoming normal wake.
    /// Skipped when nothing changed since the last successful post.
    func syncRegistration() async {
        guard !ScreenshotMode.isActive, let token = apnsTokenHex else { return }
        let now = Date()
        let plans: [DelayAPIClient.DevicePlan] = planStore.enabledPlans.compactMap { plan in
            let pending = alarms.record(for: plan.id).flatMap { $0.fireDate > now ? $0.normalWakeAt : nil }
            guard let wake = pending ?? WakePlanner.nextOccurrence(of: plan, after: now, calendar: calendar)
            else { return nil }
            return DelayAPIClient.DevicePlan(planId: plan.id, line: plan.line, normalWakeAt: wake)
        }
        let baseURL = settings.backendURL
        let signature = baseURL.absoluteString + token + plans
            .map { "\($0.planId)|\($0.line.rawValue)|\(Int($0.normalWakeAt.timeIntervalSince1970))" }
            .sorted()
            .joined(separator: ",")
        guard signature != lastSyncedSignature else { return }
        do {
            try await DelayAPIClient(baseURL: baseURL).registerDevice(apnsToken: token, plans: plans)
            lastSyncedSignature = signature
            lastSyncedAt = Date()
            lastRegistrationError = nil
        } catch {
            lastRegistrationError = error.localizedDescription
        }
    }

    func handleSilentPush(_ payload: PushPayload?) async -> UIBackgroundFetchResult {
        if let payload {
            await refresh.ingestPush(payload.lineStatus(receivedAt: Date()))
        } else {
            await refresh.refresh(trigger: .push)
        }
        return refresh.lastFetchError == nil || payload != nil ? .newData : .failed
    }
}
