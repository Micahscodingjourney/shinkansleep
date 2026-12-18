//
//  AnnouncementEventCard.swift
//  Shinkansleep — Features/Announcements
//
//  Wave 3 (listen), docs/WAVE3.md §4: one heard announcement ("Platform changed to 15").
//  The headline comes from `AnnouncementWording` templates with numbers from the event's fields,
//  never from a translation. The Japanese snippet is shown as heard; when the app is in English, a
//  machine translation (Apple Translation, on device) is added underneath and labelled as such.
//  Disruptions our feed doesn't show are labelled "Unconfirmed".
//

import SwiftUI
import Translation

struct AnnouncementEventCard: View {
    let item: HeardAnnouncement

    private var japanese: Bool { AppLanguage.isJapanese }
    private var event: AnnouncementEvent { item.event }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Label(kindTitle, systemImage: symbol)
                    .font(.system(.caption, design: .rounded, weight: .heavy))
                    .textCase(.uppercase)
                    .foregroundStyle(tint)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(tint.opacity(0.14), in: .capsule)
                Spacer(minLength: 4)
                Text(item.heardAt, style: .time)
                    .font(.system(.caption, design: .rounded, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(Theme.secondaryInk)
            }
            Text(AnnouncementWording.headline(event, japanese: japanese))
                .font(.system(.headline, design: .rounded))
                .foregroundStyle(Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
            if let note = AnnouncementWording.feedNote(event, contextLine: item.contextLine, japanese: japanese) {
                Label(note, systemImage: feedSymbol)
                    .font(.system(.subheadline, design: .rounded, weight: .bold))
                    .foregroundStyle(event.feedCheck == .unconfirmed ? Theme.amber : Theme.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if item.movedNapAlarm {
                Label("Nap alarm moved earlier", systemImage: "alarm.fill")
                    .font(.system(.subheadline, design: .rounded, weight: .bold))
                    .foregroundStyle(Theme.green)
            }
            if !event.transcript.isEmpty {
                Text(verbatim: "“\(event.transcript)”")
                    .font(.system(.footnote, design: .rounded))
                    .foregroundStyle(Theme.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
                if !japanese {
                    AnnouncementTranslationLine(text: event.transcript)
                }
            }
            Text("Heard with \(event.confidence.formatted(.percent.precision(.fractionLength(0)))) confidence")
                .font(.system(.caption2, design: .rounded))
                .foregroundStyle(Theme.secondaryInk)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
        .overlay(alignment: .leading) {
            UnevenRoundedRectangle(topLeadingRadius: Theme.cornerRadius, bottomLeadingRadius: Theme.cornerRadius)
                .fill(tint)
                .frame(width: 6)
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
    }

    private var kindTitle: LocalizedStringKey {
        switch event.kind {
        case .platformChange: "Platform change"
        case .suspended: "Suspended"
        case .delay: "Delay"
        case .arriving: "Arriving"
        case .nextStop: "Next stop"
        case .stops: "Stops"
        case .transfer: "Transfer"
        case .substituteTransport: "Substitute transport"
        }
    }

    private var symbol: String {
        switch event.kind {
        case .platformChange: "arrow.left.arrow.right.square.fill"
        case .suspended: "xmark.octagon.fill"
        case .delay: "clock.badge.exclamationmark.fill"
        case .arriving: "flag.checkered"
        case .nextStop: "arrow.right.circle.fill"
        case .stops: "list.bullet"
        case .transfer: "arrow.triangle.branch"
        case .substituteTransport: "ticket.fill"
        }
    }

    private var tint: Color {
        if event.feedCheck == .unconfirmed { return Theme.amber }
        switch event.kind {
        case .platformChange: return Theme.blue
        case .suspended: return Theme.red
        case .delay, .substituteTransport: return Theme.amber
        case .arriving, .nextStop, .stops, .transfer: return Theme.green
        }
    }

    private var feedSymbol: String {
        switch event.feedCheck {
        case .confirmed: "checkmark.seal.fill"
        case .unconfirmed: "questionmark.circle.fill"
        case .noData, .notApplicable: "antenna.radiowaves.left.and.right.slash"
        }
    }
}

/// The heard Japanese in English (Apple Translation, on device). Translates by itself when the
/// ja→en languages are installed; otherwise offers a button (iOS may ask to download them).
/// Hidden when translation isn't supported. Never used for the card's headline.
struct AnnouncementTranslationLine: View {
    let text: String

    @State private var configuration: TranslationSession.Configuration?
    @State private var translated: String?
    @State private var canOffer = false

    private static let source = Locale.Language(identifier: "ja")
    private static let target = Locale.Language(identifier: "en")

    var body: some View {
        Group {
            if let translated {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: translated)
                        .font(.system(.footnote, design: .rounded))
                        .foregroundStyle(Theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Machine translation")
                        .font(.system(.caption2, design: .rounded, weight: .semibold))
                        .foregroundStyle(Theme.secondaryInk)
                }
            } else if canOffer {
                Button {
                    configuration = TranslationSession.Configuration(source: Self.source, target: Self.target)
                } label: {
                    Label("Translate", systemImage: "translate")
                        .font(.system(.footnote, design: .rounded, weight: .semibold))
                }
                .buttonStyle(.borderless)
            }
        }
        .task(id: text) {
            translated = nil
            let status = await LanguageAvailability().status(from: Self.source, to: Self.target)
            switch status {
            case .installed:
                configuration = TranslationSession.Configuration(source: Self.source, target: Self.target)
            case .supported:
                canOffer = true
            default:
                canOffer = false
            }
        }
        .translationTask(configuration) { session in
            // The session is only used here, for this one request.
            nonisolated(unsafe) let translator = session
            do {
                let response = try await translator.translate(text)
                translated = response.targetText
            } catch {
                canOffer = false
            }
        }
    }
}
