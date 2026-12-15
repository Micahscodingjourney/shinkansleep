//
//  AskSheet.swift
//  Shinkansleep — Intelligence
//
//  "Ask Shinkansleep" (docs/AI.md 5.3): a question field with suggestions, an answer card,
//  and — for skips and one-off wake times — Confirm / Cancel. Nothing changes until Confirm;
//  after it, Undo restores the previous alarm.
//

import SwiftUI

struct AskSheet: View {
    @Environment(IntelligenceCoordinator.self) private var intelligence
    @Environment(\.dismiss) private var dismiss

    @State private var question = ""
    @State private var outcome: AskOutcome?
    @State private var isAsking = false
    @State private var confirmation: String?
    @State private var travelMinutes = 60
    @FocusState private var focused: Bool

    private var japanese: Bool { Locale.current.identifier.hasPrefix("ja") }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    field
                    if outcome == nil && !isAsking { suggestions }
                    if isAsking { ProgressView().frame(maxWidth: .infinity) }
                    if let outcome { answerCard(outcome) }
                    if let confirmation { confirmationCard(confirmation) }
                }
                .padding(20)
            }
            .background(Theme.cream.ignoresSafeArea())
            .navigationTitle("Ask")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .onAppear { focused = true }
        }
    }

    private var field: some View {
        HStack {
            TextField(japanese ? "列車やアラームについて質問" : "Ask about your train or alarm", text: $question, axis: .vertical)
                .focused($focused)
                .submitLabel(.send)
                .onSubmit { submit(question) }
            Button {
                submit(question)
            } label: {
                Image(systemName: "arrow.up.circle.fill").font(.title2)
            }
            .disabled(question.trimmingCharacters(in: .whitespaces).isEmpty || isAsking)
            .accessibilityLabel("Ask")
        }
        .padding(14)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16))
    }

    private var suggestions: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(AskService.suggestions(japanese: japanese), id: \.self) { suggestion in
                Button(suggestion) {
                    question = suggestion
                    submit(suggestion)
                }
                .buttonStyle(.bordered)
                .tint(Theme.blue)
            }
        }
    }

    private func answerCard(_ outcome: AskOutcome) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(outcome.text)
                .font(.system(.body, design: .rounded))
                .foregroundStyle(Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
            if outcome.needsTravelMinutes {
                Stepper(value: $travelMinutes, in: 5...300, step: 5) {
                    Text(japanese ? "乗車から到着まで\(travelMinutes)分" : "Boarding to event: \(travelMinutes) min")
                }
                Button(japanese ? "保存して確認" : "Save and check") {
                    Task {
                        await intelligence.ask?.setTravelMinutes(travelMinutes)
                        submit(question)
                    }
                }
                .buttonStyle(.borderedProminent)
            }
            if let proposal = outcome.proposal {
                HStack {
                    Button(japanese ? "確認" : "Confirm") { confirm(proposal) }
                        .buttonStyle(.borderedProminent)
                        .tint(Theme.blue)
                    Button(japanese ? "キャンセル" : "Cancel", role: .cancel) { self.outcome = nil }
                        .buttonStyle(.bordered)
                }
            }
            Text(sourceLabel(outcome.source))
                .font(.caption2)
                .foregroundStyle(Theme.secondaryInk)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.cornerRadius))
    }

    private func confirmationCard(_ text: String) -> some View {
        HStack {
            Label(text, systemImage: "checkmark.circle.fill").foregroundStyle(Theme.green)
            Spacer()
            if intelligence.ask?.canUndo == true {
                Button(japanese ? "元に戻す" : "Undo") {
                    Task {
                        await intelligence.ask?.undo()
                        confirmation = japanese ? "元に戻しました。" : "Restored your alarm."
                    }
                }
            }
        }
        .padding(16)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16))
    }

    private func sourceLabel(_ source: AskOutcome.Source) -> String {
        switch source {
        case .rules, .fallback: japanese ? "端末上で計算" : "Computed on device"
        case .modelRouter, .agent: japanese ? "Apple Intelligence（端末上）" : "Apple Intelligence, on device"
        }
    }

    private func submit(_ text: String) {
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty, let ask = intelligence.ask else { return }
        isAsking = true
        confirmation = nil
        outcome = nil
        Task {
            outcome = await ask.ask(text)
            isAsking = false
        }
    }

    private func confirm(_ proposal: ProposedAction) {
        Task {
            let ok = await intelligence.ask?.confirm(proposal) ?? false
            outcome = nil
            confirmation = ok
                ? (japanese ? "アラームを変更しました。" : "Done. Your alarm is updated.")
                : (japanese ? "この変更はもう使えません。" : "That change is no longer possible.")
        }
    }
}
