import Foundation

public struct SSEFrame: Sendable, Equatable {
    public let event: String?
    public let data: String

    public init(event: String?, data: String) {
        self.event = event
        self.data = data
    }
}

/// Incremental parser for `text/event-stream`.
///
/// Feed it one line at a time (newline already stripped). It returns a frame
/// each time it reaches the blank line that terminates an SSE block. Comment
/// lines — which is how the API sends its keep-alive heartbeats — are dropped.
public struct SSEParser {
    private var eventName: String?
    private var dataLines: [String] = []

    public init() {}

    public mutating func consume(line: String) -> SSEFrame? {
        // A blank line dispatches whatever has accumulated.
        if line.isEmpty {
            defer {
                eventName = nil
                dataLines.removeAll()
            }
            guard !dataLines.isEmpty else { return nil }
            return SSEFrame(event: eventName, data: dataLines.joined(separator: "\n"))
        }

        // ":" introduces a comment / heartbeat.
        if line.hasPrefix(":") { return nil }

        guard let colon = line.firstIndex(of: ":") else {
            // A bare field name with no value carries no data we need.
            return nil
        }

        let field = String(line[line.startIndex..<colon])
        var value = String(line[line.index(after: colon)...])
        // The spec strips exactly one leading space after the colon.
        if value.hasPrefix(" ") { value.removeFirst() }

        switch field {
        case "event": eventName = value
        case "data": dataLines.append(value)
        default: break  // "id" and "retry" are irrelevant here: the stream has no replay.
        }
        return nil
    }
}
