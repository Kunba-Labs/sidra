import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

/// The voice session on the Lock Screen and in the Dynamic Island: the microphone's state, the time, and Stop.
/// The app starts and ends it (VoiceBadge in Assistant.swift). No live waveform: iOS limits how often this redraws.
@main
struct SidraLiveBundle: WidgetBundle {
    var body: some Widget { VoiceLiveActivity() }
}

// ponytail: the system font and colours by value; link SidraDesign if this grows past one card
private let ground = Color(red: 0x0c / 255, green: 0x0e / 255, blue: 0x12 / 255)
private let raised = Color(red: 0x23 / 255, green: 0x2a / 255, blue: 0x33 / 255)
private let muted = Color(red: 0x82 / 255, green: 0x8b / 255, blue: 0x98 / 255)
private let gradient = LinearGradient(colors: [Color(red: 0.84, green: 0.71, blue: 0.95), Color(red: 0.95, green: 0.64, blue: 0.53),
                                               Color(red: 0.91, green: 0.54, blue: 0.31), Color(red: 0.72, green: 0.60, blue: 0.23)],
                                      startPoint: .leading, endPoint: .trailing)

private extension VoiceBadgeMode {
    var text: String {
        switch self {
        case .listening: "Microphone on"
        case .muted: "Microphone muted"
        case .paused: "Paused by another app"
        }
    }
    var symbol: String { self == .listening ? "mic.fill" : self == .muted ? "mic.slash.fill" : "pause.fill" }
}

private struct Orb: View {
    let mode: VoiceBadgeMode
    var body: some View {
        Circle().fill(mode == .listening ? AnyShapeStyle(gradient) : AnyShapeStyle(muted))
    }
}

private struct StopButton: View {
    var body: some View {
        Button(intent: StopVoiceIntent()) {
            Text("Stop").font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                .padding(.horizontal, 16).frame(height: 36).background(raised, in: Capsule())
        }
        .buttonStyle(.plain).accessibilityLabel("Stop the voice session")
    }
}

struct VoiceLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: VoiceActivityAttributes.self) { context in
            HStack(spacing: 12) {
                Orb(mode: context.state.mode).frame(width: 34, height: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Sidra voice session").font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                    HStack(spacing: 6) {
                        Text(context.state.mode.text)
                        Text(context.attributes.started, style: .timer).monospacedDigit()
                    }
                    .font(.system(size: 13)).foregroundStyle(muted)
                }
                Spacer(minLength: 8)
                StopButton()
            }
            .padding(14)
            .activityBackgroundTint(ground).activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Orb(mode: context.state.mode).frame(width: 30, height: 30).padding(.leading, 4) }
                DynamicIslandExpandedRegion(.center) {
                    VStack(spacing: 2) {
                        Text(context.state.mode.text).font(.system(size: 14, weight: .semibold))
                        Text(context.attributes.started, style: .timer).font(.system(size: 12)).monospacedDigit().foregroundStyle(muted).multilineTextAlignment(.center)
                    }
                }
                DynamicIslandExpandedRegion(.trailing) { StopButton() }
            } compactLeading: {
                Orb(mode: context.state.mode).frame(width: 18, height: 18)
            } compactTrailing: {
                Image(systemName: context.state.mode.symbol).font(.system(size: 12, weight: .semibold)).foregroundStyle(muted)
            } minimal: {
                Orb(mode: context.state.mode).frame(width: 16, height: 16)
            }
        }
    }
}
