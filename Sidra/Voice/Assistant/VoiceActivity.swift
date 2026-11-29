import Foundation
#if os(iOS)
import ActivityKit
import AppIntents
#endif

/// What the Lock Screen says about the microphone during a voice session.
enum VoiceBadgeMode: String, Codable, Hashable, Sendable { case listening, muted, paused }

extension Notification.Name { static let sidraStopVoice = Notification.Name("sidra.stopVoice") }

// This file is in the app and in the SidraLive extension: the Live Activity's data and its Stop button.
#if os(iOS)
struct VoiceActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable { var mode: VoiceBadgeMode }
    var started: Date
}

/// The Stop button on the Lock Screen and in the Dynamic Island. iOS runs it in the app, not in the extension.
struct StopVoiceIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Stop the voice session"
    func perform() async throws -> some IntentResult {
        await MainActor.run { NotificationCenter.default.post(name: .sidraStopVoice, object: nil) }
        // Also when no session object answers (iOS started Sidra only for this tap): the card must not stay.
        for a in Activity<VoiceActivityAttributes>.activities { await a.end(nil, dismissalPolicy: .immediate) }
        return .result()
    }
}
#endif
