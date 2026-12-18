//
//  AnnouncementSpeechSession.swift
//  Shinkansleep — Intelligence/Announcements
//
//  Wave 3 (listen), docs/WAVE3.md §4: the microphone → iOS 26 `SpeechAnalyzer` +
//  `SpeechTranscriber` (ja-JP) plumbing for the announcement listener.
//
//  - On device only: the Japanese speech model is an on-device asset. When it is not installed we
//    ask `AssetInventory` to install it; when the device or locale is not supported we fail soft
//    (`Failure.notSupported` / `.modelUnavailable`) and the UI says so. Nothing is sent anywhere.
//  - Never stores audio: buffers go from the input tap straight into the analyzer's stream and
//    are dropped; no file is written, no buffer is kept. Only text comes out.
//  - The tap block is built outside any actor (`AnnouncementAudioFeed.tapBlock`) so it is not
//    main-actor isolated: it runs on the audio thread.
//

import AVFoundation
import Foundation
import Speech

@available(iOS 26.0, *)
@MainActor
final class AnnouncementSpeechSession {
    enum Failure: Error, Equatable {
        /// This iPhone (or iOS) can't transcribe Japanese on device.
        case notSupported
        /// The Japanese speech model could not be installed (offline, no space…).
        case modelUnavailable
        /// Microphone access was refused.
        case microphoneDenied
        /// The audio engine could not start (another app holds the mic, a call…).
        case audio

        var isUnavailable: Bool { self == .notSupported || self == .modelUnavailable }

        var message: String {
            switch self {
            case .notSupported:
                String(localized: "This iPhone can't transcribe Japanese on device, so listening is off.")
            case .modelUnavailable:
                String(localized: "The Japanese speech model isn't on this iPhone yet. Connect to the internet and try again.")
            case .microphoneDenied:
                String(localized: "Allow the microphone in Settings to listen for announcements.")
            case .audio:
                String(localized: "Couldn't start the microphone. Try again in a moment.")
            }
        }
    }

    private var transcriber: SpeechTranscriber?
    private var analyzer: SpeechAnalyzer?
    private var inputContinuation: AsyncStream<AnalyzerInput>.Continuation?
    private var resultsTask: Task<Void, Never>?
    private let audioEngine = AVAudioEngine()
    private var tapInstalled = false

    // MARK: Permissions

    /// Microphone permission (asks once).
    static func requestMicrophone() async -> Bool {
        switch AVAudioApplication.shared.recordPermission {
        case .granted: return true
        case .denied: return false
        default: return await AVAudioApplication.requestRecordPermission()
        }
    }

    /// Speech recognition permission, asked once when undetermined. Not blocking: on-device
    /// transcription may not need it, and a refusal shows up as a start failure instead.
    nonisolated static func requestSpeechAuthorizationIfNeeded() async {
        guard SFSpeechRecognizer.authorizationStatus() == .notDetermined else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            SFSpeechRecognizer.requestAuthorization { _ in continuation.resume() }
        }
    }

    // MARK: Model

    /// The ja-JP locale as the transcriber spells it, nil when Japanese is not supported here.
    static func japaneseLocale() async -> Locale? {
        let supported = await SpeechTranscriber.supportedLocales
        return supported.first { $0.identifier(.bcp47) == "ja-JP" }
            ?? supported.first { $0.language.languageCode?.identifier == "ja" }
    }

    /// Makes sure the Japanese model is installed. `downloading` is called before a download.
    func prepare(downloading: @MainActor () -> Void) async throws {
        guard let locale = await Self.japaneseLocale() else { throw Failure.notSupported }
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [],
                                            reportingOptions: [.volatileResults], attributeOptions: [])
        self.transcriber = transcriber
        let wanted = locale.identifier(.bcp47)
        let installed = await SpeechTranscriber.installedLocales
        guard !installed.contains(where: { $0.identifier(.bcp47) == wanted }) else { return }
        do {
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                downloading()
                try await request.downloadAndInstall()
            }
        } catch {
            throw Failure.modelUnavailable
        }
    }

    // MARK: Run

    /// Starts the microphone and the analyzer. `onText` gets every (volatile and final) result.
    func start(onText: @escaping @MainActor (String, Bool) -> Void,
               onEnd: @escaping @MainActor () -> Void) async throws {
        guard let transcriber else { throw Failure.notSupported }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .default,
                                    options: [.mixWithOthers, .defaultToSpeaker, .allowBluetoothA2DP])
            try session.setActive(true)
        } catch {
            throw Failure.audio
        }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw Failure.audio
        }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        self.analyzer = analyzer
        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        inputContinuation = continuation

        resultsTask = Task { @MainActor in
            do {
                for try await result in transcriber.results {
                    onText(String(result.text.characters), result.isFinal)
                }
            } catch {
                // Ended with an error (model removed, analyzer stopped): the listener just stops.
            }
            onEnd()
        }

        do {
            try await analyzer.start(inputSequence: stream)
            let input = audioEngine.inputNode
            let inputFormat = input.outputFormat(forBus: 0)
            guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else { throw Failure.audio }
            let feed = AnnouncementAudioFeed(continuation: continuation, target: format)
            input.installTap(onBus: 0, bufferSize: 4096, format: inputFormat, block: AnnouncementAudioFeed.tapBlock(feed))
            tapInstalled = true
            audioEngine.prepare()
            try audioEngine.start()
        } catch {
            await stop()
            throw Failure.audio
        }
    }

    /// Stops the microphone and the analyzer. Safe to call twice.
    func stop() async {
        if tapInstalled {
            audioEngine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        audioEngine.stop()
        inputContinuation?.finish()
        inputContinuation = nil
        if let analyzer {
            try? await analyzer.finalizeAndFinishThroughEndOfInput()
        }
        analyzer = nil
        resultsTask?.cancel()
        resultsTask = nil
        transcriber = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

// MARK: - Audio feed

/// Converts tap buffers to the analyzer's format and yields them. Lives on the audio thread;
/// keeps no audio (each buffer is converted, handed over and forgotten).
@available(iOS 26.0, *)
final class AnnouncementAudioFeed: @unchecked Sendable {
    private let continuation: AsyncStream<AnalyzerInput>.Continuation
    private let target: AVAudioFormat
    private var converter: AVAudioConverter?
    private let lock = NSLock()

    init(continuation: AsyncStream<AnalyzerInput>.Continuation, target: AVAudioFormat) {
        self.continuation = continuation
        self.target = target
    }

    /// Built outside any actor so the block is not main-actor isolated (it runs on the audio thread).
    nonisolated static func tapBlock(_ feed: AnnouncementAudioFeed) -> AVAudioNodeTapBlock {
        { buffer, _ in feed.push(buffer) }
    }

    func push(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        defer { lock.unlock() }
        guard let converted = convert(buffer) else { return }
        continuation.yield(AnalyzerInput(buffer: converted))
    }

    private func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        if buffer.format == target { return buffer }
        if converter == nil || converter?.inputFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: target)
            converter?.primeMethod = .none
        }
        guard let converter, buffer.format.sampleRate > 0 else { return nil }
        let ratio = target.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 1
        guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return nil }
        nonisolated(unsafe) let source = buffer
        let supplied = SuppliedFlag()
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, inputStatus in
            if supplied.value {
                inputStatus.pointee = .noDataNow
                return nil
            }
            supplied.value = true
            inputStatus.pointee = .haveData
            return source
        }
        guard status != .error, output.frameLength > 0 else { return nil }
        return output
    }

    private final class SuppliedFlag: @unchecked Sendable {
        var value = false
    }
}
