import Foundation

/// Connection settings for the Anthropic Managed Agents API.
///
/// `agentID` and `environmentID` are created once with `scripts/setup-agent.sh`;
/// the app only ever creates *sessions* against them.
public struct AgentConfig: Sendable, Equatable, Codable {
    public static let betaHeader = "managed-agents-2026-04-01"
    public static let apiVersion = "2023-06-01"

    public var apiKey: String
    public var agentID: String
    public var environmentID: String
    public var baseURL: URL
    /// Optional GitHub repo mounted into the session sandbox.
    public var repository: Repository?

    public struct Repository: Sendable, Equatable, Codable {
        public var url: String
        public var branch: String?
        public var mountPath: String
        /// GitHub PAT. Stored in the Keychain, never in the bundle.
        public var authorizationToken: String?

        public init(url: String, branch: String? = nil,
                    mountPath: String = "/workspace/repo",
                    authorizationToken: String? = nil) {
            self.url = url
            self.branch = branch
            self.mountPath = mountPath
            self.authorizationToken = authorizationToken
        }
    }

    public init(apiKey: String,
                agentID: String,
                environmentID: String,
                baseURL: URL = URL(string: "https://api.anthropic.com")!,
                repository: Repository? = nil) {
        self.apiKey = apiKey
        self.agentID = agentID
        self.environmentID = environmentID
        self.baseURL = baseURL
        self.repository = repository
    }

    public var isComplete: Bool {
        !apiKey.isEmpty && !agentID.isEmpty && !environmentID.isEmpty
    }
}
