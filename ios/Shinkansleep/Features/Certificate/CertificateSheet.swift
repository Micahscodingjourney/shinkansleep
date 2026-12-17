//
//  CertificateSheet.swift
//  Shinkansleep — Features/Certificate
//
//  Delay certificate kit (docs/WAVE1.md §7 G): for every line in today's plans that was
//  delayed or suspended, links to the operator's official 遅延証明書 page, plus an "I'm late"
//  message to share. The message is a deterministic bilingual template whose times come from
//  the plan and the live delay; "Smoother wording" may reword it on device with Apple
//  Intelligence, and the rewording is used only if it keeps every time and fact (checked in
//  Core). Nothing here changes an alarm.
//

import SwiftUI

struct CertificateSheet: View {
    @Environment(AppServices.self) private var services
    @Environment(ExperienceStore.self) private var experience
    @Environment(\.dismiss) private var dismiss

    /// The line the message is about.
    @State private var selectedLine: ShinkansenLine?
    /// Message language; starts as the app's language.
    @State private var japaneseMessage = AppLanguage.isJapanese
    /// Reworded message for the current line and language, when the user asked for one.
    @State private var polished: String?
    @State private var isPolishing = false
    @State private var polishFailed = false

    private var japaneseUI: Bool { AppLanguage.isJapanese }

    private var delayed: [DelayedLine] {
        DelayCertificates.delayedToday(plans: services.planStore.plans,
                                       statuses: services.statusCache.allStatuses,
                                       outcomes: experience.journal.outcomes,
                                       now: .now, calendar: services.refresh.calendar)
    }

    var body: some View {
        let lines = delayed
        NavigationStack {
            Form {
                if lines.isEmpty {
                    ContentUnavailableView {
                        Label("No delays today", systemImage: "checkmark.seal")
                    } description: {
                        Text("When a line in your trains is delayed or suspended today, its operator's delay certificate page shows up here, with a message you can send.")
                    }
                    yourOperators
                } else {
                    ForEach(lines) { item in
                        certificateSection(item)
                    }
                    messageSection(lines)
                }
            }
            .scrollContentBackground(.hidden)
            .creamBackground()
            .fontDesign(.rounded)
            .navigationTitle("Delay certificates")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .onChange(of: selectedLine) { _, _ in polished = nil; polishFailed = false }
        .onChange(of: japaneseMessage) { _, _ in polished = nil; polishFailed = false }
    }

    // MARK: Certificates

    private func certificateSection(_ item: DelayedLine) -> some View {
        Section {
            ForEach(item.operators) { op in
                let page = op.certificatePage
                Link(destination: page.url(japanese: japaneseUI)) {
                    HStack(spacing: 12) {
                        Image(systemName: page.kind == .certificate ? "doc.text.fill" : "tram.fill")
                            .foregroundStyle(Theme.blue)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(op.name(japanese: japaneseUI))
                                .font(.system(.body, design: .rounded, weight: .semibold))
                                .foregroundStyle(Theme.ink)
                            Text(page.kind == .certificate ? "Delay certificate page" : "Train status page (links to the certificate)")
                                .font(.system(.footnote, design: .rounded))
                                .foregroundStyle(Theme.secondaryInk)
                        }
                        Spacer(minLength: 8)
                        Image(systemName: "arrow.up.right.square")
                            .foregroundStyle(Theme.secondaryInk)
                            .accessibilityHidden(true)
                    }
                }
            }
        } header: {
            HStack(spacing: 8) {
                Circle().fill(item.line.color).frame(width: 10, height: 10).accessibilityHidden(true)
                Text(item.line.localizedFullName)
                Spacer()
                Text(statusText(item))
                    .foregroundStyle(item.suspended ? Theme.red : Theme.amber)
            }
        } footer: {
            Text("Each operator decides which delays get a certificate and how long it stays online. Save or screenshot it today.")
        }
    }

    private func statusText(_ item: DelayedLine) -> LocalizedStringKey {
        if item.suspended { return "Suspended" }
        if let minutes = item.delayMinutes { return "+\(minutes) min" }
        return "Delayed"
    }

    /// With no delay today: the operators of the user's lines, for reference.
    @ViewBuilder
    private var yourOperators: some View {
        let operators = orderedOperators(services.planStore.plans.map(\.line))
        if !operators.isEmpty {
            Section {
                ForEach(operators) { op in
                    Link(op.name(japanese: japaneseUI), destination: op.certificatePage.url(japanese: japaneseUI))
                }
            } header: {
                Text("Your operators")
            }
        }
    }

    private func orderedOperators(_ lines: [ShinkansenLine]) -> [CertificateOperator] {
        var seen = Set<CertificateOperator>()
        var result: [CertificateOperator] = []
        for line in lines {
            for op in DelayCertificates.operators(for: line) where !seen.contains(op) {
                seen.insert(op)
                result.append(op)
            }
        }
        return result
    }

    // MARK: "I'm late" message

    @ViewBuilder
    private func messageSection(_ lines: [DelayedLine]) -> some View {
        let item = lines.first { $0.line == selectedLine } ?? lines[0]
        let note = LateNoteTemplate.make(for: item, japanese: japaneseMessage)
        let message = polished ?? note.text
        Section {
            if lines.count > 1 {
                Picker("Line", selection: Binding(get: { item.line }, set: { selectedLine = $0 })) {
                    ForEach(lines) { line in
                        Text(line.line.localizedFullName).tag(line.line)
                    }
                }
            }
            Picker("Language", selection: $japaneseMessage) {
                Text(verbatim: "English").tag(false)
                Text(verbatim: "日本語").tag(true)
            }
            .pickerStyle(.segmented)

            Text(message)
                .font(.system(.body, design: .rounded))
                .foregroundStyle(Theme.ink)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)

            ShareLink(item: message) {
                Label("Share message", systemImage: "square.and.arrow.up")
            }

            if polished == nil {
                Button {
                    polish(note)
                } label: {
                    HStack {
                        Label("Smoother wording", systemImage: "wand.and.sparkles")
                        Spacer()
                        if isPolishing { ProgressView() }
                    }
                }
                .disabled(isPolishing)
            } else {
                Button("Use the standard wording", systemImage: "arrow.uturn.backward") { polished = nil }
            }
            if polishFailed {
                Text("Kept the standard wording: a reworded version has to keep every time and fact.")
                    .font(.system(.footnote, design: .rounded))
                    .foregroundStyle(Theme.secondaryInk)
            }
        } header: {
            Text("I'm late")
        } footer: {
            Text("Times come from your train and the live delay. Smoother wording runs on this iPhone and may change words, never times.")
        }
    }

    private func polish(_ note: LateNote) {
        isPolishing = true
        polishFailed = false
        Task {
            let result = await LateNotePolisher().polish(note)
            isPolishing = false
            if let result {
                polished = result
            } else {
                polishFailed = true
            }
        }
    }
}

#Preview {
    CertificateSheet()
        .environment(AppServices.shared)
        .environment(ExperienceStore.shared)
}
