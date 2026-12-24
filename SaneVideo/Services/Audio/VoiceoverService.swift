import AppKit
import AVFoundation
import Combine
import Foundation

/// Text-to-speech voiceover generation using AVSpeechSynthesizer
@MainActor
@Observable
class VoiceoverService: NSObject {

    private let synthesizer = AVSpeechSynthesizer()

    var isGenerating = false

    /// Progress (0-1)
    var progress: Float = 0

    var availableVoices: [VoiceInfo] = []

    var selectedVoiceId: String = ""

    /// Speech rate (0.0 - 1.0, default 0.5)
    var speechRate: Float = 0.5

    /// Pitch multiplier (0.5 - 2.0, default 1.0)
    var pitchMultiplier: Float = 1.0

    private var audioOutput: AVAudioFile?
    private var completion: ((Result<URL, Error>) -> Void)?

    override init() {
        super.init()
        synthesizer.delegate = self
        loadAvailableVoices()
    }

    // MARK: - Public API

    func loadAvailableVoices() {
        let locale = Locale(identifier: Locale.preferredLanguages.first ?? "en-US")
        availableVoices = VoiceInfo.choices(
            from: AVSpeechSynthesisVoice.speechVoices().map { voice in
                VoiceInfo(
                    identifier: voice.identifier,
                    name: voice.name,
                    language: voice.language,
                    quality: voice.quality,
                    gender: voice.gender,
                    isNovelty: voice.voiceTraits.contains(.isNoveltyVoice)
                )
            },
            for: locale
        )

        if !availableVoices.contains(where: { $0.identifier == selectedVoiceId }), let best = availableVoices.first {
            selectedVoiceId = best.identifier
        }
    }

    func previewVoice(_ voiceId: String) {
        let utterance = AVSpeechUtterance(string: "Hello, this is a preview of the selected voice.")
        utterance.voice = AVSpeechSynthesisVoice(identifier: voiceId)
        utterance.rate = speechRate
        utterance.pitchMultiplier = pitchMultiplier

        synthesizer.speak(utterance)
    }

    func stopPreview() {
        synthesizer.stopSpeaking(at: .immediate)
    }

    func generateVoiceover(from text: String, outputURL: URL) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            isGenerating = true
            progress = 0

            let utterance = AVSpeechUtterance(string: text)
            utterance.voice = AVSpeechSynthesisVoice(identifier: selectedVoiceId)
            utterance.rate = speechRate
            utterance.pitchMultiplier = pitchMultiplier

            synthesizer.write(utterance) { [weak self] buffer in
                guard let self = self else { return }
                guard let pcmBuffer = buffer as? AVAudioPCMBuffer, pcmBuffer.frameLength > 0 else {
                    return
                }

                do {
                    if self.audioOutput == nil {
                        // Create audio file on first buffer
                        self.audioOutput = try AVAudioFile(
                            forWriting: outputURL,
                            settings: pcmBuffer.format.settings
                        )
                    }
                    try self.audioOutput?.write(from: pcmBuffer)
                } catch {
                    Task { @MainActor in
                        self.isGenerating = false
                        continuation.resume(throwing: error)
                    }
                }
            }

            self.completion = { result in
                Task { @MainActor [weak self] in
                    self?.isGenerating = false
                    self?.audioOutput = nil

                    switch result {
                    case .success:
                        continuation.resume()
                    case let .failure(error):
                        continuation.resume(throwing: error)
                    }
                }
            }
        }
    }

    func generateVoiceoverFromCaptions(_ captions: [Caption], outputURL: URL) async throws {
        let fullText = captions.map { $0.text }.joined(separator: " ")
        try await ExportActivity.run(savingTo: outputURL) { partial in
            try await withTaskCancellationHandler {
                try await self.generateVoiceover(from: fullText, outputURL: partial)
            } onCancel: {
                Task { @MainActor in self.synthesizer.stopSpeaking(at: .immediate) }
            }
        }
    }

    func estimateDuration(for text: String) -> TimeInterval {
        // Rough estimate based on word count and speech rate
        let words = text.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
        let wordsPerMinute = 150.0 * Double(speechRate * 2)
        return Double(words.count) / wordsPerMinute * 60
    }
}

// MARK: - AVSpeechSynthesizerDelegate

extension VoiceoverService: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(_: AVSpeechSynthesizer, didFinish _: AVSpeechUtterance) {
        Task { @MainActor in
            if let audioOutput = audioOutput {
                completion?(.success(audioOutput.url))
            }
            completion = nil
        }
    }

    nonisolated func speechSynthesizer(_: AVSpeechSynthesizer, willSpeakRangeOfSpeechString characterRange: NSRange, utterance: AVSpeechUtterance) {
        let total = utterance.speechString.count
        let progressValue = Float(characterRange.location + characterRange.length) / Float(total)

        Task { @MainActor in
            self.progress = progressValue
        }
    }

    nonisolated func speechSynthesizer(_: AVSpeechSynthesizer, didCancel _: AVSpeechUtterance) {
        Task { @MainActor in
            completion?(.failure(VoiceoverError.cancelled))
            completion = nil
        }
    }
}

// MARK: - Supporting Types

struct VoiceInfo: Identifiable {
    let identifier: String
    let name: String
    let language: String
    let quality: AVSpeechSynthesisVoiceQuality
    let gender: AVSpeechSynthesisVoiceGender
    var isNovelty = false

    var id: String { identifier }

    /// Apple's recorded human voices. The others (Eddy, Flo, Fred) are synthetic and sound like a machine.
    private var isNatural: Bool { quality != .default || identifier.hasPrefix("com.apple.voice.") }

    /// The voices to offer, best first: premium, enhanced, then standard, human voices before synthetic ones and
    /// the person's own region before others. Their own language comes first, then English. Joke voices
    /// (Bells, Bubbles) are left out.
    static func choices(from voices: [VoiceInfo], for locale: Locale, perLanguage: Int = 8) -> [VoiceInfo] {
        func code(_ identifier: String) -> String? { Locale(identifier: identifier).language.languageCode?.identifier }
        let own = code(locale.identifier) ?? "en"
        let region = locale.region?.identifier

        func rank(_ voice: VoiceInfo) -> [Int] {
            [
                -voice.quality.rawValue,
                voice.isNatural ? 0 : 1,
                Locale(identifier: voice.language).region?.identifier == region ? 0 : 1
            ]
        }
        return (own == "en" ? ["en"] : [own, "en"]).flatMap { language in
            voices
                .filter { !$0.isNovelty && code($0.language) == language }
                .sorted { first, second in
                    let (left, right) = (rank(first), rank(second))
                    return left == right ? first.name < second.name : left.lexicographicallyPrecedes(right)
                }
                .prefix(perLanguage)
        }
    }

    var displayName: String {
        let qualityBadge = quality == .premium ? " ★" : ""
        return "\(name)\(qualityBadge)"
    }
}

enum VoiceoverError: LocalizedError {
    case cancelled
    case noVoiceSelected
    case generationFailed

    var errorDescription: String? {
        switch self {
        case .cancelled: return "Voiceover generation was cancelled"
        case .noVoiceSelected: return "No voice selected"
        case .generationFailed: return "Failed to generate voiceover"
        }
    }
}
