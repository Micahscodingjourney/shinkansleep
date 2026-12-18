//
//  SeatReportCard.swift
//  Shinkansleep — Features/Seats
//
//  Wave 2 (seats), docs/WAVE2.md §6: after the ride, one tap — "Got a seat" or "Standing" —
//  sharpens tomorrow's seat odds for everyone on that line. Shown on Home from the first
//  train's arrival for 3 hours, once per ride (answering or closing it both count).
//  The car defaults to the one we suggested; the user can change it or say "Not sure".
//
//  Sends only the line, the two stations, the departure time, the car and the anonymous
//  per-install reporter id. Nothing here can touch an alarm.
//

import SwiftUI

struct SeatReportCard: View {
    @Environment(AppServices.self) private var services
    @Environment(ExperienceStore.self) private var experience
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // Not `private`: keeps the memberwise init internal (HomeView builds this card).
    @State var car: Int? = nil
    @State var carRideKey: String? = nil
    @State var sending = false
    @State var outcome: SeatStore.ReportOutcome? = nil

    private var store: SeatStore { SeatStore.shared }

    private struct Pending {
        var plan: TrainPlan
        var ride: SeatQuery
        var key: String
    }

    var body: some View {
        TimelineView(.everyMinute) { context in
            Group {
                if let outcome {
                    thanks(outcome)
                        .transition(reduceMotion ? .opacity : .scale(scale: 0.9).combined(with: .opacity))
                } else if let pending = pending(now: context.date) {
                    card(pending)
                        .transition(reduceMotion ? .opacity : .move(edge: .leading).combined(with: .opacity))
                }
            }
        }
        .animation(reduceMotion ? nil : .spring(duration: 0.45, bounce: 0.3), value: outcome)
        .task(id: outcome) {
            guard outcome != nil else { return }
            try? await Task.sleep(for: .seconds(4))
            outcome = nil
        }
        // This card is always in Home's stack (the TimelineView exists even when it shows
        // nothing), so it also loads the seat odds the plan cards and the decision card show.
        .task(id: upcomingRides) {
            for plan in services.planStore.enabledPlans {
                await store.load(plan: plan, calendar: services.refresh.calendar)
            }
        }
    }

    /// The next ride of every plan; a change (new plan, next day) reloads the odds.
    private var upcomingRides: [SeatQuery] {
        let now = Date()
        return services.planStore.enabledPlans.compactMap {
            SeatPlanner.query(for: $0, after: now, calendar: services.refresh.calendar)
        }
    }

    private func pending(now: Date) -> Pending? {
        let calendar = services.refresh.calendar
        for plan in services.planStore.plans where plan.isEnabled {
            if let ride = store.pendingRide(for: plan, now: now, calendar: calendar) {
                return Pending(plan: plan, ride: ride, key: SeatPlanner.rideKey(planID: plan.id, departure: ride.at))
            }
        }
        return nil
    }

    // MARK: Question

    private func card(_ pending: Pending) -> some View {
        let tint = pending.plan.line.color
        let cars = carChoices(for: pending.ride)
        let selected = carRideKey == pending.key ? car : store.suggestedCar(for: pending.ride)
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                ZStack {
                    Circle().fill(tint.opacity(0.12))
                    Image(systemName: "tram.fill")
                        .font(.system(.title3, design: .rounded, weight: .bold))
                        .foregroundStyle(tint)
                }
                .frame(width: 44, height: 44)
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("How was the ride?")
                        .font(.system(.headline, design: .rounded, weight: .bold))
                        .foregroundStyle(Theme.ink)
                    Text("\(pending.plan.routeLabel) · \(pending.ride.at.formatted(date: .omitted, time: .shortened))")
                        .font(.system(.subheadline, design: .rounded))
                        .foregroundStyle(Theme.secondaryInk)
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
                Button {
                    store.dismiss(planID: pending.plan.id, ride: pending.ride)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(.title3, design: .rounded))
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(Theme.secondaryInk)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(.rect)
                }
                .accessibilityLabel("Not now")
            }

            Menu {
                Picker("Car", selection: Binding(get: { selected }, set: { car = $0; carRideKey = pending.key })) {
                    Text("Not sure").tag(Int?.none)
                    ForEach(cars, id: \.self) { n in
                        Text("Car \(n)").tag(Int?.some(n))
                    }
                }
            } label: {
                Label(selected.map { String(localized: "Car \($0)") } ?? String(localized: "Which car?"),
                      systemImage: "chevron.up.chevron.down")
                    .font(.system(.subheadline, design: .rounded, weight: .semibold))
                    .foregroundStyle(tint)
            }
            .accessibilityHint("The car you rode in")

            HStack(spacing: 10) {
                answerButton(.seat, pending: pending, car: selected)
                answerButton(.standing, pending: pending, car: selected)
            }

            Text("One tap makes tomorrow's seat odds better for everyone on this line.")
                .font(.system(.caption, design: .rounded))
                .foregroundStyle(Theme.secondaryInk)
        }
        .card()
        .overlay(alignment: .leading) {
            UnevenRoundedRectangle(topLeadingRadius: Theme.cornerRadius, bottomLeadingRadius: Theme.cornerRadius)
                .fill(tint)
                .frame(width: 8)
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("seatReportCard")
    }

    private func answerButton(_ kind: SeatReportKind, pending: Pending, car: Int?) -> some View {
        let isSeat = kind == .seat
        return Button {
            send(kind, pending: pending, car: car)
        } label: {
            Label(isSeat ? "Got a seat" : "Standing", systemImage: isSeat ? "chair.fill" : "figure.stand")
                .font(.system(.headline, design: .rounded, weight: .bold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, minHeight: 48)
                .background(isSeat ? Theme.green : Theme.amber, in: .capsule)
        }
        .trainTapStyle()
        .disabled(sending)
    }

    private func carChoices(for ride: SeatQuery) -> [Int] {
        if let cars = store.answer(for: ride)?.cars.map(\.car), !cars.isEmpty { return cars }
        return ride.line.isShinkansen ? [1, 2, 3] : Array(1...10)
    }

    private func send(_ kind: SeatReportKind, pending: Pending, car: Int?) {
        guard !sending else { return }
        sending = true
        Task {
            let result = await store.report(kind, planID: pending.plan.id, ride: pending.ride, car: car,
                                            deviceID: experience.reporterID)
            sending = false
            if case .sent = result { Haptics.success() }
            outcome = result
        }
    }

    // MARK: Thanks

    @ViewBuilder
    private func thanks(_ outcome: SeatStore.ReportOutcome) -> some View {
        HStack(spacing: 14) {
            switch outcome {
            case .sent(.seat):
                ZStack {
                    Image(systemName: "chair.fill")
                        .font(.system(.title2, design: .rounded, weight: .bold))
                        .foregroundStyle(Theme.green)
                    SleepyZsView(fontSize: 11, drift: 1)
                        .offset(x: 10, y: -6)
                }
                .frame(width: 44, height: 44)
                Text("Nice nap spot! Thanks, your report helps tomorrow's odds.")
            case .sent(.standing):
                StrapSwing(tint: Theme.amber)
                    .frame(width: 44, height: 44)
                Text("Thanks for the report. We'll steer you to a better car.")
            case .tooSoon(let minutes):
                Image(systemName: "clock.fill").foregroundStyle(Theme.amber)
                Text("You can report again in \(minutes) min.")
            case .failed:
                Image(systemName: "wifi.exclamationmark").foregroundStyle(Theme.secondaryInk)
                Text("Couldn't send the report.")
            }
        }
        .font(.system(.subheadline, design: .rounded, weight: .semibold))
        .foregroundStyle(Theme.ink)
        .card()
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("seatReportThanks")
    }
}

/// A hanging strap (吊り革) swinging gently, for "Standing". Still with Reduce Motion.
private struct StrapSwing: View {
    var tint: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            let angle = reduceMotion ? 0 : sin(t * 2.6) * 14
            VStack(spacing: 0) {
                Capsule().fill(tint.opacity(0.6)).frame(width: 3, height: 14)
                Circle().stroke(tint, lineWidth: 4).frame(width: 18, height: 18)
            }
            .rotationEffect(.degrees(angle), anchor: .top)
        }
        .accessibilityHidden(true)
    }
}
