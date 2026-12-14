//
//  PassByState.swift
//  Shinkansleep — Features
//
//  Glue between screens and the Animations layer's pass-by overlay
//  (`.shinkansenPassBy(trigger:direction:accent:)`).
//

import SwiftUI

/// Counter + direction for the bullet-train pass-by. Keep it in `@State` and call
/// `fire(_:)`; attach `.trainPassBy(state)` as high in the screen as possible.
struct PassByState: Equatable {
    private(set) var count = 0
    private(set) var direction: TrainDirection = .right

    mutating func fire(_ direction: TrainDirection) {
        self.direction = direction
        count &+= 1
    }
}

extension View {
    /// Sends a Shinkansen across this view whenever `state.fire(_:)` is called.
    /// Reduce Motion and haptics are handled by the Animations layer.
    func trainPassBy(_ state: PassByState, accent: Color = Theme.green) -> some View {
        shinkansenPassBy(trigger: state.count, direction: state.direction, accent: accent)
    }
}
