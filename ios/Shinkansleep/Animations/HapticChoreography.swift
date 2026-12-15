import CoreHaptics
import SwiftUI

/// A named haptic moment of the motion kit. Each cue is timed to its animation.
enum HapticCue: Sendable, Hashable {
    /// A rumble that ramps up as a train approaches, a sharp transient as it passes,
    /// then a fade out. `approach` and `fade` are seconds. The defaults match
    /// `ShinkansenPassByView` (whoosh at 0.33 s, gone by 0.71 s).
    case trainPass(approach: Double = 0.33, fade: Double = 0.38)
    /// The "you get to sleep longer" moment: two soft rising taps, a warm swell and a
    /// bright final tap. About 0.8 s long; play it as the extra-sleep badge pops.
    case extraSleepWin
    /// Three light ascending ticks and a soft settle: the line is clear again.
    case allClear
    /// A tiny crisp tick, for one split-flap tile landing.
    case flapTick
}

/// Plays Core Haptics patterns that are choreographed with the kit's animations.
///
///     HapticChoreography.shared.play(.trainPass())
///     HapticChoreography.shared.play(.extraSleepWin)
///
/// Or declaratively, honouring `\.shinkansenHapticsEnabled`:
///
///     content.hapticCue(.allClear, trigger: resolvedCount)
///
/// On hardware without Core Haptics (simulators, iPads, older devices) or when the engine
/// fails, it falls back to the UIKit generators in `Haptics`, so every cue still "lands".
/// Respects `Haptics.isEnabled`. Main-actor only, like UIKit.
@MainActor
final class HapticChoreography {
    static let shared = HapticChoreography()

    private var engine: CHHapticEngine?
    private var player: CHHapticAdvancedPatternPlayer?
    private var engineFailed = false

    /// True when this device can play Core Haptics patterns.
    let supportsCoreHaptics: Bool

    init() {
        supportsCoreHaptics = CHHapticEngine.capabilitiesForHardware().supportsHaptics
    }

    /// Plays `cue`, interrupting any cue that is still playing.
    func play(_ cue: HapticCue) {
        guard Haptics.isEnabled else { return }
        guard supportsCoreHaptics, !engineFailed else {
            playFallback(cue)
            return
        }
        do {
            let engine = try readyEngine()
            let pattern = try Self.pattern(for: cue)
            try player?.stop(atTime: CHHapticTimeImmediate)
            let newPlayer = try engine.makeAdvancedPlayer(with: pattern)
            try newPlayer.start(atTime: CHHapticTimeImmediate)
            player = newPlayer
        } catch {
            engineFailed = true
            playFallback(cue)
        }
    }

    /// Stops whatever is playing (e.g. when an animation is interrupted).
    func stop() {
        try? player?.stop(atTime: CHHapticTimeImmediate)
        player = nil
    }

    /// Optionally warms the engine up just before an expected cue.
    func prepare() {
        guard Haptics.isEnabled, supportsCoreHaptics, !engineFailed else {
            Haptics.prepare()
            return
        }
        _ = try? readyEngine()
    }

    // MARK: Engine

    private func readyEngine() throws -> CHHapticEngine {
        if let engine {
            try engine.start()
            return engine
        }
        let engine = try CHHapticEngine()
        engine.playsHapticsOnly = true
        engine.isAutoShutdownEnabled = true
        Self.installHandlers(on: engine)
        try engine.start()
        self.engine = engine
        return engine
    }

    /// The engine calls these on its own queue, so the closures are built outside the
    /// main actor and hop back explicitly.
    nonisolated private static func installHandlers(on engine: CHHapticEngine) {
        engine.resetHandler = {
            Task { @MainActor in
                HapticChoreography.shared.handleReset()
            }
        }
        engine.stoppedHandler = { _ in
            Task { @MainActor in
                HapticChoreography.shared.handleStopped()
            }
        }
    }

    private func handleReset() {
        // The haptic server restarted: players are invalid, the engine can be restarted.
        player = nil
        do {
            try engine?.start()
        } catch {
            engine = nil
        }
    }

    private func handleStopped() {
        player = nil
    }

    // MARK: Fallback

    private func playFallback(_ cue: HapticCue) {
        switch cue {
        case .trainPass:
            Haptics.passBy()
        case .extraSleepWin, .allClear:
            Haptics.success()
        case .flapTick:
            Haptics.selection()
        }
    }

    // MARK: Patterns

    /// Builds the Core Haptics pattern for `cue`. Pure, so it can be unit tested.
    nonisolated static func pattern(for cue: HapticCue) throws -> CHHapticPattern {
        switch cue {
        case let .trainPass(approach, fade):
            return try trainPassPattern(approach: max(0.05, approach), fade: max(0.05, fade))
        case .extraSleepWin:
            return try extraSleepPattern()
        case .allClear:
            return try allClearPattern()
        case .flapTick:
            return try CHHapticPattern(
                events: [transient(at: 0, intensity: 0.45, sharpness: 0.85)],
                parameters: []
            )
        }
    }

    nonisolated private static func trainPassPattern(approach: Double, fade: Double) throws -> CHHapticPattern {
        let total = approach + fade
        let rumble = CHHapticEvent(
            eventType: .hapticContinuous,
            parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: 1),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.15),
            ],
            relativeTime: 0,
            duration: total
        )
        // Intensity: a low rumble that ramps up, peaks at the pass, then fades to nothing.
        let intensity = CHHapticParameterCurve(
            parameterID: .hapticIntensityControl,
            controlPoints: [
                .init(relativeTime: 0, value: 0.12),
                .init(relativeTime: approach * 0.7, value: 0.45),
                .init(relativeTime: approach, value: 0.9),
                .init(relativeTime: approach + fade * 0.35, value: 0.35),
                .init(relativeTime: total, value: 0),
            ],
            relativeTime: 0
        )
        // Sharpness rises a little as the train gets close (rumble -> whoosh).
        let sharpness = CHHapticParameterCurve(
            parameterID: .hapticSharpnessControl,
            controlPoints: [
                .init(relativeTime: 0, value: -0.1),
                .init(relativeTime: approach, value: 0.25),
                .init(relativeTime: total, value: -0.2),
            ],
            relativeTime: 0
        )
        return try CHHapticPattern(
            events: [rumble, transient(at: approach, intensity: 1, sharpness: 0.9)],
            parameterCurves: [intensity, sharpness]
        )
    }

    nonisolated private static func extraSleepPattern() throws -> CHHapticPattern {
        let swell = CHHapticEvent(
            eventType: .hapticContinuous,
            parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.5),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.1),
            ],
            relativeTime: 0.22,
            duration: 0.45
        )
        let swellCurve = CHHapticParameterCurve(
            parameterID: .hapticIntensityControl,
            controlPoints: [
                .init(relativeTime: 0, value: 0.2),
                .init(relativeTime: 0.25, value: 0.8),
                .init(relativeTime: 0.45, value: 0),
            ],
            relativeTime: 0.22
        )
        return try CHHapticPattern(
            events: [
                transient(at: 0, intensity: 0.45, sharpness: 0.3),
                transient(at: 0.12, intensity: 0.65, sharpness: 0.45),
                swell,
                transient(at: 0.7, intensity: 1, sharpness: 0.65),
            ],
            parameterCurves: [swellCurve]
        )
    }

    nonisolated private static func allClearPattern() throws -> CHHapticPattern {
        let settle = CHHapticEvent(
            eventType: .hapticContinuous,
            parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.35),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.05),
            ],
            relativeTime: 0.3,
            duration: 0.35
        )
        let fade = CHHapticParameterCurve(
            parameterID: .hapticIntensityControl,
            controlPoints: [
                .init(relativeTime: 0, value: 1),
                .init(relativeTime: 0.35, value: 0),
            ],
            relativeTime: 0.3
        )
        return try CHHapticPattern(
            events: [
                transient(at: 0, intensity: 0.4, sharpness: 0.4),
                transient(at: 0.1, intensity: 0.5, sharpness: 0.6),
                transient(at: 0.2, intensity: 0.65, sharpness: 0.8),
                settle,
            ],
            parameterCurves: [fade]
        )
    }

    nonisolated private static func transient(at time: Double, intensity: Float, sharpness: Float) -> CHHapticEvent {
        CHHapticEvent(
            eventType: .hapticTransient,
            parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: intensity),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: sharpness),
            ],
            relativeTime: time
        )
    }
}

// MARK: - SwiftUI

private struct HapticCueModifier<Trigger: Equatable>: ViewModifier {
    let cue: HapticCue
    let trigger: Trigger

    @Environment(\.shinkansenHapticsEnabled) private var hapticsEnabled

    func body(content: Content) -> some View {
        content.onChange(of: trigger) {
            guard hapticsEnabled else { return }
            HapticChoreography.shared.play(cue)
        }
    }
}

extension View {
    /// Plays a choreographed haptic `cue` every time `trigger` changes.
    /// Silent when `\.shinkansenHapticsEnabled` is false or `Haptics.isEnabled` is false.
    func hapticCue<Trigger: Equatable>(_ cue: HapticCue, trigger: Trigger) -> some View {
        modifier(HapticCueModifier(cue: cue, trigger: trigger))
    }
}

#Preview("Haptic cues") {
    VStack(spacing: 14) {
        Button("Train pass") { HapticChoreography.shared.play(.trainPass()) }
        Button("Extra sleep win") { HapticChoreography.shared.play(.extraSleepWin) }
        Button("All clear") { HapticChoreography.shared.play(.allClear) }
        Button("Flap tick") { HapticChoreography.shared.play(.flapTick) }
    }
    .buttonStyle(PrimaryButtonStyle())
    .padding()
    .background(Theme.cream)
}
