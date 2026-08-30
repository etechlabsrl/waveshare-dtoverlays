import Foundation
import Combine
import ClaudeAgentKit
import os

/// The hands-free loop: listen, send, stream, speak, listen again.
///
/// Everything the driver experiences is sequenced here. The two rules that
/// shape the design:
///
/// * **A turn ends when the agent goes idle *and* the synthesizer has drained.**
///   One agent turn can emit several messages around its tool calls, so the
///   synthesizer running dry mid-turn is not the end of anything.
/// * **The microphone never reopens while an answer is still queued**, except
///   in barge-in mode where only "ferma" / "ripeti" / "annulla" are honoured.
@MainActor
final class VoiceLoopController: ObservableObject {

    enum LoopState: Equatable {
        case idle
        case connecting
        case listening
        case working
        case speaking
        case failed(String)
    }

    private enum ListeningMode {
        /// Full command set; the transcript becomes a message to the agent.
        case command
        /// Playback control only, while the synthesizer is talking.
        case bargeIn
    }

    // MARK: - Published state

    @Published private(set) var state: LoopState = .idle
    /// Live transcript of what the driver is saying.
    @Published private(set) var partialTranscript = ""
    /// What the agent is doing right now, e.g. "bash".
    @Published private(set) var activity: String?
    /// Running conversation, newest last.
    @Published private(set) var transcript: [Turn] = []
    @Published private(set) var sessionID: String?

    struct Turn: Identifiable, Equatable {
        enum Speaker { case driver, agent, system }
        let id = UUID()
        let speaker: Speaker
        let text: String
    }

    // MARK: - Dependencies

    private let log = Logger(subsystem: "eu.deepinclusion.claudecarplay", category: "loop")
    private let recognizer = SpeechRecognizerService()
    private let synthesizer = SpeechSynthesizerService()
    private var client: AgentSessionClient
    private var config: AgentConfig

    private var streamTask: Task<Void, Never>?
    private var mode: ListeningMode = .command
    /// The agent has gone idle; the turn ends once playback drains.
    private var turnComplete = false
    /// Everything the agent said this turn, kept apart from the playback queue
    /// so that "ripeti" still works after "ferma" has emptied it.
    private var lastAnswerChunks: [String] = []
    /// Consecutive turns that heard nothing. The loop stops after a few so the
    /// audio session is released instead of being held for the whole drive.
    private var silentTurns = 0
    private let maxSilentTurns = 3
    /// Keep the loop going after each answer.
    @Published var handsFree = true
    /// Listen for interrupt words while speaking. Needs the echo canceller.
    @Published var bargeInEnabled = true

    init(config: AgentConfig) {
        self.config = config
        self.client = AgentSessionClient(config: config)
        wireCallbacks()
    }

    func update(config: AgentConfig) {
        self.config = config
        Task { await client.update(config: config) }
    }

    private func wireCallbacks() {
        recognizer.onPartial = { [weak self] text in
            guard let self else { return }
            switch self.mode {
            case .command:
                self.partialTranscript = text
            case .bargeIn:
                if let command = VoiceCommandRouter.bargeInCommand(for: text) {
                    self.recognizer.stop()
                    self.perform(command)
                }
            }
        }

        recognizer.onFinal = { [weak self] text in
            guard let self else { return }
            switch self.mode {
            case .command:
                self.partialTranscript = ""
                self.handleUtterance(text)
            case .bargeIn:
                // Silence while we were talking. Keep an ear open.
                if self.synthesizer.isSpeaking { self.startBargeIn() }
            }
        }

        recognizer.onError = { [weak self] error in
            self?.fail(error.localizedDescription)
        }

        synthesizer.onFinished = { [weak self] in
            guard let self else { return }
            self.recognizer.stop()
            if case .failed = self.state {
                self.releaseAudio()
                return
            }
            if self.turnComplete {
                self.finishTurn()
            } else if self.bargeInEnabled {
                // More of this turn is still coming.
                self.startBargeIn()
            }
        }
    }

    // MARK: - Entry points

    /// Starts (or resumes) the hands-free loop.
    func begin() {
        switch state {
        case .listening, .working, .speaking: return
        default: break
        }

        Task {
            do {
                // Leaving idle is what puts the voice-control template on the
                // CarPlay screen, and the guide only permits recording while
                // that template is showing. So the state change comes first,
                // the audio session second, the microphone last.
                state = .connecting
                guard await SpeechRecognizerService.requestAuthorization() else {
                    fail("Permesso microfono o riconoscimento vocale negato.")
                    return
                }
                try AudioSessionManager.activateForVoice()
                silentTurns = 0
                try await ensureSession()
                startListening()
            } catch {
                fail(error.localizedDescription)
            }
        }
    }

    /// Stops everything and releases the audio route.
    ///
    /// Leaves `handsFree` alone: it is the user's preference, not loop state.
    func end() {
        synthesizer.reset()
        streamTask?.cancel()
        streamTask = nil
        goIdle()
    }

    /// Back to rest, with the car's own audio handed back.
    private func goIdle() {
        state = .idle
        releaseAudio()
    }

    private func releaseAudio() {
        recognizer.stop()
        AudioSessionManager.deactivate()
    }

    /// Abandons the session and starts a new one on the next turn.
    func resetSession() {
        streamTask?.cancel()
        streamTask = nil
        sessionID = nil
        transcript.removeAll()
        synthesizer.reset()
        announce("Nuova sessione.")
    }

    func repeatLastAnswer() {
        perform(.repeatLast)
    }

    func interruptAgent() {
        perform(.interruptAgent)
    }

    // MARK: - Session and stream

    private func ensureSession() async throws {
        if sessionID != nil, streamTask != nil { return }
        state = .connecting

        let id: String
        if let existing = sessionID {
            id = existing
        } else {
            id = try await client.createSession()
            sessionID = id
            log.info("session created")
        }

        // Stream-first ordering: the SSE stream carries only events that occur
        // after it opens, so it must be live before any message is sent.
        let stream = client.eventStream(for: id)
        streamTask = Task { [weak self] in
            do {
                for try await event in stream {
                    guard let self else { return }
                    await MainActor.run { self.handle(event) }
                }
            } catch {
                guard let self, !Task.isCancelled else { return }
                await MainActor.run { self.fail(error.localizedDescription) }
            }
        }
    }

    // MARK: - Listening

    private func startListening() {
        recognizer.stop()
        mode = .command
        recognizer.endpointSilence = 1.4
        partialTranscript = ""
        do {
            try recognizer.start()
            state = .listening
        } catch {
            fail(error.localizedDescription)
        }
    }

    private func startBargeIn() {
        guard bargeInEnabled else { return }
        // Already listening for interrupts — restarting would only lose audio.
        guard !(recognizer.isRunning && mode == .bargeIn) else { return }
        recognizer.stop()
        mode = .bargeIn
        // Long, because in this mode the timer firing means nothing happened.
        recognizer.endpointSilence = 8
        try? recognizer.start()
    }

    private func handleUtterance(_ text: String) {
        guard !text.isEmpty else {
            silentTurns += 1
            // Holding the microphone open through a silent drive would keep the
            // car's own audio muted for no reason.
            guard silentTurns < maxSilentTurns, handsFree else {
                goIdle()
                return
            }
            startListening()
            return
        }
        silentTurns = 0
        perform(VoiceCommandRouter.command(for: text))
    }

    private func perform(_ command: VoiceCommand) {
        switch command {
        case .stopSpeaking:
            // Stop the voice but keep the queue: "continua" needs to know where
            // it got to, and "ripeti" needs the answer to still exist.
            synthesizer.cancel()
            if handsFree { startListening() } else { goIdle() }

        case .repeatLast:
            guard !lastAnswerChunks.isEmpty else {
                announce("Non ho ancora niente da ripetere.")
                return
            }
            let chunks = lastAnswerChunks
            synthesizer.reset()
            state = .speaking
            synthesizer.enqueue(chunks)
            startBargeIn()

        case .continueReading:
            let chunks = synthesizer.remaining
            guard !chunks.isEmpty else {
                announce("Ho già letto tutto.")
                return
            }
            synthesizer.reset()
            state = .speaking
            synthesizer.enqueue(chunks)
            startBargeIn()

        case .interruptAgent:
            synthesizer.reset()
            guard let id = sessionID else { return }
            Task {
                try? await client.interrupt(sessionID: id)
                announce("Fermato.")
            }

        case .newSession:
            resetSession()

        case .dictation(let text):
            send(text)
        }
    }

    private func send(_ text: String) {
        transcript.append(Turn(speaker: .driver, text: text))
        synthesizer.reset()
        lastAnswerChunks.removeAll()
        turnComplete = false
        activity = nil
        state = .working

        Task {
            do {
                try await ensureSession()
                guard let id = sessionID else { throw AgentClientError.notConfigured }
                try await client.send(text: text, to: id)
            } catch {
                fail(error.localizedDescription)
            }
        }
    }

    // MARK: - Event handling

    private func handle(_ event: AgentEvent) {
        switch event {
        case .statusRunning:
            state = .working

        case .thinking:
            activity = "sta ragionando"

        case .toolUse(let name):
            activity = name

        case .toolResult:
            activity = nil

        case .message(_, let text):
            transcript.append(Turn(speaker: .agent, text: text))
            let chunks = SpeechChunker.chunks(from: text)
            guard !chunks.isEmpty else { return }
            lastAnswerChunks.append(contentsOf: chunks)
            state = .speaking
            synthesizer.enqueue(chunks)
            startBargeIn()

        case .statusIdle(let stopReason):
            activity = nil
            switch StopReason(rawValue: stopReason ?? "") {
            case .requiresAction:
                announce("Claude aspetta una conferma che non posso dare in auto.")
            case .budgetReached:
                announce("Budget della sessione esaurito.")
            case .refusal:
                announce("Claude ha rifiutato la richiesta.")
            default:
                break
            }
            turnComplete = true
            if !synthesizer.isSpeaking { finishTurn() }

        case .terminated:
            announce("Sessione terminata.")
            streamTask?.cancel()
            streamTask = nil
            sessionID = nil

        case .error(let message):
            fail(message)

        case .deltaStart, .delta, .other:
            break
        }
    }

    /// The agent is idle and everything queued has been spoken.
    private func finishTurn() {
        turnComplete = false
        activity = nil
        if handsFree {
            startListening()
        } else {
            goIdle()
        }
    }

    // MARK: - Feedback

    /// Says something in our own voice, outside the agent's transcript.
    private func announce(_ text: String) {
        transcript.append(Turn(speaker: .system, text: text))
        state = .speaking
        synthesizer.enqueue([text])
    }

    private func fail(_ message: String) {
        log.error("\(message, privacy: .public)")
        recognizer.stop()
        state = .failed(message)
        transcript.append(Turn(speaker: .system, text: message))
        synthesizer.enqueue(["Errore. \(message)"])
    }
}
