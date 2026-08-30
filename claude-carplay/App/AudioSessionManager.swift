import AVFoundation
import os

/// Owns the shared `AVAudioSession`.
///
/// The whole app runs in one configuration — `.playAndRecord` + `.voiceChat` —
/// and never switches. That choice is deliberate:
///
/// * `.voiceChat` turns on the system's echo canceller, which is what makes
///   barge-in possible at all: without it the recogniser hears the synthesizer
///   and the app argues with itself.
/// * Staying in one category avoids a route change between every listen and
///   speak turn — each of those is an audible gap of roughly half a second in
///   the car, several times a minute.
///
/// The cost is real and worth stating: over Bluetooth this pins the car to the
/// hands-free profile (narrowband), so the synthesized voice sounds like a
/// phone call rather than music. Over a wired CarPlay connection it does not
/// apply.
enum AudioSessionManager {

    private static let log = Logger(subsystem: "eu.deepinclusion.claudecarplay", category: "audio")

    static func activate() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord,
                                mode: .voiceChat,
                                options: [.allowBluetooth, .allowBluetoothA2DP, .duckOthers])
        try session.setActive(true, options: [])
        log.debug("audio session active, route: \(session.currentRoute.outputs.map(\.portType.rawValue).joined(separator: ","), privacy: .public)")
    }

    static func deactivate() {
        do {
            try AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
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
