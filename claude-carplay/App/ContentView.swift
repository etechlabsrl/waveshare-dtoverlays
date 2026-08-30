import SwiftUI
import ClaudeAgentKit

/// The phone screen. Used to set the app up and to watch what happened; the
/// driving experience is the CarPlay scene and the voice loop.
struct ContentView: View {

    @ObservedObject var settings: SettingsStore
    @ObservedObject var loop: VoiceLoopController

    var body: some View {
        NavigationStack {
            List {
                statusSection
                if !loop.transcript.isEmpty { transcriptSection }
                connectionSection
                repositorySection
                behaviourSection
            }
            .navigationTitle("Claude in auto")
        }
    }

    // MARK: - Status

    private var statusSection: some View {
        Section {
            HStack {
                Circle()
                    .fill(statusColor)
                    .frame(width: 10, height: 10)
                Text(statusText)
                    .font(.headline)
                Spacer()
                if let activity = loop.activity {
                    Text(activity)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if !loop.partialTranscript.isEmpty {
                Text(loop.partialTranscript)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Button(isActive ? "Ferma" : "Parla con Claude") {
                if isActive { loop.end() } else { loop.begin() }
            }
            .font(.headline)
            .frame(maxWidth: .infinity)
            .disabled(!settings.config.isComplete)

            if !settings.config.isComplete {
                Text("Inserisci API key, agent ID e environment ID per iniziare.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var isActive: Bool {
        switch loop.state {
        case .idle, .failed: return false
        default: return true
        }
    }

    private var statusText: String {
        switch loop.state {
        case .idle: return "Pronto"
        case .connecting: return "Connessione…"
        case .listening: return "Ti ascolto"
        case .working: return "Claude sta lavorando"
        case .speaking: return "Claude sta parlando"
        case .failed(let message): return message
        }
    }

    private var statusColor: Color {
        switch loop.state {
        case .idle: return .secondary
        case .connecting: return .orange
        case .listening: return .green
        case .working: return .blue
        case .speaking: return .purple
        case .failed: return .red
        }
    }

    // MARK: - Transcript

    private var transcriptSection: some View {
        Section("Conversazione") {
            ForEach(loop.transcript.reversed()) { turn in
                VStack(alignment: .leading, spacing: 2) {
                    Text(label(for: turn.speaker))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(turn.text)
                        .font(.callout)
                }
            }
        }
    }

    private func label(for speaker: VoiceLoopController.Turn.Speaker) -> String {
        switch speaker {
        case .driver: return "Tu"
        case .agent: return "Claude"
        case .system: return "App"
        }
    }

    // MARK: - Configuration

    private var connectionSection: some View {
        Section {
            SecureField("sk-ant-…", text: $settings.config.apiKey)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            TextField("agent_…", text: $settings.config.agentID)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            TextField("env_…", text: $settings.config.environmentID)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
        } header: {
            Text("Connessione")
        } footer: {
            Text("Crea agent ed environment una volta sola con scripts/setup-agent.sh. La chiave resta nel Keychain del dispositivo.")
        }
    }

    private var repositorySection: some View {
        Section {
            TextField("https://github.com/owner/repo", text: repositoryBinding(\.url))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            TextField("branch (opzionale)", text: repositoryBinding(\.branch, default: ""))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            SecureField("token GitHub (opzionale)", text: repositoryBinding(\.authorizationToken, default: ""))
        } header: {
            Text("Repository")
        } footer: {
            Text("Montato in \(settings.config.repository?.mountPath ?? "/workspace/repo") nella sandbox della sessione.")
        }
    }

    /// Editing a field of the optional `repository` creates it on first keystroke
    /// and drops it again when the URL is cleared.
    private func repositoryBinding(_ keyPath: WritableKeyPath<AgentConfig.Repository, String>) -> Binding<String> {
        Binding(
            get: { settings.config.repository?[keyPath: keyPath] ?? "" },
            set: { newValue in
                var repository = settings.config.repository ?? AgentConfig.Repository(url: "")
                repository[keyPath: keyPath] = newValue
                settings.config.repository = repository.url.isEmpty ? nil : repository
            }
        )
    }

    private func repositoryBinding(_ keyPath: WritableKeyPath<AgentConfig.Repository, String?>,
                                   default fallback: String) -> Binding<String> {
        Binding(
            get: { settings.config.repository?[keyPath: keyPath] ?? fallback },
            set: { newValue in
                guard var repository = settings.config.repository else { return }
                repository[keyPath: keyPath] = newValue.isEmpty ? nil : newValue
                settings.config.repository = repository
            }
        )
    }

    private var behaviourSection: some View {
        Section {
            Toggle("Loop a mani libere", isOn: $loop.handsFree)
            Toggle("Interrompi a voce mentre parla", isOn: $loop.bargeInEnabled)
        } header: {
            Text("Comportamento")
        } footer: {
            Text("Comandi vocali: ferma, ripeti, continua, annulla, nuova sessione.")
        }
    }
}
