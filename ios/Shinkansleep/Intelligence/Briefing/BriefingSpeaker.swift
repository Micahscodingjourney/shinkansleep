//
//  BriefingSpeaker.swift
//  Shinkansleep — Intelligence
//
//  Speaks the briefing with AVSpeechSynthesizer. Uses the `.ambient` audio category so the
//  ring/silent switch is respected (AI.md 4.2 suggested `.playback`; the owner asked for
//  silent mode to win), preferring premium/enhanced installed voices.
//

import AVFoundation
import Foundation
import Observation

@MainActor
@Observable
final class BriefingSpeaker {
    static let shared = BriefingSpeaker()

    private(set) var isSpeaking = false
    @ObservationIgnored private let synthesizer = AVSpeechSynthesizer()
    @ObservationIgnored private var watcher: Task<Void, Never>?

    func speak(_ text: String, locale: Locale, voiceIdentifier: String? = nil) {
        stop()
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.ambient)
        try? session.setActive(true)

        let utterance = AVSpeechUtterance(string: text)
        let language = locale.identifier.hasPrefix("ja") ? "ja-JP" : "en-US"
        utterance.voice = voiceIdentifier.flatMap(AVSpeechSynthesisVoice.init(identifier:))
            .flatMap { $0.language.hasPrefix(String(language.prefix(2))) ? $0 : nil }
            ?? Self.bestVoice(language: language)
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        synthesizer.speak(utterance)
        isSpeaking = true
        // Poll instead of a delegate (keeps this class free of nonisolated callbacks).
        watcher = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(300))
                guard let self else { return }
                if !self.synthesizer.isSpeaking {
                    self.isSpeaking = false
                    try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
                    return
                }
            }
        }
    }

    func stop() {
        watcher?.cancel()
        watcher = nil
        if synthesizer.isSpeaking { synthesizer.stopSpeaking(at: .immediate) }
        isSpeaking = false
    }

    /// Installed voices for a language, best quality first.
    static func voices(language: String) -> [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language == language }
            .sorted { $0.quality.rawValue > $1.quality.rawValue }
    }

    static func bestVoice(language: String) -> AVSpeechSynthesisVoice? {
        voices(language: language).first ?? AVSpeechSynthesisVoice(language: language)
    }
}
