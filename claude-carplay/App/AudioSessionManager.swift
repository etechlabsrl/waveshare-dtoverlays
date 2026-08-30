import AVFoundation
import os

/// Owns the shared `AVAudioSession`, and releases it as soon as the voice turn
/// is over.
///
/// The lifecycle here is dictated by the CarPlay Developer Guide, not by
/// convenience. Two rules from it shape this file:
///
/// * *"Only activate your audio session the moment you are ready to play
///   audio."* Activating it stops whatever the car was playing — someone's FM
///   radio dies the instant we go active. So the session is activated per turn
///   and deactivated when the loop goes quiet, never held for the drive.
/// * *"Recording features may be used, but only in conjunction with the voice
///   control template."* Recording is otherwise unsupported in CarPlay; the
///   exception for conversational apps is conditional on that template being
///   on screen. `VoiceLoopController` and `CarPlaySceneDelegate` keep the two
///   in lockstep: any non-idle state both opens the microphone and presents
///   the template.
///
/// `.voiceChat` is the mode because it enables the system echo canceller,
/// without which barge-in makes the app argue with its own synthesizer. The
/// cost is that over Bluetooth it pins the car to the hands-free profile, so
/// the synthesized voice sounds like a phone call; over a wired CarPlay
/// connection it does not apply.
enum AudioSessionManager {

    private static let log = Logger(subsystem: "eu.deepinclusion.claudecarplay", category: "audio")

    /// Call immediately before opening the microphone, not at launch.
    static func activateForVoice() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord,
                                mode: .voiceChat,
                                options: [.allowBluetooth, .allowBluetoothA2DP, .duckOthers])
        try session.setActive(true, options: [])
        log.debug("audio active, route: \(session.currentRoute.outputs.map(\.portType.rawValue).joined(separator: ","), privacy: .public)")
    }

    /// Call as soon as voice services stop, so the car's own audio resumes.
    static func deactivate() {
        do {
            try AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
            log.debug("audio released")
        } catch {
            log.error("deactivate failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// True when audio is currently routed through a car (CarPlay or Bluetooth HFP).
    static var isConnectedToCar: Bool {
        AVAudioSession.sharedInstance().currentRoute.outputs.contains { output in
            output.portType == .carAudio || output.portType == .bluetoothHFP
        }
    }
}
