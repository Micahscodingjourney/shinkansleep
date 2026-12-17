//
//  TicketScanSheet.swift
//  Shinkansleep — Intelligence
//
//  "Scan ticket" (docs/AI.md 6.3): pick or shoot a photo of a ticket or booking screen, read
//  it on device, then review every field (with its confidence) before it fills the editor.
//  Seat and car are shown but never saved. Nothing is saved until the user taps Save in the
//  editor itself.
//

import PhotosUI
import SwiftUI

struct TicketScanSheet: View {
    /// Called with a one-off plan draft after the user confirms the review.
    var onUse: (TrainPlan) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(IntelligenceCoordinator.self) private var intelligence

    @State private var pickerItem: PhotosPickerItem?
    @State private var showCamera = false
    @State private var isReading = false
    @State private var result: TicketScanResult?
    @State private var errorText: String?

    var body: some View {
        NavigationStack {
            Group {
                if let result {
                    TicketReviewView(result: result) { plan in
                        onUse(plan)
                        dismiss()
                    } onRetry: {
                        self.result = nil
                    }
                } else {
                    chooser
                }
            }
            .navigationTitle("Scan ticket")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
        .fullScreenCover(isPresented: $showCamera) {
            CameraPicker { image in read(image) }.ignoresSafeArea()
        }
        .onChange(of: pickerItem) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) {
                    read(image)
                } else {
                    errorText = String(localized: "Couldn't open that photo.")
                }
                pickerItem = nil
            }
        }
    }

    private var chooser: some View {
        VStack(spacing: 20) {
            Image(systemName: "ticket")
                .font(.system(size: 56))
                .foregroundStyle(Theme.blue)
            Text("Photograph your Shinkansen ticket or booking screen. It's read on this iPhone; the image isn't saved or sent anywhere.")
                .font(.system(.callout, design: .rounded))
                .multilineTextAlignment(.center)
                .foregroundStyle(Theme.secondaryInk)
            if isReading {
                ProgressView("Reading ticket…")
            } else {
                if CameraPicker.isAvailable {
                    Button {
                        showCamera = true
                    } label: {
                        Label("Take photo", systemImage: "camera")
                    }
                    .buttonStyle(PrimaryButtonStyle())
                }
                PhotosPicker(selection: $pickerItem, matching: .images) {
                    Label("Choose photo", systemImage: "photo")
                }
                .buttonStyle(.bordered)
            }
            if let errorText {
                Text(errorText).font(.footnote).foregroundStyle(Theme.red)
            }
        }
        .padding(24)
    }

    private func read(_ image: UIImage) {
        isReading = true
        errorText = nil
        Task {
            defer { isReading = false }
            do {
                result = try await TicketScanService.scan(image, store: intelligence.store)
            } catch {
                errorText = String(localized: "No ticket text found. Try a sharper, flatter photo.")
            }
        }
    }
}

/// Every field with a confidence badge; low-confidence required fields are flagged. The user
/// can fix the line, station and time before using the ticket.
struct TicketReviewView: View {
    let result: TicketScanResult
    var onConfirm: (TrainPlan) -> Void
    var onRetry: () -> Void

    @State private var draft: TicketDraft
    @State private var departure: Date

    init(result: TicketScanResult, onConfirm: @escaping (TrainPlan) -> Void, onRetry: @escaping () -> Void) {
        self.result = result
        self.onConfirm = onConfirm
        self.onRetry = onRetry
        _draft = State(initialValue: result.draft)
        let parts = result.draft.departureTime ?? DateComponents(hour: 7, minute: 0)
        _departure = State(initialValue: Calendar.current.date(bySettingHour: parts.hour ?? 7, minute: parts.minute ?? 0,
                                                               second: 0, of: Date()) ?? Date())
    }

    var body: some View {
        Form {
            Section {
                row("Train", value: [draft.trainName, draft.trainNumber.map { "No. \($0)" }].compactMap { $0 }.joined(separator: " "),
                    field: .trainName)
                Picker("Line", selection: lineBinding) {
                    Text("Choose…").tag(ShinkansenLine?.none)
                    ForEach(ShinkansenLine.allCases.filter(\.isShinkansen), id: \.self) { line in
                        Text(line.localizedFullName).tag(ShinkansenLine?.some(line))
                    }
                }
                badge(for: .line)
                TextField("Departure station", text: stationBinding)
                badge(for: .departureStation)
                row("To", value: draft.arrivalStation ?? "—", field: .arrivalStation)
                DatePicker("Departs at", selection: $departure, displayedComponents: .hourAndMinute)
                badge(for: .departureTime)
            } header: {
                Text("Check the details")
            } footer: {
                Text(result.usedModel ? "Read with on-device text recognition and Apple Intelligence. Check anything marked."
                                      : "Read with on-device text recognition. Check anything marked.")
            }

            if draft.seat != nil || draft.car != nil {
                Section {
                    row("Seat", value: [draft.car.map { String(localized: "Car \($0)") }, draft.seat].compactMap { $0 }.joined(separator: ", "), field: .seat)
                } footer: {
                    Text("Seat and car aren't saved.")
                }
            }

            Section {
                Button("Use this ticket") { confirm() }
                    .disabled(draft.line == nil)
                Button("Scan again", action: onRetry)
            }
        }
    }

    private func row(_ title: LocalizedStringKey, value: String, field: TicketField) -> some View {
        LabeledContent(title) {
            HStack(spacing: 6) {
                Text(value.isEmpty ? "—" : value)
                confidenceDot(field)
            }
        }
    }

    @ViewBuilder
    private func badge(for field: TicketField) -> some View {
        if draft.needsReview.contains(field) {
            Label("Please check", systemImage: "exclamationmark.circle")
                .font(.footnote)
                .foregroundStyle(Theme.amber)
        }
    }

    private func confidenceDot(_ field: TicketField) -> some View {
        let value = draft.confidence(for: field)
        return Circle()
            .fill(value >= 0.8 ? Theme.green : value >= 0.5 ? Theme.amber : Theme.red)
            .frame(width: 8, height: 8)
            .accessibilityLabel("Confidence \(Int(value * 100)) percent")
    }

    private var lineBinding: Binding<ShinkansenLine?> {
        Binding(get: { draft.line }, set: { draft.line = $0; draft.confidence[.line] = 1 })
    }

    private var stationBinding: Binding<String> {
        Binding(get: { draft.departureStation ?? "" },
                set: { draft.departureStation = $0; draft.confidence[.departureStation] = 1 })
    }

    private func confirm() {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: departure)
        var confirmed = draft
        confirmed.departureTime = DateComponents(hour: parts.hour, minute: parts.minute)
        guard let plan = confirmed.toPlanDraft(calendar: .current) else { return }
        onConfirm(plan)
    }
}
