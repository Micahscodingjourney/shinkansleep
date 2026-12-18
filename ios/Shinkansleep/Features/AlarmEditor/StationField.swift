//
//  StationField.swift
//  Shinkansleep — Features/AlarmEditor
//
//  A station text field with an autocomplete dropdown (StationCatalog.search), and the
//  "Looks like the … Shinkansen" card that suggests a line (LineSuggester).
//  Free text still works: picking from the list is a shortcut, never required.
//

import SwiftUI

// MARK: - Station field

struct StationField: View {
    /// Placeholder, e.g. "Departure station, e.g. Sendai" (a String Catalog key).
    var placeholder: String
    /// VoiceOver name, e.g. "Departure station" (a String Catalog key).
    var accessibilityName: String
    var systemImage: String = "tram.fill"
    @Binding var text: String
    /// Called after the user picks a station from the list.
    var onPick: (ShinkansenStation) -> Void = { _ in }

    @FocusState private var isFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// The station the text names exactly (after a pick, or typed in full).
    private var pickedStation: ShinkansenStation? {
        guard !trimmed.isEmpty else { return nil }
        return StationCatalog.all.first { $0.nameEn == trimmed } ?? StationCatalog.match(name: trimmed)
    }

    var body: some View {
        let picked = pickedStation
        let isPicked = picked?.nameEn == trimmed
        let results = isFocused && !isPicked ? StationCatalog.search(trimmed, limit: 6) : []
        let showsDropdown = !results.isEmpty

        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: systemImage)
                    .foregroundStyle(picked?.primaryLine.color ?? Theme.secondaryInk)
                    .accessibilityHidden(true)
                TextField(AppLanguage.localized(placeholder), text: $text)
                    .focused($isFocused)
                    .textInputAutocapitalization(.words)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .onSubmit {
                        if let first = results.first { pick(first) }
                    }
                    .accessibilityLabel(AppLanguage.localized(accessibilityName))
                    .accessibilityValue(picked.map { "\($0.nameEn), \($0.nameJa)" } ?? text)
                    .accessibilityHint("Type a few letters, then pick your station from the list.")
                if let picked, !isFocused || isPicked {
                    Text(picked.nameJa)
                        .font(.system(.subheadline, design: .rounded))
                        .foregroundStyle(Theme.secondaryInk)
                        .lineLimit(1)
                        .accessibilityHidden(true)
                        .transition(.opacity)
                }
                if isFocused, !text.isEmpty {
                    Button {
                        text = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(Theme.secondaryInk.opacity(0.6))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear \(AppLanguage.localized(accessibilityName).lowercased())")
                }
            }

            if showsDropdown {
                StationDropdown(stations: results, isPopular: trimmed.isEmpty) { station in
                    pick(station)
                }
                .transition(dropdownTransition)
            }
        }
        .animation(reduceMotion ? nil : .spring(duration: 0.35, bounce: 0.25), value: showsDropdown)
        .animation(reduceMotion ? nil : .spring(duration: 0.3, bounce: 0.15), value: results.map(\.id))
        .animation(.easeOut(duration: 0.2), value: isPicked)
    }

    private var dropdownTransition: AnyTransition {
        if reduceMotion { return .opacity }
        return .asymmetric(
            insertion: AnyTransition.opacity
                .combined(with: .scale(scale: 0.96, anchor: .top))
                .combined(with: .offset(y: -6)),
            removal: .opacity)
    }

    private func pick(_ station: ShinkansenStation) {
        text = station.nameEn
        isFocused = false
        onPick(station)
        let message = String(localized: "\(AppLanguage.isJapanese ? station.nameJa : station.nameEn) picked")
        AccessibilityNotification.Announcement(message).post()
    }
}

// MARK: - Dropdown

private struct StationDropdown: View {
    var stations: [ShinkansenStation]
    var isPopular: Bool
    var onPick: (ShinkansenStation) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if isPopular {
                Text("Popular stations")
                    .font(.system(.caption, design: .rounded, weight: .semibold))
                    .foregroundStyle(Theme.secondaryInk)
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
                    .padding(.bottom, 2)
                    .accessibilityAddTraits(.isHeader)
            }
            ForEach(Array(stations.enumerated()), id: \.element.id) { index, station in
                if index > 0 {
                    Divider().padding(.leading, 12)
                }
                Button {
                    onPick(station)
                } label: {
                    StationSuggestionRow(station: station)
                }
                .buttonStyle(.plain)
            }
        }
        .background(Theme.cream.opacity(0.7), in: .rect(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.blue.opacity(0.08)))
    }
}

/// One station in the dropdown: English name, Japanese name underneath, line chips.
struct StationSuggestionRow: View {
    var station: ShinkansenStation

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(station.nameEn)
                    .font(.system(.body, design: .rounded, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                Text(station.nameJa)
                    .font(.system(.subheadline, design: .rounded))
                    .foregroundStyle(Theme.secondaryInk)
            }
            Spacer(minLength: 8)
            ViewThatFits(in: .horizontal) {
                MiniLineChips(lines: station.lines, limit: 3)
                MiniLineChips(lines: station.lines, limit: 1)
                LineDots(lines: station.lines)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(station.nameEn), \(station.nameJa)")
        .accessibilityValue(LineSuggester.listed(station.lines.map(\.fullName)))
        .accessibilityAddTraits(.isButton)
    }
}

/// Small colored capsules for a station's lines, with "+N" when there are more.
struct MiniLineChips: View {
    var lines: [ShinkansenLine]
    var limit: Int

    var body: some View {
        HStack(spacing: 4) {
            ForEach(lines.prefix(limit)) { line in
                Text(line.lineCode ?? line.englishName)
                    .font(.system(.caption2, design: .rounded, weight: .bold))
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .foregroundStyle(.white)
                    .background(line.color, in: .capsule)
            }
            if lines.count > limit {
                Text("+\(lines.count - limit)")
                    .font(.system(.caption2, design: .rounded, weight: .bold))
                    .fixedSize()
                    .foregroundStyle(Theme.secondaryInk)
            }
        }
    }
}

/// The most compact form: one dot per line.
struct LineDots: View {
    var lines: [ShinkansenLine]

    var body: some View {
        HStack(spacing: 3) {
            ForEach(lines) { line in
                Circle().fill(line.color).frame(width: 8, height: 8)
            }
        }
    }
}

// MARK: - Suggestion card

/// "Looks like the Tōhoku Shinkansen (Hayabusa, Yamabiko)" with a one-tap "Use this"
/// and alternative chips when several lines fit.
struct LineSuggestionCard: View {
    var suggestions: [LineSuggestion]
    /// The line picked so far; nil when none is picked yet.
    var selection: ShinkansenLine?
    var onUse: (ShinkansenLine) -> Void

    var body: some View {
        if let top = suggestions.first {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "sparkles")
                        .font(.system(.title3, weight: .bold))
                        .foregroundStyle(top.line.color)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Looks like the \(top.line.fullName)")
                            .font(.system(.headline, design: .rounded, weight: .bold))
                            .foregroundStyle(Theme.ink)
                        if !top.typicalTrains.isEmpty {
                            Text("(\(top.typicalTrains.prefix(2).joined(separator: ", ")))")
                                .font(.system(.subheadline, design: .rounded, weight: .semibold))
                                .foregroundStyle(top.line.color)
                        }
                    }
                }
                .accessibilityElement(children: .combine)

                Text(top.reason)
                    .font(.system(.footnote, design: .rounded))
                    .foregroundStyle(Theme.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)

                // Wave 3 (visitor): "Covered by your pass" / "Extra ticket needed" (visitor mode with a pass).
                JRPassBadge(line: top.line)

                if let note = top.note {
                    Label(note, systemImage: "moon.zzz.fill")
                        .font(.system(.footnote, design: .rounded))
                        .foregroundStyle(Theme.amber)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if selection == top.line {
                    Label("You're on it", systemImage: "checkmark.circle.fill")
                        .font(.system(.subheadline, design: .rounded, weight: .bold))
                        .foregroundStyle(Theme.green)
                        .transition(AnyTransition.scale(scale: 0.8).combined(with: .opacity))
                } else {
                    Button {
                        onUse(top.line)
                    } label: {
                        Label("Use this", systemImage: "checkmark")
                            .font(.system(.subheadline, design: .rounded, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 9)
                            .background(top.line.color, in: .capsule)
                            .contentShape(.capsule)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Use the \(top.line.fullName)")
                    .transition(AnyTransition.scale(scale: 0.8).combined(with: .opacity))
                }

                if suggestions.count > 1 {
                    Text("Or maybe")
                        .font(.system(.caption, design: .rounded, weight: .semibold))
                        .foregroundStyle(Theme.secondaryInk)
                    ChipFlowLayout(spacing: 8) {
                        ForEach(suggestions.dropFirst()) { suggestion in
                            Button {
                                onUse(suggestion.line)
                            } label: {
                                LineChip(line: suggestion.line, isSelected: suggestion.line == selection)
                            }
                            .buttonStyle(.plain)
                            .accessibilityHint(suggestion.reason)
                        }
                    }
                }
            }
            .padding(.vertical, 4)
        }
    }
}

#Preview("Station field") {
    @Previewable @State var text = "send"
    Form {
        StationField(placeholder: "Departure station, e.g. Sendai", accessibilityName: "Departure station", text: $text)
    }
}

#Preview("Suggestion card") {
    let tokyo = StationCatalog.station(id: "tokyo")!
    let sendai = StationCatalog.station(id: "sendai")
    Form {
        LineSuggestionCard(suggestions: LineSuggester.suggest(from: tokyo, to: sendai, departure: nil),
                           selection: .tokaido) { _ in }
    }
}
