//
//  JRPassBadge.swift
//  Shinkansleep — Features/Visitor
//
//  Wave 3 (visitor): "Covered by your pass" / "Extra ticket needed" on route suggestions.
//  Shown only when visitor mode is on and the visitor holds a pass. Verdicts come from
//  `JRPass` (Core), never from a model.
//

import SwiftUI

/// The pass label for a line, with the one-sentence why underneath.
struct JRPassBadge: View {
    var line: ShinkansenLine
    /// Show the explanation under the label.
    var showsDetail = true

    @State private var visitor = VisitorStore.shared

    var body: some View {
        if visitor.settings.showsPassLabels {
            let advice = JRPass.advice(for: line)
            VStack(alignment: .leading, spacing: 4) {
                PassVerdictLabel(verdict: advice.verdict)
                if showsDetail {
                    Text(advice.summary)
                        .font(.system(.footnote, design: .rounded))
                        .foregroundStyle(Theme.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
        }
    }
}

/// The capsule: green check "Covered by your pass" or amber ticket "Extra ticket needed".
struct PassVerdictLabel: View {
    var verdict: PassVerdict

    var body: some View {
        Label(LocalizedStringKey(verdict.label), systemImage: verdict.symbol)
            .font(.system(.subheadline, design: .rounded, weight: .bold))
            .foregroundStyle(verdict.isCovered ? Theme.green : Theme.amber)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background((verdict.isCovered ? Theme.green : Theme.amber).opacity(0.12), in: .capsule)
    }
}
