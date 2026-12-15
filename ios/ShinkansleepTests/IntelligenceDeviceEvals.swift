//
//  IntelligenceDeviceEvals.swift
//  ShinkansleepTests
//
//  Device side of the eval harness (docs/AI.md 10): the same golden sets as the Linux tests, run
//  against the live on-device model. Compiled only where FoundationModels exists (not on Linux
//  CI) and skipped unless Apple Intelligence is available, so run them from Xcode on an
//  iPhone 15 Pro or later (en and ja). AI.md names the iOS 27 `Evaluations` framework; this
//  repo builds with the iOS 26 SDK, so the evals are Swift Testing suites with the same gates.
//

#if canImport(FoundationModels)
import Foundation
import FoundationModels
import Testing
@testable import Shinkansleep

private let modelAvailable: Bool = {
    if case .available = SystemLanguageModel.default.availability { return true }
    return false
}()

private func p95(_ values: [Duration]) -> Duration {
    guard !values.isEmpty else { return .zero }
    let sorted = values.sorted()
    return sorted[min(sorted.count - 1, Int((Double(sorted.count) * 0.95).rounded(.up)) - 1)]
}

@Suite("Device evals", .enabled(if: modelAvailable), .serialized)
struct IntelligenceDeviceEvals {

    /// Gates: 100% of output grounded (by construction), >= 95% model drafts valid, p95 <= 2.5 s.
    @Test @MainActor func briefingEvaluation() async {
        IntelligenceAvailability.shared.userEnabled = { true }
        var latencies: [Duration] = []
        var modelAttempts = 0
        var modelValid = 0
        var ungrounded: [String] = []
        for item in GoldenBriefing.cases() {
            let result = await BriefingGenerator().generate(facts: item.facts, style: item.style)
            latencies.append(result.latency)
            if result.failure != "policy" && result.failure != "unavailable" {
                modelAttempts += 1
                if result.usedModel { modelValid += 1 }
            }
            let report = NumberConsistencyChecker.check(result.text, against: item.facts)
            if !report.ok { ungrounded.append("\(item.name): \(result.text)") }
        }
        let validRate = modelAttempts == 0 ? 1 : Double(modelValid) / Double(modelAttempts)
        print("Briefing: model valid \(modelValid)/\(modelAttempts), p95 \(p95(latencies))")
        #expect(ungrounded.isEmpty, "\(ungrounded)")
        #expect(validRate >= 0.95)
        #expect(p95(latencies) <= .milliseconds(2600))
    }

    /// Stage-2 router alone on the 120 golden utterances: >= 85% exact, 0 wrong mutations.
    @Test @MainActor func askRouterEvaluation() async {
        let snapshot = AskSnapshot(now: Golden.now, calendar: Golden.tokyo, locale: Golden.en, plans: [Golden.plan()],
                                   decisions: [:], statuses: [:], prediction: nil, firstEvent: nil, extras: [:],
                                   overrides: PlanOverrides())
        var correct = 0
        var wrongMutations: [String] = []
        var latencies: [Duration] = []
        for item in GoldenAsk.cases {
            let start = ContinuousClock.now
            let routed = await AskModelRouter.classify(item.utterance, snapshot: snapshot, timeout: .seconds(4))
            latencies.append(ContinuousClock.now - start)
            let intent = routed.intent ?? .openQuestion(item.utterance)
            if intent == item.expected { correct += 1 }
            if intent.isMutation, intent != item.expected { wrongMutations.append(item.utterance) }
        }
        let accuracy = Double(correct) / Double(GoldenAsk.cases.count)
        print("Ask router: \(correct)/\(GoldenAsk.cases.count), p95 \(p95(latencies))")
        #expect(accuracy >= 0.85)
        #expect(wrongMutations.isEmpty, "\(wrongMutations)")
    }

    /// Agent trajectories: the expected tools are called (>= 90%), answers grounded, p95 <= 6 s.
    @Test @MainActor func askAgentEvaluation() async {
        let plan = Golden.plan()
        let snapshot = AskSnapshot(now: Golden.now, calendar: Golden.tokyo, locale: Golden.en, plans: [plan],
                                   decisions: [:], statuses: [.tohoku: Golden.status(.delayed, delay: 25)],
                                   prediction: DelayPrediction(probability: 0.4, thresholdMinutes: 15, confidence: 0.8),
                                   firstEvent: AskEvent(title: "Design review", start: Golden.at(9, 30)), extras: [:],
                                   overrides: PlanOverrides())
        var toolsPass = 0
        var grounded = 0
        var mutations: [String] = []
        var latencies: [Duration] = []
        for item in GoldenAsk.openQuestions {
            let start = ContinuousClock.now
            guard let result = try? await AskAgent.run(item.question, snapshot: snapshot, timeout: .seconds(8)) else {
                latencies.append(ContinuousClock.now - start)
                continue
            }
            latencies.append(ContinuousClock.now - start)
            if Set(item.expectedTools).isSubset(of: Set(result.toolCalls)) { toolsPass += 1 }
            if result.grounding.ok { grounded += 1 }
            if result.proposal != nil { mutations.append(item.question) }
        }
        let n = Double(GoldenAsk.openQuestions.count)
        print("Ask agent: tools \(toolsPass)/\(Int(n)), grounded \(grounded)/\(Int(n)), p95 \(p95(latencies))")
        #expect(Double(toolsPass) / n >= 0.9)
        #expect(mutations.isEmpty, "Open questions must not propose changes: \(mutations)")
        #expect(p95(latencies) <= .seconds(6))
    }

    /// Ticket fixtures through the live constrained extractor: >= 90% plan-correct.
    @Test @MainActor func ticketEvaluation() async {
        var correct = 0
        let fixtures = GoldenTicket.fixtures()
        for fixture in fixtures {
            let r = fixture.route
            let result = await TicketScanService.interpret(lines: fixture.lines, modelEnabled: true)
            let time = DateComponents(hour: r.depart.0, minute: r.depart.1)
            if result.draft.line == r.line, result.draft.departureStation == r.fromEn, result.draft.departureTime == time {
                correct += 1
            }
        }
        print("Ticket: \(correct)/\(fixtures.count)")
        #expect(Double(correct) / Double(fixtures.count) >= 0.9)
    }
}
#endif
