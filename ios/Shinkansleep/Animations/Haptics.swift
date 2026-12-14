import SwiftUI
import UIKit

/// Tiny imperative haptics helper for places where SwiftUI's `.sensoryFeedback`
/// is awkward (e.g. after an async save). Main-actor only, like UIKit.
///
///     Haptics.tap()
///     Haptics.success()
///     Haptics.passBy()   // light -> medium -> soft, timed to the pass-by animation
///
/// Set `Haptics.isEnabled = false` to silence everything (e.g. from Settings).
/// The SwiftUI views in this folder use `.sensoryFeedback` and the
/// `\.shinkansenHapticsEnabled` environment value instead.
@MainActor
enum Haptics {
    static var isEnabled = true

    private static let light = UIImpactFeedbackGenerator(style: .light)
    private static let medium = UIImpactFeedbackGenerator(style: .medium)
    private static let soft = UIImpactFeedbackGenerator(style: .soft)
    private static let rigid = UIImpactFeedbackGenerator(style: .rigid)
    private static let notifier = UINotificationFeedbackGenerator()
    private static let selector = UISelectionFeedbackGenerator()

    /// Optional: warms up the Taptic Engine just before an expected haptic.
    static func prepare() {
        guard isEnabled else { return }
        light.prepare()
        medium.prepare()
    }

    /// A light tap, for buttons and toggles.
    static func tap() {
        impact(.light, intensity: 0.6)
    }

    static func impact(_ style: UIImpactFeedbackGenerator.FeedbackStyle = .medium, intensity: CGFloat = 1) {
        guard isEnabled else { return }
        let generator: UIImpactFeedbackGenerator
        switch style {
        case .light: generator = light
        case .medium: generator = medium
        case .soft: generator = soft
        case .rigid, .heavy: generator = rigid
        @unknown default: generator = medium
        }
        generator.impactOccurred(intensity: min(max(intensity, 0), 1))
    }

    static func selection() {
        guard isEnabled else { return }
        selector.selectionChanged()
    }

    static func success() {
        guard isEnabled else { return }
        notifier.notificationOccurred(.success)
    }

    static func warning() {
        guard isEnabled else { return }
        notifier.notificationOccurred(.warning)
    }

    static func error() {
        guard isEnabled else { return }
        notifier.notificationOccurred(.error)
    }

    /// The "train rushing past" pattern: light as it arrives, medium at the whoosh,
    /// soft as it leaves. Matches `ShinkansenPassByView` timing.
    static func passBy() {
        guard isEnabled else { return }
        Task { @MainActor in
            impact(.light, intensity: 0.5)
            try? await Task.sleep(for: .milliseconds(330))
            impact(.medium, intensity: 0.9)
            try? await Task.sleep(for: .milliseconds(380))
            impact(.soft, intensity: 0.45)
        }
    }
}

/// The haptic beats of the pass-by, expressed as SwiftUI `SensoryFeedback`.
enum TrainHapticBeat: Equatable, Sendable {
    case silent, arrive, whoosh, depart, gentle

    var feedback: SensoryFeedback? {
        switch self {
        case .silent: nil
        case .arrive: .impact(weight: .light, intensity: 0.5)
        case .whoosh: .impact(weight: .medium, intensity: 0.9)
        case .depart: .impact(flexibility: .soft, intensity: 0.45)
        case .gentle: .impact(flexibility: .soft, intensity: 0.4)
        }
    }

    /// Delays (seconds from start) for the full-motion pass-by sequence.
    static let passBySequence: [(delay: Double, beat: TrainHapticBeat)] = [
        (0.0, .arrive), (0.33, .whoosh), (0.71, .depart),
    ]
}
