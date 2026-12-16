import CoreMotion
import SwiftUI

/// Device-tilt source for parallax effects. One shared instance feeds every
/// `.parallax(depth:)` view; it only runs while at least one of them is on screen,
/// the scene is active and Reduce Motion is off.
///
///     ParallaxMotionManager.shared.start()   // usually done for you by .parallax
///     let tilt = ParallaxMotionManager.shared.tilt   // -1...1 on each axis
///
/// The first sample after starting is "level"; the reference then slowly follows the way
/// the phone is held, so the layers drift back to centre when you keep still.
/// Updates are delivered on the main queue, so all state is main-actor isolated.
@Observable
@MainActor
final class ParallaxMotionManager {
    static let shared = ParallaxMotionManager()

    /// Smoothed tilt: `width` is left/right (roll), `height` is towards/away (pitch),
    /// each in -1...1. Zero when motion is unavailable or stopped.
    private(set) var tilt: CGSize = .zero

    /// Tilt (radians) that maps to a full ±1.
    var range: Double = 0.35
    /// Low-pass factor per update (0 = frozen, 1 = raw).
    var smoothing: Double = 0.18

    /// False on the simulator and devices without a gyro.
    var isAvailable: Bool { motion.isDeviceMotionAvailable }

    @ObservationIgnored private let motion = CMMotionManager()
    @ObservationIgnored private var clients = 0
    @ObservationIgnored private var reference: (pitch: Double, roll: Double)?

    init() {}

    /// Adds a client; starts device-motion updates for the first one.
    func start() {
        clients += 1
        guard clients == 1, motion.isDeviceMotionAvailable else { return }
        reference = nil
        motion.deviceMotionUpdateInterval = 1.0 / 30.0
        motion.startDeviceMotionUpdates(to: .main) { [weak self] data, _ in
            guard let data else { return }
            let pitch = data.attitude.pitch
            let roll = data.attitude.roll
            // Delivered on OperationQueue.main, so we are on the main actor.
            MainActor.assumeIsolated {
                self?.ingest(pitch: pitch, roll: roll)
            }
        }
    }

    /// Removes a client; stops updates (and recentres) when none are left.
    func stop() {
        clients = max(clients - 1, 0)
        guard clients == 0 else { return }
        motion.stopDeviceMotionUpdates()
        reference = nil
        tilt = .zero
    }

    private func ingest(pitch: Double, roll: Double) {
        guard var ref = reference else {
            reference = (pitch, roll)
            return
        }
        // Let "level" slowly follow the way the phone is held.
        ref.pitch += (pitch - ref.pitch) * 0.01
        ref.roll += (roll - ref.roll) * 0.01
        reference = ref

        let x = Self.clamp((roll - ref.roll) / range)
        let y = Self.clamp((pitch - ref.pitch) / range)
        let k = min(max(smoothing, 0), 1)
        let next = CGSize(
            width: tilt.width + (x - tilt.width) * k,
            height: tilt.height + (y - tilt.height) * k
        )
        // Skip sub-pixel changes to avoid needless view updates.
        if abs(next.width - tilt.width) > 0.002 || abs(next.height - tilt.height) > 0.002 {
            tilt = next
        }
    }

    private static func clamp(_ value: Double) -> Double {
        min(max(value, -1), 1)
    }
}

// MARK: - Modifier

private struct ParallaxModifier: ViewModifier {
    var depth: CGFloat
    var manager: ParallaxMotionManager

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        let running = !reduceMotion && scenePhase == .active && depth != 0
        let tilt = running ? manager.tilt : .zero
        content
            .offset(x: tilt.width * depth, y: tilt.height * depth)
            .task(id: running) {
                guard running else { return }
                manager.start()
                // Hold the subscription until this view goes away or `running` changes.
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(3_600))
                }
                manager.stop()
            }
    }
}

extension View {
    /// Shifts this view with the device tilt by up to `depth` points: use small values for
    /// far layers (sky: 4), bigger ones for near layers (train: 14), negative to move
    /// against the tilt. No-op under Reduce Motion, in the background or without a gyro.
    ///
    ///     SceneBackground(appearance: .day).parallax(depth: -6)
    ///     ShinkansenView().frame(width: 200).parallax(depth: 14)
    func parallax(depth: CGFloat, manager: ParallaxMotionManager = .shared) -> some View {
        modifier(ParallaxModifier(depth: depth, manager: manager))
    }
}

#Preview("Parallax") {
    ZStack {
        SceneBackground(appearance: .night)
            .scaleEffect(1.08)
            .parallax(depth: -8)
        ShinkansenView(cars: 3)
            .frame(width: 280)
            .parallax(depth: 16)
    }
    .ignoresSafeArea()
}
