//
//  BoardScanSheet.swift
//  Shinkansleep — Features/BoardScan
//
//  Wave 3 (camera), docs/WAVE3.md §3: "Read departure board". Scan live (VisionKit), take a
//  photo or pick one; the board is read on this iPhone (`BoardScanService`) and the result
//  card shows the user's train, cross-checked with our status and their plan. The image is
//  never saved or sent anywhere, and nothing here moves an alarm.
//

import PhotosUI
import SwiftUI

struct BoardScanSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppServices.self) private var services

    @State private var pickerItem: PhotosPickerItem?
    @State private var showCamera = false
    @State private var showLive = false
    @State private var isReading = false
    @State private var result: BoardScanResult?
    @State private var errorText: String?
    @State private var planID: UUID?

    private var plans: [TrainPlan] { services.planStore.plans }
    private var plan: TrainPlan? { plans.first { $0.id == planID } }

    var body: some View {
        NavigationStack {
            Group {
                if let result {
                    BoardResultView(result: result, plans: plans, planID: $planID) {
                        self.result = nil
                    }
                } else {
                    chooser
                }
            }
            .creamBackground()
            .navigationTitle("Departure board")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
            }
        }
        .fullScreenCover(isPresented: $showLive) {
            BoardLiveScannerScreen { image in read(image) }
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
        .onAppear {
            if planID == nil { planID = Self.likelyPlan(plans, now: Date())?.id }
        }
    }

    private var chooser: some View {
        ScrollView {
            VStack(spacing: 20) {
                Image(systemName: "text.viewfinder")
                    .font(.system(size: 56))
                    .foregroundStyle(Theme.blue)
                    .accessibilityHidden(true)
                Text("Point the camera at the departure board. We'll find your train, its platform and any delay, and check them against our live status.")
                    .font(.system(.callout, design: .rounded))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(Theme.secondaryInk)

                if !plans.isEmpty {
                    BoardPlanPicker(plans: plans, planID: $planID)
                        .card()
                }

                if isReading {
                    ProgressView("Reading the board…")
                        .padding(.vertical, 12)
                } else {
                    VStack(spacing: 12) {
                        if BoardLiveScanner.isAvailable {
                            Button {
                                showLive = true
                            } label: {
                                Label("Scan live", systemImage: "camera.viewfinder")
                            }
                            .buttonStyle(PrimaryButtonStyle())
                        } else if CameraPicker.isAvailable {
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
                }
                if let errorText {
                    Text(errorText)
                        .font(.footnote)
                        .foregroundStyle(Theme.red)
                        .multilineTextAlignment(.center)
                }
                Text("Read on this iPhone. The picture isn't saved or sent anywhere.")
                    .font(.system(.footnote, design: .rounded))
                    .foregroundStyle(Theme.secondaryInk)
                    .multilineTextAlignment(.center)
            }
            .padding(24)
        }
    }

    private func read(_ image: UIImage) {
        isReading = true
        errorText = nil
        let plan = plan
        let modelEnabled = IntelligenceCoordinator.shared.store.smartFeaturesEnabled
        Task {
            defer { isReading = false }
            do {
                let scanned = try await BoardScanService.scan(image, plan: plan, modelEnabled: modelEnabled)
                if scanned.reading.isEmpty {
                    errorText = String(localized: "No departures found. Try again a little closer, with the rows level.")
                } else {
                    Haptics.success()
                    result = scanned
                }
            } catch {
                errorText = String(localized: "No departures found. Try again a little closer, with the rows level.")
            }
        }
    }

    /// The enabled plan whose departure is next (from 30 min ago), else the first enabled one.
    static func likelyPlan(_ plans: [TrainPlan], now: Date, calendar: Calendar = .current) -> TrainPlan? {
        let parts = calendar.dateComponents([.hour, .minute], from: now)
        let nowMinutes = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        let enabled = plans.filter(\.isEnabled)
        let upcoming = enabled.compactMap { plan -> (plan: TrainPlan, wait: Int)? in
            let departure = (plan.departureTime.hour ?? 0) * 60 + (plan.departureTime.minute ?? 0)
            let wait = BoardClock.circular(departure - nowMinutes)
            return wait >= -30 ? (plan, wait) : nil
        }
        return upcoming.min { $0.wait < $1.wait }?.plan ?? enabled.first
    }
}

/// "For: Commute to Tokyo" menu (or no plan).
struct BoardPlanPicker: View {
    var plans: [TrainPlan]
    @Binding var planID: UUID?

    var body: some View {
        HStack {
            Label("For", systemImage: "tram.fill")
                .font(.system(.subheadline, design: .rounded, weight: .semibold))
                .foregroundStyle(Theme.ink)
            Spacer()
            Picker("For", selection: $planID) {
                Text("No plan").tag(UUID?.none)
                ForEach(plans) { plan in
                    Text(plan.label).tag(UUID?.some(plan.id))
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
        }
    }
}
