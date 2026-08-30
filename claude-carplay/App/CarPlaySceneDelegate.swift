import CarPlay
import Combine

/// The car screen.
///
/// Built to the rules for a CarPlay **voice-based conversational app**:
///
/// * *"Must have a primary modality of voice upon launch."* The loop starts
///   when the scene connects — the driver never has to reach for the screen.
/// * *"Recording features may be used, but only in conjunction with the voice
///   control template."* The template is presented for every non-idle state
///   and dismissed on idle, which is exactly when the microphone is open.
/// * *"Don't show text or imagery in response to queries."* Claude's answers
///   are spoken, never drawn: the list shows only what the app is doing, and
///   the transcript lives on the phone.
///
/// Two templates deep, well inside the depth limit of 3 for this category.
@MainActor
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {

    private var interfaceController: CPInterfaceController?
    private var listTemplate: CPListTemplate?
    private var voiceTemplate: CPVoiceControlTemplate?
    private var cancellables = Set<AnyCancellable>()

    private var loop: VoiceLoopController { AppEnvironment.shared.loop }

    // MARK: - Scene lifecycle

    func templateApplicationScene(_ scene: CPTemplateApplicationScene,
                                  didConnect interfaceController: CPInterfaceController) {
        self.interfaceController = interfaceController

        let template = makeRootTemplate()
        listTemplate = template
        interfaceController.setRootTemplate(template, animated: true, completion: nil)

        observeLoop()

        // Voice is the primary modality: start listening on connect rather than
        // waiting for a tap. `begin()` is a no-op if a turn is already running.
        loop.begin()
    }

    func templateApplicationScene(_ scene: CPTemplateApplicationScene,
                                  didDisconnectInterfaceController interfaceController: CPInterfaceController) {
        cancellables.removeAll()
        self.interfaceController = nil
        listTemplate = nil
        voiceTemplate = nil
        loop.end()
    }

    // MARK: - Templates

    private func makeRootTemplate() -> CPListTemplate {
        let template = CPListTemplate(title: "Claude", sections: [])
        template.updateSections([makeSection()])
        return template
    }

    private func makeSection() -> CPListSection {
        let talk = CPListItem(text: "Parla con Claude", detailText: statusDetail)
        talk.handler = { [weak self] _, completion in
            self?.loop.begin()
            completion()
        }

        let repeatItem = CPListItem(text: "Ripeti l'ultima risposta", detailText: nil)
        repeatItem.handler = { [weak self] _, completion in
            self?.loop.repeatLastAnswer()
            completion()
        }

        let interrupt = CPListItem(text: "Interrompi Claude", detailText: nil)
        interrupt.handler = { [weak self] _, completion in
            self?.loop.interruptAgent()
            completion()
        }

        let reset = CPListItem(text: "Nuova sessione", detailText: nil)
        reset.handler = { [weak self] _, completion in
            self?.loop.resetSession()
            completion()
        }

        return CPListSection(items: [talk, repeatItem, interrupt, reset])
    }

    private var statusDetail: String {
        switch loop.state {
        case .idle: return "Pronto"
        case .connecting: return "Connessione…"
        case .listening: return "Ti ascolto"
        case .working: return loop.activity.map { "Claude: \($0)" } ?? "Claude sta lavorando"
        case .speaking: return "Claude sta parlando"
        case .failed(let message): return message
        }
    }

    // MARK: - State

    private func observeLoop() {
        loop.$state
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] state in
                MainActor.assumeIsolated {
                    self?.refreshList()
                    self?.syncVoiceTemplate(for: state)
                }
            }
            .store(in: &cancellables)

        loop.$activity
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshList() }
            }
            .store(in: &cancellables)
    }

    private func refreshList() {
        listTemplate?.updateSections([makeSection()])
    }

    /// The voice-control modal is shown for the whole active cycle rather than
    /// per phase: presenting and dismissing it on every transition flashes the
    /// car screen several times per turn.
    private func syncVoiceTemplate(for state: VoiceLoopController.LoopState) {
        switch state {
        case .connecting, .listening, .working, .speaking:
            presentVoiceTemplateIfNeeded()
            voiceTemplate?.activateVoiceControlState(withIdentifier: identifier(for: state))
        case .idle, .failed:
            dismissVoiceTemplateIfNeeded()
        }
    }

    private func identifier(for state: VoiceLoopController.LoopState) -> String {
        switch state {
        case .connecting: return "connecting"
        case .listening: return "listening"
        case .working: return "working"
        case .speaking: return "speaking"
        case .idle, .failed: return "connecting"
        }
    }

    private func presentVoiceTemplateIfNeeded() {
        guard voiceTemplate == nil, let interfaceController else { return }

        let states = [
            CPVoiceControlState(identifier: "connecting",
                                titleVariants: ["Connessione…"], image: nil, repeats: false),
            CPVoiceControlState(identifier: "listening",
                                titleVariants: ["Ti ascolto…", "Parla pure"], image: nil, repeats: true),
            CPVoiceControlState(identifier: "working",
                                titleVariants: ["Claude sta lavorando…"], image: nil, repeats: true),
            CPVoiceControlState(identifier: "speaking",
                                titleVariants: ["Di' \"ferma\" per interrompere"], image: nil, repeats: false)
        ]

        let template = CPVoiceControlTemplate(voiceControlStates: states)
        voiceTemplate = template
        interfaceController.presentTemplate(template, animated: true, completion: nil)
    }

    private func dismissVoiceTemplateIfNeeded() {
        guard voiceTemplate != nil, let interfaceController else { return }
        voiceTemplate = nil
        interfaceController.dismissTemplate(animated: true, completion: nil)
    }
}
