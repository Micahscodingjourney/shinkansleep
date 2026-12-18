//
//  BoardOCR.swift
//  Shinkansleep — Intelligence
//
//  Wave 3 (camera), docs/WAVE3.md §3: text recognition for a departure-board photo.
//
//  1. iOS 26 Vision `RecognizeDocumentsRequest` first: it finds the board's table and hands
//     back one row per departure, which is exactly the parser's unit. Paragraphs outside the
//     table (station name, line, notices) come along as headings.
//  2. If that fails or finds fewer than two departures (LED boards often are not read as a
//     table), `VNRecognizeTextRequest` (accurate, ja-JP + en-US, station and train-type names
//     as custom words) returns every fragment with its box; `BoardTextParser.assembleRows`
//     joins the fragments into rows.
//
//  Everything runs on this iPhone; the image is not stored and nothing is sent anywhere.
//

import CoreGraphics
import Foundation
import ImageIO
import UIKit
@preconcurrency import Vision

enum BoardOCR {
    enum Failure: Error { case noImage, noText }

    struct Output: Sendable {
        var lines: [BoardOCRLine]
        /// "documents" or "text" (logged in the result for debugging).
        var engine: String
    }

    private struct OCRInput: @unchecked Sendable {
        let cgImage: CGImage
        let orientation: CGImagePropertyOrientation
    }

    /// Station names, train types and board words, so Vision does not "correct" them away.
    static var customWords: [String] {
        var seen = Set<String>()
        var words: [String] = []
        let all = TicketStations.allNames + StationCatalog.all.flatMap { [$0.nameEn, $0.nameJa] } + BoardTextParser.vocabulary
        for word in all where seen.insert(word).inserted { words.append(word) }
        return words
    }

    static func recognize(_ image: UIImage) async throws -> Output {
        guard let cgImage = image.cgImage else { throw Failure.noImage }

        if let data = image.jpegData(compressionQuality: 0.9) {
            let rows = await documentRows(data)
            if BoardTextParser.parse(lines: rows).rows.count >= 2 {
                return Output(lines: rows, engine: "documents")
            }
        }

        let input = OCRInput(cgImage: cgImage, orientation: orientation(image.imageOrientation))
        let words = customWords
        let lines = try await Task.detached(priority: .userInitiated) {
            try recognizeSync(input, customWords: words)
        }.value
        guard !lines.isEmpty else { throw Failure.noText }
        return Output(lines: lines, engine: "text")
    }

    // MARK: iOS 26 document recognition

    /// Headings (paragraphs outside any table) first, then each table row as one line with
    /// its cells in column order. Empty on any failure.
    private nonisolated static func documentRows(_ data: Data) async -> [BoardOCRLine] {
        var request = RecognizeDocumentsRequest()
        request.textRecognitionOptions.recognitionLanguages = [Locale.Language(identifier: "ja-JP"),
                                                               Locale.Language(identifier: "en-US")]
        request.textRecognitionOptions.useLanguageCorrection = true
        guard let observations = try? await request.perform(on: data),
              let document = observations.first?.document else { return [] }

        let tableBoxes = document.tables.map { $0.boundingRegion.boundingBox.cgRect }
        var lines: [BoardOCRLine] = []
        for paragraph in document.paragraphs {
            let box = paragraph.boundingRegion.boundingBox.cgRect
            let insideTable = tableBoxes.contains { $0.minY <= box.midY && box.midY <= $0.maxY }
            let text = paragraph.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
            if !insideTable, !text.isEmpty {
                for line in text.components(separatedBy: .newlines) where !line.isEmpty { lines.append(BoardOCRLine(line)) }
            }
        }
        for table in document.tables {
            for cells in table.rows {
                let ordered = cells.sorted { $0.columnRange.lowerBound < $1.columnRange.lowerBound }
                let text = ordered
                    .map { $0.content.text.transcript.replacingOccurrences(of: "\n", with: " ") }
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                    .joined(separator: " ")
                if !text.isEmpty { lines.append(BoardOCRLine(text)) }
            }
        }
        return lines
    }

    // MARK: Vision text recognition (fallback)

    private nonisolated static func recognizeSync(_ input: OCRInput, customWords: [String]) throws -> [BoardOCRLine] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["ja-JP", "en-US"]
        request.usesLanguageCorrection = true
        request.customWords = customWords
        let handler = VNImageRequestHandler(cgImage: input.cgImage, orientation: input.orientation, options: [:])
        try handler.perform([request])
        return (request.results ?? []).compactMap { observation in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            // Vision's origin is bottom-left; the parser's boxes are top-left.
            let b = observation.boundingBox
            return BoardOCRLine(candidate.string, confidence: Double(candidate.confidence),
                                box: BoardBox(x: Double(b.minX), y: Double(1 - b.maxY),
                                              width: Double(b.width), height: Double(b.height)))
        }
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
