//
//  BoardPinStore.swift
//  Shinkansleep — Features/BoardScan
//
//  Wave 3 (camera): "Use this for my plan" saves today's train and platform from a departure
//  board as a one-off note on the plan (`BoardPin`). It is shown on the plan card for that day
//  only. It never edits the plan and never touches an alarm.
//

import Observation
import SwiftUI

@MainActor
@Observable
final class BoardPinStore {
    static let shared = BoardPinStore()

    private(set) var pins: [BoardPin] = []
    @ObservationIgnored private let defaults: UserDefaults
    private static let key = "boardScan.pins.v1"
    /// Pins older than this are dropped on launch.
    private static let keepFor: TimeInterval = 7 * 86_400

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let saved = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([BoardPin].self, from: $0) } ?? []
        let cutoff = Date().addingTimeInterval(-Self.keepFor)
        pins = saved.filter { $0.savedAt > cutoff }
    }

    /// The pin for `planID` on `date`, if one was saved that day.
    func pin(for planID: UUID, on date: Date = Date(), calendar: Calendar = .current) -> BoardPin? {
        pins.last { $0.planID == planID && $0.isFor(date, calendar: calendar) }
    }

    /// Saves `pin`, replacing the plan's pin for the same day.
    func save(_ pin: BoardPin, calendar: Calendar = .current) {
        pins.removeAll { $0.planID == pin.planID && $0.isFor(pin.savedAt, calendar: calendar) }
        pins.append(pin)
        persist()
    }

    func remove(planID: UUID, on date: Date = Date(), calendar: Calendar = .current) {
        pins.removeAll { $0.planID == planID && $0.isFor(date, calendar: calendar) }
        persist()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(pins) { defaults.set(data, forKey: Self.key) }
    }
}

/// On the plan card: "Today: Nozomi 225 · Platform 14" after the user used a board reading.
struct BoardPinChip: View {
    var plan: TrainPlan

    private var store: BoardPinStore { .shared }

    var body: some View {
        if let pin = store.pin(for: plan.id) {
            Label {
                Text(Self.text(for: pin))
            } icon: {
                Image(systemName: "signpost.right.fill")
            }
            .font(.system(.caption, design: .rounded, weight: .bold))
            .lineLimit(2)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .foregroundStyle(plan.line.color)
            .background(plan.line.color.opacity(0.12), in: .capsule)
        }
    }

    static func text(for pin: BoardPin) -> String {
        var parts: [String] = []
        if let label = pin.trainLabel { parts.append(label) }
        if let platform = pin.platform { parts.append(String(localized: "Platform \(platform)")) }
        if parts.isEmpty, let departure = pin.departure { parts.append(departure) }
        return String(localized: "Today: \(parts.joined(separator: " · "))")
    }
}

/// Home toolbar button that opens the board reader.
struct BoardScanToolbarButton: View {
    @State private var showScan = false

    var body: some View {
        Button {
            showScan = true
        } label: {
            Image(systemName: "text.viewfinder")
        }
        .accessibilityLabel("Read departure board")
        .accessibilityIdentifier("boardScanButton")
        .sheet(isPresented: $showScan) { BoardScanSheet() }
    }
}
