import Foundation

/// A decoded session event, reduced to the cases the voice loop reacts to.
///
/// The API emits many more types (`span.*`, `session.usage`, thread events…);
/// everything we don't model lands in `.other` and is ignored by the UI.
public enum AgentEvent: Sendable, Equatable {
    /// Buffered assistant text. This is the authoritative record — the one we speak.
    case message(id: String, text: String)
    /// The agent started thinking. Carries no content by design.
    case thinking
    case toolUse(name: String)
    case toolResult(name: String?, isError: Bool)
    case statusRunning
    /// The agent finished its turn. `stopReason` explains why it stopped.
    case statusIdle(stopReason: String?)
    case terminated
    case error(message: String)
    /// A previewed message is starting (live-preview streams only).
    case deltaStart(id: String)
    /// Incremental text for a previewed message.
    case delta(id: String, text: String)
    case other(type: String)

    /// Identifier of the underlying session event, when it has one.
    /// `event_start` / `event_delta` report the id of the event they preview.
    public var eventID: String? {
        switch self {
        case .message(let id, _), .deltaStart(let id), .delta(let id, _): return id
        default: return nil
        }
    }
}

/// Why a session went idle. Only the values the voice loop treats specially.
public enum StopReason: String, Sendable {
    case endTurn = "end_turn"
    case requiresAction = "requires_action"
    case budgetReached = "budget_reached"
    case refusal
    case interrupted
}

enum SessionEventDecoder {
    private struct ContentBlock: Decodable {
        let type: String
        let text: String?
    }

    private struct Envelope: Decodable {
        let id: String?
        let type: String
        let content: [ContentBlock]?
        let stopReason: String?
        let name: String?
        let isError: Bool?
        let error: ErrorBody?
        let message: String?
        // event_start
        let event: PreviewRef?
        // event_delta
        let eventID: String?
        let delta: Delta?

        struct ErrorBody: Decodable {
            let message: String?
            let type: String?
        }

        struct PreviewRef: Decodable {
            let id: String?
            let type: String?
        }

        struct Delta: Decodable {
            let type: String?
            let index: Int?
            let content: ContentBlock?
        }

        enum CodingKeys: String, CodingKey {
            case id, type, content, name, error, message, event, delta
            case stopReason = "stop_reason"
            case isError = "is_error"
            case eventID = "event_id"
        }
    }

    /// Maps one `data:` payload from the SSE stream (or one element of the
    /// paginated event list) onto an `AgentEvent`.
    static func decode(_ data: Data) throws -> AgentEvent {
        let envelope = try JSONDecoder().decode(Envelope.self, from: data)
        let text = envelope.content?
            .compactMap { $0.type == "text" ? $0.text : nil }
            .joined(separator: "\n\n") ?? ""

        switch envelope.type {
        case "agent.message":
            return .message(id: envelope.id ?? "", text: text)
        case "agent.thinking":
            return .thinking
        case "agent.tool_use", "agent.mcp_tool_use", "agent.custom_tool_use":
            return .toolUse(name: envelope.name ?? "tool")
        case "agent.tool_result", "agent.mcp_tool_result":
            return .toolResult(name: envelope.name, isError: envelope.isError ?? false)
        case "session.status_running":
            return .statusRunning
        case "session.status_idle":
            return .statusIdle(stopReason: envelope.stopReason)
        case "session.status_terminated":
            return .terminated
        case "session.error":
            let detail = envelope.error?.message ?? envelope.message ?? "errore della sessione"
            return .error(message: detail)
        case "event_start":
            guard let id = envelope.event?.id else { return .other(type: envelope.type) }
            return .deltaStart(id: id)
        case "event_delta":
            guard let id = envelope.eventID,
                  let chunk = envelope.delta?.content?.text else {
                return .other(type: envelope.type)
            }
            return .delta(id: id, text: chunk)
        default:
            return .other(type: envelope.type)
        }
    }
}
