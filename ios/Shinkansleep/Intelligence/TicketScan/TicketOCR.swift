//
//  TicketOCR.swift
//  Shinkansleep — Intelligence
//
//  Text recognition for ticket scans (docs/AI.md 6.1): Vision's `VNRecognizeTextRequest`
//  (accurate, ja-JP + en-US, language correction) with the station and service names as
//  custom words, so "Shin-Yokohama" or "はやぶさ" are not "corrected" away. Lines are returned
//  top to bottom. Runs off the main actor.
//

import CoreGraphics
import Foundation
import ImageIO
import UIKit
@preconcurrency import Vision

enum TicketOCR {
    enum Failure: Error { case noImage, noText }

    private struct OCRInput: @unchecked Sendable {
        let cgImage: CGImage
        let orientation: CGImagePropertyOrientation
    }

    static var customWords: [String] {
        var words = TicketStations.allNames
        for service in TicketTextParser.services {
            words.append(service.english)
            words.append(service.japanese)
        }
        return words
    }

    static func recognize(_ image: UIImage) async throws -> [String] {
        guard let cgImage = image.cgImage else { throw Failure.noImage }
        let input = OCRInput(cgImage: cgImage, orientation: orientation(image.imageOrientation))
        let words = customWords
        let lines = try await Task.detached(priority: .userInitiated) {
            try recognizeSync(input, customWords: words)
        }.value
        guard !lines.isEmpty else { throw Failure.noText }
        return lines
    }

    private nonisolated static func recognizeSync(_ input: OCRInput, customWords: [String]) throws -> [String] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["ja-JP", "en-US"]
        request.usesLanguageCorrection = true
        request.customWords = customWords
        let handler = VNImageRequestHandler(cgImage: input.cgImage, orientation: input.orientation, options: [:])
        try handler.perform([request])
        let observations = request.results ?? []
        // Vision's origin is bottom-left: higher midY = higher on the ticket.
        let sorted = observations.sorted { a, b in
            if abs(a.boundingBox.midY - b.boundingBox.midY) > 0.01 { return a.boundingBox.midY > b.boundingBox.midY }
            return a.boundingBox.minX < b.boundingBox.minX
        }
        return sorted.compactMap { $0.topCandidates(1).first?.string }
    }

    private static func orientation(_ value: UIImage.Orientation) -> CGImagePropertyOrientation {
        switch value {
        case .up: .up
        case .down: .down
        case .left: .left
        case .right: .right
        case .upMirrored: .upMirrored
        case .downMirrored: .downMirrored
        case .leftMirrored: .leftMirrored
        case .rightMirrored: .rightMirrored
        @unknown default: .up
        }
    }
}
