//
//  EveningCardView.swift
//  Shinkansleep — Features/Evening
//
//  Wave 2 (evening): the Home card from 21:00 for an evening plan active tonight:
//  "Last train tonight 23:41, leave by 23:20", the chain of trains, and the live note when a
//  delay moved it earlier. Hidden outside the evening, without an evening plan, or when the
//  server has no timetable for the stations (fail soft).
//

import SwiftUI

struct EveningCardView: View {
    @Environment(AppServices.self) private var services
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var guardian: EveningGuardian { EveningGuardian.shared }
    private var calendar: Calendar { services.refresh.calendar }

    var body: some View {
        TimelineView(.everyMinute) { context in
            if let item = guardian.cardItem(now: context.date), !item.tonight.isHome {
                card(plan: item.plan, tonight: item.tonight, now: context.date)
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? nil : .spring(duration: 0.45, bounce: 0.2),
                   value: guardian.tonight.values.map(\.fetchedAt))
        .task {
            // Ticks while Home is on screen; the guardian throttles its own fetches.
            while !Task.isCancelled {
                await guardian.refresh()
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    // MARK: Card

    @ViewBuilder
    private func card(plan: TrainPlan, tonight: EveningGuardian.Tonight, now: Date) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "moon.stars.fill")
                    .foregroundStyle(Theme.blue)
                    .accessibilityHidden(true)
                Text("Last train home")
                    .font(.system(.headline, design: .rounded))
                    .foregroundStyle(Theme.secondaryInk)
                Spacer()
                Text(plan.routeLabel)
                    .font(.system(.footnote, design: .rounded, weight: .semibold))
                    .foregroundStyle(Theme.secondaryInk)
                    .lineLimit(1)
            }

            if let connection = tonight.connection,
               let state = EveningPlanner.cardState(connection: connection, walkMinutes: tonight.walkMinutes, now: now) {
                headline(state)
                legs(connection)
                if let note = liveNote(connection) {
                    Label(note, systemImage: "exclamationmark.triangle.fill")
                        .font(.system(.footnote, design: .rounded))
                        .foregroundStyle(Theme.amber)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text("\(tonight.walkMinutes) min walk to \(LastTrain.stationName(connection.from)). Times from the official timetable, adjusted for live delays.")
                    .font(.system(.caption, design: .rounded))
                    .foregroundStyle(Theme.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            } else if tonight.noConnection {
                Text("No train home tonight")
                    .font(.system(.title3, design: .rounded, weight: .bold))
                    .foregroundStyle(Theme.ink)
                Text("The last train has left, or a suspension leaves no way through. Check a taxi or a night bus.")
                    .font(.system(.subheadline, design: .rounded))
                    .foregroundStyle(Theme.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .card()
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("eveningCard")
    }

    @ViewBuilder
    private func headline(_ state: EveningPlanner.CardState) -> some View {
        switch state {
        case .upcoming(let lastTrain, let leaveAt, let minutesLeft):
            Text("Last train tonight \(clock(lastTrain)), leave by \(clock(leaveAt))")
                .font(.system(.title2, design: .rounded, weight: .bold))
                .foregroundStyle(Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
            Text(minutesLeft >= 60
                 ? String(localized: "\(minutesLeft / 60) h \(minutesLeft % 60) min until you need to leave")
                 : String(localized: "\(minutesLeft) min until you need to leave"))
                .font(.system(.subheadline, design: .rounded, weight: .semibold))
                .foregroundStyle(minutesLeft <= EveningPlanner.headsUpMinutes ? Theme.amber : Theme.green)
                .monospacedDigit()
        case .leaveNow(let lastTrain, _):
            Text("Leave now for the \(clock(lastTrain))")
                .font(.system(.title2, design: .rounded, weight: .bold))
                .foregroundStyle(Theme.red)
            Text("It's your last train home tonight.")
                .font(.system(.subheadline, design: .rounded, weight: .semibold))
                .foregroundStyle(Theme.ink)
        case .gone(let lastTrain):
            Text("The \(clock(lastTrain)) has left")
                .font(.system(.title2, design: .rounded, weight: .bold))
                .foregroundStyle(Theme.ink)
            Text("That was the last train tonight. Check a taxi or a night bus.")
                .font(.system(.subheadline, design: .rounded))
                .foregroundStyle(Theme.secondaryInk)
        }
    }

    private func legs(_ connection: LastTrainConnection) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(connection.legs.enumerated()), id: \.offset) { _, leg in
                HStack(spacing: 8) {
                    Circle()
                        .fill(leg.railLine?.color ?? Theme.secondaryInk)
                        .frame(width: 10, height: 10)
                        .accessibilityHidden(true)
                    Text(clock(leg.departs))
                        .font(.system(.subheadline, design: .rounded, weight: .bold))
                        .monospacedDigit()
                    Text("\(leg.railLine?.englishName ?? leg.line) · \(LastTrain.stationName(leg.from)) → \(LastTrain.stationName(leg.to))")
                        .font(.system(.subheadline, design: .rounded))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    if leg.delayMin > 0 {
                        Text("+\(leg.delayMin)")
                            .font(.system(.caption, design: .rounded, weight: .bold))
                            .foregroundStyle(Theme.amber)
                    }
                }
                .foregroundStyle(Theme.ink)
            }
        }
    }

    /// The live note: a moved connection first, then the server's sentence.
    private func liveNote(_ connection: LastTrainConnection) -> String? {
        if connection.live.lostConnection, let scheduled = connection.live.scheduledLeaveBy {
            return String(localized: "Delays moved your last connection earlier (it was \(clock(scheduled))).")
        }
        return connection.live.delayed ? connection.live.note : nil
    }

    private func clock(_ date: Date) -> String { SmartWakeWindow.clock(date, calendar) }
}

#Preview {
    EveningCardView()
        .padding()
        .environment(AppServices.shared)
}
