import AVFoundation
import os

/// Reads the agent's answers out loud, one chunk at a time.
///
/// Chunking matters for responsiveness, not for pronunciation: because each
/// sentence is its own utterance, "ferma" stops playback at the next boundary
/// and the position is known, so "continua" can pick the answer back up
/// instead of restarting it.
@MainActor
final class SpeechSynthesizerService: NSObject {

    private let log = Logger(subsystem: "eu.deepinclusion.claudecarplay", category: "speech-out")
    private let synthesizer = AVSpeechSynthesizer()
    private var queue: [String] = []
    private var spokenCount = 0

    /// Slightly above the system default: the default reads too slowly to keep
    /// up with a train of thought.
    var rate: Float = AVSpeechUtteranceDefaultSpeechRate * 1.05

    var onFinished: (@MainActor () -> Void)?

    private(set) var isSpeaking = false

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    /// The best Italian voice installed on the device.
    private lazy var voice: AVSpeechSynthesisVoice? = {
        let italian = AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix("it") }
        let byQuality = italian.sorted { lhs, rhs in
            quality(lhs.quality) > quality(rhs.quality)
        }
        return byQuality.first ?? AVSpeechSynthesisVoice(language: "it-IT")
    }()

    private func quality(_ value: AVSpeechSynthesisVoiceQuality) -> Int {
        switch value {
        case .premium: return 3
        case .enhanced: return 2
        default: return 1
        }
    }

    /// Appends to the queue rather than replacing it: one agent turn can produce
    /// several messages (text, a tool call, more text), and each must be read in
    /// the order it arrived instead of cutting off the one before it.
    func enqueue(_ chunks: [String]) {
        guard !chunks.isEmpty else { return }
        queue.append(contentsOf: chunks)
        isSpeaking = true
        for chunk in chunks {
            let utterance = AVSpeechUtterance(string: chunk)
            utterance.voice = voice
            utterance.rate = rate
            utterance.postUtteranceDelay = 0.08
            synthesizer.speak(utterance)
        }
    }

    /// Stops immediately. What was not yet spoken stays available via `remaining`.
    func cancel() {
        if synthesizer.isSpeaking || synthesizer.isPaused {
            synthesizer.stopSpeaking(at: .immediate)
        }
        isSpeaking = false
    }

    /// Drops the queue as well as stopping playback. Used when a new turn begins.
    func reset() {
        cancel()
        queue.removeAll()
        spokenCount = 0
    }

    /// The chunks that were queued but never spoken.
    var remaining: [String] {
        guard spokenCount < queue.count else { return [] }
        return Array(queue[spokenCount...])
    }

    /// Everything that was queued, for "ripeti".
    var all: [String] { queue }
}

extension SpeechSynthesizerService: AVSpeechSynthesizerDelegate {

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer,
                                       didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in
            self.spokenCount += 1
            if self.spokenCount >= self.queue.count {
                self.isSpeaking = false
                self.onFinished?()
            }
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer,
                                       didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in
            self.isSpeaking = false
        }
    }
}
