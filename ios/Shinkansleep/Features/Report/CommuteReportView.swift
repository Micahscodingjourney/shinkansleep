//
//  CommuteReportView.swift
//  Shinkansleep — Features/Report
//
//  Wave 3 (report, docs/WAVE3.md §6): the monthly commute report screen. Month picker, the report
//  card (shareable as an image, Year-in-Sleep style), the 定期 advice, and how the numbers are made.
//  Everything is computed on the phone from the wake journal; only the fares request leaves it.
//

import SwiftUI

struct CommuteReportView: View {
    @Environment(AppServices.self) private var services
    @Environment(ExperienceStore.self) private var experience
    @Environment(\.shinkansenLivery) private var livery
    @Environment(\.displayScale) private var displayScale
    @State private var month: ReportMonth
    @State private var poster: Image?

    init(month: ReportMonth? = nil) {
        _month = State(initialValue: month ?? ReportMonth.containing(.now, calendar: .current))
    }

    private var currentReport: CommuteReport {
        CommuteReport.build(outcomes: experience.journal.outcomes, plans: services.planStore.plans,
                            month: month, calendar: experience.calendar)
    }

    var body: some View {
        let report = currentReport
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                monthPicker
                CommuteReportCard(report: report, livery: livery, calendar: experience.calendar)
                    .shadow(color: .black.opacity(0.06), radius: 12, y: 4)
                if let poster, !report.isEmpty {
                    ShareLink(item: poster,
                              preview: SharePreview(Text("My commute report"), image: poster)) {
                        Label("Share my month", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .frame(maxWidth: .infinity)
                }
                TeikiSection(report: report, plans: services.planStore.plans, calendar: experience.calendar,
                             baseURL: services.settings.backendURL)
                method(report)
            }
            .padding(20)
        }
        .creamBackground()
        .navigationTitle("Commute report")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: report) { render(report) }
    }

    private var monthPicker: some View {
        let current = ReportMonth.containing(.now, calendar: experience.calendar)
        return HStack {
            Button { month = month.previous } label: { Image(systemName: "chevron.left") }
                .accessibilityLabel("Previous month")
            Spacer()
            Text(month.firstDay(calendar: experience.calendar)?.formatted(.dateTime.month(.wide).year()) ?? "")
                .font(.system(.title3, design: .rounded, weight: .heavy))
                .foregroundStyle(Theme.ink)
            Spacer()
            Button { month = month.next } label: { Image(systemName: "chevron.right") }
                .accessibilityLabel("Next month")
                .disabled(month >= current)
        }
        .font(.title3.weight(.bold))
    }

    private func method(_ report: CommuteReport) -> some View {
        Text("Smooth means on time or under 10 min late. Mornings without data are left out. The most reliable departure looks at the last \(report.slotLookbackDays) days and needs \(CommuteReport.minSlotTrials) mornings; the range is a 95% Wilson interval. Your journal never leaves this iPhone.")
            .font(.system(.caption, design: .rounded))
            .foregroundStyle(Theme.secondaryInk)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func render(_ report: CommuteReport) {
        let renderer = ImageRenderer(content: CommuteReportCard(report: report, livery: livery,
                                                                calendar: experience.calendar, forSharing: true)
            .frame(width: 390)
            .padding(16)
            .background(Theme.cream))
        renderer.scale = displayScale
        poster = renderer.uiImage.map { Image(uiImage: $0) }
    }
}

extension ReportMonth: Identifiable {
    var id: String { "\(year)-\(month)" }
}

/// Presents the report in a sheet (Home teaser, Year in Sleep link).
private struct CommuteReportSheet: View {
    var month: ReportMonth?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            CommuteReportView(month: month)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
        }
    }
}

/// Home teaser on the 1st of the month: "Your November commute report is ready".
struct CommuteReportTeaser: View {
    @Environment(AppServices.self) private var services
    @Environment(ExperienceStore.self) private var experience
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("report.teaserDismissedMonth") private var dismissedMonth = ""
    @State private var open: ReportMonth?

    var body: some View {
        TimelineView(.everyMinute) { context in
            if let month = CommuteReport.teaserMonth(now: context.date, calendar: experience.calendar),
               month.id != dismissedMonth {
                let report = CommuteReport.build(outcomes: experience.journal.outcomes, plans: services.planStore.plans,
                                                 month: month, calendar: experience.calendar)
                if !report.isEmpty {
                    teaser(month: month, report: report)
                        .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                }
            }
        }
        .sheet(item: $open) { month in CommuteReportSheet(month: month) }
    }

    private func teaser(month: ReportMonth, report: CommuteReport) -> some View {
        let name = month.firstDay(calendar: experience.calendar)?.formatted(.dateTime.month(.wide)) ?? ""
        return Button { open = month } label: {
            HStack(spacing: 14) {
                Text(report.persona.emoji)
                    .font(.system(size: 30))
                    .frame(width: 48, height: 48)
                    .background(Theme.blue.opacity(0.12), in: .circle)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Your \(name) commute report is ready")
                        .font(.system(.body, design: .rounded, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                        .multilineTextAlignment(.leading)
                    Text("\(report.smoothMornings) smooth mornings, \(SleepBank.format(minutes: report.extraSleepMinutes, japanese: ExperienceStore.prefersJapanese)) of extra sleep")
                        .font(.system(.subheadline, design: .rounded))
                        .foregroundStyle(Theme.secondaryInk)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .foregroundStyle(Theme.secondaryInk)
            }
            .card()
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens your monthly commute report")
        .contextMenu {
            Button("Hide until next month", systemImage: "eye.slash") { dismissedMonth = month.id }
        }
    }
}

/// A row that opens this month's report (Year in Sleep screen).
struct CommuteReportLink: View {
    @State private var isOpen = false

    var body: some View {
        Button { isOpen = true } label: {
            Label("Monthly commute report", systemImage: "chart.bar.doc.horizontal")
                .font(.system(.body, design: .rounded, weight: .semibold))
                .frame(maxWidth: .infinity, alignment: .leading)
                .card()
        }
        .buttonStyle(.plain)
        .foregroundStyle(Theme.blue)
        .sheet(isPresented: $isOpen) { CommuteReportSheet(month: nil) }
    }
}
