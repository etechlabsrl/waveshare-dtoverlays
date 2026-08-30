import XCTest
@testable import ClaudeAgentKit

final class SpeechChunkerTests: XCTestCase {

    func testCodeBlockBecomesSpokenSummary() {
        let markdown = """
        Ecco la funzione:

        ```swift
        func foo() {
            print("bar")
        }
        ```

        Fatto.
        """
        let spoken = SpeechChunker.speakableText(from: markdown)
        XCTAssertTrue(spoken.contains("Blocco di codice, 3 righe, in swift."))
        XCTAssertFalse(spoken.contains("print"))
        XCTAssertTrue(spoken.contains("Fatto."))
    }

    func testUnterminatedFenceDoesNotLeakCode() {
        let markdown = """
        Guarda:

        ```python
        import os
        os.system("rm -rf /")
        """
        let spoken = SpeechChunker.speakableText(from: markdown)
        XCTAssertFalse(spoken.contains("rm -rf"))
        XCTAssertTrue(spoken.contains("Blocco di codice"))
    }

    func testMarkdownSyntaxIsStripped() {
        let markdown = """
        ## Titolo
        - **primo** punto
        - un [link](https://example.com/x) e `codice`
        """
        let spoken = SpeechChunker.speakableText(from: markdown)
        XCTAssertEqual(spoken, "Titolo\nprimo punto\nun link e codice")
    }

    func testBareURLIsNotReadOut() {
        let spoken = SpeechChunker.speakableText(from: "Vedi https://example.com/a/b?c=1 per i dettagli")
        XCTAssertEqual(spoken, "Vedi un link per i dettagli")
    }

    func testHorizontalRuleAndTableSeparatorAreDropped() {
        let markdown = """
        ---
        | File | Righe |
        |------|-------|
        | a.swift | 12 |
        """
        let spoken = SpeechChunker.speakableText(from: markdown)
        XCTAssertEqual(spoken, "File, Righe\na.swift, 12")
    }

    func testSentenceSplitKeepsDecimalsIntact() {
        let sentences = SpeechChunker.sentences(in: "La versione 3.5 è pronta. Compila senza errori.")
        XCTAssertEqual(sentences, ["La versione 3.5 è pronta.", "Compila senza errori."])
    }

    func testEllipsisDoesNotSplit() {
        let sentences = SpeechChunker.sentences(in: "Aspetta... ho finito.")
        XCTAssertEqual(sentences, ["Aspetta... ho finito."])
    }

    func testLongSentenceIsSplitUnderLimit() {
        let sentence = String(repeating: "parola ", count: 100).trimmingCharacters(in: .whitespaces)
        let pieces = SpeechChunker.split(sentence, limit: 100)
        XCTAssertGreaterThan(pieces.count, 1)
        for piece in pieces {
            XCTAssertLessThanOrEqual(piece.count, 100)
        }
        XCTAssertEqual(pieces.joined(separator: " "), sentence)
    }

    func testChunksAreNonEmptyAndOrdered() {
        let chunks = SpeechChunker.chunks(from: "Primo. Secondo.\n\nTerzo.")
        XCTAssertEqual(chunks, ["Primo.", "Secondo.", "Terzo."])
    }
}
