import Foundation

/// Turns the agent's markdown into something a car speaker can read out.
///
/// Two jobs, and the first matters more than the second:
///
/// 1. **Drop what must not be spoken.** Code blocks, URLs and markdown syntax
///    are unbearable read aloud — a fenced block becomes "blocco di codice,
///    12 righe, swift" instead of 12 lines of punctuation.
/// 2. **Cut into utterances.** Speaking sentence by sentence is what makes
///    "ferma" responsive: the synthesizer stops at the next boundary instead
///    of finishing a five-paragraph answer.
public enum SpeechChunker {

    public static let defaultChunkLimit = 240

    // MARK: - Public API

    /// Markdown in, speakable prose out.
    public static func speakableText(from markdown: String) -> String {
        let withoutCode = stripCodeFences(markdown)
        let lines = withoutCode
            .components(separatedBy: .newlines)
            .map(cleanLine)
            .filter { !$0.isEmpty }
        return lines.joined(separator: "\n")
    }

    /// Speakable text, split into utterance-sized chunks.
    public static func chunks(from markdown: String,
                              limit: Int = defaultChunkLimit) -> [String] {
        let text = speakableText(from: markdown)
        guard !text.isEmpty else { return [] }
        return text
            .components(separatedBy: .newlines)
            .flatMap { sentences(in: $0) }
            .flatMap { split($0, limit: limit) }
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    // MARK: - Code fences

    /// Replaces ``` / ~~~ blocks with a spoken summary. Lines inside a fence are
    /// never emitted, so an unterminated fence swallows the rest of the message
    /// rather than reading it out — the safe failure direction here.
    static func stripCodeFences(_ text: String) -> String {
        var output: [String] = []
        var insideFence = false
        var language: String?
        var fenceLineCount = 0
        var fenceMarker = ""

        for line in text.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let isFence = trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~")

            if isFence {
                let marker = String(trimmed.prefix(3))
                if !insideFence {
                    insideFence = true
                    fenceMarker = marker
                    fenceLineCount = 0
                    let info = trimmed.dropFirst(3).trimmingCharacters(in: .whitespaces)
                    language = info.isEmpty ? nil : info.components(separatedBy: " ").first
                } else if marker == fenceMarker {
                    insideFence = false
                    output.append(codeBlockSummary(lines: fenceLineCount, language: language))
                    language = nil
                } else {
                    fenceLineCount += 1
                }
                continue
            }

            if insideFence {
                fenceLineCount += 1
            } else {
                output.append(line)
            }
        }

        if insideFence {
            output.append(codeBlockSummary(lines: fenceLineCount, language: language))
        }
        return output.joined(separator: "\n")
    }

    static func codeBlockSummary(lines: Int, language: String?) -> String {
        let count = lines == 1 ? "1 riga" : "\(lines) righe"
        if let language, !language.isEmpty {
            return "Blocco di codice, \(count), in \(language)."
        }
        return "Blocco di codice, \(count)."
    }

    // MARK: - Inline markdown

    static func cleanLine(_ line: String) -> String {
        var s = line.trimmingCharacters(in: .whitespaces)
        if s.isEmpty { return "" }

        // Horizontal rules carry no meaning aloud.
        if s.allSatisfy({ $0 == "-" || $0 == "=" || $0 == "*" || $0 == "_" }), s.count >= 3 {
            return ""
        }

        s = regexReplace(s, #"^#{1,6}\s+"#, with: "")            // headings
        s = regexReplace(s, #"^>\s*"#, with: "")                  // block quotes
        s = regexReplace(s, #"^\s*[-*+]\s+"#, with: "")           // bullets
        s = regexReplace(s, #"^\s*\d+[.)]\s+"#, with: "")         // numbered items
        s = regexReplace(s, #"^\s*\[[ xX]\]\s+"#, with: "")       // task boxes

        s = regexReplace(s, #"!\[([^\]]*)\]\([^)]*\)"#, with: "immagine")
        s = regexReplace(s, #"\[([^\]]*)\]\([^)]*\)"#, with: "$1")
        s = regexReplace(s, #"https?://\S+"#, with: "un link")

        s = s.replacingOccurrences(of: "**", with: "")
        s = s.replacingOccurrences(of: "__", with: "")
        s = s.replacingOccurrences(of: "`", with: "")
        s = s.replacingOccurrences(of: "*", with: "")

        // Table rows read better as comma-separated fields.
        if s.hasPrefix("|") {
            // A separator row (|---|---|) is pure layout.
            let body = s.replacingOccurrences(of: "|", with: "")
                .trimmingCharacters(in: .whitespaces)
            if body.allSatisfy({ $0 == "-" || $0 == ":" || $0 == " " }) { return "" }
            s = s.split(separator: "|")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
                .joined(separator: ", ")
        }

        s = regexReplace(s, #"\s{2,}"#, with: " ")
        return s.trimmingCharacters(in: .whitespaces)
    }

    // MARK: - Sentence splitting

    /// Splits on sentence terminators, leaving decimals ("3.5") and ellipses intact.
    static func sentences(in line: String) -> [String] {
        var result: [String] = []
        var current = ""
        let characters = Array(line)

        for (index, character) in characters.enumerated() {
            current.append(character)
            guard character == "." || character == "!" || character == "?" else { continue }

            let next = index + 1 < characters.count ? characters[index + 1] : nil
            // "3.5" and "v1.2" are one token, not two sentences.
            if character == ".", let next, next.isNumber,
               index > 0, characters[index - 1].isNumber {
                continue
            }
            // Run out the whole "..." before breaking.
            if let next, next == "." || next == "!" || next == "?" { continue }
            // A terminator must be followed by whitespace (or end of line).
            if let next, !next.isWhitespace { continue }

            // A lowercase word after the terminator means the sentence carries
            // on: "Aspetta... ho finito." is one breath, and so is "es. questo".
            var lookahead = index + 1
            while lookahead < characters.count, characters[lookahead].isWhitespace {
                lookahead += 1
            }
            if lookahead < characters.count, characters[lookahead].isLowercase { continue }

            result.append(current.trimmingCharacters(in: .whitespaces))
            current = ""
        }

        let tail = current.trimmingCharacters(in: .whitespaces)
        if !tail.isEmpty { result.append(tail) }
        return result.filter { !$0.isEmpty }
    }

    /// Breaks a sentence that is too long for one utterance, preferring commas.
    static func split(_ sentence: String, limit: Int) -> [String] {
        guard sentence.count > limit else { return [sentence] }

        var pieces: [String] = []
        var current = ""
        for word in sentence.split(separator: " ", omittingEmptySubsequences: true) {
            let candidate = current.isEmpty ? String(word) : current + " " + word
            if candidate.count > limit, !current.isEmpty {
                pieces.append(current)
                current = String(word)
            } else {
                current = candidate
            }
            // A comma is a natural place to breathe once we're past half the limit.
            if current.count >= limit / 2, current.hasSuffix(",") {
                pieces.append(current)
                current = ""
            }
        }
        if !current.isEmpty { pieces.append(current) }
        return pieces
    }

    // MARK: - Helpers

    static func regexReplace(_ input: String, _ pattern: String, with template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return input }
        let range = NSRange(input.startIndex..., in: input)
        return regex.stringByReplacingMatches(in: input, range: range, withTemplate: template)
    }
}
