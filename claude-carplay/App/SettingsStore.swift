import Foundation
import Security
import Combine
import ClaudeAgentKit

/// Persists the `AgentConfig` in the Keychain.
///
/// The API key and the GitHub token are the only real secrets in this app and
/// neither is ever compiled into the bundle: the user pastes their own on the
/// settings screen. An app binary is not a safe place for a key that can spend
/// money, and a shipped one would be extractable by anyone who downloads it.
@MainActor
final class SettingsStore: ObservableObject {

    private static let service = "eu.deepinclusion.claudecarplay"
    private static let account = "agent-config"

    @Published var config: AgentConfig {
        didSet { save() }
    }

    init() {
        self.config = Self.load() ?? AgentConfig(apiKey: "", agentID: "", environmentID: "")
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(config) else { return }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: Self.account
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            // Readable while the loop runs in the background with the screen
            // locked, but never migrated to another device.
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]

        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            SecItemAdd(query.merging(attributes) { $1 } as CFDictionary, nil)
        }
    }

    private static func load() -> AgentConfig? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return try? JSONDecoder().decode(AgentConfig.self, from: data)
    }
}

/// Shared state, because the phone scene and the CarPlay scene drive the same
/// conversation and must never own separate copies of it.
@MainActor
final class AppEnvironment {
    static let shared = AppEnvironment()

    let settings: SettingsStore
    let loop: VoiceLoopController

    private var cancellable: AnyCancellable?

    private init() {
        let settings = SettingsStore()
        self.settings = settings
        self.loop = VoiceLoopController(config: settings.config)
        cancellable = settings.$config.sink { [loop] newValue in
            MainActor.assumeIsolated { loop.update(config: newValue) }
        }
    }
}
