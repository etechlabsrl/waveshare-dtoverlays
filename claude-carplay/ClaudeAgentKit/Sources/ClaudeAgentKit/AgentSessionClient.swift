import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum AgentClientError: Error, LocalizedError {
    case notConfigured
    case http(status: Int, body: String)
    case badResponse
    case streamEnded

    public var errorDescription: String? {
        switch self {
        case .notConfigured:
            return "Configurazione incompleta: servono API key, agent ID e environment ID."
        case .http(let status, let body):
            return "Errore HTTP \(status): \(body)"
        case .badResponse:
            return "Risposta non valida dall'API."
        case .streamEnded:
            return "Lo stream si è chiuso."
        }
    }
}

/// Talks to the Anthropic Managed Agents API: creates sessions, sends the
/// driver's messages, and streams the agent's events back.
public actor AgentSessionClient {

    private var config: AgentConfig
    private let session: URLSession

    public init(config: AgentConfig) {
        self.config = config
        let configuration = URLSessionConfiguration.default
        // The SSE stream is long-lived and kept warm by server heartbeats, so
        // this is an inactivity timeout, not a total-duration cap.
        configuration.timeoutIntervalForRequest = 120
        configuration.timeoutIntervalForResource = 60 * 60
        configuration.waitsForConnectivity = true
        self.session = URLSession(configuration: configuration)
    }

    public func update(config: AgentConfig) {
        self.config = config
    }

    // MARK: - Session lifecycle

    /// Creates a session and returns its ID.
    public func createSession(title: String = "CarPlay") async throws -> String {
        guard config.isComplete else { throw AgentClientError.notConfigured }

        var body: [String: Any] = [
            "agent": config.agentID,
            "environment_id": config.environmentID,
            "title": title
        ]

        if let repo = config.repository, !repo.url.isEmpty {
            var resource: [String: Any] = [
                "type": "github_repository",
                "url": repo.url,
                "mount_path": repo.mountPath
            ]
            if let branch = repo.branch, !branch.isEmpty {
                resource["branch"] = branch
            }
            if let token = repo.authorizationToken, !token.isEmpty {
                resource["authorization_token"] = token
            }
            body["resources"] = [resource]
        }

        let data = try await perform(method: "POST", path: "/v1/sessions", body: body)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = json["id"] as? String else {
            throw AgentClientError.badResponse
        }
        return id
    }

    /// Queues a user message. Safe to call while the agent is still working —
    /// events are processed server-side in order.
    public func send(text: String, to sessionID: String) async throws {
        let body: [String: Any] = [
            "events": [[
                "type": "user.message",
                "content": [["type": "text", "text": text]]
            ]]
        ]
        _ = try await perform(method: "POST", path: "/v1/sessions/\(sessionID)/events", body: body)
    }

    /// Tells the agent to abandon the current turn.
    public func interrupt(sessionID: String) async throws {
        let body: [String: Any] = ["events": [["type": "user.interrupt"]]]
        _ = try await perform(method: "POST", path: "/v1/sessions/\(sessionID)/events", body: body)
    }

    /// Full event history, used to close the gap after a dropped stream.
    public func history(for sessionID: String) async throws -> [AgentEvent] {
        let data = try await perform(method: "GET", path: "/v1/sessions/\(sessionID)/events", body: nil)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = json["data"] as? [[String: Any]] else {
            throw AgentClientError.badResponse
        }
        return items.compactMap { item in
            guard let raw = try? JSONSerialization.data(withJSONObject: item) else { return nil }
            return try? SessionEventDecoder.decode(raw)
        }
    }

    // MARK: - Streaming

    /// Live event stream, with reconnection.
    ///
    /// The SSE stream has no replay: events emitted while the connection is
    /// down are gone from it forever. So on every reconnect we pull the event
    /// history and re-emit whatever was missed, deduplicated by event ID.
    /// Deltas can't be recovered that way, but the buffered `agent.message`
    /// always can — and that is the one we actually speak.
    public nonisolated func eventStream(for sessionID: String,
                                        previewDeltas: Bool = true,
                                        maxReconnects: Int = 5) -> AsyncThrowingStream<AgentEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                let seen = SeenEvents()
                var attempt = 0

                while !Task.isCancelled {
                    do {
                        try await self.streamOnce(sessionID: sessionID,
                                                  previewDeltas: previewDeltas,
                                                  seen: seen,
                                                  continuation: continuation)
                        // A clean close means the session is done with us.
                        continuation.finish()
                        return
                    } catch is CancellationError {
                        continuation.finish()
                        return
                    } catch {
                        attempt += 1
                        guard attempt <= maxReconnects, !Task.isCancelled else {
                            continuation.finish(throwing: error)
                            return
                        }
                        await self.replayGap(sessionID: sessionID,
                                             seen: seen,
                                             continuation: continuation)
                        let backoff = UInt64(min(8, 1 << (attempt - 1))) * 1_000_000_000
                        try? await Task.sleep(nanoseconds: backoff)
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func streamOnce(sessionID: String,
                            previewDeltas: Bool,
                            seen: SeenEvents,
                            continuation: AsyncThrowingStream<AgentEvent, Error>.Continuation) async throws {
        var path = "/v1/sessions/\(sessionID)/events/stream"
        if previewDeltas {
            // Bracketed query parameter, one value per previewed event type.
            path += "?event_deltas%5B%5D=agent.message"
        }
        var request = try makeRequest(method: "GET", path: path, body: nil)
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")

        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw AgentClientError.badResponse }
        guard (200..<300).contains(http.statusCode) else {
            var body = ""
            for try await line in bytes.lines { body += line }
            throw AgentClientError.http(status: http.statusCode, body: body)
        }

        var parser = SSEParser()
        for try await line in bytes.lines {
            try Task.checkCancellation()
            guard let frame = parser.consume(line: line) else { continue }
            guard let data = frame.data.data(using: .utf8),
                  let event = try? SessionEventDecoder.decode(data) else { continue }

            // Deltas share the previewed message's ID and must not be deduped
            // against it, so only buffered events go through the seen set.
            if case .message(let id, _) = event, !id.isEmpty {
                guard await seen.insert(id) else { continue }
            }
            continuation.yield(event)
        }
    }

    /// Re-emits events that landed while the stream was down.
    private func replayGap(sessionID: String,
                           seen: SeenEvents,
                           continuation: AsyncThrowingStream<AgentEvent, Error>.Continuation) async {
        guard let past = try? await history(for: sessionID) else { return }
        for event in past {
            if case .message(let id, _) = event, !id.isEmpty {
                guard await seen.insert(id) else { continue }
                continuation.yield(event)
            }
        }
    }

    // MARK: - Plumbing

    private func makeRequest(method: String, path: String, body: [String: Any]?) throws -> URLRequest {
        guard config.isComplete else { throw AgentClientError.notConfigured }
        guard let url = URL(string: path, relativeTo: config.baseURL) else {
            throw AgentClientError.badResponse
        }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue(config.apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue(AgentConfig.apiVersion, forHTTPHeaderField: "anthropic-version")
        request.setValue(AgentConfig.betaHeader, forHTTPHeaderField: "anthropic-beta")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        return request
    }

    @discardableResult
    private func perform(method: String, path: String, body: [String: Any]?) async throws -> Data {
        let request = try makeRequest(method: method, path: path, body: body)
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw AgentClientError.badResponse }
        guard (200..<300).contains(http.statusCode) else {
            throw AgentClientError.http(status: http.statusCode,
                                        body: String(data: data, encoding: .utf8) ?? "")
        }
        return data
    }
}

/// Event IDs already delivered, so a reconnect never speaks an answer twice.
actor SeenEvents {
    private var ids: Set<String> = []

    /// Returns true when the ID is new.
    func insert(_ id: String) -> Bool {
        ids.insert(id).inserted
    }
}
