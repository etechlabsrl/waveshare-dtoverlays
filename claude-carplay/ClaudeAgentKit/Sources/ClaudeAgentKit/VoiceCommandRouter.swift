import Foundation

/// What the driver just asked for.
public enum VoiceCommand: Sendable, Equatable {
    /// Shut the synthesizer up, keep the answer.
    case stopSpeaking
    /// Read the last answer again from the top.
    case repeatLast
    /// Resume reading an answer that was cut short.
    case continueReading
    /// Tell the agent to abandon what it is doing (`user.interrupt`).
    case interruptAgent
    /// Throw the session away and start a fresh one.
    case newSession
    /// Not a command — send it to the agent as a message.
    case dictation(String)
}

/// Recognises a small set of Italian control phrases before anything is sent
/// to the agent.
///
/// Matching is deliberately strict: only the **last few words** of the
/// utterance are considered, and they must match a phrase exactly. Substring
/// matching would make "non fermarti finché non compila" stop the playback,
/// which is precisely the failure you cannot debug at 130 km/h.
public enum VoiceCommandRouter {

    static let stopPhrases: Set<String> = [
        "stop", "ferma", "fermati", "basta", "zitto", "silenzio", "taci", "ok basta"
    ]
    static let repeatPhrases: Set<String> = [
        "ripeti", "ripetilo", "come hai detto", "non ho capito", "di nuovo", "ripeti per favore"
    ]
    static let continuePhrases: Set<String> = [
        "continua", "vai avanti", "prosegui", "continua a leggere", "avanti"
    ]
    static let interruptPhrases: Set<String> = [
        "annulla", "interrompi", "lascia stare", "cambia idea", "fermati subito"
    ]
    static let newSessionPhrases: Set<String> = [
        "nuova sessione", "ricomincia", "riparti da zero", "azzera", "nuova chat"
    ]

    /// Longest phrase we recognise, in words. Bounds how far back we look.
    static let maxPhraseWords = 4

    /// Full routing, used when the app is idle and listening for a request.
    public static func command(for transcript: String) -> VoiceCommand {
        let normalized = normalize(transcript)
        guard !normalized.isEmpty else { return .dictation("") }

        if matches(normalized, stopPhrases) { return .stopSpeaking }
        if matches(normalized, repeatPhrases) { return .repeatLast }
        if matches(normalized, continuePhrases) { return .continueReading }
        if matches(normalized, interruptPhrases) { return .interruptAgent }
        if matches(normalized, newSessionPhrases) { return .newSession }

        return .dictation(transcript.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Restricted routing, used while the synthesizer is talking (barge-in).
    ///
    /// Only playback control is honoured here. Anything else is ignored rather
    /// than queued, because a partial transcript captured over the top of our
    /// own speech is the least trustworthy input the app ever sees.
    public static func bargeInCommand(for transcript: String) -> VoiceCommand? {
        let normalized = normalize(transcript)
        guard !normalized.isEmpty else { return nil }

        if matches(normalized, stopPhrases) { return .stopSpeaking }
        if matches(normalized, repeatPhrases) { return .repeatLast }
        if matches(normalized, interruptPhrases) { return .interruptAgent }
        return nil
    }

    // MARK: - Matching

    /// True when the utterance *ends* with one of the phrases. Recognition
    /// transcripts accumulate, so the command is at the tail, not the head.
    static func matches(_ normalized: String, _ phrases: Set<String>) -> Bool {
        let words = normalized.split(separator: " ").map(String.init)
        guard !words.isEmpty else { return false }

        let window = min(maxPhraseWords, words.count)
        for length in 1...window {
            let tail = words.suffix(length).joined(separator: " ")
            if phrases.contains(tail) { return true }
        }
        return false
    }

    static func normalize(_ text: String) -> String {
        let folded = text.folding(options: [.diacriticInsensitive, .caseInsensitive],
                                 locale: Locale(identifier: "it_IT"))
        let stripped = folded.unicodeScalars
            .map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " }
        return String(stripped)
            .split(separator: " ", omittingEmptySubsequences: true)
            .joined(separator: " ")
    }
}
