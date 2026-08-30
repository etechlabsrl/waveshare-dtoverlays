import XCTest
@testable import ClaudeAgentKit

final class VoiceCommandRouterTests: XCTestCase {

    func testStopPhraseIsRecognised() {
        XCTAssertEqual(VoiceCommandRouter.command(for: "ferma"), .stopSpeaking)
        XCTAssertEqual(VoiceCommandRouter.command(for: "Basta!"), .stopSpeaking)
    }

    func testCommandAtTailOfAccumulatedTranscript() {
        // Recognition transcripts accumulate; the command lands at the end.
        XCTAssertEqual(VoiceCommandRouter.command(for: "ehm allora ripeti"), .repeatLast)
    }

    func testSubstringDoesNotFalseTrigger() {
        // The failure that matters: a request that merely contains "ferma".
        let transcript = "non fermarti finché i test non passano"
        XCTAssertEqual(VoiceCommandRouter.command(for: transcript), .dictation(transcript))
    }

    func testDictationPassesThroughUnchanged() {
        let transcript = "Apri il file di configurazione e aggiungi il timeout"
        XCTAssertEqual(VoiceCommandRouter.command(for: transcript), .dictation(transcript))
    }

    func testMultiWordPhrase() {
        XCTAssertEqual(VoiceCommandRouter.command(for: "nuova sessione"), .newSession)
        XCTAssertEqual(VoiceCommandRouter.command(for: "vai avanti"), .continueReading)
    }

    func testAccentsAndPunctuationAreIgnored() {
        XCTAssertEqual(VoiceCommandRouter.command(for: "  RIPETI, per favore  "), .repeatLast)
    }

    func testBargeInIgnoresNonPlaybackCommands() {
        XCTAssertNil(VoiceCommandRouter.bargeInCommand(for: "nuova sessione"))
        XCTAssertNil(VoiceCommandRouter.bargeInCommand(for: "aggiungi un test"))
        XCTAssertEqual(VoiceCommandRouter.bargeInCommand(for: "stop"), .stopSpeaking)
    }

    func testEmptyTranscript() {
        XCTAssertNil(VoiceCommandRouter.bargeInCommand(for: "   "))
        XCTAssertEqual(VoiceCommandRouter.command(for: ""), .dictation(""))
    }
}
