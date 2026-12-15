//
//  IntelligenceAvailability.swift
//  Shinkansleep — Intelligence
//
//  The single gate for Apple Foundation Models (docs/AI.md 2.3). Checked before every
//  feature call (the model can be downloading); a Settings switch forces it off; every
//  feature has a deterministic path for `.unavailable`.
//

import Foundation
import FoundationModels
import Observation

enum IntelligenceMode: Sendable, Equatable {
    /// SystemLanguageModel.default is available and supports the locale.
    case onDevice
    /// Reason for logs/UI ("deviceNotEligible", "modelNotReady", "locale ja_JP not supported", "userDisabled").
    case unavailable(String)

    var isOnDevice: Bool { self == .onDevice }
}

@MainActor
@Observable
final class IntelligenceAvailability {
    static let shared = IntelligenceAvailability()

    private(set) var mode: IntelligenceMode = .unavailable("notChecked")
    /// Whether Japanese generation is possible on this device right now.
    private(set) var supportsJapanese = false

    /// Mirrors `Settings > Smart features` (stored by `IntelligenceStore`).
    @ObservationIgnored var userEnabled: () -> Bool = { true }

    /// Reads `SystemLanguageModel.default.availability` and `supportsLocale(_:)`.
    func refresh(locale: Locale = .current) {
        guard userEnabled() else {
            mode = .unavailable("userDisabled")
            supportsJapanese = false
            return
        }
        let model = SystemLanguageModel.default
        if case .available = model.availability {
            supportsJapanese = model.supportsLocale(Locale(identifier: "ja_JP"))
            mode = model.supportsLocale(locale) ? .onDevice : .unavailable("locale \(locale.identifier) not supported")
        } else {
            supportsJapanese = false
            mode = .unavailable(Self.reason(String(describing: model.availability)))
        }
    }

    /// Refreshes, then answers for `locale` (Japanese needs `supportsLocale(ja_JP)`).
    func isAvailable(for locale: Locale) -> Bool {
        refresh(locale: locale)
        return mode.isOnDevice
    }

    /// Logged with every generation. `SystemLanguageModel.variant` is iOS 27 SDK only, so on
    /// the iOS 26 SDK the OS version identifies the model version (26.0-26.3, 26.4, 27.0).
    nonisolated static var modelVariantDescription: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "system-ios\(v.majorVersion).\(v.minorVersion)"
    }

    var modelVariantDescription: String { Self.modelVariantDescription }

    private static func reason(_ raw: String) -> String {
        for known in ["deviceNotEligible", "appleIntelligenceNotEnabled", "modelNotReady"] where raw.contains(known) {
            return known
        }
        return raw
    }
}

// MARK: - Shared helpers

enum IntelligenceError: Error, Sendable {
    case timeout
    case unavailable
}

enum IntelligenceRuntime {
    /// Runs `operation`, throwing `IntelligenceError.timeout` after `timeout`. The losing
    /// task is cancelled.
    static func withTimeout<T: Sendable>(_ timeout: Duration,
                                         _ operation: @escaping @Sendable () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw IntelligenceError.timeout
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw IntelligenceError.timeout }
            return first
        }
    }

    static func milliseconds(since start: ContinuousClock.Instant) -> Int {
        let elapsed = ContinuousClock.now - start
        return Int(elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000)
    }

    /// Short failure code for an error (logs and eval reports).
    static func code(for error: Error) -> String {
        if let e = error as? IntelligenceError { return e == .timeout ? "timeout" : "unavailable" }
        if error is LanguageModelSession.ToolCallError { return "toolError" }
        let text = String(describing: error)
        for known in ["exceededContextWindowSize", "contextSizeExceeded", "guardrailViolation", "unsupportedLanguageOrLocale",
                      "assetsUnavailable", "rateLimited", "decodingFailure", "refusal"] where text.contains(known) {
            return known
        }
        return "error"
    }
}
