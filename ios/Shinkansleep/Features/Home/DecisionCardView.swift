//
//  DecisionCardView.swift
//  Shinkansleep — Features/Home
//
//  Wave 1 (decide), docs/WAVE1.md §5 B: "Will you make it?" A departure-board card that
//  shows the journey's on-time odds and the ranked choices from `DecisionAdvisor` — stay,
//  leave N min earlier, or plan on a later train — each with its odds and a why built from
//  numbers. Shown only for journeys with a connection or an arrive-by time that are not all
//  clear (odds below 90 % or a live delay on any leg).
//
//  Safety: "Leave earlier" proposes an *earlier* one-off alarm through the same confirm path
//  as Ask (`ProposedAction.setOneOffWake` → `AskService.confirm`, with Undo). The proposed
//  time is always before both the scheduled alarm and the normal wake. Nothing here ever
//  moves an alarm later; "later train" is advice only.
//
//  Also: `LatenessWeightSection`, the Settings row for the lateness weight (default 0.7).
//

import SwiftUI

struct DecisionCardView: View {
    @Environment(AppServices.self) private var services
    @Environment(IntelligenceCoordinator.self) private var intelligence
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var pending: PendingEarlier?
    @State private var confirmation: Confirmation?
    @State private var showsWhy = false

    private var monitor: JourneyOddsMonitor { JourneyOddsMonitor.shared }
    private var calendar: Calendar { services.refresh.calendar }
    private var japanese: Bool { JourneyOddsMonitor.japanese }

    var body: some View {
        // Re-evaluated every minute so the card leaves on time after the journey.
        TimelineView(.everyMinute) { context in
            if let report = monitor.cardReport(now: context.date) {
                card(report, options: monitor.options(for: report, calendar: calendar, japanese: japanese),
                     now: context.date)
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
            } else if let confirmation {
                confirmationBanner(confirmation)
            }
        }
        .animation(reduceMotion ? nil : .spring(duration: 0.45, bounce: 0.25),
                   value: monitor.reports.values.map(\.odds.pOnTime))
        .confirmationDialog(pending?.title ?? "", isPresented: isConfirming, titleVisibility: .visible,
                            presenting: pending) { pending in
            Button(pending.confirmLabel) { confirm(pending) }
            Button("Cancel", role: .cancel) { self.pending = nil }
        } message: { pending in
            Text(pending.message)
        }
    }

    private var isConfirming: Binding<Bool> {
        Binding(get: { pending != nil }, set: { if !$0 { pending = nil } })
    }

    // MARK: Card

    private func card(_ report: JourneyOddsMonitor.Report, options: [DecisionOption], now: Date) -> some View {
        let tint = Self.tint(for: report.odds.pOnTime)
        let stay = options.first(where: \.isStay)
        return VStack(alignment: .leading, spacing: 14) {
            header(report, tint: tint)

            if let stay {
                Text(stay.why)
                    .font(.system(.subheadline, design: .rounded))
                    .foregroundStyle(Theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // Wave 2 (seats): "Car 3: 60% chance of a seat, stops by the Karasuma exit".
            SeatDecisionLine(plan: report.plan)

            if options.count > 1 {
                VStack(spacing: 8) {
                    ForEach(Array(options.enumerated()), id: \.element.id) { index, option in
                        OptionRow(option: option, isBest: index == 0, japanese: japanese,
                                  action: action(for: option, report: report, now: now))
                    }
                }
            }

            if let confirmation, confirmation.planID == report.plan.id {
                confirmationBanner(confirmation)
            }

            Text(japanese
                 ? "確率は端末上で計算しています。アラームが遅くなることはありません。"
                 : "Odds are worked out on your iPhone. This card can only make your alarm earlier, never later.")
                .font(.system(.caption, design: .rounded))
                .foregroundStyle(Theme.secondaryInk)
        }
        .card()
        .overlay(alignment: .top) {
            // The blue Shinkansen stripe along the top of the card.
            Capsule()
                .fill(tint.gradient)
                .frame(height: 4)
                .padding(.horizontal, 28)
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("decisionCard")
    }

    private func header(_ report: JourneyOddsMonitor.Report, tint: Color) -> some View {
        let percent = DecisionWhy.percent(report.odds.pOnTime)
        return HStack(alignment: .center, spacing: 14) {
            OddsBoard(percent: percent, tint: tint)
            VStack(alignment: .leading, spacing: 4) {
                Label(japanese ? "間に合う？" : "Will you make it?", systemImage: Self.symbol(for: report.odds.pOnTime))
                    .font(.system(.headline, design: .rounded, weight: .bold))
                    .foregroundStyle(tint)
                Text(report.plan.label)
                    .font(.system(.subheadline, design: .rounded, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(2)
                if let line = DecisionAdvisor.weakestLegLine(odds: report.odds, legs: report.journey.legs) {
                    LineWeakSpot(line: line, japanese: japanese)
                }
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(japanese
            ? Text("\(report.plan.label)、間に合う確率\(percent)パーセント")
            : Text("\(report.plan.label): \(percent) percent chance you make it"))
    }

    private func confirmationBanner(_ confirmation: Confirmation) -> some View {
        HStack(spacing: 10) {
            Label(confirmation.text, systemImage: "checkmark.circle.fill")
                .font(.system(.subheadline, design: .rounded, weight: .semibold))
                .foregroundStyle(Theme.green)
            Spacer(minLength: 4)
            if confirmation.canUndo, intelligence.ask?.canUndo == true {
                Button(japanese ? "元に戻す" : "Undo") { undo(confirmation) }
                    .font(.system(.subheadline, design: .rounded, weight: .bold))
                    .tint(Theme.blue)
            }
        }
        .padding(12)
        .background(Theme.green.opacity(0.1), in: .rect(cornerRadius: 14))
    }

    // MARK: Actions

    /// "Set alarm 5:50" for leave-earlier before the alarm rings; advice only otherwise.
    private func action(for option: DecisionOption, report: JourneyOddsMonitor.Report, now: Date) -> OptionRow.Action? {
        guard case .leaveEarlier(let minutes) = option.kind, report.room.viaAlarm,
              intelligence.ask != nil else { return nil }
        let wake = DecisionAdvisor.earlierWake(alarmAt: report.alarmAt, normalWake: report.occurrence,
                                               minutes: minutes, calendar: calendar)
        let parts = calendar.dateComponents([.hour, .minute], from: wake)
        let proposal = ProposedAction.setOneOffWake(planID: report.plan.id, date: report.occurrence,
                                                    hour: parts.hour ?? 0, minute: parts.minute ?? 0)
        guard case .success = proposal.validate(plans: services.planStore.plans, now: now, calendar: calendar) else {
            return nil
        }
        let clock = SmartWakeWindow.clock(wake, calendar)
        let pending = PendingEarlier(proposal: proposal, planID: report.plan.id, occurrence: report.occurrence,
                                     minutes: minutes, through: option.shiftedThroughLeg ?? 0, clock: clock,
                                     percent: DecisionWhy.percent(option.pOnTime), japanese: japanese)
        return OptionRow.Action(label: japanese ? "\(clock)に起こして" : "Wake me at \(clock)") {
            Haptics.tap()
            self.pending = pending
        }
    }

    private func confirm(_ pending: PendingEarlier) {
        self.pending = nil
        // Record first: the refresh inside `confirm` then already assumes the earlier train.
        monitor.recordLeaveEarlier(planID: pending.planID, occurrence: pending.occurrence,
                                   minutes: pending.minutes, through: pending.through)
        Task {
            let ok = await intelligence.ask?.confirm(pending.proposal) ?? false
            if ok {
                Haptics.success()
                confirmation = Confirmation(planID: pending.planID, occurrence: pending.occurrence, canUndo: true,
                                            text: japanese ? "アラームを\(pending.clock)にしました。" : "Alarm set to \(pending.clock).")
            } else {
                monitor.clearLeaveEarlier(planID: pending.planID, occurrence: pending.occurrence)
                Haptics.warning()
                confirmation = Confirmation(planID: pending.planID, occurrence: pending.occurrence, canUndo: false,
                                            text: japanese ? "この変更はもう使えません。" : "That change is no longer possible.")
            }
        }
    }

    private func undo(_ confirmation: Confirmation) {
        monitor.clearLeaveEarlier(planID: confirmation.planID, occurrence: confirmation.occurrence)
        Task {
            await intelligence.ask?.undo()
            self.confirmation = Confirmation(planID: confirmation.planID, occurrence: confirmation.occurrence,
                                             canUndo: false,
                                             text: japanese ? "元に戻しました。" : "Restored your alarm.")
        }
    }

    // MARK: Style

    static func tint(for pOnTime: Double) -> Color {
        switch pOnTime {
        case 0.9...: Theme.green
        case 0.7..<0.9: Theme.amber
        default: Theme.red
        }
    }

    static func symbol(for pOnTime: Double) -> String {
        switch pOnTime {
        case 0.9...: "checkmark.seal.fill"
        case 0.7..<0.9: "exclamationmark.triangle.fill"
        default: "exclamationmark.octagon.fill"
        }
    }
}

// MARK: - Pieces

private struct PendingEarlier: Equatable {
    var proposal: ProposedAction
    var planID: UUID
    var occurrence: Date
    var minutes: Int
    var through: Int
    var clock: String
    var percent: Int
    var japanese: Bool

    var title: String {
        japanese ? "\(minutes)分早く出発しますか？" : "Leave \(minutes) min earlier?"
    }

    var message: String {
        japanese
            ? "今朝だけアラームを\(clock)にします。間に合う確率は\(percent)%になります。あとで元に戻せます。"
            : "Your alarm rings at \(clock) this once, for \(percent)% odds. You can undo this."
    }

    var confirmLabel: String { japanese ? "\(clock)に設定" : "Set alarm to \(clock)" }
}

private struct Confirmation: Equatable {
    var planID: UUID
    var occurrence: Date
    var canUndo: Bool
    var text: String
}

/// The odds on a mini split-flap board ("72%").
private struct OddsBoard: View {
    var percent: Int
    var tint: Color
    @ScaledMetric(relativeTo: .title) private var fontSize: CGFloat = 30

    init(percent: Int, tint: Color) {
        self.percent = percent
        self.tint = tint
    }

    var body: some View {
        VStack(spacing: 2) {
            SplitFlapDisplay("\(percent)%", fontSize: fontSize, textColor: .white,
                             tileColor: TrainPalette.boardTile, stagger: 0.06, cyclesThroughDigits: true,
                             haptics: false)
            Text("ON TIME")
                .font(.system(.caption2, design: .monospaced, weight: .bold))
                .foregroundStyle(tint)
        }
        .accessibilityHidden(true)
    }
}

/// "Weak spot: Yamanote" chip in the line's colour.
private struct LineWeakSpot: View {
    var line: ShinkansenLine
    var japanese: Bool

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "arrow.triangle.swap")
                .accessibilityHidden(true)
            Text(japanese ? "要注意: \(line.japaneseName)への乗り換え" : "Weak spot: change to \(line.englishName)")
                .lineLimit(2)
        }
        .font(.system(.caption, design: .rounded, weight: .bold))
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(line.color.opacity(0.15), in: .capsule)
        .foregroundStyle(line.color)
    }
}

/// One ranked choice: a little ticket with its odds bar.
private struct OptionRow: View {
    struct Action {
        var label: String
        var perform: () -> Void
    }

    var option: DecisionOption
    var isBest: Bool
    var japanese: Bool
    var action: Action?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shownOdds: Double = 0

    init(option: DecisionOption, isBest: Bool, japanese: Bool, action: Action?) {
        self.option = option
        self.isBest = isBest
        self.japanese = japanese
        self.action = action
    }

    private var tint: Color { DecisionCardView.tint(for: option.pOnTime) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: symbol)
                    .foregroundStyle(Theme.blue)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.system(.subheadline, design: .rounded, weight: .bold))
                    .foregroundStyle(Theme.ink)
                if isBest {
                    Text(japanese ? "おすすめ" : "Best bet")
                        .font(.system(.caption2, design: .rounded, weight: .heavy))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Theme.green, in: .capsule)
                        .foregroundStyle(.white)
                }
                Spacer(minLength: 4)
                Text(verbatim: "\(DecisionWhy.percent(option.pOnTime))%")
                    .font(.system(.headline, design: .rounded, weight: .heavy).monospacedDigit())
                    .foregroundStyle(tint)
            }
            OddsTrack(value: shownOdds, tint: tint)
                .frame(height: 8)
                .accessibilityHidden(true)
            if !option.isStay {
                Text(option.why)
                    .font(.system(.footnote, design: .rounded))
                    .foregroundStyle(Theme.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if option.expectedLateMinutes > 0 {
                Text(japanese ? "平均の遅れ: 約\(option.expectedLateMinutes)分" : "Average lateness: about \(option.expectedLateMinutes) min")
                    .font(.system(.caption, design: .rounded))
                    .foregroundStyle(Theme.secondaryInk)
            }
            if let action {
                Button(action: action.perform) {
                    Label(action.label, systemImage: "alarm.fill")
                        .font(.system(.subheadline, design: .rounded, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Theme.blue, in: .capsule)
                }
                .trainTapStyle(haptics: false)
                .accessibilityHint(japanese ? "確認のあと、アラームを早めます" : "Asks before moving your alarm earlier")
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(isBest ? Theme.cream : Theme.cream.opacity(0.5), in: .rect(cornerRadius: 16))
        .overlay {
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(isBest ? tint.opacity(0.6) : .clear, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
        }
        .accessibilityElement(children: .combine)
        .onAppear { animate(to: option.pOnTime) }
        .onChange(of: option.pOnTime) { _, value in animate(to: value) }
    }

    private func animate(to value: Double) {
        if reduceMotion {
            shownOdds = value
        } else {
            withAnimation(.spring(duration: 0.8, bounce: 0.3)) { shownOdds = value }
        }
    }

    private var symbol: String {
        switch option.kind {
        case .stay: "tram.fill"
        case .leaveEarlier: "figure.walk.departure"
        case .laterTrain: "clock.arrow.circlepath"
        }
    }

    private var title: String {
        switch option.kind {
        case .stay:
            japanese ? "予定どおり" : "Stick with the plan"
        case .leaveEarlier(let minutes):
            japanese ? "\(minutes)分早く出発" : "Leave \(minutes) min earlier"
        case .laterTrain(let minutes):
            japanese ? "\(minutes)分後の列車にする" : "Take a later train (+\(minutes) min)"
        }
    }
}

/// A rail with a tiny Shinkansen nose at the odds point.
private struct OddsTrack: View {
    var value: Double
    var tint: Color

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let x = width * min(1, max(0, value))
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.secondaryInk.opacity(0.15))
                Capsule().fill(tint.gradient).frame(width: max(proxy.size.height, x))
                Image(systemName: "tram.fill")
                    .font(.system(size: proxy.size.height * 1.4))
                    .foregroundStyle(Theme.blue)
                    .offset(x: max(0, x - proxy.size.height * 1.6))
            }
        }
    }
}

// MARK: - Settings

/// Settings: how much being late matters compared with waiting (0...1, default 0.7).
struct LatenessWeightSection: View {
    @Environment(AppServices.self) private var services
    private var monitor: JourneyOddsMonitor { JourneyOddsMonitor.shared }
    private var japanese: Bool { JourneyOddsMonitor.japanese }

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Slider(value: Binding(get: { monitor.latenessWeight },
                                      set: { monitor.setLatenessWeight(($0 * 10).rounded() / 10) }),
                       in: 0...1, step: 0.1) {
                    Text(japanese ? "遅刻の重み" : "Lateness weight")
                } minimumValueLabel: {
                    Image(systemName: "hourglass")
                        .accessibilityLabel(japanese ? "待つのが嫌" : "Hate waiting")
                } maximumValueLabel: {
                    Image(systemName: "figure.run")
                        .accessibilityLabel(japanese ? "遅れるのが嫌" : "Hate being late")
                } onEditingChanged: { editing in
                    // The Live Activity's suggestion follows the new weight right away.
                    if !editing { Task { await services.platform.platformSettingsChanged() } }
                }
                .tint(Theme.blue)
                .accessibilityValue(Text(monitor.latenessWeight, format: .percent.precision(.fractionLength(0))))
                Text(label)
                    .font(.system(.footnote, design: .rounded, weight: .semibold))
                    .foregroundStyle(Theme.ink)
            }
        } header: {
            Text(japanese ? "乗り換えの判断" : "Connection advice")
        } footer: {
            Text(japanese
                 ? "乗り換えや到着時刻がある旅で、早めに出る・後の列車にするといった提案の優先度を決めます。アラームが自動で遅くなることはありません。"
                 : "For trips with a change or an arrive-by time, this decides how strongly we suggest leaving earlier or taking a later train. It never moves your alarm later.")
        }
    }

    private var label: String {
        let weight = monitor.latenessWeight
        switch weight {
        case ..<0.35: return japanese ? "待ち時間を減らしたい" : "Keep waiting short"
        case ..<0.65: return japanese ? "バランス重視" : "Balanced"
        case ..<0.9: return japanese ? "遅刻はなるべく避けたい（標準）" : "Rather not be late (default)"
        default: return japanese ? "絶対に遅刻したくない" : "Never late, whatever it takes"
        }
    }
}

#Preview("Lateness setting") {
    Form { LatenessWeightSection() }
        .environment(AppServices.shared)
}
