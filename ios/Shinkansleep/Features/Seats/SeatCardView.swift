//
//  SeatCardView.swift
//  Shinkansleep — Features/Seats
//
//  Wave 2 (seats), docs/WAVE2.md §6: the sleep-seat planner on Home.
//
//  - `SeatCardView`: on each plan card, a little train pulls in car by car; each car is filled
//    up to its seat odds, the suggested car rides a bit higher with sleepy "z"s (sleep) or a
//    walking figure (fast exit), and a door marks the car that stops by the exit. Under it:
//    "Car 3: 60% chance of a seat, stops by the Karasuma exit".
//  - `SeatDecisionLine`: the same headline as one line in the decision card.
//  - `SeatSettingsSection`: the sleep / fast exit preference.
//
//  Numbers come from `SeatPlanner` (the server's odds); nothing here can touch an alarm.
//

import SwiftUI

// MARK: - Plan card

struct SeatCardView: View {
    var plan: TrainPlan

    private var store: SeatStore { SeatStore.shared }
    private var japanese: Bool { AppLanguage.isJapanese }

    var body: some View {
        Group {
            if plan.isEnabled, let result = store.choice(for: plan) {
                content(answer: result.answer, choice: result.choice)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .task(id: SeatPlanner.query(for: plan, after: Date(), calendar: .current)) {
            await store.load(plan: plan)
        }
    }

    private func content(answer: SeatsAnswer, choice: SeatChoice) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SeatCarStrip(cars: answer.cars, chosen: choice.car, exitCar: answer.exitCar?.car,
                         tint: plan.line.color, preference: store.preference)
            Label {
                Text(SeatPlanner.headline(choice, japanese: japanese))
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: store.preference == .sleep ? "moon.zzz.fill" : "figure.walk.motion")
                    .foregroundStyle(plan.line.color)
            }
            .font(.system(.footnote, design: .rounded, weight: .semibold))
            .foregroundStyle(Theme.ink)
            if let tradeOff = SeatPlanner.tradeOff(choice, japanese: japanese) {
                Text(tradeOff)
                    .font(.system(.caption, design: .rounded))
                    .foregroundStyle(Theme.secondaryInk)
            } else if answer.usesRiderReports {
                Label("Riders' reports helped", systemImage: "person.2.fill")
                    .font(.system(.caption, design: .rounded))
                    .foregroundStyle(Theme.secondaryInk)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(plan.line.color.opacity(0.08), in: .rect(cornerRadius: 14))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("seatCard")
    }
}

// MARK: - Decision card line

/// "Car 3: 60% chance of a seat, stops by the Karasuma exit", for the decision card.
struct SeatDecisionLine: View {
    var plan: TrainPlan

    private var store: SeatStore { SeatStore.shared }

    var body: some View {
        Group {
            if let result = store.choice(for: plan) {
                Label {
                    Text(SeatPlanner.headline(result.choice, japanese: AppLanguage.isJapanese))
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "chair.fill")
                        .foregroundStyle(plan.line.color)
                }
                .font(.system(.subheadline, design: .rounded, weight: .semibold))
                .foregroundStyle(Theme.ink)
                .accessibilityIdentifier("seatDecisionLine")
            }
        }
        .task(id: SeatPlanner.query(for: plan, after: Date(), calendar: .current)) {
            await store.load(plan: plan)
        }
    }
}

// MARK: - The little train

/// A row of cars, left to right from car 1. Each car fills up to its seat odds; the chosen car
/// rides higher with a mood glyph above; the exit car gets a door below. Decorative: the text
/// next to it says the same thing for VoiceOver.
struct SeatCarStrip: View {
    var cars: [SeatCarOdds]
    var chosen: Int
    var exitCar: Int?
    var tint: Color
    var preference: SeatPreference

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    // Not `private`: keeps the memberwise init internal.
    @ScaledMetric(relativeTo: .footnote) var carWidth: CGFloat = 15
    @ScaledMetric(relativeTo: .footnote) var carHeight: CGFloat = 22
    @State var arrived = false

    var body: some View {
        HStack(alignment: .bottom, spacing: max(2, carWidth * 0.18)) {
            ForEach(Array(cars.enumerated()), id: \.element.car) { index, car in
                cell(car, isFirst: index == 0)
                    .offset(x: arrived || reduceMotion ? 0 : 220)
                    .opacity(arrived || reduceMotion ? 1 : 0)
                    .animation(reduceMotion ? nil
                               : .spring(duration: 0.7, bounce: 0.25).delay(Double(cars.count - index) * 0.03),
                               value: arrived)
            }
        }
        .padding(.top, carHeight * 0.9)
        .padding(.bottom, exitCar == nil ? 0 : carHeight * 0.55)
        .onAppear { arrived = true }
        .sensoryFeedback(.selection, trigger: chosen)
        .accessibilityHidden(true)
    }

    private func cell(_ car: SeatCarOdds, isFirst: Bool) -> some View {
        let isChosen = car.car == chosen
        let p = min(1, max(0, car.pSeat.isFinite ? car.pSeat : 0))
        let shape = UnevenRoundedRectangle(topLeadingRadius: isFirst ? carWidth * 0.6 : 4,
                                           bottomLeadingRadius: 3, bottomTrailingRadius: 3,
                                           topTrailingRadius: 4)
        return shape
            .fill(Color.white)
            .overlay(alignment: .bottom) {
                // Seat odds as a "fill level".
                Rectangle()
                    .fill(tint.opacity(isChosen ? 0.95 : 0.4))
                    .frame(height: carHeight * p)
            }
            .clipShape(shape)
            .overlay { shape.stroke(tint.opacity(isChosen ? 1 : 0.5), lineWidth: isChosen ? 2 : 1) }
            .frame(width: carWidth, height: carHeight)
            .overlay(alignment: .top) {
                if isChosen { mood.offset(y: -carHeight * 0.85) }
            }
            .overlay(alignment: .bottom) {
                if car.car == exitCar {
                    Image(systemName: "door.left.hand.open")
                        .font(.system(size: carHeight * 0.42, weight: .bold))
                        .foregroundStyle(Theme.green)
                        .offset(y: carHeight * 0.55)
                }
            }
            .offset(y: isChosen && !reduceMotion ? -3 : 0)
            .shadow(color: isChosen ? tint.opacity(0.35) : .clear, radius: 4, y: 2)
    }

    @ViewBuilder
    private var mood: some View {
        switch preference {
        case .sleep:
            SleepyZsView(fontSize: carHeight * 0.32, drift: 1)
        case .fastExit:
            Image(systemName: "figure.walk.motion")
                .font(.system(size: carHeight * 0.5, weight: .bold))
                .foregroundStyle(tint)
                .symbolEffect(.bounce, options: .repeat(2), value: arrived)
        }
    }
}

// MARK: - Settings

/// "Seat planner": nap on the way (seat odds first) or be first off (car by the exit).
struct SeatSettingsSection: View {
    private var store: SeatStore { SeatStore.shared }

    var body: some View {
        Section {
            Picker("Car choice", selection: Binding(get: { store.preference }, set: { store.preference = $0 })) {
                Text("Sleep").tag(SeatPreference.sleep)
                Text("Fast exit").tag(SeatPreference.fastExit)
            }
            .pickerStyle(.segmented)
        } header: {
            Text("Seat planner")
        } footer: {
            Text("Sleep picks the car where you're most likely to get a seat. Fast exit picks the car that stops by the exit, even if you might stand. Seat odds come from station surveys and riders' reports.")
        }
    }
}
