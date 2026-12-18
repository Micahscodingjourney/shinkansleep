//
//  BoardLiveScanner.swift
//  Shinkansleep — Features/BoardScan
//
//  Wave 3 (camera): the live camera for reading a departure board. VisionKit's
//  `DataScannerViewController` highlights text as the user aims (Japanese and English); the
//  "Read board" button takes a still with `capturePhoto()`, which then goes through the same
//  pipeline as a photo. Devices without live text scanning use `CameraPicker` instead.
//

import SwiftUI
import UIKit
import VisionKit

struct BoardLiveScanner: UIViewControllerRepresentable {
    /// Each increment asks for one still.
    var captureToken: Int
    var onImage: @MainActor (UIImage) -> Void
    var onFailure: @MainActor () -> Void

    /// Live text scanning is supported on this device and allowed (camera permission).
    @MainActor static var isAvailable: Bool {
        DataScannerViewController.isSupported && DataScannerViewController.isAvailable
    }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        DataScannerViewController(recognizedDataTypes: [.text(languages: ["ja", "en"])],
                                  qualityLevel: .accurate,
                                  recognizesMultipleItems: true,
                                  isHighFrameRateTrackingEnabled: false,
                                  isPinchToZoomEnabled: true,
                                  isGuidanceEnabled: false,
                                  isHighlightingEnabled: true)
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {
        if !scanner.isScanning { try? scanner.startScanning() }
        guard captureToken != context.coordinator.handledToken else { return }
        context.coordinator.handledToken = captureToken
        let onImage = onImage
        let onFailure = onFailure
        Task { @MainActor in
            do {
                let image = try await scanner.capturePhoto()
                onImage(image)
            } catch {
                onFailure()
            }
        }
    }

    static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Coordinator) {
        scanner.stopScanning()
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    @MainActor
    final class Coordinator {
        var handledToken = 0
    }
}

/// Full-screen live scanner with a "Read board" shutter and Cancel.
struct BoardLiveScannerScreen: View {
    var onImage: (UIImage) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var captureToken = 0
    @State private var isCapturing = false
    @State private var failed = false

    var body: some View {
        ZStack(alignment: .bottom) {
            BoardLiveScanner(captureToken: captureToken, onImage: { image in
                isCapturing = false
                onImage(image)
                dismiss()
            }, onFailure: {
                isCapturing = false
                failed = true
            })
            .ignoresSafeArea()

            VStack(spacing: 12) {
                Text(hint)
                    .font(.system(.subheadline, design: .rounded, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.black.opacity(0.55), in: .capsule)
                HStack(spacing: 16) {
                    Button("Cancel") { dismiss() }
                        .buttonStyle(.bordered)
                        .tint(.white)
                    Button {
                        isCapturing = true
                        failed = false
                        captureToken += 1
                    } label: {
                        Label("Read board", systemImage: "text.viewfinder")
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(isCapturing)
                }
            }
            .padding(20)
        }
        .background(Color.black)
    }

    private var hint: LocalizedStringKey {
        failed ? "Couldn't take the picture. Try again." : "Fit the departure rows in the frame, level."
    }
}
