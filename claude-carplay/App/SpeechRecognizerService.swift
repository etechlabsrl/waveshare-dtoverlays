import AVFoundation
import Speech
import os

/// Microphone capture plus on-going transcription.
///
/// `SFSpeechRecognizer` never decides on its own that the speaker has finished,
/// so end-of-turn is detected here: a timer that resets on every partial result
/// and fires after a stretch of silence.
@MainActor
final class SpeechRecognizerService: NSObject {

    enum RecognizerError: LocalizedError {
        case unauthorized
        case unavailable
        case noAudioInput

        var errorDescription: String? {
            switch self {
            case .unauthorized: return "Permesso per microfono o riconoscimento vocale negato."
            case .unavailable: return "Riconoscimento vocale non disponibile per l'italiano."
            case .noAudioInput: return "Nessun ingresso audio disponibile."
            }
        }
    }

    /// Silence after which the utterance is considered finished.
    var endpointSilence: TimeInterval = 1.4
    /// Hard cap on a single utterance, so a noisy cabin can't listen forever.
    var maxUtterance: TimeInterval = 30

    private let log = Logger(subsystem: "eu.deepinclusion.claudecarplay", category: "speech-in")
    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "it-IT"))
    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var silenceTimer: Timer?
    private var deadlineTimer: Timer?
    private var lastTranscript = ""

    var onPartial: (@MainActor (String) -> Void)?
    var onFinal: (@MainActor (String) -> Void)?
    var onError: (@MainActor (Error) -> Void)?

    private(set) var isRunning = false

    // MARK: - Authorization

    static func requestAuthorization() async -> Bool {
        let speech = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
        guard speech == .authorized else { return false }

        return await withCheckedContinuation { continuation in
            AVAudioApplication.requestRecordPermission { continuation.resume(returning: $0) }
        }
    }

    // MARK: - Capture

    func start() throws {
        guard !isRunning else { return }
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else {
            throw RecognizerError.unauthorized
        }
        guard let recognizer, recognizer.isAvailable else {
            throw RecognizerError.unavailable
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        request.addsPunctuation = true
        self.request = request

        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0 else { throw RecognizerError.noAudioInput }

        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak request] buffer, _ in
            request?.append(buffer)
        }

        engine.prepare()
        try engine.start()

        lastTranscript = ""
        isRunning = true

        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            guard let self else { return }
            Task { @MainActor in
                if let result {
                    let text = result.bestTranscription.formattedString
                    if text != self.lastTranscript {
                        self.lastTranscript = text
                        self.onPartial?(text)
                        self.restartSilenceTimer()
                    }
                    if result.isFinal { self.finish() }
                }
                if let error {
                    // A cancelled task after a normal stop is not a failure.
                    if self.isRunning {
                        self.log.error("recognition: \(error.localizedDescription, privacy: .public)")
                        self.stop()
                        self.onError?(error)
                    }
                }
            }
        }

        restartSilenceTimer()
        deadlineTimer?.invalidate()
        deadlineTimer = Timer.scheduledTimer(withTimeInterval: maxUtterance, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.finish() }
        }
    }

    /// Stops capture and discards whatever was heard.
    func stop() {
        guard isRunning else { return }
        isRunning = false
        silenceTimer?.invalidate(); silenceTimer = nil
        deadlineTimer?.invalidate(); deadlineTimer = nil
        engine.inputNode.removeTap(onBus: 0)
        if engine.isRunning { engine.stop() }
        request?.endAudio()
        task?.cancel()
        request = nil
        task = nil
    }

    // MARK: - Endpointing

    private func restartSilenceTimer() {
        silenceTimer?.invalidate()
        silenceTimer = Timer.scheduledTimer(withTimeInterval: endpointSilence, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.finish() }
        }
    }

    /// Stops capture and hands over whatever was heard.
    private func finish() {
        guard isRunning else { return }
        let transcript = lastTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        stop()
        onFinal?(transcript)
    }
}
