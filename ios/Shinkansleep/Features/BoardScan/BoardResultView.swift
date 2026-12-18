//
//  BoardResultView.swift
//  Shinkansleep — Features/BoardScan
//
//  Wave 3 (camera), docs/WAVE3.md §3: the result card. "Your train: Platform 14, Nozomi 225
//  to Shin-Ōsaka, 3 min late", what the board says against our live status and the plan, and
//  two actions:
//  - "Use this for my plan": after a confirmation, saves today's train and platform as a
//    one-off note on the plan card (`BoardPin`). The plan and its alarm are not changed.
//  - "Nap until …": opens the nap alarm with the line, this station and the stop filled in.
//
//  The card sentence comes from `BoardCardText.groundedSummary` (every number must be on the
//  board or computed by code). The board never moves an alarm.
//

import SwiftUI

struct BoardResultView: View {
    let result: BoardScanResult
    var plans: [TrainPlan]
    @Binding var planID: UUID?
    var onRetry: () -> Void

    @Environment(AppServices.self) private var services
    @State private var chosenRow: Int?
    @State private var confirmsUse = false
    @State private var showNap = false
    @State private var savedNote = false

    private var japanese: Bool { AppLanguage.isJapanese }
    private var reading: BoardReading { result.reading }
    private var plan: TrainPlan? { plans.first { $0.id == planID } }
    private var match: BoardMatch? { BoardMatcher.yourTrain(in: reading, plan: plan, now: Date(), calendar: .current) }
    private var rowIndex: Int? { chosenRow ?? match?.rowIndex }
    private var row: BoardRow? { rowIndex.flatMap { reading.rows.indices.contains($0) ? reading.rows[$0] : nil } }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                if !plans.isEmpty {
                    BoardPlanPicker(plans: plans, planID: $planID)
                        .card()
                }
                if let row {
                    yourTrainCard(row)
                    actions(row)
                } else {
                    noTrainCard
                }
                if reading.rows.count > 1 { otherDepartures }
                ForEach(Array(reading.notices.enumerated()), id: \.offset) { _, notice in
                    Label(notice.text, systemImage: "exclamationmark.bubble.fill")
                        .font(.system(.footnote, design: .rounded))
                        .foregroundStyle(notice.status.isStopped ? Theme.red : Theme.amber)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .card()
                }
                Button("Scan again", systemImage: "arrow.counterclockwise", action: onRetry)
                    .buttonStyle(.bordered)
                Text(footer)
                    .font(.system(.footnote, design: .rounded))
                    .foregroundStyle(Theme.secondaryInk)
                    .multilineTextAlignment(.center)
            }
            .padding(20)
        }
        .onChange(of: planID) { _, _ in chosenRow = nil }
        .sheet(isPresented: $showNap) { NapView() }
        .sensoryFeedback(.success, trigger: savedNote) { _, saved in saved }
    }

    private var footer: LocalizedStringKey {
        result.usedModel
            ? "Read on this iPhone with text recognition and Apple Intelligence. The board never changes your alarm."
            : "Read on this iPhone with text recognition. The board never changes your alarm."
    }

    // MARK: Your train

    private func yourTrainCard(_ row: BoardRow) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .font(.system(.subheadline, design: .rounded, weight: .semibold))
                    .foregroundStyle(Theme.secondaryInk)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if let line = row.line { LineChip(line: line) }
            }
            if let time = row.time {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(time.label)
                        .font(.system(size: 48, weight: .heavy, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(Theme.ink)
                    if let minutes = match?.minutesUntil, chosenRow == nil, minutes >= 0 {
                        Text(minutes == 0 ? String(localized: "leaving now") : String(localized: "in \(minutes) min"))
                            .font(.system(.subheadline, design: .rounded, weight: .semibold))
                            .foregroundStyle(Theme.secondaryInk)
                    }
                }
            }
            Text(BoardCardText.groundedSummary(row, japanese: japanese))
                .font(.system(.title3, design: .rounded, weight: .bold))
                .foregroundStyle(Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
            badges(row)
            if !checkFields(row).isEmpty {
                Label(String(localized: "Please check on the board: \(checkFields(row))"), systemImage: "exclamationmark.circle")
                    .font(.system(.footnote, design: .rounded, weight: .semibold))
                    .foregroundStyle(Theme.amber)
            }
            if case .towardDestination(exact: false)? = match?.reason, chosenRow == nil, let arrival = plan?.arrivalStation {
                Label(String(localized: "This train goes beyond \(arrival). Check that it stops there."), systemImage: "signpost.right")
                    .font(.system(.footnote, design: .rounded))
                    .foregroundStyle(Theme.secondaryInk)
            }
            ForEach(Array(checks(row).enumerated()), id: \.offset) { _, check in
                let note = Self.note(for: check)
                Label(note.text, systemImage: note.symbol)
                    .font(.system(.footnote, design: .rounded))
                    .foregroundStyle(note.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
        .accessibilityElement(children: .combine)
    }

    private var title: String {
        if chosenRow != nil { return String(localized: "Selected train") }
        switch match?.reason {
        case .plannedTrain?: return String(localized: "Your train")
        case .towardDestination(exact: true)?:
            if let arrival = plan?.arrivalStation { return String(localized: "Next train to \(arrival)") }
            return String(localized: "Your train")
        case .towardDestination(exact: false)?:
            if let arrival = plan?.arrivalStation { return String(localized: "Next train towards \(arrival)") }
            return String(localized: "Your train")
        default: return String(localized: "Next departure")
        }
    }

    private func badges(_ row: BoardRow) -> some View {
        HStack(spacing: 8) {
            if let platform = row.platform {
                badge(String(localized: "Platform \(platform)"), symbol: "signpost.right.fill", color: Theme.blue)
            }
            switch row.status {
            case .onTime:
                badge(String(localized: "On time"), symbol: "checkmark.circle.fill", color: Theme.green)
            case .delayed(let minutes):
                badge(minutes.map { String(localized: "\($0) min late") } ?? String(localized: "Delayed"),
                      symbol: "clock.badge.exclamationmark.fill", color: Theme.amber)
            case .suspended:
                badge(String(localized: "Suspended"), symbol: "xmark.octagon.fill", color: Theme.red)
            case .cancelled:
                badge(String(localized: "Cancelled"), symbol: "xmark.octagon.fill", color: Theme.red)
            case .unknown:
                EmptyView()
            }
        }
    }

    private func badge(_ text: String, symbol: String, color: Color) -> some View {
        Label(text, systemImage: symbol)
            .font(.system(.caption, design: .rounded, weight: .bold))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .foregroundStyle(color)
            .background(color.opacity(0.14), in: .capsule)
    }

    /// Fields the user should double-check (shown, never silently trusted).
    private func checkFields(_ row: BoardRow) -> String {
        row.weakFields.compactMap { field -> String? in
            switch field {
            case .time: row.time != nil ? String(localized: "time") : nil
            case .platform: row.platform != nil ? String(localized: "platform") : nil
            case .destination: row.destination != nil ? String(localized: "destination") : nil
            case .service, .trainNumber: row.service != nil ? String(localized: "train") : nil
            case .status: row.status != .unknown ? String(localized: "delay") : nil
            case .line: nil
            }
        }
        .reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        .joined(separator: ", ")
    }

    private func checks(_ row: BoardRow) -> [BoardCheck] {
        let line = row.line ?? plan?.line
        let status = line.flatMap { services.statusCache.status(for: $0) }
        let pinned = plan.flatMap { BoardPinStore.shared.pin(for: $0.id)?.platform }
        return BoardCrossCheck.evaluate(row: row, status: status, plan: plan, pinnedPlatform: pinned, now: Date())
    }

    static func note(for check: BoardCheck) -> (text: String, symbol: String, color: Color) {
        switch check {
        case .feedAgrees:
            return (String(localized: "Matches our live status."), "checkmark.seal.fill", Theme.green)
        case .boardShowsDelay(let minutes):
            if let minutes {
                return (String(localized: "The board shows \(minutes) min late; our live status says the line is running normally. Trust the board for this train."),
                        "exclamationmark.triangle.fill", Theme.amber)
            }
            return (String(localized: "The board shows a delay; our live status says the line is running normally. Trust the board for this train."),
                    "exclamationmark.triangle.fill", Theme.amber)
        case .feedShowsDelay(let minutes):
            if let minutes {
                return (String(localized: "Our live status shows the line \(minutes) min late; the board doesn't show it for this train yet."),
                        "clock.badge.exclamationmark.fill", Theme.amber)
            }
            return (String(localized: "Our live status shows delays on the line; the board doesn't show them for this train yet."),
                    "clock.badge.exclamationmark.fill", Theme.amber)
        case .delayDiffers(let board, let feed):
            return (String(localized: "The board says \(board) min late, our live status \(feed) min. The board is closer to your train."),
                    "arrow.left.arrow.right", Theme.amber)
        case .boardStopped:
            return (String(localized: "The board says this train isn't running. Listen for announcements or ask station staff."),
                    "xmark.octagon.fill", Theme.red)
        case .feedSuspended:
            return (String(localized: "Our live status says the line is suspended. Check with station staff before boarding."),
                    "xmark.octagon.fill", Theme.red)
        case .feedStale:
            return (String(localized: "Our live status is out of date, so this is from the board only."), "wifi.exclamationmark", Theme.secondaryInk)
        case .noFeed:
            return (String(localized: "No live status for this line, so this is from the board only."), "wifi.slash", Theme.secondaryInk)
        case .differentTrain(let planned, let board):
            return (String(localized: "Your plan leaves at \(planned.label); this train leaves at \(board.label)."),
                    "clock.arrow.2.circlepath", Theme.secondaryInk)
        case .otherLine(let board, let planLine):
            return (String(localized: "This train is on the \(board.localizedFullName); your plan is on the \(planLine.localizedFullName)."),
                    "arrow.triangle.branch", Theme.amber)
        case .platformChanged(let from, let to):
            return (String(localized: "Platform changed from \(from) to \(to)."), "signpost.right.and.left.fill", Theme.red)
        }
    }

    // MARK: Actions

    @ViewBuilder
    private func actions(_ row: BoardRow) -> some View {
        VStack(spacing: 12) {
            if let plan {
                Button {
                    confirmsUse = true
                } label: {
                    Label(savedNote ? String(localized: "Saved for today") : String(localized: "Use this for my plan"),
                          systemImage: savedNote ? "checkmark.circle.fill" : "pin.fill")
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(savedNote || (row.platform == nil && row.trainNumber == nil))
                .confirmationDialog("Use this train for today?", isPresented: $confirmsUse, titleVisibility: .visible) {
                    Button("Use for today") {
                        BoardPinStore.shared.save(BoardPin.make(planID: plan.id, row: row, now: Date(), calendar: .current))
                        savedNote = true
                    }
                } message: {
                    Text("Shows \(BoardCardText.groundedSummary(row, japanese: japanese)) on “\(plan.label)” today. Your plan and alarm stay as they are.")
                }
            }
            if let handoff = BoardNapHandoff.make(row: row, boardStationID: reading.stationID, plan: plan) {
                Button {
                    startNap(handoff)
                } label: {
                    Label(String(localized: "Nap until \(handoff.destinationName)"), systemImage: "moon.zzz.fill")
                }
                .buttonStyle(PrimaryButtonStyle(tint: row.line?.color ?? Theme.blue))
            }
        }
        .onChange(of: rowIndex) { _, _ in savedNote = false }
    }

    /// Fills the nap setup with this ride (the nap view reads the same keys) and opens it.
    private func startNap(_ handoff: BoardNapHandoff) {
        let defaults = UserDefaults.standard
        defaults.set(handoff.line.rawValue, forKey: "nap.lastLine")
        defaults.set(handoff.fromID, forKey: "nap.lastFrom")
        defaults.set(handoff.toID, forKey: "nap.lastTo")
        defaults.set(handoff.allStations, forKey: "nap.lastAllStations")
        showNap = true
    }

    // MARK: Other rows

    private var noTrainCard: some View {
        VStack(spacing: 8) {
            Text("No train to pick yet")
                .font(.system(.headline, design: .rounded))
                .foregroundStyle(Theme.ink)
            Text("All the trains we read have left or are cancelled. Tap one below, or scan again.")
                .font(.system(.footnote, design: .rounded))
                .foregroundStyle(Theme.secondaryInk)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .card()
    }

    private var otherDepartures: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("On the board")
                .font(.system(.headline, design: .rounded))
                .foregroundStyle(Theme.ink)
                .accessibilityAddTraits(.isHeader)
            ForEach(reading.rows.indices, id: \.self) { index in
                let item = reading.rows[index]
                Button {
                    chosenRow = index
                } label: {
                    HStack(spacing: 10) {
                        Text(item.time?.label ?? "—")
                            .font(.system(.subheadline, design: .rounded, weight: .bold))
                            .monospacedDigit()
                            .frame(minWidth: 48, alignment: .leading)
                        Text(BoardCardText.summary(item, japanese: japanese))
                            .font(.system(.subheadline, design: .rounded))
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                        if index == rowIndex {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.green)
                        }
                    }
                    .foregroundStyle(item.status == .cancelled ? Theme.secondaryInk : Theme.ink)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(index == rowIndex ? .isSelected : [])
                if index != reading.rows.indices.last { Divider() }
            }
        }
        .card()
    }
}
