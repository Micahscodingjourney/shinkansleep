//
//  AskAgent.swift
//  Shinkansleep — Intelligence
//
//  Stage 3 of Ask (docs/AI.md 5.2): open questions go to a small tool-calling agent. The model
//  plans which read-only tools to call (plan, status, forecast, first event) and may *propose*
//  a change through `propose_change`, which only records a validated `ProposedAction` for the
//  confirm card: the agent can never change an alarm. Guard rails:
//  - tool budget (4 calls; the 5th throws, ending the turn),
//  - 6 s overall timeout,
//  - every tool result is also recorded as facts, and the final answer must pass
//    `NumberConsistencyChecker` against them (no invented numbers, lines, trains, promises).
//  Any failure → the deterministic help answer.
//

import Foundation
import FoundationModels

/// Collects what the tools returned, enforces the budget and holds the proposal.
actor AskToolRecorder {
    let budget: Int
    private(set) var calls: [String] = []
    private(set) var facts: FactSheet
    private(set) var proposal: ProposedAction?

    enum Failure: Error { case budgetExceeded }

    init(locale: String, budget: Int = 4) {
        self.budget = budget
        self.facts = FactSheet(locale: locale)
    }

    func begin(_ tool: String) throws {
        guard calls.count < budget else { throw Failure.budgetExceeded }
        calls.append(tool)
    }

    /// Adds facts without dropping earlier ones (several tools may report several values).
    func record(_ sheet: FactSheet) {
        facts.facts.append(contentsOf: sheet.facts)
    }

    func propose(_ action: ProposedAction) {
        proposal = action
    }
}

// MARK: - Tools

private func dayArgument(_ value: String) -> AskDay {
    switch value.lowercased() {
    case "today": .today
    case "tomorrow": .tomorrow
    default: .nextAlarm
    }
}

private func lineArgument(_ value: String?) -> ShinkansenLine? {
    guard let value, !value.isEmpty else { return nil }
    let key = value.lowercased().replacingOccurrences(of: " shinkansen", with: "")
    return ShinkansenLine.allCases.first {
        $0.rawValue.lowercased() == key || $0.englishName.lowercased() == key
            || TicketTextParser.normalize($0.englishName).lowercased() == key || $0.japaneseName == value
    }
}

private func clock(_ date: Date, _ calendar: Calendar) -> (hour: Int, minute: Int) {
    let parts = calendar.dateComponents([.hour, .minute], from: date)
    return (parts.hour ?? 0, parts.minute ?? 0)
}

private func hhmm(_ value: (hour: Int, minute: Int)) -> String {
    String(format: "%02d:%02d", value.hour, value.minute)
}

struct GetPlanTool: Tool {
    let name = "get_plan"
    let description = "The user's alarm and train for a day: normal and decided wake time, departure, line, train, reason."
    let snapshot: AskSnapshot
    let recorder: AskToolRecorder

    @Generable
    struct Arguments {
        @Guide(description: "today, tomorrow or next")
        var day: String
    }

    func call(arguments: Arguments) async throws -> String {
        try await recorder.begin(name)
        guard let target = snapshot.target(for: dayArgument(arguments.day)) else { return "No alarm that day." }
        let decision = snapshot.decision(for: target.plan, occurrence: target.occurrence)
        let facts = BriefingFactsBuilder.build(plan: target.plan, decision: decision, status: snapshot.statuses[target.plan.line],
                                               prediction: nil, firstEvent: nil, weather: nil, now: snapshot.now,
                                               calendar: snapshot.calendar, locale: snapshot.locale)
        await recorder.record(facts)
        let departure = WakePlanner.departureDate(for: target.plan, wakeDate: target.occurrence, calendar: snapshot.calendar)
        return """
        label: \(target.plan.label); line: \(target.plan.line.englishName) Shinkansen; train: \(target.plan.line.trainName); \
        from: \(target.plan.departureStation); normal wake: \(hhmm(clock(target.occurrence, snapshot.calendar))); \
        alarm: \(hhmm(clock(decision.wakeAt, snapshot.calendar))); extra sleep: \(decision.extraSleepMinutes) min; \
        departure: \(hhmm(clock(departure, snapshot.calendar))); prep: \(target.plan.prepMinutes) min; \
        reason: \(WakeOutcome.Reason(decision.reason).rawValue)
        """
    }
}

struct GetStatusTool: Tool {
    let name = "get_status"
    let description = "Current operating status of a Shinkansen line (the user's line if empty)."
    let snapshot: AskSnapshot
    let recorder: AskToolRecorder

    @Generable
    struct Arguments {
        @Guide(description: "Line name such as Tokaido or Tohoku, or empty for the user's line")
        var line: String
    }

    func call(arguments: Arguments) async throws -> String {
        try await recorder.begin(name)
        guard let line = lineArgument(arguments.line) ?? snapshot.primary?.plan.line else { return "No line." }
        var facts = FactSheet(locale: snapshot.japanese ? "ja" : "en")
        facts[.line] = .line(line)
        guard let status = snapshot.statuses[line] else {
            await recorder.record(facts)
            return "\(line.englishName) Shinkansen: no recent status."
        }
        facts[.statusKind] = .text(status.kind.rawValue)
        if let delay = status.delayMinutes { facts[.delay] = .minutes(delay) }
        if let message = status.message { facts[.operatorMessage] = .text(message) }
        await recorder.record(facts)
        let age = max(0, Int(snapshot.now.timeIntervalSince(status.fetchedAt) / 60))
        return "\(line.englishName) Shinkansen: \(status.kind.rawValue)"
            + (status.delayMinutes.map { ", about \($0) min late" } ?? "")
            + (status.message.map { "; operator: \($0)" } ?? "")
            + "; checked \(age) min ago"
    }
}

struct GetForecastTool: Tool {
    let name = "get_forecast"
    let description = "Chance of a delay on the user's line for their next train (a forecast, not a confirmed delay)."
    let snapshot: AskSnapshot
    let recorder: AskToolRecorder

    @Generable
    struct Arguments {
        @Guide(description: "Line name, or empty for the user's line")
        var line: String
    }

    func call(arguments: Arguments) async throws -> String {
        try await recorder.begin(name)
        let userLine = snapshot.primary?.plan.line
        let line = lineArgument(arguments.line) ?? userLine
        guard let prediction = snapshot.prediction, line == userLine, let line else { return "No forecast available." }
        let percent = Int((min(1, max(0, prediction.probability)) * 100).rounded())
        var facts = FactSheet(locale: snapshot.japanese ? "ja" : "en")
        facts[.line] = .line(line)
        facts[.delayProbability] = .percent(percent)
        facts[.delayThreshold] = .minutes(prediction.thresholdMinutes)
        await recorder.record(facts)
        return "\(line.englishName) Shinkansen: \(percent)% chance of a delay of \(prediction.thresholdMinutes)+ min"
            + (prediction.rationale.map { " (\($0))" } ?? "") + ". The alarm only moves on a confirmed delay."
    }
}

struct GetFirstEventTool: Tool {
    let name = "get_first_event"
    let description = "The user's first calendar event on their next alarm day (title and start time)."
    let snapshot: AskSnapshot
    let recorder: AskToolRecorder

    @Generable
    struct Arguments {
        @Guide(description: "Leave empty")
        var note: String
    }

    func call(arguments: Arguments) async throws -> String {
        try await recorder.begin(name)
        guard let event = snapshot.firstEvent else { return "No calendar event (or no calendar access)." }
        var facts = FactSheet(locale: snapshot.japanese ? "ja" : "en")
        let start = clock(event.start, snapshot.calendar)
        facts[.firstEventTime] = .clock(hour: start.hour, minute: start.minute)
        facts[.firstEventTitle] = .text(event.title)
        await recorder.record(facts)
        return "\(event.title) at \(hhmm(start))"
    }
}

struct ProposeChangeTool: Tool {
    let name = "propose_change"
    let description = "Proposes skipping an alarm or a one-time wake time. The user must confirm; nothing changes now."
    let snapshot: AskSnapshot
    let recorder: AskToolRecorder

    @Generable
    struct Arguments {
        @Guide(description: "skip or setWake")
        var kind: String
        @Guide(description: "today, tomorrow or next")
        var day: String
        @Guide(description: "For setWake: hour 0-23, else -1", .range(-1...23))
        var hour: Int
        @Guide(description: "For setWake: minute 0-59, else -1", .range(-1...59))
        var minute: Int
    }

    func call(arguments: Arguments) async throws -> String {
        try await recorder.begin(name)
        guard let target = snapshot.target(for: dayArgument(arguments.day)) else { return "Rejected: no alarm that day." }
        let action: ProposedAction
        if arguments.kind.lowercased().hasPrefix("skip") {
            action = .skip(planID: target.plan.id, date: target.occurrence)
        } else {
            action = .setOneOffWake(planID: target.plan.id, date: target.occurrence,
                                    hour: arguments.hour, minute: max(0, arguments.minute))
        }
        switch action.validate(plans: snapshot.plans, now: snapshot.now, calendar: snapshot.calendar) {
        case .success(let valid):
            await recorder.propose(valid)
            if case .setOneOffWake(_, _, let h, let m) = valid {
                var facts = FactSheet(locale: snapshot.japanese ? "ja" : "en")
                facts[.wakeTime] = .clock(hour: h, minute: m)
                await recorder.record(facts)
            }
            return "Proposed. The user will see a confirm button; say it changes only after they confirm."
        case .failure(let error):
            return "Rejected: \(error). " + AskExecutor.message(for: error, plan: target.plan, occurrence: target.occurrence, snapshot)
        }
    }
}

// MARK: - Agent

enum AskAgent {
    static let promptVersion = "ask-agent-v1"
    static let toolBudget = 4

    static func instructions(japanese: Bool) -> String {
        let language = japanese ? "Answer in Japanese." : "Answer in English."
        return """
        You are Shinkansleep, an alarm app for Shinkansen commuters. Answer the user's question in one or two short sentences. \
        Use the tools to look up facts; only state times, numbers, lines and trains that a tool returned. \
        If the tools do not answer it, say you don't know. Never promise the user will make a train. \
        You cannot change alarms: to suggest a change call propose_change, then tell the user to confirm it. \(language)
        """
    }

    struct Result: Sendable {
        var text: String
        var proposal: ProposedAction?
        var toolCalls: [String]
        var grounding: GroundingReport
    }

    /// Runs the agent. Throws on timeout/model errors; returns a result whose `grounding.ok`
    /// must be checked by the caller.
    static func run(_ utterance: String, snapshot: AskSnapshot, timeout: Duration = .seconds(6)) async throws -> Result {
        let recorder = AskToolRecorder(locale: snapshot.japanese ? "ja" : "en", budget: toolBudget)
        let tools: [any Tool] = [
            GetPlanTool(snapshot: snapshot, recorder: recorder),
            GetStatusTool(snapshot: snapshot, recorder: recorder),
            GetForecastTool(snapshot: snapshot, recorder: recorder),
            GetFirstEventTool(snapshot: snapshot, recorder: recorder),
            ProposeChangeTool(snapshot: snapshot, recorder: recorder),
        ]
        let instructions = instructions(japanese: snapshot.japanese)
        let text = try await IntelligenceRuntime.withTimeout(timeout) {
            let session = LanguageModelSession(tools: tools, instructions: instructions)
            let response = try await session.respond(to: utterance, options: GenerationOptions(temperature: 0.2))
            return response.content
        }
        let facts = await recorder.facts
        let report = NumberConsistencyChecker.check(text, against: facts)
        return Result(text: text, proposal: await recorder.proposal, toolCalls: await recorder.calls, grounding: report)
    }
}
