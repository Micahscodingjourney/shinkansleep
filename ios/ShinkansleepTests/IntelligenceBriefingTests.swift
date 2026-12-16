//
//  IntelligenceBriefingTests.swift
//  ShinkansleepTests
//
//  Morning briefing evals (docs/AI.md 4.3): 60 golden fact sheets through the template
//  (target: 100% grounded) and recorded model drafts through the validator (target: 100% of
//  the adversarial set caught, good drafts accepted).
//

import Foundation
import Testing
@testable import Shinkansleep

@Suite("Intelligence briefing")
struct IntelligenceBriefingTests {

    @Test func goldenSetCoversEveryReasonLocaleAndStyle() {
        let cases = GoldenBriefing.cases()
        let reasons = Set(cases.compactMap { $0.facts.text(.reason) })
        let locales = Set(cases.map(\.facts.locale))
        #expect(cases.count == 60)
        #expect(reasons == Set(WakeOutcome.Reason.allCases.map(\.rawValue)))
        #expect(locales == ["en", "ja"])
    }

    @Test func templateIsGroundedForAllSixtySheets() {
        var failures: [String] = []
        for item in GoldenBriefing.cases() {
            let text = BriefingTemplate.render(item.facts, style: item.style)
            let report = NumberConsistencyChecker.check(text, against: item.facts)
            var withoutTitle = text
            if let title = item.facts.text(.firstEventTitle) { withoutTitle = withoutTitle.replacingOccurrences(of: title, with: "") }
            let languageOK = item.facts.isJapanese == GroundingText.containsJapanese(withoutTitle)
            if text.isEmpty || text.contains("{") || !report.ok || !languageOK {
                failures.append("\(item.name): \(text) \(report)")
            }
        }
        #expect(failures.isEmpty, "\(failures.joined(separator: "\n"))")
    }

    @Test func templateSlotsAlwaysResolve() {
        var unresolved: [String] = []
        for item in GoldenBriefing.cases() {
            for template in BriefingTemplate.sentenceTemplates(item.facts, style: item.style) {
                if case .failure(let failure) = SlotRenderer.render(template, facts: item.facts, locale: Locale(identifier: item.facts.isJapanese ? "ja_JP" : "en_US")) {
                    unresolved.append("\(item.name): \(template) \(failure)")
                }
                if NumberConsistencyChecker.rawNumber(in: template) != nil { unresolved.append("\(item.name): raw number in \(template)") }
            }
        }
        #expect(unresolved.isEmpty, "\(unresolved.joined(separator: "\n"))")
    }

    @Test func delayedTemplateReadsNaturally() {
        let item = GoldenBriefing.cases().first { $0.name == "delayed-en-calm" }
        let text = item.map { BriefingTemplate.render($0.facts, style: $0.style) }
        #expect(text == "Good morning. Your Hayabusa is running 25 minutes late, so you slept 25 minutes longer. It is scheduled to leave at 7:05.")
        let ja = GoldenBriefing.cases().first { $0.name == "delayed-ja-calm" }.map { BriefingTemplate.render($0.facts, style: $0.style) }
        #expect(ja == "おはようございます。はやぶさが25分遅れているため、25分長く眠れました。出発は7時5分の予定です。")
    }

    @Test func goodDraftsPassValidation() {
        let cases = GoldenBriefing.cases()
        let en = cases.first { $0.name == "delayed-en-calm" }!.facts
        let ja = cases.first { $0.name == "delayed-ja-calm" }!.facts
        let enResult = BriefingValidator.validate(sentenceTemplates: GoldenBriefing.goodDraftsEnglish, facts: en,
                                                  maxCharacters: BriefingPolicy.maxCharacters(for: en))
        let jaResult = BriefingValidator.validate(sentenceTemplates: GoldenBriefing.goodDraftsJapanese, facts: ja,
                                                  maxCharacters: BriefingPolicy.maxCharacters(for: ja))
        #expect(enResult == .success("Good morning, your Hayabusa is running 25 minutes late. You got 25 minutes of extra sleep, and it leaves at 7:05."))
        #expect(jaResult == .success("おはようございます。はやぶさは25分遅れています。25分長く眠れました。"))
    }

    @Test func validatorCatchesEveryAdversarialDraft() {
        let cases = GoldenBriefing.cases()
        let en = cases.first { $0.name == "delayed-en-calm" }!.facts
        let ja = cases.first { $0.name == "delayed-ja-calm" }!.facts
        var missed: [String] = []
        for (drafts, expected) in GoldenBriefing.adversarialEnglish {
            let result = BriefingValidator.validate(sentenceTemplates: drafts, facts: en, maxCharacters: BriefingPolicy.maxCharactersEnglish)
            switch result {
            case .success(let text): missed.append("accepted: \(text)")
            case .failure(let failure) where failure.code != expected: missed.append("\(drafts): \(failure.code) != \(expected)")
            case .failure: break
            }
        }
        for (drafts, expected) in GoldenBriefing.adversarialJapanese {
            let result = BriefingValidator.validate(sentenceTemplates: drafts, facts: ja, maxCharacters: BriefingPolicy.maxCharactersJapanese)
            switch result {
            case .success(let text): missed.append("accepted: \(text)")
            case .failure(let failure) where failure.code != expected: missed.append("\(drafts): \(failure.code) != \(expected)")
            case .failure: break
            }
        }
        #expect(missed.isEmpty, "\(missed.joined(separator: "\n"))")
    }

    @Test func promptNeverContainsValues() {
        for item in GoldenBriefing.cases() {
            let prompt = BriefingPrompt.prompt(facts: item.facts)
            let numbers = NumberExtractor.mentions(in: prompt)
            #expect(numbers.isEmpty, "\(item.name): \(numbers)")
            if let title = item.facts.text(.firstEventTitle) {
                #expect(!prompt.contains(title))
            }
            #expect(prompt.contains("{trainName}"))
        }
    }

    @Test func instructionsAreShort() {
        for style in BriefingStyle.allCases {
            let words = BriefingPrompt.instructions(style: style, japanese: false).split(separator: " ").count
            #expect(words < 120)
            #expect(BriefingPrompt.instructions(style: style, japanese: true).count < 240)
        }
    }

    @Test func safetyReasonsNeverUseTheModel() {
        for item in GoldenBriefing.cases() {
            let reason = item.facts.text(.reason) ?? ""
            let expected = !["noData", "stale", "suspended"].contains(reason)
            #expect(BriefingPolicy.modelAllowed(for: item.facts) == expected)
        }
    }

    @Test func factsBuilderReportsWhatHappened() {
        let plan = Golden.plan()
        let decision = Golden.decide(plan, Golden.status(.delayed, delay: 25))
        let facts = BriefingFactsBuilder.build(plan: plan, decision: decision, status: Golden.status(.delayed, delay: 25),
                                               prediction: DelayPrediction(probability: 0.1, thresholdMinutes: 15, confidence: 1),
                                               firstEvent: ("Old", Golden.at(3, 0)), weather: nil, now: Golden.now,
                                               calendar: Golden.tokyo, locale: Golden.en)
        #expect(facts[.wakeTime] == .clock(hour: 6, minute: 25))
        #expect(facts[.normalWakeTime] == .clock(hour: 6, minute: 0))
        #expect(facts[.extraSleep] == .minutes(25))
        #expect(facts[.delay] == .minutes(25))
        #expect(facts[.trainName] == .text("Hayabusa"))
        // A 10% forecast and a past event are not worth mentioning.
        #expect(facts[.delayProbability] == nil)
        #expect(facts[.firstEventTime] == nil)
    }
}
