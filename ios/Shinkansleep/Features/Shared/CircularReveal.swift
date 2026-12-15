//
//  CircularReveal.swift
//  Shinkansleep — Features/Shared
//
//  A full-screen overlay that grows out of a small circle (a button) and shrinks back
//  into it. The circle starts in a tint colour (the sun or the moon) that fades into the
//  overlay's own background as it grows, so the button seems to swell into the screen.
//  Reduce Motion: a plain cross-fade.
//
//  Usage:
//      NavigationStack { … }
//          .circularReveal(isPresented: showSettings, origin: buttonFrameInGlobal,
//                          tint: .yellow, onDismiss: { showSettings = false }) {
//              NavigationStack { SettingsView() }
//          }
//

import SwiftUI

extension View {
    /// Covers this view with `content`, revealed by a circle that grows from `origin`.
    /// - Parameters:
    ///   - isPresented: Show or hide the overlay. Changes animate.
    ///   - origin: The frame, in the global coordinate space, the circle grows from and returns to.
    ///   - tint: The circle's colour at the start of the reveal.
    ///   - background: What fills the circle behind `content` (and the safe areas).
    ///   - onDismiss: Called for the accessibility escape gesture; set `isPresented` to false here.
    func circularReveal<Overlay: View>(
        isPresented: Bool,
        origin: CGRect,
        tint: Color,
        background: Color = Theme.cream,
        onDismiss: @escaping () -> Void,
        @ViewBuilder content: () -> Overlay
    ) -> some View {
        modifier(CircularRevealModifier(isPresented: isPresented, origin: origin, tint: tint,
                                        background: background, onDismiss: onDismiss,
                                        overlay: content()))
    }
}

private struct CircularRevealModifier<Overlay: View>: ViewModifier {
    var isPresented: Bool
    var origin: CGRect
    var tint: Color
    var background: Color
    var onDismiss: () -> Void
    var overlay: Overlay

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Whether the overlay is in the hierarchy (it stays while the closing animation runs).
    @State private var isMounted = false
    /// 0 = a circle the size of the button, 1 = the whole screen.
    @State private var progress: CGFloat = 0
    /// The latest requested state, read by animation completions.
    @State private var wantsPresented = false

    private var openAnimation: Animation {
        reduceMotion ? .easeInOut(duration: 0.25) : .spring(duration: 0.55, bounce: 0.12)
    }

    private var closeAnimation: Animation {
        reduceMotion ? .easeInOut(duration: 0.25) : .spring(duration: 0.45, bounce: 0)
    }

    func body(content: Content) -> some View {
        content
            .overlay {
                if isMounted {
                    revealLayer
                        .onAppear {
                            withAnimation(openAnimation) { progress = 1 }
                        }
                }
            }
            .onChange(of: isPresented, initial: true) { _, presented in
                wantsPresented = presented
                if presented {
                    if isMounted {
                        // Re-opened while still closing: grow again from where it is.
                        withAnimation(openAnimation) { progress = 1 }
                    } else {
                        progress = 0
                        isMounted = true // onAppear starts the growth
                    }
                } else if isMounted {
                    withAnimation(closeAnimation) {
                        progress = 0
                    } completion: {
                        if !wantsPresented { isMounted = false }
                    }
                }
            }
    }

    private var revealLayer: some View {
        GeometryReader { proxy in
            let geometry = RevealGeometry(origin: origin, container: proxy.frame(in: .global),
                                          safeArea: proxy.safeAreaInsets)
            let clamped = min(max(progress, 0), 1)
            let radius = reduceMotion
                ? geometry.endRadius
                : max(0, geometry.startRadius + (geometry.endRadius - geometry.startRadius) * progress)

            ZStack {
                background
                    .ignoresSafeArea()
                overlay
                    // The real screen comes through once the circle is well on its way.
                    .opacity(reduceMotion ? 1 : min(max(clamped * 1.6 - 0.35, 0), 1))
                tint
                    .ignoresSafeArea()
                    .opacity(reduceMotion ? 0 : max(0, 1 - clamped * 1.5))
                    .allowsHitTesting(false)
            }
            .mask(alignment: .topLeading) {
                Circle()
                    .frame(width: radius * 2, height: radius * 2)
                    .position(geometry.center)
            }
            .opacity(reduceMotion ? clamped : 1)
        }
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape, onDismiss)
    }
}

/// Where the circle sits and how big it gets, in the reveal layer's own coordinates.
private struct RevealGeometry {
    let center: CGPoint
    let startRadius: CGFloat
    let endRadius: CGFloat

    init(origin: CGRect, container: CGRect, safeArea: EdgeInsets) {
        // The whole screen, including the safe areas the background spills into.
        let screen = CGRect(x: -safeArea.leading, y: -safeArea.top,
                            width: container.width + safeArea.leading + safeArea.trailing,
                            height: container.height + safeArea.top + safeArea.bottom)
        if origin.isEmpty || origin.isNull {
            center = CGPoint(x: screen.midX, y: screen.midY)
            startRadius = 22
        } else {
            center = CGPoint(x: origin.midX - container.minX, y: origin.midY - container.minY)
            startRadius = max(origin.width, origin.height) / 2
        }
        let corners = [
            CGPoint(x: screen.minX, y: screen.minY), CGPoint(x: screen.maxX, y: screen.minY),
            CGPoint(x: screen.minX, y: screen.maxY), CGPoint(x: screen.maxX, y: screen.maxY),
        ]
        let c = center
        endRadius = corners
            .map { hypot($0.x - c.x, $0.y - c.y) }
            .max() ?? hypot(screen.width, screen.height)
    }
}
